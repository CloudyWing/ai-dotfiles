// 攔截 subagent 在連結工作樹內，以 Bash 或 PowerShell 執行、且命令文字含主 checkout 內路徑的命令。
// 這是最佳努力的提醒，不是安全邊界：只比對命令全文（含引號、heredoc 與 here-string 內的文字）中以字串常值寫出的絕對路徑，
// 不解析重新導向、命令引數、別名與變數，因此從工作樹讀取主 checkout 也會被攔下。由變數或相對路徑組出的主 checkout 路徑、
// 腳本或子行程內部組出的路徑都偵測不到。判定只讀檔，不執行 git 或其他行程；任何例外與無法判定的情況一律放行。
import type { HookIo } from './io'
import { isBlank, sameText } from './io'

export interface WorktreeShellInput {
  tool: unknown
  command: unknown
  /** 工作階段的目前目錄。 */
  cwd: unknown
  /** 事件的 agentId（subagent 才有）。 */
  agentId: unknown
}

interface WorktreeContext {
  /** 連結工作樹的根目錄（含 .git 檔案的目錄），保留原大小寫。 */
  worktreeRoot: string
  /** 主 checkout 的根目錄，保留原大小寫。 */
  mainRoot: string
}

interface Hit {
  /** 命令中出現的路徑原文。 */
  shown: string
  /** 折疊 . 與 .. 後的路徑，保留原大小寫。 */
  resolved: string
  /** 路徑位於主 checkout 之下的其他工作樹。 */
  isOtherWorktree: boolean
}

export const WORKTREE_SHELL_DENY_REASON_PREFIX = '禁止存取主 checkout：'
export const OTHER_WORKTREE_DENY_REASON_PREFIX = '禁止存取其他工作樹：'

const NAME_CHAR = '[\\p{L}\\p{N}_\\-]'
// 主根目錄之後接路徑字元（含名稱延伸如 main2、main.bak）時不算命中；句尾的句點不算延伸。
const ROOT_END = `(?!${NAME_CHAR}|\\.${NAME_CHAR})`
// 根目錄之後的子路徑：分隔符開頭，到空白、引號、命令分隔或括號為止。
const SUBPATH = /(?:[\\/]+[^\s"'`<>|;&(){}[\],*?]*)?/uy
const MAX_SHOWN = 200
const MAX_LISTED = 3

function escapeRegExp(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\]/gu, '\\$&')
}

/** 轉成以 / 分隔、折疊 . 與 .. 的 Windows 絕對路徑，接受 C:\、C:/ 與 /c/ 形式；不是磁碟機絕對路徑時回傳 undefined。lower 為 true 時轉小寫供比較。 */
function normalizeDrivePath(path: string, lower: boolean): string | undefined {
  let text = path.replace(/\\/gu, '/')
  const posixDrive = /^\/([A-Za-z])(?:\/(.*))?$/u.exec(text)
  if (posixDrive !== null) text = posixDrive[1] + ':/' + (posixDrive[2] ?? '')
  const match = /^([A-Za-z]):(?:\/(.*))?$/u.exec(text)
  if (match === null) return undefined
  const parts: string[] = []
  for (const part of (match[2] ?? '').split('/')) {
    if (part === '' || part === '.') continue
    if (part === '..') { parts.pop(); continue }
    parts.push(part)
  }
  const result = (match[1] ?? '') + ':' + (parts.length === 0 ? '' : '/' + parts.join('/'))
  return lower ? result.toLowerCase() : result
}

function isUnder(path: string, root: string): boolean {
  return path === root || path.startsWith(root + '/')
}

/** 依根目錄產生比對樣式：C:\、C:/ 與 /c/ 形式、大小寫不分、分隔符不分（連續分隔符視為一個）；根目錄是磁碟機根時回傳 undefined。 */
function rootPattern(root: string): string | undefined {
  const normalized = normalizeDrivePath(root, false)
  const match = normalized === undefined ? null : /^([A-Za-z]):(?:\/(.*))?$/u.exec(normalized)
  if (match === null) return undefined
  const segments = (match[2] ?? '').split('/').filter(segment => segment !== '')
  if (segments.length === 0) return undefined
  const drive = match[1] ?? ''
  const head = `(?:(?<![\\p{L}\\p{N}_])${drive}:|(?<![\\p{L}\\p{N}_.~/\\\\$])/${drive})`
  return head + segments.map(segment => `[\\\\/]+${escapeRegExp(segment)}`).join('') + ROOT_END
}

