// 推送類判定。推送只經單一入口，確認框內容取自入口的通過紀錄，不從命令文字推導 repo 或 SHA。
import type { GateInput, GateIo, Verdict } from './io'
import { PASS, mergeVerdicts } from './io'
import { commandName, resolvePath } from './shell-segments'
import type { Arg, Segment } from './shell-segments'

export const ENTRY_NAME = 'Invoke-GatedPush.ps1'
const STANDARD_ENTRY = `~/.ai-agents/scripts/${ENTRY_NAME}`
const DESCRIBE_TIMEOUT_MS = 60_000

const USAGE = `推送只能經由固定入口。先執行 pwsh -NoProfile -File ${STANDARD_ENTRY} -Check -Ref <分支或 refs/tags/標籤>，通過後單獨執行它印出的 -ConfirmPlan 命令。刪除遠端分支用 -Check -DeleteBranch <分支>，改寫遠端歷史另加 -AllowRewrite -Backup <分支或 SHA> -Reason <一句話>。`

const deny = (text: string): Verdict => ({ kind: 'deny', text })

// git 在子命令之前、會吃掉下一個引數的全域選項。
const GIT_VALUE_OPTIONS = new Set(['-C', '-c', '--git-dir', '--work-tree', '--namespace', '--config-env', '--super-prefix', '--attr-source'])

/** git 子命令與其後的引數。-C 的值另外回傳。 */
export function gitCommand(segment: Segment): { subcommand: string; rest: Arg[]; directories: Arg[] } | undefined {
  if (segment.name !== 'git') return undefined
  const directories: Arg[] = []
  let index = 1
  while (index < segment.args.length) {
    const text = segment.args[index]?.text ?? ''
    if (!text.startsWith('-')) break
    if (GIT_VALUE_OPTIONS.has(text)) {
      const value = segment.args[index + 1]
      if (text === '-C' && value !== undefined) directories.push(value)
      index += 2
      continue
    }
    index++
  }
  const subcommand = segment.args[index]
  if (subcommand === undefined || subcommand.hasVariable) return undefined
  return { subcommand: subcommand.text, rest: segment.args.slice(index + 1), directories }
}

function isGitPush(segment: Segment): boolean {
  const git = gitCommand(segment)
  if (git === undefined) return false
  return git.subcommand === 'push' || (git.subcommand === 'subtree' && git.rest.some(arg => arg.text === 'push'))
}

// 只輸出或搜尋文字的命令，引數中出現 git push 不代表要推送。
const TEXT_COMMANDS = new Set(['echo', 'printf', 'rg', 'grep', 'egrep', 'fgrep', 'findstr', 'cat', 'man', 'which', 'type', 'write', 'write-output', 'write-host', 'write-verbose', 'write-warning', 'write-error', 'write-information', 'select-string', 'sls', 'get-content', 'get-command', 'gcm', 'get-help', 'help'])

/** 切段器沒有辨認出的前置寫法：引數中仍有依序出現、沒加引號的 git 與 push。 */
function mentionsGitPush(segment: Segment): boolean {
  if (segment.name === 'git' || TEXT_COMMANDS.has(segment.name)) return false
  const words = segment.args.filter(arg => arg.isQuoted !== true).map(arg => arg.text)
  const at = words.findIndex(word => commandName(word) === 'git')
  return at >= 0 && words.slice(at + 1).includes('push')
}

/** 參數名稱可以縮寫，因此比對前綴。 */
function hasParameter(args: readonly Arg[], name: string, minimum: number): boolean {
  return args.some(arg => {
    const option = (arg.text.split(':', 1)[0] ?? '').toLowerCase()
    return option.startsWith('-') && option.length > minimum && name.startsWith(option.slice(1))
  })
}

interface EntryCall {
  script: Arg
  parameters: Arg[]
}

/** 這一段執行腳本檔時回傳腳本與其參數。 */
export function scriptCall(segment: Segment): EntryCall | undefined {
  const first = segment.args[0]
  if (first === undefined) return undefined
  if (segment.name === 'pwsh' || segment.name === 'powershell') {
    for (let index = 1; index < segment.args.length; index++) {
      const arg = segment.args[index] as Arg
      const option = arg.text.toLowerCase()
      if (option === '-file' || option === '-f') {
        const script = segment.args[index + 1]
        return script === undefined ? undefined : { script, parameters: segment.args.slice(index + 2) }
      }
      if (/\.ps1$/iu.test(arg.text)) return { script: arg, parameters: segment.args.slice(index + 1) }
    }
    return undefined
  }
  if (first.hasVariable || segment.name.endsWith('.ps1')) return { script: first, parameters: segment.args.slice(1) }
  return undefined
}

