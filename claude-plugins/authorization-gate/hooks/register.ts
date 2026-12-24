import type { EngineInterface, Register } from 'claude-code'
import type { GateInput, GateIo, Verdict } from './core/io'
import { mergeVerdicts } from './core/io'
import { judgeDelete } from './core/delete-gate'
import { judgeInstall } from './core/install-gate'
import { judgePush } from './core/push-gate'
import { parseCommand } from './core/shell-segments'

// 只有含這些字樣的命令才進入判定，也只有它們會在攔截出錯時被拒絕；其他命令照常執行，攔截有缺陷時仍能修復。
export const SUSPECT = new RegExp([
  'push|ConfirmPlan|Invoke-GatedPush',
  'npm|yarn|npx|pip|winget|choco|cinst|cuninst|\\bcup\\b|scoop|\\buv\\b|playwright|Register-InstallApproval',
  '(?:Un)?[Ii]nstall-|Update-(?:Module|PSResource|Script|Package)|\\bisres\\b',
  'dotnet(?:\\.exe)?["\']?\\s+(?:add|remove|tool|new|workload|package|restore)|--source|--registry|--index-url',
  'dotnet(?:\\.exe)?\\s+build[^|;&\\n]*\\s-s\\s',
  '\\b(?:rm|unlink|rmdir|del|erase|rd|ri)\\b|Remove-Item',
  // 登記命令的腳本路徑是變數時，只剩項目內容可辨認。
  '(?:nuget|dotnet-(?:tool|template|workload)|psgallery)\\|',
  '\\bgit\\b[\\s\\S]*?\\b(?:tag|branch|stash|reset|worktree)\\b'
].join('|'), 'iu')

export const FAILURE_TEXT = '授權攔截程式出錯，這個命令沒有執行。使用者可以在自己的終端機執行 claude plugin disable authorization-gate@ai-agents-local 停用攔截，再於 Session 執行 /reload-plugins。'

export async function judge(io: GateIo, tool: string, command: string): Promise<Verdict> {
  if (!SUSPECT.test(command)) return { kind: 'pass' }
  const home = await io.home()
  const input: GateInput = { tool, command, home, ...parseCommand(tool, command, await io.cwd(), home) }
  return mergeVerdicts([await judgePush(io, input), await judgeInstall(io, input), await judgeDelete(io, input)])
}

/** hook 出錯或逾時時的處置：含關鍵字的命令拒絕，其他照常執行。 */
export function onFailure<E extends { command: string }, R>(e: E, next: (e: E) => R): R | { deny: string } {
  return SUSPECT.test(e.command) ? { deny: FAILURE_TEXT } : next(e)
}

function ioOf($: EngineInterface): GateIo {
  return {
    run: async (argv, timeoutMs) => {
      const result = await $.process.run(argv, { timeoutMs })
      return { exitCode: result.exitCode, stdout: result.stdout, isTruncated: result.isStdoutTruncated }
    },
    exists: path => $.fs.exists(path),
    readText: path => $.fs.read(path),
    cwd: () => $.session.cwd(),
    root: () => $.session.root(),
    home: async () => (await $.env.get('USERPROFILE')) ?? (await $.env.get('HOME')) ?? '',
    localAppData: () => $.env.get('LOCALAPPDATA'),
    temporaryRoots: async () => {
      const localAppData = await $.env.get('LOCALAPPDATA')
      const roots = [await $.env.get('TEMP'), await $.env.get('TMP'), localAppData ? `${localAppData}\\Temp` : undefined]
      return roots.flatMap(root => root ? [root] : [])
    },
    pluginRoot: $.plugin.root
  }
}

export const register: Register = on => {
  on('classic.PreToolUse', { tool: ['Bash', 'PowerShell'] }, async ($, e, next) => {
    if (!SUSPECT.test(e.command)) return next(e)
    const verdict = await judge(ioOf($), e.tool, e.command)
    if (verdict.kind === 'deny') return { deny: verdict.text }
    // 先完成判定再問下層，下層的拒絕才不會被確認框蓋過。
    const below = await next(e)
    if (verdict.kind === 'pass' || below.deny !== undefined) return below
    const { updatedInput, additionalContext } = below
    return { ask: verdict.text, ...(updatedInput === undefined ? {} : { updatedInput }), ...(additionalContext === undefined ? {} : { additionalContext }) }
  }).catch((_$, e, next) => onFailure(e, next))
}
