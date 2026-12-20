import { test, expect } from 'claude-code/testing'
import { parseScriptOutput } from '../hooks/board/script'
import type { Document } from '../hooks/board/script'

const root = 'C:\\Users\\X\\.ai-agents'
const linked = root + '\\worktree'
const doc: Document = {
  scannedRoots: [root, linked],
  workRoots: [{ Path: root, IsLinkedWorktree: false }, { Path: linked, IsLinkedWorktree: true }],
  lines: [{ LineSlug: 'line-one', WorkRoot: linked, CheckpointType: 'design-accepted', NextStepSummary: '審查。' }],
  quota: [{ Name: 'account', State: 'unknown', Error: 'unavailable' }],
  warnings: []
}

test('P7 phase 2 quota optional strings are validated independently', () => {
  const value = { ...doc, quota: [
    { Name: 'old', State: 'unknown' },
    { Name: 'new', State: 'unknown', CodexHome: null, ErrorKind: 'auth-expired', ErrorReason: '登入失效' },
    { Name: 'bad-home', State: 'unknown', CodexHome: 1 },
    { Name: 'bad-kind', State: 'unknown', ErrorKind: false },
    { Name: 'bad-reason', State: 'unknown', ErrorReason: {} }
  ] }
  const parsed = parseScriptOutput(JSON.stringify(value))
  expect(parsed.ok).toBe(true)
  if (parsed.ok) expect(parsed.value.quota.map(item => item.Name)).toEqual(['old', 'new'])
})

test('P6 dispatch runs with process fields parse, and a wrong numeric type drops only that run', () => {
  const run = (key: string, extra: Record<string, unknown>) => ({ RunKey: key, LineSlug: 'line-a', State: 'pending', ...extra })
  const value = { ...doc, dispatch: { totalCount: 5, accounts: [], warnings: [], error: null, runs: [
    run('old', { State: 'running' }),
    run('new', { OwnerRole: 'claude-host', OwnerPid: 1234, OwnerLiveness: 'gone', ChildPid: null, ChildLiveness: null }),
    run('bad-owner-pid', { OwnerPid: '1234' }),
    run('bad-child-pid', { ChildPid: false }),
    run('bad-role', { OwnerRole: 1 })
  ] } }
  const parsed = parseScriptOutput(JSON.stringify(value))
  expect(parsed.ok).toBe(true)
  if (parsed.ok) expect(parsed.value.dispatch?.runs.map(item => item.RunKey)).toEqual(['old', 'new'])
})

test('P2-g noisy script JSON', () => {
  expect(parseScriptOutput('noise ' + JSON.stringify(doc)).ok).toBe(true)
  expect(parseScriptOutput('{}').ok).toBe(false)
})

test('P14b isQuota accepts numeric and null PrimaryWindowMinutes and rejects strings', () => {
  const account = { Name: 'a', State: 'ok', PrimaryRemaining: 40 }
  const parse = (item: unknown) => {
    const parsed = parseScriptOutput(JSON.stringify({ ...doc, quota: [item] }))
    return parsed.ok ? parsed.value.quota.length : -1
  }
  expect(parse({ ...account, PrimaryWindowMinutes: 43200 })).toBe(1)
  expect(parse({ ...account, PrimaryWindowMinutes: null })).toBe(1)
  expect(parse(account)).toBe(1)
  expect(parse({ ...account, PrimaryWindowMinutes: '43200' })).toBe(0)
})

test('subviews-8 parseScriptOutput drops the reserved coordination line', () => {
  const lines = [
    { LineSlug: 'coordination', WorkRoot: linked },
    { LineSlug: 'line-one', WorkRoot: linked },
    { LineSlug: 'Coordination', WorkRoot: linked }
  ]
  const parsed = parseScriptOutput(JSON.stringify({ ...doc, lines }))
  expect(parsed.ok).toBe(true)
  if (parsed.ok) expect(parsed.value.lines.map(item => item.LineSlug)).toEqual(['line-one', 'Coordination'])
})

test('P7 dispatchTokens is accepted as an object or null, a missing field is allowed and other types drop the line', () => {
  const tokens = { inputTokens: 1, cachedInputTokens: 2, outputTokens: 3, incomplete: false }
  const value = { ...doc, lines: [
    { LineSlug: 'with', WorkRoot: root, dispatchTokens: tokens },
    { LineSlug: 'null', WorkRoot: root, dispatchTokens: null },
    { LineSlug: 'missing', WorkRoot: root },
    { LineSlug: 'bad-string', WorkRoot: root, dispatchTokens: 'x' },
    { LineSlug: 'bad-number', WorkRoot: root, dispatchTokens: 1 }
  ] }
  const parsed = parseScriptOutput(JSON.stringify(value))
  expect(parsed.ok).toBe(true)
  if (parsed.ok) {
    expect(parsed.value.lines.map(item => item.LineSlug)).toEqual(['with', 'null', 'missing'])
    expect(parsed.value.lines[0].dispatchTokens).toEqual(tokens)
  }
})
