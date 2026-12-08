import { expect, test } from 'claude-code/testing'
import { buildAttention } from '../hooks/board/attention'
import type { AttentionInput, AttentionWaiting } from '../hooks/board/attention'
import type { Dispatch, DispatchAccount, DispatchRun } from '../hooks/board/dispatch'
import { loginCommand } from '../hooks/board/quota'
import type { Quota } from '../hooks/board/quota'
import type { Root } from '../hooks/board/workroots'

const now = new Date('2026-12-08T12:00:00Z')
const nowMs = now.getTime()
const HOUR = 3600000
const iso = (ms: number) => new Date(ms).toISOString()
const waitingItem = (sessionId: string, kind: 'permission' | 'question' | 'plan', at: number, lineSlug: string | null = null, tool: string | null = null): AttentionWaiting => ({
  item: { session: { sessionId, title: `標題 ${sessionId}`, link: `claude://claude.ai/epitaxy/${sessionId}` }, entry: { key: `waiting:${sessionId}:c1`, sessionId, callId: 'c1', kind, tool, at }, state: 'active' },
  title: `標題 ${sessionId}`, link: `claude://claude.ai/epitaxy/${sessionId}`, lineSlug
})
const run = (fields: Partial<DispatchRun>): DispatchRun => ({ RunKey: 'k', LineSlug: 'line-a', State: 'running', TaskType: 'review', ...fields })
const account = (fields: Partial<DispatchAccount> & { Name: string }): DispatchAccount => ({ Platform: 'codex', Unsupported: [], ...fields })
const dispatchOf = (runs: DispatchRun[] = [], accounts: DispatchAccount[] = []): Dispatch => ({ runs, accounts, totalCount: runs.length, warnings: [], error: null })
const empty: AttentionInput = { waiting: [], dispatch: null, quota: [], roots: [], now }
const okQuota = (name: string): Quota => ({ Name: name, State: 'ok', PrimaryRemaining: 80 })
const mainRoot = (fields: Partial<Root> = {}): Root => ({ Path: 'C:\\repo', IsLinkedWorktree: false, Branch: 'main', DirtyCount: 0, MainBehind: 0, ...fields })

