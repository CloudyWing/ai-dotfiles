import { test, expect } from 'claude-code/testing'
import { dispatchDetailText } from '../hooks/board/dispatch'
import type { Session } from '../hooks/board/sessions'
import { ACTIVITY_TOLERANCE_MS, PERMISSION_ACTIVE_MS, WAITING_MAX_AGE_MS, newWaiting, parseWaiting, pickPermissionCall, prunableWaitingKeys, scopedWaiting, staleWaitingText, waitingDiagnostics, waitingKey, waitingKindForTool, waitingText, waitingToastText, waitingVerdict } from '../hooks/board/waiting'
import type { PendingCall, WaitingEntry } from '../hooks/board/waiting'

const now = new Date('2026-11-16T12:00:00Z')
const entry = (sessionId: string, kind: WaitingEntry['kind'], at: number, tool: string | null = null, callId = 'toolu_1'): WaitingEntry => ({ key: `waiting:${sessionId}:${callId}`, sessionId, callId, kind, tool, at })
const nowMs = now.getTime()
test('Z2a waiting entries parse per tool call and hide internal tool names', () => {
  expect(waitingKey('local_1', 'toolu_a')).toBe('waiting:local_1:toolu_a')
  expect(waitingKey('local 1', 'toolu_a')).toBe(null)
  expect(waitingKey('local_1', 'a:b')).toBe(null)
  expect(parseWaiting('waiting:local_1:toolu_a', { kind: 'permission', tool: 'Write', at: 1794852541585 })).toEqual(entry('local_1', 'permission', 1794852541585, 'Write', 'toolu_a'))
  expect(parseWaiting('waiting:local_1:toolu_a', { kind: 'permission', tool: 'mcp__server__tool', at: 1794852541585 })?.tool).toBe(null)
  for (const [key, value] of [['other:x:y', { kind: 'plan', at: 1 }], ['waiting:local_1', { kind: 'plan', at: 1794852541585 }], ['waiting::x', { kind: 'plan', at: 1 }], ['waiting:x:y', { kind: 'nope', at: 1794852541585 }], ['waiting:x:y', { kind: 'plan', at: 'soon' }], ['waiting:x:y', { kind: 'plan', at: -1 }], ['waiting:x:y', { kind: 'plan', at: 1e20 }], ['waiting:x:y', 'plan']] as const) expect(parseWaiting(key, value)).toBe(null)
  expect([waitingText(entry('a', 'permission', 0, 'Bash')), waitingText(entry('a', 'permission', 0)), waitingText(entry('a', 'question', 0)), waitingText(entry('a', 'plan', 0))]).toEqual(['等你同意：Bash', '等你同意', '等你回答', '等你核准計畫'])
  expect([waitingKindForTool('AskUserQuestion'), waitingKindForTool('ExitPlanMode'), waitingKindForTool('Bash')]).toEqual(['question', 'plan', null])
})
test('Z2a waiting verdicts rely on write time, listing and later activity, with isRunning only removing old permission requests', () => {
  const at = nowMs - 120000
  const live: Session = { sessionId: 'a', isRunning: true, lastActivityAt: new Date(at - 5000).toISOString() }
  const verdict = (session: Session | undefined, value: WaitingEntry) => { const result = waitingVerdict(session, value, nowMs); return `${result.state}:${result.reason}` }
  expect(verdict(live, entry('a', 'permission', at))).toBe('active:ok')
  expect(verdict({ ...live, isRunning: false }, entry('a', 'permission', at))).toBe('active:ok')
  expect(verdict({ ...live, isRunning: undefined }, entry('a', 'permission', at))).toBe('active:ok')
  expect(verdict({ ...live, isRunning: false, lastActivityAt: new Date(nowMs - 31 * 60000).toISOString() }, entry('a', 'plan', nowMs - 30 * 60000))).toBe('active:ok')
  expect(verdict({ ...live, lastActivityAt: new Date(at + ACTIVITY_TOLERANCE_MS).toISOString() }, entry('a', 'permission', at))).toBe('active:ok')
  expect(verdict({ ...live, lastActivityAt: new Date(at + ACTIVITY_TOLERANCE_MS + 1).toISOString() }, entry('a', 'permission', at))).toBe('hidden:activity-after')
  expect(verdict({ ...live, isArchived: true }, entry('a', 'permission', at))).toBe('hidden:archived')
  expect(verdict({ ...live, lastActivityAt: undefined }, entry('a', 'permission', at))).toBe('hidden:no-activity-time')
  expect(verdict({ ...live, lastActivityAt: new Date(nowMs - WAITING_MAX_AGE_MS - 10000).toISOString() }, entry('a', 'question', nowMs - WAITING_MAX_AGE_MS - 1))).toBe('hidden:expired')
  expect(verdict(live, entry('a', 'permission', nowMs + 10 * 60000))).toBe('hidden:future')
  expect(verdict(undefined, entry('a', 'permission', at))).toBe('hidden:not-listed')
  const old = nowMs - PERMISSION_ACTIVE_MS - 1000
  const oldSession = { ...live, lastActivityAt: new Date(old - 1000).toISOString() }
  expect(verdict(oldSession, entry('a', 'permission', old))).toBe('stale:stale-permission')
  expect(verdict({ ...oldSession, isRunning: undefined }, entry('a', 'permission', old))).toBe('stale:stale-permission')
  expect(verdict({ ...oldSession, isRunning: false }, entry('a', 'permission', old))).toBe('hidden:not-running')
  expect(verdict(oldSession, entry('a', 'permission', nowMs - PERMISSION_ACTIVE_MS))).toBe('active:ok')
  expect(staleWaitingText(entry('a', 'permission', nowMs - 12 * 60000, 'Bash'), now)).toBe('同意請求 12 分鐘前：Bash')
  expect(staleWaitingText(entry('a', 'permission', nowMs - 12 * 60000), now)).toBe('同意請求 12 分鐘前')
  const sessions: Session[] = [{ ...live, sessionId: 'a', title: 'A' }, { ...live, sessionId: 'b', title: 'B' }, { title: 'no id' }, { ...live, sessionId: 'archived', isArchived: true, title: 'Archived' }, { ...oldSession, sessionId: 'old', title: 'Old' }]
  const picked = scopedWaiting(sessions, [entry('b', 'plan', at - 1000, null, 'c1'), entry('a', 'question', at, null, 'c2'), entry('a', 'permission', at - 3000, 'Bash', 'c3'), entry('archived', 'plan', at), entry('zzz', 'plan', at), entry('old', 'permission', old, 'Bash', 'c4'), entry('old', 'question', old + 500, null, 'c5')], nowMs)
  expect(picked.map(item => [item.session.title, item.entry.callId, item.state])).toEqual([['Old', 'c5', 'active'], ['A', 'c3', 'active'], ['B', 'c1', 'active']])
  const onlyStale = scopedWaiting([{ ...oldSession, sessionId: 'old', title: 'Old' }], [entry('old', 'permission', old, 'Bash', 'c4')], nowMs)
  expect(onlyStale.map(item => [item.entry.callId, item.state])).toEqual([['c4', 'stale']])
})
test('Z2a the reader prunes keys of archived, answered, expired, or stopped sessions but never its own or keys of unlisted sessions', () => {
  const at = nowMs - 120000
  const old = nowMs - PERMISSION_ACTIVE_MS - 1000
  const sessions: Session[] = [
    { sessionId: 'live', isRunning: false, lastActivityAt: new Date(at - 1000).toISOString() },
    { sessionId: 'archived', isArchived: true, lastActivityAt: new Date(at - 1000).toISOString() },
    { sessionId: 'answered', isRunning: true, lastActivityAt: new Date(at + ACTIVITY_TOLERANCE_MS + 5000).toISOString() },
    { sessionId: 'stopped', isRunning: false, lastActivityAt: new Date(old - 1000).toISOString() },
    { sessionId: 'unknown-time', isRunning: true }
  ]
  const waiting = [
    entry('live', 'permission', at, 'Bash', 'k1'), entry('archived', 'plan', at, null, 'k2'), entry('answered', 'question', at, null, 'k3'),
    entry('stopped', 'permission', old, 'Bash', 'k4'), entry('unknown-time', 'plan', at, null, 'k5'), entry('gone', 'plan', at, null, 'k6'),
    entry('gone', 'plan', old, null, 'k7'), entry('local_me', 'plan', old, null, 'k8'), entry('live', 'question', nowMs - WAITING_MAX_AGE_MS - 1, null, 'k9')
  ]
  expect(prunableWaitingKeys(waiting, sessions, 'local_me', nowMs).map(key => key.split(':')[2])).toEqual(['k2', 'k3', 'k4', 'k9'])
})
test('Z2a waiting diagnostics show what the reader saw for each entry', () => {
  const at = nowMs - 120000
  const sessions: Session[] = [{ sessionId: 'a', title: 'A', isRunning: false, lastActivityAt: new Date(at - 1000).toISOString() }]
  const diag = waitingDiagnostics([entry('a', 'permission', at, 'Bash'), entry('gone', 'plan', at - 1)], sessions, nowMs)
  expect(diag.map(item => [item.sessionId, item.title, item.state, item.reason, item.isRunning, item.lastActivityAt, item.ageSeconds])).toEqual([
    ['gone', null, 'hidden', 'not-listed', null, null, 120],
    ['a', 'A', 'active', 'ok', false, new Date(at - 1000).toISOString(), 120]
  ])
  const text = dispatchDetailText(null, diag)
  expect(JSON.parse(text ?? '{}').waiting.length).toBe(2)
  expect(dispatchDetailText(null, [])).toBe(null)
})
test('Z2a permission requests map to the pending tool call without overwriting questions or plans', () => {
  const calls = new Map<string, PendingCall>([['t1', { tool: 'Bash', asked: false, marked: false }], ['t2', { tool: 'Bash', asked: true, marked: false }], ['t3', { tool: 'ExitPlanMode', asked: false, marked: true }], ['t4', { tool: 'Write', asked: false, marked: true }]])
  expect(pickPermissionCall(calls, 'Bash')).toBe('t2')
  calls.get('t2')!.marked = true
  expect(pickPermissionCall(calls, 'Bash')).toBe('t1')
  expect(pickPermissionCall(calls, 'ExitPlanMode')).toBe(null)
  expect(pickPermissionCall(calls, 'AskUserQuestion')).toBe(null)
  expect(pickPermissionCall(calls, 'Write')).toBe(null)
  expect(pickPermissionCall(calls, 'Read')).toBe(null)
  const ambiguous = new Map<string, PendingCall>([['u1', { tool: 'Edit', asked: false, marked: false }], ['u2', { tool: 'Edit', asked: false, marked: false }], ['v1', { tool: 'Write', asked: true, marked: false }], ['v2', { tool: 'Write', asked: true, marked: false }], ['v3', { tool: 'Write', asked: false, marked: false }]])
  expect(pickPermissionCall(ambiguous, 'Edit')).toBe(null)
  expect(pickPermissionCall(ambiguous, 'Write')).toBe(null)
})
test('Z2a new waiting toasts start from a baseline, fire once per wait and skip stale requests', () => {
  const items = [{ session: { sessionId: 'a', title: '任務一' }, entry: entry('a', 'permission', 10, 'Write') }]
  const first = newWaiting(null, items)
  expect(first.added).toEqual([])
  expect(newWaiting(first.next, items).added).toEqual([])
  const again = newWaiting(first.next, [...items, { session: { sessionId: 'b', name: 'line-b' }, entry: entry('b', 'question', 20) }, { session: { sessionId: 'c', name: 'line-c' }, entry: entry('c', 'permission', 30, 'Bash'), state: 'stale' as const }])
  expect(again.added).toEqual([{ title: 'line-b', text: '等你回答' }])
  expect(waitingToastText(again.added)).toBe('「line-b」等你回答')
  expect(waitingToastText([{ title: 'A', text: 'x' }, { title: 'B', text: 'y' }, { title: 'C', text: 'z' }, { title: 'D', text: 'w' }])).toBe('4 個 Session 在等你：A、B、C…')
})
