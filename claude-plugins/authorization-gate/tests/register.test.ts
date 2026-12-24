// 註冊層的測試：接線、回傳形狀與出錯時的行為。判定邏輯由 scripts/tests 的 PowerShell 測試經 tests/run-hook.ts 驗證。
import { expect, mock, test } from 'claude-code/testing'
import type { On, Register } from 'claude-code'
import { FAILURE_TEXT, onFailure } from '../hooks/register'

const CONFIRM = 'pwsh -NoProfile -File ~/.ai-agents/scripts/Invoke-GatedPush.ps1 -ConfirmPlan 0123456789ab'

type World = { ran: string[]; argv: string[][]; checks: unknown[]; asked: number }

interface Options {
  describe?: { decision: string; text: string }
  isRunBroken?: boolean
  isCwdBroken?: boolean
  isBelowBroken?: boolean
  below?: string
  isExistsBroken?: boolean
  /** 路徑含這段文字時查詢失敗，其餘路徑視為存在。 */
  brokenPath?: string
  /** 路徑含這段文字時視為不存在，其餘路徑視為存在。 */
  missingPath?: string
  file?: string
  env?: Record<string, string>
  stdout?: string
}

function world(on: On, options: Options = {}): World {
  const state: World = { ran: [], argv: [], checks: [], asked: 0 }
  mock.env(on, { USERPROFILE: 'C:\\Users\\tester', ...options.env })
  on('session.cwd', () => {
    if (options.isCwdBroken === true) throw new Error('broken cwd')
    return { value: 'C:\\repo' }
  })
  on('session.root', () => ({ value: 'C:\\repo' }))
  on('fs.exists', (_$, e) => {
    if (options.isExistsBroken === true) throw new Error('broken exists')
    if (options.brokenPath === undefined && options.missingPath === undefined) return { value: false }
    if (options.brokenPath !== undefined && e.path.includes(options.brokenPath)) throw new Error('broken exists')
    return { value: options.missingPath === undefined || !e.path.includes(options.missingPath) }
  })
  on('fs.read', () => options.file === undefined ? { deny: 'missing' } : { value: options.file })
  on('process.run', (_$, e) => {
    state.argv.push([...e.argv])
    if (options.isRunBroken === true) throw new Error('broken run')
    return { value: { exitCode: 0, stdout: options.stdout ?? JSON.stringify(options.describe ?? { decision: 'ask', text: '推送確認內容' }), stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
  on('tool.call', (_$, e) => { state.ran.push(String((e as { command?: unknown }).command)); return { result: {} } })
  on('classic.PreToolUse', () => {
    if (options.isBelowBroken === true) throw new Error('broken below')
    return options.below === undefined ? {} : { deny: options.below }
  })
  on('tool.check', async (_$, e, next) => {
    const verdict = await next(e)
    state.checks.push(verdict)
    return verdict
  })
  on('classic.PermissionRequest', () => { state.asked++; return {} })
  return state
}

test('G01 next(e) 取得結果後回傳 ask 仍要求確認，沒有人回答時不執行', async ($, on) => {
  const state = world(on)
  const result = await $.tool.call({ tool: 'Bash', command: CONFIRM })
  expect(result.isError).toBe(true)
  expect(state.ran).toEqual([])
  expect(state.asked).toBe(1)
  expect(JSON.stringify(state.checks)).toContain('ask')
  expect(state.argv[0]).toEqual(['pwsh', '-NoProfile', '-NonInteractive', '-File', 'C:\\Users\\tester\\.ai-agents\\scripts\\Invoke-GatedPush.ps1', '-ConfirmPlan', '0123456789ab', '-Describe'])
})

test('G02 下層拒絕時沿用下層的拒絕，不跳確認框', async ($, on) => {
  const state = world(on, { below: '下層拒絕' })
  const result = await $.tool.call({ tool: 'PowerShell', command: CONFIRM })
  expect(result.isError).toBe(true)
  expect(result.text).toContain('下層拒絕')
  expect(state.asked).toBe(0)
})

test('G03 入口回傳 allow 時照常執行', async ($, on) => {
  const state = world(on, { describe: { decision: 'allow', text: '' } })
  const result = await $.tool.call({ tool: 'Bash', command: CONFIRM })
  expect(result.isError ?? false).toBe(false)
  expect(state.ran).toEqual([CONFIRM])
})

test('G04 直接 git push 被拒絕，並指出入口', async ($, on) => {
  const state = world(on)
  for (const tool of ['Bash', 'PowerShell'] as const) {
    const result = await $.tool.call({ tool, command: 'git push origin main' })
    expect(result.isError).toBe(true)
    expect(result.text).toContain('Invoke-GatedPush.ps1')
  }
  expect(state.ran).toEqual([])
})

test('G05 取得推送內容的程序拋出例外時拒絕，沒有關鍵字的命令照常執行', async ($, on) => {
  const state = world(on, { isRunBroken: true })
  const result = await $.tool.call({ tool: 'Bash', command: CONFIRM })
  expect(result.isError).toBe(true)
  expect(result.text).toContain('攔截程式出錯')
  expect((await $.tool.call({ tool: 'Bash', command: 'ls' })).isError ?? false).toBe(false)
  expect(state.ran).toEqual(['ls'])
})

test('G06 判定本身拋出例外時由 .catch 拒絕，沒有關鍵字的命令照常執行', async ($, on) => {
  const state = world(on, { isCwdBroken: true })
  const result = await $.tool.call({ tool: 'Bash', command: 'git push' })
  expect(result.isError).toBe(true)
  expect(result.text).toContain('claude plugin disable authorization-gate@ai-agents-local')
  expect((await $.tool.call({ tool: 'Bash', command: 'ls' })).isError ?? false).toBe(false)
  expect(state.ran).toEqual(['ls'])
})

test('G09 問過下層之後才出錯時，不得直接執行', async ($, on) => {
  const state = world(on, { isBelowBroken: true })
  const result = await $.tool.call({ tool: 'Bash', command: 'rm -rf D:/data/x' })
  expect(result.isError).toBe(true)
  expect(state.ran).toEqual([])
})

// 逾時無法從外部注入到本 plugin（$ 呼叫進行中的時間不計入），改以內嵌 plugin 確認引擎在逾時後會問 .catch。
// 內嵌 plugin 不能引用其他模組的函式，正式接線的出錯處置由 G06、G09 與 G10 驗證。
const hanging: Register = on => {
  on('classic.PreToolUse', { tool: 'Bash' }, async (_$, e, next) => {
    if (e.command === 'echo hang') await new Promise(() => {})
    return next(e)
  }).catch((_$, e, next) => next.called ? next(e) : { deny: 'caught ' + next.error.kind })
}

test('G07 hook 逾時時 .catch 會執行並拒絕', { plugins: [{ name: 'hanging', register: hanging }], timeoutMs: 90_000 }, async ($, on) => {
  const state = world(on)
  const result = await $.tool.call({ tool: 'Bash', command: 'echo hang' })
  expect(result.isError).toBe(true)
  expect(result.text).toContain('caught timeout')
  expect(state.ran).toEqual([])
})

test('G10 出錯處置只拒絕含關鍵字的命令', () => {
  const next = (): string => 'ran'
  expect(onFailure({ command: 'git push' }, next)).toEqual({ deny: FAILURE_TEXT })
  expect(onFailure({ command: 'pwsh -NoProfile -File $r -Items \'nuget|Dapper|2.1.66|default\'' }, next)).toEqual({ deny: FAILURE_TEXT })
  expect(onFailure({ command: 'ls' }, next)).toBe('ran')
})

test('G08 暫存目錄以外的刪除要求確認，暫存目錄內照常執行', async ($, on) => {
  const state = world(on)
  const result = await $.tool.call({ tool: 'Bash', command: 'rm -rf D:/data/x' })
  expect(result.isError).toBe(true)
  expect(state.asked).toBe(1)
  expect((await $.tool.call({ tool: 'Bash', command: 'rm -rf /tmp/x' })).isError ?? false).toBe(false)
  expect(state.ran).toEqual(['rm -rf /tmp/x'])
})

test('G11 目錄查詢失敗時，丟掉改動的命令要求確認', async ($, on) => {
  const state = world(on, { isExistsBroken: true })
  for (const command of ['git reset --hard', 'git worktree remove --force D:/data/tree']) {
    expect((await $.tool.call({ tool: 'Bash', command })).isError).toBe(true)
  }
  expect(state.asked).toBe(2)
  expect(state.ran).toEqual([])
})

const APPROVED = {
  file: JSON.stringify({ entries: [{ key: 'C:/repo', lineJson: 'C:\\repo\\line.json', closureReport: 'C:\\repo\\closure-report.md', items: [{ tool: 'npm', name: 'vue', version: '3.5.13', source: 'default' }] }] }),
  stdout: 'C:/repo',
  env: { LOCALAPPDATA: 'C:\\local' }
}

test('G12 查不到線是否結案時不套用同意清單', async ($, on) => {
  const state = world(on, { ...APPROVED, brokenPath: 'closure-report' })
  expect((await $.tool.call({ tool: 'Bash', command: 'npm install vue@3.5.13' })).isError).toBe(true)
  expect(state.asked).toBe(1)
  expect(state.ran).toEqual([])
})

test('G13 查得到線尚未結案時套用同意清單', async ($, on) => {
  const state = world(on, { ...APPROVED, missingPath: 'closure-report' })
  expect((await $.tool.call({ tool: 'Bash', command: 'npm install vue@3.5.13' })).isError ?? false).toBe(false)
  expect(state.ran).toEqual(['npm install vue@3.5.13'])
})