test('attention returns an empty list when no condition holds', () => {
  expect(buildAttention(empty)).toEqual([])
  expect(buildAttention({ ...empty, dispatch: dispatchOf([run({ State: 'running' }), run({ RunKey: 'e', State: 'ended' })], [account({ Name: 'a' })]), quota: [okQuota('a')], roots: [mainRoot()] })).toEqual([])
})
test('attention lists a waiting session with its line, kind and link', () => {
  const items = buildAttention({ ...empty, waiting: [waitingItem('s1', 'permission', nowMs - 5 * 60000, 'line-a', 'Bash')] })
  expect(items).toEqual([{ id: 'session:s1', category: 'Session', tone: 'warning', title: '標題 s1', badge: '等你同意：Bash', when: '5 分鐘前', detail: '工作線 line-a · 需要你同意工具使用', link: 'claude://claude.ai/epitaxy/s1', login: null }])
  const plain = buildAttention({ ...empty, waiting: [waitingItem('s2', 'question', nowMs - 60000), waitingItem('s3', 'plan', nowMs - 120000)] })
  expect(plain.map(item => [item.id, item.badge, item.detail])).toEqual([['session:s3', '等你核准計畫', '需要你核准計畫'], ['session:s2', '等你回答', '需要你回答問題']])
})
test('attention lists pending and overdue dispatches, with overdue as an error', () => {
  const items = buildAttention({ ...empty, dispatch: dispatchOf([
    run({ RunKey: 'p', State: 'pending', LineSlug: 'line-p', StartedUtc: iso(nowMs - 2 * HOUR), ChildLiveness: 'alive' }),
    run({ RunKey: 'o', State: 'overdue', LineSlug: 'line-o', TaskType: 'edit', StartedUtc: iso(nowMs - 3 * HOUR), LastEventUtc: iso(nowMs - 2 * HOUR) }),
    run({ RunKey: 'ok', State: 'running', LineSlug: 'line-r' })
  ]) })
  expect(items.map(item => [item.id, item.category, item.tone, item.title, item.badge, item.when])).toEqual([
    ['dispatch:p', '派工', 'warning', 'line-p · 審查', '待判定', '2 小時前開始'],
    ['dispatch:o', '派工', 'error', 'line-o · 實作', '逾時', '3 小時前開始']
  ])
  expect(items[0].detail).toBe('派工程式已中斷，子行程仍在執行，暫勿重派')
  expect(items[1].detail).toBe('超過時限仍沒有結果，可能已中斷 · 最後事件 2 小時前')
})
test('attention lists an expired Codex login with a login command', () => {
  const items = buildAttention({ ...empty, quota: [okQuota('a'), { Name: 'b', State: 'unknown', ErrorKind: 'auth-expired', CodexHome: 'C:\\home\\b' }] })
  expect(items.length).toBe(1)
  expect(items[0]).toMatchObject({ id: 'account:b', category: '帳號', tone: 'error', title: 'b · 登入失效', badge: '需登入', detail: '登入憑證已失效，需重新登入才可派工' })
  expect(items[0].login).toEqual({ account: 'b', command: '$env:CODEX_HOME = "C:\\home\\b"; codex login; Remove-Item Env:CODEX_HOME' })
  expect(buildAttention({ ...empty, quota: [{ Name: 'c', State: 'unknown', ErrorKind: 'auth-expired' }] })[0].login).toEqual({ account: 'c', command: null })
})
test('attention reports every Codex account unavailable with the earliest recovery time', () => {
  // 純額度上限使用者只能等待，不列入「需要你處理」，恢復時間改由摘要條的執行者格呈現；登入失效仍列在帳號類。
  const until = new Date(nowMs + 3 * HOUR)
  const quota: Quota[] = [{ Name: 'a', State: 'unknown', ErrorKind: 'limit-reached' }, okQuota('c')]
  const accounts = [account({ Name: 'a', LastRejectionKind: 'usage-limit', UsageLimitUntilUtc: iso(until.getTime()), UsageLimitBasis: 'server-reset' }), account({ Name: 'c', UsageLimitUntilUtc: iso(nowMs + 5 * HOUR) })]
  expect(buildAttention({ ...empty, quota, dispatch: dispatchOf([], accounts) })).toEqual([])
})
test('attention does not report an unavailable Codex group when one account is usable, the list is empty or the query failed', () => {
  expect(buildAttention({ ...empty, quota: [{ Name: 'a', State: 'unknown', ErrorKind: 'limit-reached' }, okQuota('b')] })).toEqual([])
  expect(buildAttention({ ...empty, quota: [] })).toEqual([])
  // 額度查詢失敗的帳號不算不可用。
  expect(buildAttention({ ...empty, quota: [{ Name: 'a', State: 'unknown', ErrorKind: 'other', ErrorReason: '查詢逾時' }] })).toEqual([])
  // 恢復時間已過的額度用完紀錄不算不可用。
  expect(buildAttention({ ...empty, quota: [okQuota('a')], dispatch: dispatchOf([], [account({ Name: 'a', UsageLimitUntilUtc: iso(nowMs - HOUR) })]) })).toEqual([])
})
test('attention Z7-a quota limits never produce an item while an expired login still does', () => {
  const limited: Quota[] = [{ Name: 'a', State: 'unknown', ErrorKind: 'limit-reached' }, { Name: 'b', State: 'unknown', ErrorKind: 'limit-reached' }]
  const accounts = [account({ Name: 'a', UsageLimitUntilUtc: iso(nowMs + 3 * HOUR) }), account({ Name: 'b', UsageLimitUntilUtc: iso(nowMs + 4 * HOUR) })]
  // 所有 Codex 帳號都因額度上限不可用：不產生任何項目。
  expect(buildAttention({ ...empty, quota: limited, dispatch: dispatchOf([], accounts) })).toEqual([])
  // 額度正常但紀錄的恢復時間在未來的帳號，同樣不產生項目。
  expect(buildAttention({ ...empty, quota: [okQuota('a')], dispatch: dispatchOf([], [account({ Name: 'a', UsageLimitUntilUtc: iso(nowMs + HOUR) })]) })).toEqual([])
  // 其中一個帳號登入失效：仍產生一項帳號類，額度上限的帳號不附加項目。
  const mixed = buildAttention({ ...empty, quota: [limited[0], { Name: 'b', State: 'unknown', ErrorKind: 'auth-expired', CodexHome: 'C:\\home\\b' }], dispatch: dispatchOf([], accounts) })
  expect(mixed.map(item => [item.id, item.category])).toEqual([['account:b', '帳號']])
  // 登入失效帳號的登入指令由有效的路徑產生，不為 null。
  expect(loginCommand('C:\\home\\b')).not.toBe(null)
  expect(mixed[0].login).toEqual({ account: 'b', command: loginCommand('C:\\home\\b') })
  // 全部類別集合：Session、派工、帳號、權限、目錄。
  const everything = buildAttention({
    waiting: [waitingItem('s1', 'question', nowMs - 60000)],
    dispatch: dispatchOf([run({ RunKey: 'p', State: 'pending', StartedUtc: iso(nowMs - HOUR) })], [account({ Name: 'agy', Platform: 'antigravity', PermissionStatus: 'mismatch' })]),
    quota: [limited[0], { Name: 'b', State: 'unknown', ErrorKind: 'auth-expired', CodexHome: 'C:\\h' }],
    roots: [mainRoot({ DirtyCount: 1 })],
    now
  })
  expect([...new Set(everything.map(item => item.category))].sort()).toEqual(['Session', '派工', '帳號', '目錄', '權限'].sort())
})
test('attention lists an Antigravity permission mismatch', () => {
  const items = buildAttention({ ...empty, dispatch: dispatchOf([], [account({ Name: 'agy', Platform: 'antigravity', PermissionStatus: 'mismatch' })]) })
  expect(items).toEqual([{ id: 'permission:antigravity', category: '權限', tone: 'error', title: 'Antigravity · 權限設定不符', badge: '派工會被拒', when: '', detail: '全域允許規則不符規定，請移除不符規則後重新整理', link: null, login: null }])
  expect(buildAttention({ ...empty, dispatch: dispatchOf([], [account({ Name: 'agy', Platform: 'antigravity', PermissionStatus: 'ok' })]) })).toEqual([])
  expect(buildAttention({ ...empty, dispatch: dispatchOf([], [account({ Name: 'agy', Platform: 'codex', PermissionStatus: 'mismatch' })]) })).toEqual([])
})
test('attention lists main checkout anomalies by priority and skips linked worktrees and error roots', () => {
  const items = buildAttention({ ...empty, roots: [
    mainRoot({ Path: 'C:\\repo', Branch: '(detached)', DirtyCount: 3, MainBehind: 2 }),
    mainRoot({ Path: 'C:\\other', DirtyCount: 4 }),
    mainRoot({ Path: 'C:\\behind', MainBehind: 7 }),
    mainRoot({ Path: 'C:\\clean' }),
    mainRoot({ Path: 'C:\\wt-1', IsLinkedWorktree: true, Branch: '(detached)', DirtyCount: 2, MainBehind: 9 }),
    mainRoot({ Path: 'C:\\broken', Error: 'git 失敗', DirtyCount: 5 })
  ] })
  expect(items.map(item => [item.id, item.category, item.tone, item.title, item.badge, item.detail])).toEqual([
    ['directory:c:\\repo', '目錄', 'warning', 'repo', '未在分支上', '目前未在分支上 · 3 未 commit · 落後 2'],
    ['directory:c:\\other', '目錄', 'warning', 'other', '未提交改動', '4 未 commit'],
    ['directory:c:\\behind', '目錄', 'warning', 'behind', '落後主分支', '落後 7']
  ])
})
test('attention keeps the fixed category order with one item per category', () => {
  const items = buildAttention({
    waiting: [waitingItem('s1', 'question', nowMs - 60000)],
    dispatch: dispatchOf([run({ RunKey: 'p', State: 'pending', StartedUtc: iso(nowMs - HOUR) })], [account({ Name: 'agy', Platform: 'antigravity', PermissionStatus: 'mismatch' })]),
    quota: [{ Name: 'a', State: 'unknown', ErrorKind: 'auth-expired', CodexHome: 'C:\\h' }],
    roots: [mainRoot({ DirtyCount: 1 })],
    now
  })
  expect(items.map(item => item.category)).toEqual(['Session', '派工', '帳號', '權限', '目錄'])
  expect(items.map(item => item.id)).toEqual(['session:s1', 'dispatch:p', 'account:a', 'permission:antigravity', 'directory:c:\\repo'])
})
