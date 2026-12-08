import { test, expect } from 'claude-code/testing'
import { relativeTime } from '../hooks/board/common'
import type { Document } from '../hooks/board/script'
import { filterSessions, sortSessionsByActivity, finishedSessions, finishedToastText, SESSION_OPEN_MODE, sessionLink, sessionOpenTarget, parseSelfSession, withSelfSession } from '../hooks/board/sessions'

const root = 'C:\\Users\\X\\.ai-agents'
const linked = root + '\\worktree'
const doc: Document = {
  scannedRoots: [root, linked],
  workRoots: [{ Path: root, IsLinkedWorktree: false }, { Path: linked, IsLinkedWorktree: true }],
  lines: [{ LineSlug: 'line-one', WorkRoot: linked, CheckpointType: 'design-accepted', NextStepSummary: '審查。' }],
  quota: [{ Name: 'account', State: 'unknown', Error: 'unavailable' }],
  warnings: []
}
const noteRoot = 'C:\\Users\\X\\cloudywing-note'

test('P7 phase 3 session transitions and baseline', () => {
  const first = finishedSessions(null, [{ sessionId: 'a', title: 'Alpha', isRunning: true }, { sessionId: 'b', isRunning: false }, { isRunning: true }])
  expect([...first.next]).toEqual([['a', true], ['b', false]])
  expect(first.finished).toEqual([])
  const transitions = finishedSessions(new Map([['a', true], ['b', true], ['c', false], ['d', false], ['missing', true]]), [
    { sessionId: 'a', title: 'Alpha', isRunning: false }, { sessionId: 'b', name: 'Beta' },
    { sessionId: 'c', isRunning: true }, { sessionId: 'd', isRunning: false },
    { sessionId: 'new', isRunning: false }, { isRunning: false }
  ])
  expect(transitions.finished).toEqual(['Alpha', 'Beta'])
  expect([...transitions.next]).toEqual([['a', false], ['b', false], ['c', true], ['d', false], ['new', false]])
  expect(finishedSessions(new Map([['a', true]]), [{ sessionId: 'a', isRunning: true }]).finished).toEqual([])
  expect(finishedSessions(new Map([['a', true]]), [{ sessionId: 'a' }]).finished).toEqual(['a'])
  expect(finishedSessions(transitions.next, [{ sessionId: 'a', isRunning: false }]).finished).toEqual([])
})

test('P7 phase 3 finished toast text limits titles and count', () => {
  expect(finishedToastText(['Alpha'])).toBe('「Alpha」已跑完')
  expect(finishedToastText(['a', 'b', 'c'])).toBe('3 個 Session 已跑完：a、b、c')
  expect(finishedToastText(['a', 'b', 'c', 'd'])).toBe('4 個 Session 已跑完：a、b、c…')
  expect(finishedToastText(['😀'.repeat(31)])).toBe(`「${'😀'.repeat(30)}…」已跑完`)
})

test('P7 phase 4 session links accept only the specified Claude URI', () => {
  const link = 'claude://claude.ai/epitaxy/local_12345678-1234-1234-1234-123456789abc'
  expect(sessionLink({ link })).toBe(link)
  expect(sessionLink({ link: 'claude://claude.ai/epitaxy/A_z-09' })).toBe('claude://claude.ai/epitaxy/A_z-09')
  expect(sessionLink({ sessionId: 'local_123' })).toBe(null)
  for (const invalid of [null, undefined, 1, {}, '', 'https://claude.ai/epitaxy/local_123', `${link} x`, `${link};x`, `${link}&x`, `${link}\n`, `${link}/extra`, `${link}?x=1`]) {
    expect(sessionLink({ link: invalid })).toBe(null)
  }
})

test('P7 phase 4 open target selects link, process or no action', () => {
  const link = 'claude://claude.ai/epitaxy/local_123'
  expect(SESSION_OPEN_MODE).toBe('process')
  expect(sessionOpenTarget('link', link)).toEqual({ kind: 'link', href: link })
  expect(sessionOpenTarget('process', link)).toEqual({ kind: 'process', argv: ['explorer.exe', link] })
  expect(sessionOpenTarget('off', link)).toBe(null)
  for (const mode of ['link', 'process', 'off'] as const) expect(sessionOpenTarget(mode, null)).toBe(null)
})

test('P5 phase 1 remaining time boundaries and stable sorting', () => {
  const now = new Date('2026-11-05T01:23:10Z'), ms = now.getTime()
  for (const [delta, expected] of [[3599000, '59 分鐘前'], [86399000, '23 小時前'], [71 * 3600000, '2 天前'], [30 * 86400000, '30 天前']] as const) expect(relativeTime(ms - delta, now)).toBe(expected)
  for (const value of [null, undefined, '', 'bad']) expect(relativeTime(value, now)).toBe('')
  const items = [{ title: 'old', lastActivityAt: ms - 10800000 }, { title: 'now', lastActivityAt: ms }, { title: 'middle', lastActivityAt: ms - 720000 }, { title: 'missing' }, { title: 'bad', lastActivityAt: 'bad' }]
  expect(sortSessionsByActivity(items).map(item => item.title)).toEqual(['now', 'middle', 'old', 'missing', 'bad'])
})

test('P2-c filter cwd', () => {
  expect(filterSessions([{ cwd: 'D:\\Repos\\SampleApp' }, {}, { cwd: 7 }, { cwd: root }], doc.scannedRoots).length).toBe(1)
})

test('board-session-scope withSelfSession adds the panel session once', () => {
  const list = [{ sessionId: 'a', cwd: noteRoot }, { sessionId: 'b', cwd: noteRoot }]
  const self = { sessionId: 'me', cwd: noteRoot }
  expect(withSelfSession(list, self)).toEqual([...list, self])
  expect(withSelfSession([...list, self], self)).toEqual([...list, self])
  expect(withSelfSession(list, { sessionId: 'a', cwd: noteRoot, title: 'dup' })).toBe(list)
  expect(withSelfSession(list, null)).toBe(list)
  expect(withSelfSession(list, { cwd: noteRoot }).length).toBe(3)
})

test('board-session-scope parseSelfSession keeps the fields the board shows and rejects invalid answers', () => {
  const body = { sessionId: 'local_me', title: 'Me', name: 'line-one', cwd: noteRoot, isRunning: true, isArchived: false, lastActivityAt: 1760000000000, link: 'claude://claude.ai/epitaxy/local_me', extra: 1 }
  expect(parseSelfSession({ structuredContent: body })).toEqual({ sessionId: 'local_me', title: 'Me', name: 'line-one', cwd: noteRoot, isRunning: true, isArchived: false, lastActivityAt: 1760000000000, link: 'claude://claude.ai/epitaxy/local_me' })
  expect(parseSelfSession({ content: [{ type: 'text', text: JSON.stringify({ sessionId: 'local_x', title: 7 }) }] })?.title).toBe(undefined)
  for (const value of [null, { isError: true, structuredContent: body }, { structuredContent: { sessionId: 'bad id;' } }, { structuredContent: { title: 'x' } }, { content: [{ type: 'text', text: 'not json' }] }]) expect(parseSelfSession(value)).toBe(null)
})