/** 找出命令全文中位於主 checkout 之下、且不在本工作樹內的路徑。 */
function findMainCheckoutPaths(command: string, context: WorktreeContext): Hit[] {
  const mainPattern = rootPattern(context.mainRoot)
  const mainKey = normalizeDrivePath(context.mainRoot, true)
  const worktreeKey = normalizeDrivePath(context.worktreeRoot, true)
  if (mainPattern === undefined || mainKey === undefined || worktreeKey === undefined) return []
  const worktreePattern = rootPattern(context.worktreeRoot)
  const worktreeRegex = worktreePattern === undefined ? undefined : new RegExp(worktreePattern, 'iuy')
  const siblingsKey = mainKey + '/.claude/worktrees'
  const hits: Hit[] = []
  for (const match of command.matchAll(new RegExp(mainPattern, 'giu'))) {
    let prefix = context.mainRoot
    let end = match.index + match[0].length
    if (worktreeRegex !== undefined) {
      worktreeRegex.lastIndex = match.index
      const inside = worktreeRegex.exec(command)
      if (inside !== null) { prefix = context.worktreeRoot; end = match.index + inside[0].length }
    }
    SUBPATH.lastIndex = end
    const subpath = SUBPATH.exec(command)?.[0] ?? ''
    const key = normalizeDrivePath(prefix + subpath, true)
    const resolved = normalizeDrivePath(prefix + subpath, false)
    if (key === undefined || resolved === undefined) continue
    if (isUnder(key, worktreeKey) || !isUnder(key, mainKey)) continue
    hits.push({ shown: command.slice(match.index, end + subpath.length).slice(0, MAX_SHOWN), resolved, isOtherWorktree: key.startsWith(siblingsKey + '/') })
  }
  return hits
}

function parseGitdir(bytes: Uint8Array): string | undefined {
  const text = new TextDecoder('utf-8').decode(bytes).replace(/^\uFEFF/u, '')
  const match = /^gitdir:[ \t]*(.+?)[ \t]*$/mu.exec(text)
  return match === null ? undefined : match[1]
}

// 自 cwd 往上找最近的 .git。目錄代表一般 checkout（放行）；檔案且 gitdir 指向 <主根>/.git/worktrees/<name> 時為連結工作樹。
async function findWorktreeContext(io: HookIo, cwd: string): Promise<WorktreeContext | undefined> {
  // 讀檔時沿用 cwd 的分隔字元，與引擎回報的路徑形式一致。
  const separator = cwd.includes('\\') ? '\\' : '/'
  let directory = normalizeDrivePath(cwd, false)
  while (directory !== undefined) {
    const gitPath = (directory + '/.git').replace(/\//gu, separator)
    if (await io.isDirectory(gitPath)) return undefined
    let bytes: Uint8Array | undefined
    try { bytes = await io.readBytes(gitPath) } catch { bytes = undefined }
    if (bytes !== undefined) {
      const gitdir = parseGitdir(bytes)
      if (gitdir === undefined) return undefined
      const resolved = normalizeDrivePath(/^(?:[A-Za-z]:|[\\/])/u.test(gitdir) ? gitdir : directory + '/' + gitdir, false)
      const match = resolved === undefined ? null : /^(.+)\/\.git\/worktrees\/[^/]+$/iu.exec(resolved)
      if (match === null) return undefined
      return { worktreeRoot: directory, mainRoot: match[1] ?? '' }
    }
    const slash = directory.lastIndexOf('/')
    directory = slash < 0 ? undefined : directory.slice(0, slash)
  }
  return undefined
}

const STOP_AND_REPORT = '若該路徑是派遣指定的，請停止並回報協調者，不要改用其他工具、改寫命令或腳本重試。'

function listed(hits: readonly Hit[]): string {
  const shown = [...new Set(hits.map(hit => hit.shown))]
  return shown.slice(0, MAX_LISTED).join('、') + (shown.length > MAX_LISTED ? '等 ' + shown.length + ' 個' : '')
}

/** 應拒絕時回傳拒絕理由，放行時回傳 undefined。 */
export async function worktreeShellDenyReason(io: HookIo, input: WorktreeShellInput): Promise<string | undefined> {
  try {
    if (typeof input.agentId !== 'string' || input.agentId === '') return undefined
    if (typeof input.cwd !== 'string' || isBlank(input.cwd)) return undefined
    const { tool, command } = input
    if (typeof tool !== 'string' || (!sameText(tool, 'Bash') && !sameText(tool, 'PowerShell'))) return undefined
    if (typeof command !== 'string' || isBlank(command)) return undefined

    const context = await findWorktreeContext(io, input.cwd)
    if (context === undefined) return undefined
    const hits = findMainCheckoutPaths(command, context)
    if (hits.length === 0) return undefined

    const mainHits = hits.filter(hit => !hit.isOtherWorktree)
    if (mainHits.length === 0) {
      return OTHER_WORKTREE_DENY_REASON_PREFIX + '本 Session 位於連結工作樹（' + context.worktreeRoot + '），命令含其他工作樹內的路徑：' + listed(hits) + '，不在本工作樹內。' +
        '請改用本工作樹內的路徑。' + STOP_AND_REPORT
    }
    const relative = mainHits[0]?.resolved.slice(context.mainRoot.length).replace(/^\//u, '') ?? ''
    const suggestion = relative === '' ? context.worktreeRoot : context.worktreeRoot + '/' + relative
    return WORKTREE_SHELL_DENY_REASON_PREFIX + '本 Session 位於連結工作樹（' + context.worktreeRoot + '），命令含主 checkout（' + context.mainRoot + '）內的路徑：' + listed(mainHits) + '，不在本工作樹內。' +
      '請改用工作樹內的對應路徑（例如 ' + suggestion + '）。' + STOP_AND_REPORT
  } catch {
    return undefined
  }
}
