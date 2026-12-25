// 刪除類判定。只對不容易復原、而且看得出目標的刪除跳出確認框。
import type { GateInput, GateIo, Verdict } from './io'
import { PASS, mergeVerdicts } from './io'
import { gitCommand } from './push-gate'
import { isAbsolutePath, resolvePath } from './shell-segments'
import type { Arg, Segment } from './shell-segments'

const STATUS_TIMEOUT_MS = 10_000
const LIST_LIMIT = 20
// reset --hard 逐一查看磁碟的路徑上限，超過時直接跳框。
const RESET_PATH_LIMIT = 500
const REMOVE_COMMANDS = new Set(['rm', 'unlink', 'rmdir', 'remove-item', 'ri', 'del', 'erase', 'rd'])
// 開關寫成 /q 這種形式的 cmd 命令。
const SLASH_SWITCH_COMMANDS = new Set(['del', 'erase', 'rd', 'rmdir'])
const TEMPORARY_BRANCH = /^(backup\/|refactor\/tidy-)/u
const POWERSHELL_VALUE_PARAMETERS = ['-filter', '-include', '-exclude', '-stream', '-erroraction', '-ea', '-warningaction', '-errorvariable', '-ev']

const PATH_PARAMETERS = ['path', 'literalpath', 'pspath', 'lp']

// 命令無法完整解析時，原文含這些寫法就跳框。
const DELETE_TEXT = /\b(rm|unlink|rmdir|del|erase|rd|ri)\s|\bRemove-Item\b|\bgit\b[\s\S]*?\b(tag\s+(-d|--delete)|branch\s+-\w*[dD]|stash\s+(drop|clear)|reset\s+--hard|worktree\s+remove)\b/iu

const ask = (text: string): Verdict => ({ kind: 'ask', text })

/** PowerShell 可以把路徑寫成 -Path:目標，參數名稱可以縮寫。 */
function boundPaths(arg: Arg): Arg[] {
  const [, name, text] = /^-([a-z]+):(.+)$/isu.exec(arg.text) ?? []
  if (name === undefined || text === undefined) return []
  const isPath = PATH_PARAMETERS.some(parameter => parameter.startsWith(name.toLowerCase()))
  return isPath ? splitPaths(text, arg) : []
}