/** 腳本路徑是否為攔截認得的位置：使用者目錄下的固定位置，或 plugin 所在 repo 的 scripts。 */
export function isTrustedScript(io: GateIo, script: Arg, home: string, name: string): boolean {
  if (script.hasVariable) return false
  const actual = resolvePath(script.text, undefined, home)?.toLowerCase()
  if (actual === undefined) return false
  return [`${home}\\.ai-agents\\scripts\\${name}`, `${io.pluginRoot}\\..\\..\\scripts\\${name}`]
    .some(candidate => resolvePath(candidate, undefined, home)?.toLowerCase() === actual)
}

function standardPlanId(io: GateIo, input: GateInput): string | undefined {
  const [segment, ...others] = input.segments
  if (segment === undefined || others.length > 0 || !input.isComplete || segment.hasRedirect || segment.isNested) return undefined
  if (segment.args.length !== 6 || segment.name !== 'pwsh') return undefined
  const [, noProfile, file, script, option, planId] = segment.args as [Arg, Arg, Arg, Arg, Arg, Arg]
  if (noProfile.text.toLowerCase() !== '-noprofile' || file.text.toLowerCase() !== '-file' || option.text.toLowerCase() !== '-confirmplan') return undefined
  if (!isTrustedScript(io, script, input.home, ENTRY_NAME)) return undefined
  if (planId.hasVariable || !/^[0-9a-f]{12}$/u.test(planId.text)) return undefined
  // 命令原文不得另有換行、串接或指定之類被略過的內容。
  return /^\s*pwsh(\.exe)?\s[^\r\n;|&`$(){}<>#]*\s*$/iu.test(input.command) ? planId.text : undefined
}

async function describe(io: GateIo, planId: string): Promise<Verdict> {
  const local = `${io.pluginRoot}\\..\\..\\scripts\\${ENTRY_NAME}`
  const script = await io.exists(local) ? local : `${await io.home()}\\.ai-agents\\scripts\\${ENTRY_NAME}`
  const failed = (reason: string): Verdict => deny(`攔截程式出錯，無法取得推送內容，命令沒有執行（${reason}）。`)
  let result: { exitCode: number; stdout: string }
  try {
    result = await io.run(['pwsh', '-NoProfile', '-NonInteractive', '-File', script, '-ConfirmPlan', planId, '-Describe'], DESCRIBE_TIMEOUT_MS)
  } catch {
    return failed('入口無法執行或逾時')
  }
  if (result.exitCode !== 0) return failed(`入口結束碼 ${result.exitCode}`)
  let parsed: unknown
  try { parsed = JSON.parse(result.stdout.trim()) } catch { return failed('入口的輸出無法解析') }
  const { decision, text } = (parsed ?? {}) as { decision?: unknown; text?: unknown }
  if (typeof text !== 'string') return failed('入口的輸出無法解析')
  if (decision === 'allow') return PASS
  if (decision === 'ask') return { kind: 'ask', text }
  if (decision === 'deny') return deny(text)
  return failed('入口的輸出無法解析')
}

export async function judgePush(io: GateIo, input: GateInput): Promise<Verdict> {
  const verdicts: Verdict[] = []
  if (!input.isComplete && /\bgit\b[\s\S]*?\bpush\b/iu.test(input.command)) {
    verdicts.push(deny(`命令無法完整解析而且含有 git push，已拒絕。${USAGE}`))
  }
  if (input.segments.some(segment => isGitPush(segment) || mentionsGitPush(segment))) verdicts.push(deny(USAGE))

  let confirms = false
  for (const segment of input.segments) {
    const call = scriptCall(segment)
    if (call === undefined) continue
    const isEntry = !call.script.hasVariable && commandName(call.script.text) === ENTRY_NAME.toLowerCase()
    // 腳本路徑是變數時，-Confirm 多半是 PowerShell 的共通參數，因此要求寫出完整的 -ConfirmPlan。
    const confirmsPlan = hasParameter(call.parameters, 'confirmplan', isEntry ? 2 : 11)
    if (!isEntry && !(call.script.hasVariable && confirmsPlan)) continue
    if (hasParameter(call.parameters, 'describe', 3)) verdicts.push(deny('-Describe 只供授權攔截使用。'))
    else if (confirmsPlan) confirms = true
  }
  if (confirms) {
    const planId = standardPlanId(io, input)
    verdicts.push(planId === undefined
      ? deny(`-ConfirmPlan 只接受單獨執行的標準寫法：pwsh -NoProfile -File ${STANDARD_ENTRY} -ConfirmPlan <planId>，planId 直接寫出 12 個字元。`)
      : await describe(io, planId))
  }
  return mergeVerdicts(verdicts)
}