/** PowerShell 的路徑可以用逗號列出多個。 */
function splitPaths(text: string, arg: Arg): Arg[] {
  // 引數含變數時逐項判定，同一串裡的字面路徑照常檢查。
  return text.split(',').filter(part => part !== '').map(part => ({ text: part, hasVariable: arg.hasVariable && /[$`]|\(…\)/u.test(part) }))
}

/** 引數中指向檔案系統的目標。 */
function removeTargets(segment: Segment, isPowerShell: boolean): Arg[] {
  const targets: Arg[] = []
  let isOptionEnd = false
  for (let index = 1; index < segment.args.length; index++) {
    const arg = segment.args[index] as Arg
    if (!isOptionEnd && arg.text === '--') { isOptionEnd = true; continue }
    if (!isOptionEnd && arg.text.startsWith('-')) {
      if (isPowerShell) targets.push(...boundPaths(arg))
      if (POWERSHELL_VALUE_PARAMETERS.includes(arg.text.toLowerCase())) index++
      continue
    }
    if (SLASH_SWITCH_COMMANDS.has(segment.name) && /^\/[A-Za-z?](:.*)?$/u.test(arg.text)) continue
    targets.push(...(isPowerShell ? splitPaths(arg.text, arg) : [arg]))
  }
  return targets
}

function isUnder(path: string, root: string): boolean {
  return path.toLowerCase().startsWith(`${root.toLowerCase()}\\`)
}

/** 目標位於暫存位置之下。暫存目錄本身不算。 */
function isTemporary(target: string, path: string, isBash: boolean, temporaryRoots: readonly string[]): boolean {
  if (temporaryRoots.some(root => isUnder(path, root))) return true
  if (/\\\.local\\ai-sessions\\scratch\\./iu.test(path)) return true
  return isBash && target.startsWith('/tmp/') && /^\\tmp\\./u.test(path)
}

async function judgeRemove(io: GateIo, input: GateInput): Promise<Verdict> {
  const outside: string[] = []
  let roots: string[] | undefined
  for (const segment of input.segments) {
    if (!REMOVE_COMMANDS.has(segment.name)) continue
    const { isPowerShell } = segment
    let targets = removeTargets(segment, isPowerShell)
    // PowerShell 的目標可以由管線傳入。
    if (targets.length === 0 && isPowerShell) targets = segment.pipeInput.flatMap(arg => arg.text.startsWith('-') ? boundPaths(arg) : splitPaths(arg.text, arg))
    for (const target of targets) {
      // 變數與相對路徑看不出實際位置，由規則要求先以文字詢問。
      if (target.hasVariable || !(isAbsolutePath(target.text) || /^~($|[\\/])/u.test(target.text))) continue
      const path = resolvePath(target.text, undefined, input.home)
      if (path === undefined) continue
      roots ??= (await io.temporaryRoots()).flatMap(root => resolvePath(root, undefined, input.home) ?? [])
      if (!isTemporary(target.text, path, !isPowerShell, roots)) outside.push(target.text)
    }
  }
  if (outside.length === 0) return PASS
  return ask(`要刪除暫存目錄以外的檔案或資料夾：\n${[...new Set(outside)].map(path => `- ${path}`).join('\n')}`)
}

/** 短旗標可以併寫（-df）。只認 branch 與 worktree remove 會併寫的字母，避免把 -creatordate 之類的值當旗標。 */
function hasFlag(args: readonly Arg[], short: string, long: string): boolean {
  return args.some(arg => arg.text === long || (/^-[dDfrqv]+$/u.test(arg.text) && arg.text.includes(short)))
}

/** Git Bash 的 /tmp 實際是系統暫存目錄。 */
async function toRealPath(io: GateIo, path: string, segment: Segment, home: string): Promise<string> {
  if (segment.isPowerShell || !/^\\tmp(\\|$)/u.test(path)) return path
  const [root] = await io.temporaryRoots()
  return root === undefined ? path : resolvePath(root + path.slice(4), undefined, home) ?? path
}

/** 這一段 git 命令實際執行的目錄。看不出來時回傳 undefined。 */
function gitDirectory(segment: Segment, directories: readonly Arg[], home: string): string | undefined {
  let directory = segment.cwd === undefined ? undefined : resolvePath(segment.cwd, undefined, home)
  for (const next of directories) {
    if (next.hasVariable) return undefined
    directory = resolvePath(next.text, directory, home)
  }
  return directory
}

/** reset --hard 會覆寫的未追蹤檔案。無法確認或路徑太多時回傳 undefined。 */
async function overwrittenFiles(io: GateIo, directory: string, target: string): Promise<string[] | undefined> {
  const git = async (argv: readonly string[]): Promise<string | undefined> => {
    const result = await io.run(['git', ...argv], STATUS_TIMEOUT_MS)
    return result.exitCode === 0 && result.isTruncated !== true ? result.stdout : undefined
  }
  const top = (await git(['-C', directory, 'rev-parse', '--show-toplevel']))?.trim()
  if (top === undefined || top === '') return undefined
  // 目標版本有、索引沒有的路徑；磁碟上同名的檔案不在版控內，會被直接蓋掉。
  const listed = await git(['-C', top, 'diff', '--cached', '--name-only', '--diff-filter=D', '--no-renames', '--no-relative', '-z', target, '--'])
  if (listed === undefined) return undefined
  const paths = listed.split('\0').filter(path => path !== '')
  if (paths.length > RESET_PATH_LIMIT) return undefined
  const found: string[] = []
  const parents = new Set<string>()
  for (const path of paths) {
    if (await io.exists(`${top}/${path}`)) { found.push(path); continue }
    const parts = path.split('/')
    for (let length = 1; length < parts.length; length++) parents.add(parts.slice(0, length).join('/'))
  }
  // 目標版本的目錄位置上若是未追蹤的檔案，該檔案同樣會被蓋掉。--directory 避免展開整個未追蹤的目錄。
  const blocking: string[] = []
  for (const parent of parents) if (await io.exists(`${top}/${parent}`)) blocking.push(parent)
  if (blocking.length > 0) {
    const others = await git(['-C', top, 'ls-files', '--others', '--directory', '-z', '--', ...blocking.map(path => `:(literal)${path}`)])
    if (others === undefined) return undefined
    const untracked = new Set(others.split('\0'))
    found.push(...blocking.filter(path => untracked.has(path)))
  }
  return found
}

function listFiles(files: readonly string[]): string {
  const shown = files.slice(0, LIST_LIMIT).map(file => `- ${file}`)
  if (files.length > LIST_LIMIT) shown.push(`另有 ${files.length - LIST_LIMIT} 個`)
  return shown.join('\n')
}

/**
 * 目錄內會遺失的改動。確定目錄不存在時放行，由 git 自行回報錯誤；查詢失敗時跳框。
 * resetTarget 是 reset --hard 的目標版本，另外檢查會被覆寫的未追蹤檔案。
 */
async function judgeUncommitted(io: GateIo, directory: string, untracked: 'no' | 'all', action: string, resetTarget?: string): Promise<Verdict> {
  const unknown = ask(`${action}，但無法確認有沒有未提交的改動。\n目錄：${directory}`)
  try {
    if (!await io.exists(directory)) return PASS
    const result = await io.run(['git', '-C', directory, 'status', '--porcelain', `--untracked-files=${untracked}`], STATUS_TIMEOUT_MS)
    if (result.exitCode !== 0) return unknown
    const files = result.stdout.split(/\r?\n/u).filter(line => line.trim() !== '').map(line => line.trim())
    const changed = files.length === 0 ? PASS : ask(`${action}，下列未提交的改動會遺失：\n目錄：${directory}\n${listFiles(files)}`)
    if (resetTarget === undefined) return changed
    const overwritten = await overwrittenFiles(io, directory, resetTarget)
    if (overwritten === undefined) {
      return mergeVerdicts([changed, ask(`${action}，但無法確認會不會覆寫未追蹤的檔案。\n目錄：${directory}`)])
    }
    return overwritten.length === 0 ? changed : mergeVerdicts([changed, ask(`${action}，下列未追蹤的檔案會被覆寫：\n目錄：${directory}\n${listFiles(overwritten)}`)])
  } catch {
    return unknown
  }
}

/** -- 之後的引數都是位置引數，即使以 - 開頭。 */
function splitOptions(args: readonly Arg[]): { options: Arg[]; positionals: Arg[] } {
  const at = args.findIndex(arg => arg.text === '--')
  const head = at < 0 ? args : args.slice(0, at)
  const tail = at < 0 ? [] : args.slice(at + 1)
  return { options: head.filter(arg => arg.text.startsWith('-')), positionals: [...head.filter(arg => !arg.text.startsWith('-')), ...tail] }
}

async function judgeGit(io: GateIo, segment: Segment, home: string): Promise<Verdict> {
  const git = gitCommand(segment)
  if (git === undefined) return PASS
  const { subcommand, rest, directories } = git
  const command = segment.args.map(arg => arg.text).join(' ')
  const { options, positionals } = splitOptions(rest)
  const lost = (action: string): Verdict => segment.isDirectoryLost && !directories.some(arg => arg.hasVariable)
    ? ask(`${action}，但看不出在哪個目錄執行（前面的 popd、pushd 或 cd 推算不出目錄）。\n${command}`)
    : PASS

  if (subcommand === 'tag') {
    return options.some(arg => arg.text === '-d' || arg.text === '--delete') ? ask(`要刪除標籤：\n${command}`) : PASS
  }
  if (subcommand === 'branch') {
    const isForced = hasFlag(options, 'D', '-D') || (hasFlag(options, 'd', '--delete') && hasFlag(options, 'f', '--force'))
    if (!isForced) return PASS
    const names = positionals.filter(arg => !arg.hasVariable && !TEMPORARY_BRANCH.test(arg.text)).map(arg => arg.text)
    return names.length === 0 ? PASS : ask(`要強制刪除分支，尚未合併的 commit 可能遺失：\n${names.map(name => `- ${name}`).join('\n')}`)
  }
  if (subcommand === 'stash') {
    const action = rest[0]?.text
    return action === 'drop' || action === 'clear' ? ask(`要刪除暫存的改動（stash）：\n${command}`) : PASS
  }
  if (subcommand === 'reset') {
    if (!options.some(arg => arg.text === '--hard')) return PASS
    const action = '要執行 git reset --hard'
    const directory = gitDirectory(segment, directories, home)
    if (directory === undefined) return lost(action)
    const target = positionals[0]
    if (target?.hasVariable === true) return ask(`${action}，目標版本是變數，無法確認會覆寫哪些檔案。\n${command}`)
    return judgeUncommitted(io, await toRealPath(io, directory, segment, home), 'no', action, target?.text ?? 'HEAD')
  }
  if (subcommand === 'worktree' && rest[0]?.text === 'remove') {
    if (!hasFlag(options, 'f', '--force')) return PASS
    const action = '要強制移除工作樹'
    const target = positionals[1]
    if (target === undefined || target.hasVariable) return PASS
    const path = resolvePath(target.text, gitDirectory(segment, directories, home), home)
    return path === undefined ? lost(action) : judgeUncommitted(io, await toRealPath(io, path, segment, home), 'all', action)
  }
  return PASS
}

export async function judgeDelete(io: GateIo, input: GateInput): Promise<Verdict> {
  const verdicts: Verdict[] = []
  if (!input.isComplete && DELETE_TEXT.test(input.command)) verdicts.push(ask('命令無法完整解析，而且看起來會刪除內容。'))
  verdicts.push(await judgeRemove(io, input))
  for (const segment of input.segments) verdicts.push(await judgeGit(io, segment, input.home))
  return mergeVerdicts(verdicts)
}
