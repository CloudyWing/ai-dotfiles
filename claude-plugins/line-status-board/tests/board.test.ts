import { expect, test } from 'claude-code/testing'
import { ATTENTION_TITLE, CLOSED_LINES_NOTE, QUOTA_PENDING_TEXT, SECTION_DEFAULT_COLLAPSED, SECTION_IDS, SECTION_ORDER, SECTION_TITLES, SUBVIEW_NAV_IDS, SUBVIEW_TITLES, buildBoard, subviewCountSuffix, countText, errorBoard, isCollapsed, kpiText, normalizeSectionState, sectionTitleParts, sectionTitleText, toggleSection, iconSvg, ICON_ALT, DIVIDER_SVG, dividerText } from '../hooks/board/board'
import { clockText, segmentsText } from '../hooks/board/common'
import type { Dispatch, DispatchRun } from '../hooks/board/dispatch'
import type { Document } from '../hooks/board/script'
import type { Session } from '../hooks/board/sessions'
import type { WaitingEntry } from '../hooks/board/waiting'
import { DETACHED_BRANCH, branchText, rootAnomalies, currentLabel } from '../hooks/board/workroots'
import { quotaErrorRow, lowestPrimary, statusText } from '../hooks/board/quota'
import { parseScriptOutput } from '../hooks/board/script'
import { parseSessions, scopedSessions, SELF_SESSION_LABEL, SELF_SESSION_TIMEOUT_MS, SESSION_LIMIT, sessionDisplayName, sessionScopeRoots } from '../hooks/board/sessions'
import type { CurrentRepo } from '../hooks/board/workroots'

const root = 'C:\\Users\\X\\.ai-agents'
const linked = root + '\\worktree'
const doc: Document = {
  scannedRoots: [root, linked],
  workRoots: [{ Path: root, IsLinkedWorktree: false }, { Path: linked, IsLinkedWorktree: true }],
  lines: [{ LineSlug: 'line-one', WorkRoot: linked, CheckpointType: 'design-accepted', NextStepSummary: '審查。' }],
  quota: [{ Name: 'account', State: 'unknown', Error: 'unavailable' }],
  warnings: []
}
const other: CurrentRepo = { name: 'Other', isGit: true, roots: ['D:\\Work\\Other', 'D:\\Work\\Other.wt\\feat'], forced: ['D:\\Work\\Other', 'D:\\Work\\Other.wt\\feat'] }
const entries = [{ path: 'D:\\Work\\Other', isBare: false }, { path: 'D:\\Work\\Other.wt\\feat', isBare: false }, { path: 'D:\\Work\\Other.wt\\two', isBare: false }]
const noteRoot = 'C:\\Users\\X\\cloudywing-note'
const noteTree = 'C:\\Users\\X\\cloudywing-note.wt\\feat'
const noteRepo: CurrentRepo = { name: 'cloudywing-note', isGit: true, roots: [noteRoot, noteTree], forced: [noteRoot] }
const noteDoc: Document = { ...doc, scannedRoots: [root, linked, noteRoot, noteTree], workRoots: [...doc.workRoots, { Path: noteRoot, IsLinkedWorktree: false }] }
const sessionNames = (value: ReturnType<typeof buildBoard>) => value.sections.running.rows.map(item => item.name)

const now = new Date('2026-12-08T12:00:00Z')
const nowMs = now.getTime()
const HOUR = 3600000
const DAY = 24 * HOUR
const iso = (ms: number) => new Date(ms).toISOString()
const ago = (ms: number) => iso(nowMs - ms)
const emptyDispatch = (fields: Partial<Dispatch> = {}): Dispatch => ({ runs: [], accounts: [], totalCount: 0, warnings: [], error: null, ...fields })
const documentOf = (fields: Partial<Document> = {}): Document => ({ scannedRoots: ['C:\\repo'], lines: [], workRoots: [], quota: [], warnings: [], dispatch: emptyDispatch(), ...fields })
const build = (document: Document, sessions: Session[] = [], waiting: WaitingEntry[] = [], branches: ReadonlySet<string> | null = new Set<string>()) => buildBoard({ ok: true, value: document }, { ok: true, value: sessions }, now, null, branches, waiting, null)
const session = (id: string, fields: Partial<Session> = {}): Session => ({ sessionId: id, title: `標題 ${id}`, cwd: 'C:\\repo', isRunning: false, lastActivityAt: ago(2 * HOUR), link: `claude://claude.ai/epitaxy/${id}`, ...fields })

test('board section state falls back to the default collapsed set and toggles only the clicked section', () => {
  expect(SECTION_IDS).toEqual(['executors', 'running', 'lines', 'stalledLines'])
  expect(SECTION_ORDER).toEqual(SECTION_IDS)
  expect(SECTION_DEFAULT_COLLAPSED).toEqual({ running: false, lines: false, stalledLines: false, executors: false })
  expect(SECTION_IDS.filter(id => isCollapsed(null, id))).toEqual([])
  expect(isCollapsed(undefined, 'running')).toBe(false)
  expect(isCollapsed({ executors: false, running: true }, 'executors')).toBe(false)
  expect(isCollapsed({ executors: false, running: true }, 'running')).toBe(true)
  expect(toggleSection(null, 'executors')).toEqual({ executors: true })
  expect(toggleSection(null, 'running')).toEqual({ running: true })
  expect(toggleSection({ executors: true }, 'executors')).toEqual({ executors: false })
  expect(toggleSection({ running: false }, 'lines')).toEqual({ running: false, lines: true })
})
test('board normalizeSectionState drops unknown keys and non-boolean values', () => {
  expect(normalizeSectionState({ running: true, lines: 'yes', executors: false, stalledLines: true, endedDispatch: false, closedLines: true, workRoots: true })).toEqual({ running: true, stalledLines: true, executors: false })
  expect(normalizeSectionState({ stalledLines: 'yes' })).toEqual({})
  expect(normalizeSectionState(null)).toEqual({})
  expect(normalizeSectionState('x')).toEqual({})
  expect(normalizeSectionState(['running'])).toEqual({})
  expect(normalizeSectionState({})).toEqual({})
})
test('board countText shows one number when shown equals total', () => {
  expect(countText('項', 3, 3)).toBe('3 項')
  expect(countText('條', 0, 0)).toBe('0 條')
  expect(countText('筆', 10, 25)).toBe('顯示 10 筆，共 25 筆')
  expect(countText('條', 3, 5)).toBe('顯示 3 條，共 5 條')
})
test('board section titles use the new names, units and collapse marks', () => {
  expect(SECTION_TITLES).toEqual({ running: 'Session 與派工', lines: '進行中的工作線', stalledLines: '停擺的線', executors: '執行者狀態' })
  expect(SUBVIEW_TITLES).toEqual({ quota: '執行者額度', dispatchHistory: '派工歷史', closedLines: '已結束的線', workRoots: '工作目錄' })
  expect(SUBVIEW_NAV_IDS).toEqual(['dispatchHistory', 'closedLines', 'workRoots'])
  expect(subviewCountSuffix('dispatchHistory', 3)).toBe(' 3 筆 ›')
  expect(subviewCountSuffix('closedLines', 0)).toBe(' 0 條 ›')
  expect(subviewCountSuffix('workRoots', null)).toBe(' ›')
  expect(ATTENTION_TITLE).toBe('需要你處理')
  expect(sectionTitleText('running', { shown: 2, total: 2 }, false)).toBe('Session 與派工 2 項 ▾')
  expect(sectionTitleText('executors', { shown: 10, total: 35 }, true)).toBe('執行者狀態 顯示 10 個，共 35 個 ▸')
  expect(sectionTitleText('lines', null, true)).toBe('進行中的工作線 ▸')
  expect(sectionTitleText('stalledLines', { shown: 2, total: 2 }, false)).toBe('停擺的線 2 條 ▾')
})
test('board Z7-c the running title shows how many run now next to the total and its name part carries no count', () => {
  expect(sectionTitleText('running', { shown: 5, total: 5, active: 3 }, false)).toBe('Session 與派工 3 執行中 · 共 5 項 ▾')
  expect(sectionTitleText('running', { shown: 5, total: 5, active: 0 }, false)).toBe('Session 與派工 5 項 ▾')
  expect(sectionTitleText('running', { shown: 4, total: 5, active: 3 }, true)).toBe('Session 與派工 3 執行中 · 顯示 4 項，共 5 項 ▸')
  expect(sectionTitleText('running', { shown: 4, total: 5, active: 0 }, false)).toBe('Session 與派工 顯示 4 項，共 5 項 ▾')
  expect(sectionTitleParts('running', { shown: 5, total: 5, active: 3 }, false)).toEqual({ name: 'Session 與派工', suffix: ' 3 執行中 · 共 5 項 ▾' })
  expect(sectionTitleParts('running', null, true)).toEqual({ name: 'Session 與派工', suffix: ' ▸' })
  // 其他區塊不帶執行中數字，即使 counts 帶了 active 也沿用 countText。
  expect(sectionTitleParts('lines', { shown: 2, total: 2, active: 2 }, false)).toEqual({ name: '進行中的工作線', suffix: ' 2 條 ▾' })
})
const summaryOf = (fields: Partial<Parameters<typeof kpiText>[0]> = {}): Parameters<typeof kpiText>[0] => ({ attention: 0, attentionTone: null, runningSessions: 0, runningDispatches: 0, executors: null, cacheHitPercent: null, ...fields })
test('board kpiText follows the summary for each cell and the status badge', () => {
  const calm = kpiText(summaryOf())
  expect(calm.cells.map(cell => [cell.label, cell.value, cell.caption, cell.muted])).toEqual([['待處理', '0', '沒有待處理', true], ['執行中', '0', '0 Session · 0 派工', true], ['執行者', '-', '沒有帳號資料', true], ['快取命中', '無資料', '目前 Session', true]])
  const busy = kpiText(summaryOf({ attention: 3, attentionTone: 'warning', runningSessions: 2, runningDispatches: 1, executors: { usable: 1, total: 3, codexAllDown: false, recoveryMs: null } }))
  expect(busy.cells.map(cell => [cell.value, cell.caption, cell.muted])).toEqual([['3', '需你介入', false], ['3', '2 Session · 1 派工', false], ['1 / 3', '部分可用', false], ['無資料', '目前 Session', true]])
  const hit = kpiText(summaryOf({ cacheHitPercent: 80 })).cells[3]
  expect(hit).toMatchObject({ label: '快取命中', value: '80.0%', tone: null, muted: false })
  expect(kpiText(summaryOf({ cacheHitPercent: 0 })).cells[3].value).toBe('0.0%')
  expect(kpiText(summaryOf({ cacheHitPercent: 33.3 })).cells[3].value).toBe('33.3%')
  expect(kpiText(summaryOf({ cacheHitPercent: null })).cells[3].value).not.toContain('0.0%')
  expect(kpiText(summaryOf({ executors: { usable: 0, total: 2, codexAllDown: true, recoveryMs: null } })).cells[2].caption).toBe('派工暫停')
  expect(kpiText(summaryOf({ executors: { usable: 2, total: 2, codexAllDown: false, recoveryMs: null } })).cells[2].caption).toBe('全部可用')
})
test('board Z7-b kpiText returns only the four cells and colours each value by what needs attention', () => {
  const result = kpiText(summaryOf())
  expect(Object.keys(result)).toEqual(['cells'])
  expect(result.cells.length).toBe(4)
  // 待處理：0 淡化，有錯誤項為紅，只有警告項為橘。
  expect(kpiText(summaryOf()).cells[0]).toMatchObject({ tone: null, muted: true })
  expect(kpiText(summaryOf({ attention: 2, attentionTone: 'error' })).cells[0]).toMatchObject({ tone: 'error', muted: false })
  expect(kpiText(summaryOf({ attention: 2, attentionTone: 'warning' })).cells[0]).toMatchObject({ tone: 'warning', muted: false })
  // 執行中：0 淡化，大於 0 為綠。
  expect(kpiText(summaryOf()).cells[1]).toMatchObject({ tone: null, muted: true })
  expect(kpiText(summaryOf({ runningDispatches: 1 })).cells[1]).toMatchObject({ tone: 'success', muted: false })
  // 執行者：沒有可用者為紅並寫恢復時間，仍有可用者但 Codex 全部不可用也是紅，部分可用為橘，全部可用為一般色。
  const recoveryMs = new Date(2026, 11, 10, 16, 48).getTime()
  const label = clockText(recoveryMs)
  expect(label).toBe('12/10 16:48')
  expect(kpiText(summaryOf({ executors: { usable: 0, total: 3, codexAllDown: true, recoveryMs } })).cells[2]).toMatchObject({ value: '0 / 3', tone: 'error', caption: `派工暫停 · 恢復 ${label}`, muted: false })
  expect(kpiText(summaryOf({ executors: { usable: 1, total: 3, codexAllDown: true, recoveryMs } })).cells[2]).toMatchObject({ value: '1 / 3', tone: 'error', caption: `Codex 暫停 · 恢復 ${label}` })
  expect(kpiText(summaryOf({ executors: { usable: 0, total: 3, codexAllDown: true, recoveryMs: null } })).cells[2].caption).toBe('派工暫停')
  expect(kpiText(summaryOf({ executors: { usable: 1, total: 3, codexAllDown: true, recoveryMs: null } })).cells[2].caption).toBe('Codex 暫停')
  expect(kpiText(summaryOf({ executors: { usable: 2, total: 3, codexAllDown: false, recoveryMs: null } })).cells[2]).toMatchObject({ tone: 'warning', caption: '部分可用' })
  expect(kpiText(summaryOf({ executors: { usable: 3, total: 3, codexAllDown: false, recoveryMs: null } })).cells[2]).toMatchObject({ tone: null, caption: '全部可用', muted: false })
  expect(kpiText(summaryOf()).cells[2]).toMatchObject({ value: '-', tone: null, muted: true })
})
test('board buildBoard assembles every part of the board from one fixture', () => {
  const runs: DispatchRun[] = [
    { RunKey: 'run-1', LineSlug: 'line-a', State: 'running', TaskType: 'edit', Account: 'acct-a', StartedUtc: ago(HOUR), LastEventUtc: ago(60000) },
    { RunKey: 'run-2', LineSlug: 'line-b', State: 'pending', TaskType: 'review', StartedUtc: ago(3 * HOUR) }
  ]
  const history = [
    { RunKey: 'h1', LineSlug: 'line-a', State: 'ended', TaskType: 'review', Result: 'success', EndedUtc: ago(2 * HOUR), DurationSeconds: 120 },
    { RunKey: 'h2', LineSlug: 'line-a', State: 'ended', TaskType: 'review', Result: 'success', EndedUtc: ago(3 * HOUR), DurationSeconds: 240 },
    { RunKey: 'h3', LineSlug: 'line-b', State: 'ended', TaskType: 'edit', Result: 'failed', FailureReason: 'timeout', EndedUtc: ago(4 * HOUR) }
  ]
  const document = documentOf({
    lines: [
      { LineSlug: 'line-a', WorkRoot: 'C:\\repo', Kind: 'workflow', SemanticLabel: 'first line', CheckpointType: 'design-accepted', CheckpointUpdatedUtc: ago(5 * HOUR), HasRequirementSummary: true, HasDesign: true },
      { LineSlug: 'line-b', WorkRoot: 'C:\\repo', CheckpointUpdatedUtc: ago(10 * DAY), CheckpointType: 'design-accepted' },
      { LineSlug: 'line-c', WorkRoot: 'C:\\repo', Error: 'line.json 解析失敗' }
    ],
    workRoots: [{ Path: 'C:\\repo', IsLinkedWorktree: false, Branch: '(detached)', DirtyCount: 2 }, { Path: 'C:\\repo-wt', IsLinkedWorktree: true, Branch: 'feature/line-a', DirtyCount: 0 }],
    quota: [{ Name: 'acct-a', State: 'ok', PrimaryRemaining: 40 }, { Name: 'acct-b', State: 'unknown', ErrorKind: 'auth-expired', CodexHome: 'C:\\home\\b' }],
    dispatch: emptyDispatch({ runs, history, totalCount: 5, accounts: [{ Name: 'acct-a', Platform: 'codex', Unsupported: [] }] })
  })
  const entry: WaitingEntry = { key: 'waiting:s1:c1', sessionId: 's1', callId: 'c1', kind: 'question', tool: null, at: nowMs - 60000 }
  const board = build(document, [session('s1', { isRunning: true, lastActivityAt: ago(120000) }), session('s2')], [entry])
  expect(board.errorMessage).toBe(null)
  expect(board.summary).toEqual({ attention: board.attention.length, attentionTone: 'error', runningSessions: 1, runningDispatches: 1, executors: { usable: 1, total: 2, codexAllDown: false, recoveryMs: null }, cacheHitPercent: null })
  expect(board.attention.map(item => item.category)).toEqual(['Session', '派工', '帳號', '目錄'])
  expect(board.waitingCount).toBe(1)
  // 執行中：Session 在前（等你的列、其餘），其後是開啟中的派工。
  expect(board.sections.running.rows.map(item => item.name)).toEqual(['標題 s1', '標題 s2', 'line-a · 實作', 'line-b · 審查'])
  expect(board.sections.running.total).toBe(4)
  // 工作線：line-a 在進行中並帶派工徽章與階段，line-b 有開啟中派工所以也在進行中，line-c 為紅列。
  const lines = board.sections.lines.rows
  expect(lines.map(item => item.name)).toEqual(['line-a', 'line-b', 'line-c · line.json 解析失敗'])
  expect(lines[0].badge).toEqual({ text: '派工中 · 實作', tone: 'success' })
  expect(lines[0].right).toBe('開發中 · 1 分鐘前')
  expect(lines[0].detail?.[0].text).toBe('first line')
  expect(lines[1].badge).toEqual({ text: '待判定', tone: 'warning' })
  expect(lines[2].tone).toBe('error')
  expect(board.sections.closedLines.rows).toEqual([])
  expect(board.sections.closedLines.note).toBe(CLOSED_LINES_NOTE)
  // 執行者狀態：Codex 兩個帳號，登入失效的帳號靠右顯示狀態並帶登入命令。
  expect(board.sections.executors.rows.map(item => [item.name, item.right])).toEqual([['acct-a', '可用'], ['acct-b', '登入失效']])
  expect(board.sections.executors.rows[1].login?.account).toBe('acct-b')
  // 執行者額度：額度與視窗說明只在額度清單。
  expect(board.sections.quotaAccounts.rows.map(item => [item.name, item.right])).toEqual([['acct-a', '剩 40%'], ['acct-b', '登入失效']])
  expect(board.sections.quotaAccounts.total).toBe(2)
  // 工作目錄：分支欄把 (detached) 轉為「未在分支上」。
  expect(board.sections.workRoots.rows.map(item => [item.name, item.right])).toEqual([['repo', '未在分支上'], ['repo-wt', 'feature/line-a']])
  // 已結束派工：同一線同一類型的成功合併，失敗獨立一列。
  expect(board.ended.items.map(item => [item.row.name, item.row.detail?.[0].text, item.abnormal])).toEqual([['line-a · 審查', '完成 2 次 · 平均耗時 3 分鐘', false], ['line-b · 實作', '失敗（超過時限）', true]])
  expect(board.ended.totalRuns).toBe(3)
  expect(board.ended.abnormalRuns).toBe(1)
  expect(board.dispatchDetail).not.toBe(null)
})
test('board buildBoard lists every active line without a limit', () => {
  const lines = Array.from({ length: 24 }, (_, index) => ({ LineSlug: `line-${String(index).padStart(2, '0')}`, WorkRoot: 'C:\\repo', CreatedUtc: ago((index + 1) * 60000) }))
  const board = build(documentOf({ lines }))
  expect(board.sections.lines.rows.length).toBe(24)
  expect(board.sections.lines.total).toBe(24)
  expect(board.sections.lines.rows.every(item => item.right.startsWith('釐清中'))).toBe(true)
})
test('board buildBoard marks a closed line and keeps it out of the active group', () => {
  const lines = [
    { LineSlug: 'done', WorkRoot: 'C:\\repo', CheckpointType: 'developer-collected', CheckpointUpdatedUtc: ago(HOUR) },
    { LineSlug: 'done', WorkRoot: 'C:\\repo-wt', CheckpointType: 'developer-collected', CheckpointUpdatedUtc: ago(HOUR) },
    { LineSlug: 'recent', WorkRoot: 'C:\\repo', CheckpointType: 'design-accepted', CheckpointUpdatedUtc: ago(HOUR) }
  ]
  const workRoots = [{ Path: 'C:\\repo', IsLinkedWorktree: false }, { Path: 'C:\\repo-wt', IsLinkedWorktree: true }]
  const board = buildBoard({ ok: true, value: documentOf({ lines, workRoots, scannedRoots: ['C:\\repo', 'C:\\repo-wt'] }) }, { ok: true, value: [] }, now, { name: 'repo', isGit: true, roots: ['C:\\repo', 'C:\\repo-wt'], forced: ['C:\\repo'] }, new Set<string>(), [], null)
  expect(board.sections.lines.rows.map(item => item.name)).toEqual(['recent'])
  expect(board.sections.closedLines.rows.map(item => [item.name, item.right])).toEqual([['done', '已結案 · 1 小時前']])
  expect(board.currentLabel).toBe('目前：repo')
})
test('board buildBoard puts unlanded lines without a closure report and idle for over 24 hours in the stalled group', () => {
  const lines = [
    { LineSlug: 'recent', WorkRoot: 'C:\repo', CheckpointType: 'design-accepted', CheckpointUpdatedUtc: ago(HOUR) },
    { LineSlug: 'idle', WorkRoot: 'C:\repo', CheckpointType: 'design-accepted', CheckpointUpdatedUtc: ago(25 * HOUR) },
    { LineSlug: 'no-signal', WorkRoot: 'C:\repo' },
    { LineSlug: 'finished', WorkRoot: 'C:\repo', HasClosureReport: true, ReportUpdatedUtc: ago(26 * HOUR) },
    { LineSlug: 'ancient', WorkRoot: 'C:\repo', CheckpointType: 'design-accepted', CheckpointUpdatedUtc: ago(31 * 24 * HOUR) }
  ]
  const board = build(documentOf({ lines }))
  expect(board.sections.lines.rows.map(item => item.name)).toEqual(['recent'])
  expect(board.sections.stalledLines.rows.map(item => [item.name, item.right])).toEqual([['idle', '開發中 · 1 天前'], ['no-signal', '釐清中']])
  expect(board.sections.stalledLines.total).toBe(2)
  expect(board.sections.stalledLines.errorMessage).toBe(null)
  expect(board.sections.closedLines.rows.map(item => [item.name, item.right])).toEqual([['finished', '已結案 · 1 天前']])
  expect(buildBoard({ ok: true, value: documentOf({ lines: [lines[0]] }) }, { ok: true, value: [] }, now, null, new Set<string>(), [], null).sections.stalledLines.rows).toEqual([])
})
test('board buildBoard keeps dispatch rows when the session list fails', () => {
  const runs: DispatchRun[] = [{ RunKey: 'run-1', LineSlug: 'line-a', State: 'running', TaskType: 'edit', StartedUtc: ago(HOUR) }]
  const board = buildBoard({ ok: true, value: documentOf({ dispatch: emptyDispatch({ runs, totalCount: 1 }) }) }, { ok: false, error: 'MCP 逾時' }, now, null, null, [], null)
  expect(board.sections.running.errorMessage).toBe('MCP 逾時')
  expect(board.sections.running.rows.map(item => item.name)).toEqual(['line-a · 實作'])
  expect(board.summary.runningDispatches).toBe(1)
})
test('board buildBoard reports the dispatch error and the missing dispatch section on the ended group only', () => {
  const failed = build(documentOf({ dispatch: emptyDispatch({ error: '派工紀錄無法彙整' }) }))
  expect(failed.ended.errorMessage).toBe('派工紀錄無法彙整，請按「重新整理」再試一次')
  expect(failed.sections.executors.errorMessage).toBe(null)
  const missing = build(documentOf({ dispatch: null }))
  expect(missing.ended.errorMessage).toBe('狀態腳本沒有提供派工資料，請更新腳本後重新整理')
  expect(build(documentOf()).ended.errorMessage).toBe(null)
})
test('board script failure produces an error board with an empty attention list', () => {
  const board = buildBoard({ ok: false, error: '找不到 JSON' }, { ok: true, value: [] }, now, null, null, [], null)
  expect(board.errorMessage).toBe('找不到 JSON')
  expect(board.attention).toEqual([])
  expect(board.scannedRoots).toEqual([])
  expect(Object.keys(board.sections)).toEqual(['running', 'lines', 'stalledLines', 'executors', 'quotaAccounts', 'closedLines', 'workRoots'])
  expect(Object.values(board.sections).every(section => section.errorMessage === '找不到 JSON' && section.rows.length === 0)).toBe(true)
  expect(errorBoard('x', '目前：repo')).toMatchObject({ errorMessage: 'x', currentLabel: '目前：repo', summary: { attention: 0, executors: null } })
})
test('board buildBoard notes the omitted ended records only when history is shorter than the total', () => {
  const history = Array.from({ length: 4 }, (_, index) => ({ RunKey: `h${index}`, LineSlug: `line-${index}`, State: 'ended', TaskType: 'review', Result: 'success', EndedUtc: ago((index + 1) * HOUR) }))
  const open = [{ RunKey: 'open', LineSlug: 'line-open', State: 'running' }]
  expect(build(documentOf({ dispatch: emptyDispatch({ runs: open, history, totalCount: 5 }) })).ended.note).toBe(null)
  expect(build(documentOf({ dispatch: emptyDispatch({ runs: open, history, totalCount: 9 }) })).ended.note).toBe('僅列出最近 4 筆（共 8 筆紀錄）')
})
test('board work root branch text and anomalies follow the script literal for a detached head', () => {
  // 腳本對沒有分支的目錄寫入 (detached)，字面值改動時這裡必須失敗。
  expect(DETACHED_BRANCH).toBe('(detached)')
  expect(branchText({ Path: 'C:\\r', Branch: '(detached)' })).toBe('未在分支上')
  expect(branchText({ Path: 'C:\\r', Branch: 'main' })).toBe('main')
  expect(branchText({ Path: 'C:\\r', Branch: null })).toBe('-')
  expect(branchText({ Path: 'C:\\r' })).toBe('-')
  expect(rootAnomalies({ Path: 'C:\\r', Branch: 'main', DirtyCount: 0, MainBehind: 0 })).toEqual([])
  expect(rootAnomalies({ Path: 'C:\\r', Branch: '(detached)', DirtyCount: 2, MainBehind: 3 }).map(item => [item.kind, item.badge, item.text])).toEqual([['detached', '未在分支上', '目前未在分支上'], ['dirty', '未提交改動', '2 未 commit'], ['behind', '落後主分支', '落後 3']])
})
test('board Z7-d the summary, running count, line name tone and work root branch tone follow the new rules', () => {
  const quota = [{ Name: 'acct-a', State: 'unknown', ErrorKind: 'limit-reached' }, { Name: 'acct-b', State: 'unknown', ErrorKind: 'limit-reached' }]
  const until = nowMs + 3 * HOUR
  const accounts = [{ Name: 'acct-a', Platform: 'codex', Unsupported: [], UsageLimitUntilUtc: iso(until) }, { Name: 'acct-b', Platform: 'codex', Unsupported: [], UsageLimitUntilUtc: iso(until + HOUR) }, { Name: 'agy', Platform: 'antigravity', Unsupported: [] }]
  const lines = [{ LineSlug: 'old-line', WorkRoot: 'C:\\repo', CheckpointType: 'design-accepted', CheckpointUpdatedUtc: ago(DAY + 5 * HOUR) }]
  const runs: DispatchRun[] = [{ RunKey: 'old', LineSlug: 'old-line', State: 'running', TaskType: 'edit', StartedUtc: ago(DAY + 5 * HOUR) }]
  const roots = [{ Path: 'C:\\repo', IsLinkedWorktree: false, Branch: '(detached)', DirtyCount: 0 }, { Path: 'C:\\ok', IsLinkedWorktree: false, Branch: 'main', DirtyCount: 0, UpstreamAhead: 9 }]
  const board = build(documentOf({ lines, quota, workRoots: roots, dispatch: emptyDispatch({ runs, totalCount: 1, accounts }) }), [session('s1', { isRunning: true }), session('s2', { isRunning: true }), session('s3')])
  // 額度上限不進「需要你處理」：只有主 checkout 的未在分支上一項（warning）。
  expect(board.attention.map(item => item.category)).toEqual(['目錄'])
  expect(board.summary.attentionTone).toBe('warning')
  expect(board.summary.executors).toEqual({ usable: 1, total: 3, codexAllDown: true, recoveryMs: until })
  expect(board.sections.running.active).toBe(3)
  expect(board.summary.runningSessions + board.summary.runningDispatches).toBe(board.sections.running.active)
  // 工作線名稱一律一般色，不因超過 24 小時淡化。
  expect(board.sections.lines.rows.map(item => [item.name, item.tone])).toEqual([['old-line', 'normal']])
  // 工作目錄：未在分支上為橘點與橘字；未 push 不使圓點變橘。
  expect(board.sections.workRoots.rows.map(item => [item.name, item.dot, item.rightTone ?? null])).toEqual([['repo', 'warning', 'warning'], ['ok', 'inactive', null]])
  const errorOne = build(documentOf({ quota: [{ Name: 'b', State: 'unknown', ErrorKind: 'auth-expired', CodexHome: 'C:\\h' }] }))
  expect(errorOne.summary.attentionTone).toBe('error')
  expect(build(documentOf()).summary.attentionTone).toBe(null)
  expect(errorBoard('x').summary.attentionTone).toBe(null)
})

test('P5-f1 f2 icons and divider', () => {
  const icons = (['sessions', 'quota', 'lines', 'workRoots', 'attention'] as const).map(id => iconSvg(id))
  expect(new Set(icons).size).toBe(5)
  for (const icon of icons) expect(icon.startsWith('<svg')).toBe(true)
  for (const icon of icons.slice(0, 4)) expect(icon.includes('stroke="#808080"')).toBe(true)
  expect(iconSvg('attention', 'error').includes('stroke="#f85149"')).toBe(true)
  expect(iconSvg('attention', 'warning').includes('stroke="#d29922"')).toBe(true)
  expect(iconSvg('sessions', 'error').includes('stroke="#808080"')).toBe(true)
  expect(ICON_ALT.lines).toBe('工作線圖示')
  expect(DIVIDER_SVG.includes('height="1"')).toBe(true)
  expect([dividerText(40).length, dividerText(undefined).length, dividerText(3).length, dividerText(999).length]).toEqual([40, 40, 10, 200])
})

test('P7 phase 4 snapshot includes only validated Session links', () => {
  const link = 'claude://claude.ai/epitaxy/local_123'
  const lastActivityAt = Date.now()
  const sessions = [{ cwd: root, title: 'linked', link, lastActivityAt }, { cwd: root, title: 'invalid', link: `${link};bad`, lastActivityAt }, { cwd: root, title: 'missing', sessionId: 'local_123', lastActivityAt }]
  const board = buildBoard({ ok: true, value: doc }, { ok: true, value: sessions }, new Date())
  expect(board.sections.running.rows.map(item => [item.name, item.link])).toEqual([['linked', link], ['invalid', null], ['missing', null]])
  for (const item of [...board.sections.executors.rows, ...board.sections.lines.rows, ...board.sections.closedLines.rows, ...board.sections.workRoots.rows]) expect(item.link).toBe(null)
})

test('P7 phase 2 quota failures produce distinct rows', () => {
  const other = quotaErrorRow({ Name: 'c', State: 'unknown', ErrorKind: 'other', ErrorReason: '查詢逾時' })
  expect(other.name).toBe('c · 無法取得：查詢逾時')
  expect([other.dot, other.tone, other.login]).toEqual(['error', 'error', null])
  expect(quotaErrorRow({ Name: 'd', State: 'unknown', Error: 'exit 1：' }).name).toBe('d · 無法取得：原因不明')
  expect(quotaErrorRow({ Name: 'd', State: 'unknown', Error: 'exit 1' }).name).toBe('d · 無法取得：原因不明')
  expect(quotaErrorRow({ Name: 'e', State: 'unknown', Error: 'exit 1：Get-CodexQuota.ps1 失敗：可讀原因\n另一行' }).name).toBe('e · 無法取得：可讀原因')
  expect(quotaErrorRow({ Name: 'f', State: 'unknown', ErrorReason: '字'.repeat(41) }).name).toBe('f · 無法取得：' + '字'.repeat(40) + '…')
  const board = buildBoard({ ok: true, value: { ...doc, quota: [{ Name: 'd', State: 'unknown', Error: 'exit 1：' }] } }, { ok: true, value: [] }, new Date())
  expect(new RegExp('無法取得：' + 'exit \\d+$').test(board.sections.executors.rows[0].name)).toBe(false)
})

test('board C-002 a line stays in progress when only the panel own Session is running', () => {
  const stale = { LineSlug: 'old-line', WorkRoot: linked, CheckpointType: 'design-accepted', CheckpointUpdatedUtc: ago(DAY + 5 * HOUR) }
  const data = documentOf({ scannedRoots: [root, linked], workRoots: [{ Path: root, IsLinkedWorktree: false }, { Path: linked, IsLinkedWorktree: true }], lines: [stale] })
  const self = session('self', { cwd: linked, isRunning: true, title: 'panel' })
  const withSelf = buildBoard({ ok: true, value: data }, { ok: true, value: [] }, now, null, new Set<string>(), [], self)
  expect(withSelf.sections.lines.rows.map(item => [item.name, item.dot])).toEqual([['old-line', 'success']])
  const idleSelf = buildBoard({ ok: true, value: data }, { ok: true, value: [] }, now, null, new Set<string>(), [], { ...self, isRunning: false })
  expect(idleSelf.sections.lines.rows).toEqual([])
  expect(buildBoard({ ok: true, value: data }, { ok: true, value: [] }, now, null, new Set<string>(), [], null).sections.lines.rows).toEqual([])
})

test('P7 phase 2 status, scoped sessions and snapshot roots', () => {
  const sessions = [{ cwd: root, isRunning: true }, { cwd: linked, isRunning: false }, { cwd: 'D:\\outside', isRunning: true }, { cwd: root, isArchived: true }]
  const script = { ok: true, value: doc } as const
  const found = { ok: true, value: sessions } as const
  const failed = { ok: false, error: 'failure' } as const
  expect(scopedSessions(script, found)).toEqual(sessions.slice(0, 2))
  expect([scopedSessions(failed, found), scopedSessions(script, failed)]).toEqual([null, null])
  expect(lowestPrimary([{ Name: 'a', State: 'ok', PrimaryRemaining: 3.4 }, { Name: 'b', State: 'ok', PrimaryRemaining: 8 }, { Name: 'c', State: 'unknown', PrimaryRemaining: 0 }])).toBe(3)
  expect(lowestPrimary([{ Name: 'a', State: 'unknown', PrimaryRemaining: 0 }, { Name: 'b', State: 'ok' }])).toBe(null)
  expect([statusText(1, 3), statusText(0, null), statusText(null, 3), statusText(null, null)]).toEqual(['1 執行中 · 額度 3%', '0 執行中', '額度 3%', undefined])
  expect(buildBoard(script, found, new Date()).scannedRoots).toEqual(doc.scannedRoots)
  expect(buildBoard(failed, found, new Date()).scannedRoots).toEqual([])
  expect(errorBoard('bad').scannedRoots).toEqual([])
  expect(buildBoard(script, found, new Date()).sections.running.rows.every(item => item.link === null && item.login === null)).toBe(true)
})

test('P5 phase 1 remaining icon contract', () => {
  for (const id of ['sessions', 'dispatch', 'quota', 'lines', 'workRoots', 'attention'] as const) {
    const svg = iconSvg(id)
    for (const fragment of ['xmlns=', 'width="14"', 'height="14"', 'viewBox="0 0 14 14"', 'fill="none"', '</svg>']) expect(svg.includes(fragment)).toBe(true)
  }
  expect(Object.values(ICON_ALT)).toEqual(['Session 圖示', '派工圖示', '額度圖示', '工作線圖示', '工作目錄圖示', '需要你處理圖示'])
  expect(DIVIDER_SVG.includes('preserveAspectRatio="none"')).toBe(true)
  expect((DIVIDER_SVG.match(/<rect/g) || []).length).toBe(1)
})

test('P5-g1 session order, activity and line mapping', () => {
  const now = new Date('2026-11-05T01:23:10Z'), ms = now.getTime()
  const sessions = [{ cwd: root, title: 'A', lastActivityAt: ms - 10800000 }, { cwd: root, title: 'B', name: 'line-one', isRunning: true, lastActivityAt: ms }, { cwd: root, title: 'C', lastActivityAt: ms - 720000 }]
  const rows = buildBoard({ ok: true, value: doc }, { ok: true, value: sessions }, now).sections.running.rows
  expect(rows.map(x => x.name)).toEqual(['B', 'C', 'A'])
  expect(rows.map(x => x.right)).toEqual(['剛剛', '12 分鐘前', '3 小時前'])
  expect(rows.map(x => x.dot)).toEqual(['success', 'inactive', 'inactive'])
  expect(rows[0].tag).toBe('line-one')
})

test('P5-g3 roots and current highlight', () => {
  const data = { ...doc, workRoots: [{ Path: root, DirtyCount: 1, UpstreamAhead: 15, Branch: 'main' }, { Path: linked }, { Path: root + '\\bad', Error: 'x' }] }
  const current: CurrentRepo = { name: 'x', isGit: true, roots: [root], forced: [] }
  const rows = buildBoard({ ok: true, value: data }, { ok: true, value: [] }, new Date('2026-11-05T01:23:10Z'), current).sections.workRoots.rows
  expect(rows.map(x => x.dot)).toEqual(['warning', 'inactive', 'error'])
  expect(rows[0].right).toBe('main')
  expect(rows[0].rightShrink).toBe(true)
  expect(rows.map(x => x.isCurrent)).toEqual([true, false, false])
  expect(buildBoard({ ok: true, value: data }, { ok: true, value: [] }, new Date('2026-11-05T01:23:10Z'), null).sections.workRoots.rows.every(x => x.isCurrent === false)).toBe(true)
})

test('P5-g4 quota row and warning', () => {
  const quota = [{ Name: 'a', State: 'ok', PrimaryRemaining: 40, SecondaryRemaining: 28, SecondaryResetsAtLocal: '2026-11-10 13:16' }, { Name: 'b', State: 'ok', PrimaryRemaining: 100, SecondaryRemaining: 100 }, { Name: 'bad', State: 'unknown', Error: 'x' }]
  const built = buildBoard({ ok: true, value: { ...doc, quota, warnings: ['w'] } }, { ok: true, value: [] }, new Date('2026-11-05T01:23:10Z'))
  const status = built.sections.executors
  expect(status.rows.map(item => item.right)).toEqual(['可用', '可用', ''])
  expect(status.rows.every(item => item.bar === null)).toBe(true)
  expect(status.rows[2].dot).toBe('error')
  expect(status.warning).toBe('w')
  const result = built.sections.quotaAccounts
  expect(result.rows[0].bar).toEqual({ percent: 40, tone: 'warning', window: '5 小時' })
  expect(result.rows[0].right).toBe('剩 40%')
  expect(segmentsText(result.rows[0].detail)).toBe('5 小時 · 週 28%（11-10 13:16 重置）')
  expect(result.rows[1].dot).toBe('inactive')
  expect(result.rows[2].dot).toBe('error')
  expect(result.warning).toBe(undefined)
})

test('P6-h quota remaining', () => {
  const quota = [{ Name: 'a', State: 'ok', PrimaryRemaining: 24, SecondaryRemaining: 42 }, { Name: 'b', State: 'ok', PrimaryRemaining: null }]
  const built = buildBoard({ ok: true, value: { ...doc, quota } }, { ok: true, value: [] }, new Date())
  expect(built.sections.executors.rows.map(item => item.right)).toEqual(['可用', '可用'])
  const rows = built.sections.quotaAccounts.rows
  expect(rows.map(item => item.right)).toEqual(['剩 24%', '-'])
  expect(rows[0].bar?.percent).toBe(24)
  expect(segmentsText(rows[0].detail)).toBe('5 小時 · 週 42%')
})

test('P2-h independent errors', () => {
  const scriptError = buildBoard({ ok: false, error: 'script' }, { ok: true, value: [] }, new Date('2026-11-05T01:23:10Z'))
  expect(scriptError.sections.running.errorMessage).toBe('script')
  expect(scriptError.errorMessage).toBe('script')
  expect(scriptError.sections.lines.errorMessage).toBe('script')
  const mcpError = buildBoard({ ok: true, value: doc }, { ok: false, error: 'mcp' }, new Date('2026-11-05T01:23:10Z'))
  expect(mcpError.sections.running.errorMessage).toBe('mcp')
  expect(mcpError.sections.lines.rows.length + mcpError.sections.stalledLines.rows.length + mcpError.sections.closedLines.rows.length).toBe(1)
  expect(mcpError.sections.workRoots.rows.length).toBe(2)
  expect(mcpError.sections.executors.rows.length).toBe(1)
  expect(parseSessions({ structuredContent: { sessions: [] } }).ok).toBe(true)
})

test('P2-i truncation and limits', () => {
  const sessions = Array.from({ length: 16 }, () => ({ cwd: linked, title: '甲'.repeat(25), isRunning: true }))
  const board = buildBoard({ ok: true, value: doc }, { ok: true, value: sessions }, new Date('2026-11-05T01:23:10Z'))
  expect(board.sections.running.rows.length).toBe(15)
  expect(board.sections.running.rows[0].name).toBe('甲'.repeat(25))
  expect(board.sections.running.rows[0].tag).toBe('line-one')
  expect(board.sections.running.rows[0].dot).toBe('success')
  expect(board.sections.running.total - board.sections.running.rows.length).toBe(1)
  expect(board.sections.executors.rows[0].tone).toBe('error')
  expect(board.sections.executors.rows[0].dot).toBe('error')
})

test('P3-f g sessions and work roots', () => {
  const workRoots = [{ Path: root, DirtyCount: 0 }, { Path: linked, DirtyCount: 3, Branch: 'main', MainAhead: 1, MainBehind: 0, Upstream: 'origin', UpstreamAhead: 2 }, { Path: root + '\\null' }, { Path: root + '\\bad', Error: 'error' }]
  const board = buildBoard({ ok: true, value: { ...doc, workRoots } }, { ok: true, value: [{ cwd: root, name: 'line-one', isRunning: true }, { cwd: root, name: 'other', isRunning: false, lastActivityAt: Date.parse('2026-11-05T01:20:00Z') }] }, new Date('2026-11-05T01:23:10Z'))
  expect(board.sections.running.rows.map(x => x.dot)).toEqual(['success', 'inactive'])
  expect(board.sections.running.rows.map(x => x.tag)).toEqual(['line-one', ''])
  expect(board.sections.workRoots.rows.map(x => x.dot)).toEqual(['inactive', 'warning', 'inactive', 'error'])
  expect(segmentsText(board.sections.workRoots.rows[1].detail)).toBe('3 未 commit · 2 未 push · 領先 1')
  expect(board.sections.workRoots.rows[1].right).toBe('main')
  expect(board.sections.workRoots.rows[0].right).toBe('-')
  expect(board.sections.workRoots.rows[0].detail).toBe(null)
})

test('P3-j quota row', () => {
  const quota = [{ Name: 'a', State: 'ok', PrimaryRemaining: 78, SecondaryRemaining: 42, PrimaryResetsAtLocal: '2025-01-02T03:04:00', SecondaryResetsAtLocal: '2025-01-03T03:04:00' }, { Name: 'b', State: 'ok' }]
  const rows = buildBoard({ ok: true, value: { ...doc, quota } }, { ok: true, value: [] }, new Date('2026-11-05T01:23:10Z')).sections.quotaAccounts.rows
  expect(rows[0].right).toBe('剩 78%')
  expect(rows[0].bar).toEqual({ percent: 78, tone: 'inactive', window: '5 小時' })
  expect(segmentsText(rows[0].detail)).toBe('5 小時 · 01-02 03:04 重置 · 週 42%（01-03 03:04 重置）')
  expect(rows[0].detail?.filter(x => x.tone === 'warning').map(x => x.text)).toEqual(['42%'])
  expect(rows[1].bar?.percent).toBe(null)
  expect(rows[1].right).toBe('-')
  expect(segmentsText(rows[1].detail)).toBe('5 小時 · 無週視窗')
})

test('P14 quota row without a weekly window', () => {
  const base = { Name: 'a', State: 'ok', PrimaryRemaining: 40, PrimaryResetsAtLocal: '2026-11-10 13:16' }
  const variants = [base, { ...base, SecondaryRemaining: null, SecondaryResetsAtLocal: null }]
  for (const account of variants) {
    const rows = buildBoard({ ok: true, value: { ...doc, quota: [account] } }, { ok: true, value: [] }, new Date('2026-11-05T01:23:10Z')).sections.quotaAccounts.rows
    expect(rows.length).toBe(1)
    expect(rows[0].right).toBe('剩 40%')
    expect(rows[0].bar).toEqual({ percent: 40, tone: 'warning', window: '5 小時' })
    expect(rows[0].dot).toBe('warning')
    expect(segmentsText(rows[0].detail)).toBe('5 小時 · 11-10 13:16 重置 · 無週視窗')
  }
})

test('P14b quota row bar carries the window label', () => {
  const quota = [
    { Name: 'a', State: 'ok', PrimaryRemaining: 40, PrimaryWindowMinutes: 43200 },
    { Name: 'b', State: 'ok', PrimaryRemaining: 40, PrimaryWindowMinutes: 300, SecondaryRemaining: 70 },
    { Name: 'c', State: 'ok', PrimaryRemaining: 40 },
    { Name: 'd', State: 'ok', PrimaryRemaining: 40, PrimaryWindowMinutes: null }
  ]
  const rows = buildBoard({ ok: true, value: { ...doc, quota } }, { ok: true, value: [] }, new Date('2026-11-05T01:23:10Z')).sections.quotaAccounts.rows
  expect(rows.map(item => item.bar)).toEqual([
    { percent: 40, tone: 'warning', window: '30 天' },
    { percent: 40, tone: 'warning', window: '5 小時' },
    { percent: 40, tone: 'warning', window: '5 小時' },
    { percent: 40, tone: 'warning', window: '5 小時' }
  ])
  expect(rows[0].right).toBe('剩 40%')
})

test('F-004 invalid records are skipped independently', () => {
  const value = {
    ...doc,
    lines: [null, {}, { ...doc.lines[0], CheckpointType: 42 }, doc.lines[0]],
    workRoots: [null, { Path: 9 }, { Path: root, DirtyCount: 'bad' }, doc.workRoots[0]],
    quota: [null, { Name: 'bad' }, { Name: 'bad', State: 'ok', PrimaryRemaining: 'bad' }, doc.quota[0]]
  }
  const parsed = parseScriptOutput(JSON.stringify(value))
  expect(parsed.ok).toBe(true)
  if (parsed.ok) {
    expect(parsed.value.lines.length).toBe(1)
    expect(parsed.value.workRoots.length).toBe(1)
    expect(parsed.value.quota.length).toBe(1)
    const board = buildBoard(parsed, { ok: true, value: [] }, new Date())
    expect(board.sections.lines.rows.length + board.sections.stalledLines.rows.length + board.sections.closedLines.rows.length).toBe(1)
  }
  const failed = errorBoard('格式錯誤')
  expect(failed.sections.running.errorMessage).toBe('格式錯誤')
  expect(failed.sections.lines.errorMessage).toBe('格式錯誤')
  expect(failed.sections.workRoots.errorMessage).toBe('格式錯誤')
  expect(failed.sections.executors.errorMessage).toBe('格式錯誤')
})

test('T011 warnings do not count as quota rows', () => {
  const empty = buildBoard({ ok: true, value: { ...doc, quota: [], warnings: ['警告一', '警告二'] } }, { ok: true, value: [] }, new Date())
  expect(empty.sections.executors.rows.length).toBe(0)
  expect(empty.sections.executors.warning).toBe('警告一 / 警告二')
  const populated = buildBoard({ ok: true, value: { ...doc, warnings: ['警告'] } }, { ok: true, value: [] }, new Date())
  expect(populated.sections.executors.rows.length).toBe(1)
  expect(populated.sections.executors.warning).toBe('警告')
})

test('P4-g2 snapshot current', () => {
  const result = buildBoard({ ok: true, value: { ...doc, workRoots: [{ Path: root }, { Path: entries[0].path }] } }, { ok: true, value: [] }, new Date(), other)
  expect(result.sections.workRoots.rows[0].name).toBe('Other')
  expect(result.currentLabel).toBe('目前：Other')
  expect(buildBoard({ ok: false, error: 'x' }, { ok: true, value: [] }, new Date(), other).currentLabel).toBe('目前：Other')
  expect(errorBoard('x').currentLabel).toBe(null)
})

test('P4-g3 old call', () => {
  const result = buildBoard({ ok: true, value: doc }, { ok: true, value: [] }, new Date())
  expect(result.currentLabel).toBe(null)
  expect(result.sections.workRoots.rows.map(item => item.name)).toEqual(['.ai-agents', 'worktree'])
})

test('board-session-scope the Session block lists only the current repo and its worktrees', () => {
  const now = new Date('2026-11-05T01:23:10Z')
  const lastActivityAt = now.getTime() - 60000
  const sessions = [{ cwd: root, title: 'agents', lastActivityAt }, { cwd: linked, title: 'agents-tree', lastActivityAt }, { cwd: noteRoot + '\\docs', title: 'note', lastActivityAt }, { cwd: noteTree, title: 'note-tree', lastActivityAt }, { cwd: 'D:\\outside', title: 'outside', lastActivityAt }]
  const board = buildBoard({ ok: true, value: noteDoc }, { ok: true, value: sessions }, now, noteRepo)
  expect(sessionNames(board).sort()).toEqual(['note', 'note-tree'])
  expect(board.scannedRoots).toEqual(noteDoc.scannedRoots)
  expect(scopedSessions({ ok: true, value: noteDoc }, { ok: true, value: sessions }, noteRepo)?.map(item => item.title)).toEqual(['note', 'note-tree'])
})

test('board-session-scope lines still see running sessions in the other scanned roots', () => {
  const now = new Date('2026-11-05T01:23:10Z')
  const sessions = [{ cwd: linked, name: 'line-one', title: 'agents-tree', isRunning: true }]
  const board = buildBoard({ ok: true, value: noteDoc }, { ok: true, value: sessions }, now, noteRepo)
  expect(board.sections.running.rows).toEqual([])
  expect([...board.sections.lines.rows, ...board.sections.stalledLines.rows, ...board.sections.closedLines.rows].find(item => item.name === 'line-one')?.dot).toBe('success')
})

test('board-session-scope an unknown current repo falls back to the scanned roots', () => {
  const lastActivityAt = Date.now()
  const sessions = [{ cwd: root, title: 'agents', lastActivityAt }, { cwd: noteRoot, title: 'note', lastActivityAt }, { cwd: 'D:\\outside', title: 'outside', lastActivityAt }]
  const board = buildBoard({ ok: true, value: noteDoc }, { ok: true, value: sessions }, new Date(), null)
  expect(sessionNames(board).sort()).toEqual(['agents', 'note'])
  expect(sessionScopeRoots(null, noteDoc.scannedRoots)).toEqual(noteDoc.scannedRoots)
  expect(sessionScopeRoots({ ...noteRepo, roots: [] }, noteDoc.scannedRoots)).toEqual(noteDoc.scannedRoots)
  expect(sessionScopeRoots(noteRepo, noteDoc.scannedRoots)).toEqual(noteRepo.roots)
})

test('board-session-scope the panel session is listed with the marker in front of its title', () => {
  const now = new Date('2026-11-05T01:23:10Z'), ms = now.getTime()
  const other = { sessionId: 'other', cwd: noteRoot, title: 'other', lastActivityAt: ms - 3600000 }
  const plain = buildBoard({ ok: true, value: noteDoc }, { ok: true, value: [other] }, now, noteRepo, null, [], { sessionId: 'me', cwd: noteRoot, title: 'me', isRunning: true, lastActivityAt: ms })
  expect(plain.sections.running.rows.map(item => [item.name, item.tag, item.dot])).toEqual([[SELF_SESSION_LABEL + ' · me', '', 'success'], ['other', '', 'inactive']])
  const named = buildBoard({ ok: true, value: noteDoc }, { ok: true, value: [other] }, now, noteRepo, null, [], { sessionId: 'me', cwd: linked, name: 'line-one', title: 'me', lastActivityAt: ms })
  expect(named.sections.running.rows.find(item => item.name.startsWith(SELF_SESSION_LABEL))?.tag).toBe('line-one')
  expect(buildBoard({ ok: true, value: noteDoc }, { ok: true, value: [other] }, now, noteRepo).sections.running.rows.map(item => item.name)).toEqual(['other'])
  expect([sessionDisplayName('t', false), sessionDisplayName('t', true)]).toEqual(['t', SELF_SESSION_LABEL + ' · t'])
  expect(SELF_SESSION_TIMEOUT_MS).toBe(5000)
})

test('board-session-scope the panel session shows outside the roots, and a failed session list keeps the error block', () => {
  const now = new Date('2026-11-05T01:23:10Z')
  const self = { sessionId: 'me', cwd: 'D:\\elsewhere', title: 'me', lastActivityAt: now.getTime() }
  expect(sessionNames(buildBoard({ ok: true, value: noteDoc }, { ok: true, value: [] }, now, noteRepo, null, [], self))).toEqual([SELF_SESSION_LABEL + ' · me'])
  expect(buildBoard({ ok: true, value: noteDoc }, { ok: false, error: 'mcp' }, now, noteRepo, null, [], self).sections.running.errorMessage).toBe('mcp')
})

test('board-session-scope the panel session is pinned to the first row and survives the row limit', () => {
  const now = new Date('2026-11-05T01:23:10Z'), ms = now.getTime()
  const many = Array.from({ length: SESSION_LIMIT + 5 }, (_, index) => ({ sessionId: 'o' + index, cwd: noteRoot, title: 'other-' + index, lastActivityAt: ms - 1000 * (index + 1) }))
  const self = { sessionId: 'me', cwd: noteRoot, title: 'me', lastActivityAt: ms - 86400000 }
  const mine = SELF_SESSION_LABEL + ' · me'
  const rows = buildBoard({ ok: true, value: noteDoc }, { ok: true, value: many }, now, noteRepo, null, [], self).sections.running
  expect(rows.rows.length).toBe(SESSION_LIMIT)
  expect(rows.rows[0].name).toBe(mine)
  expect(rows.total - rows.rows.length).toBe(6)
  const entry = (id: string, at: number) => ({ key: 'waiting:' + id + ':c1', sessionId: id, callId: 'c1', kind: 'question' as const, tool: null, at })
  const someWaiting = buildBoard({ ok: true, value: noteDoc }, { ok: true, value: many }, now, noteRepo, null, [entry('o3', ms - 5000)], self).sections.running.rows
  expect(someWaiting.slice(0, 2).map(item => [item.name, item.dot])).toEqual([[mine, 'inactive'], ['other-3', 'warning']])
  const allWaiting = many.map((item, index) => entry(item.sessionId, ms - 60000 + index * 1000))
  const full = buildBoard({ ok: true, value: noteDoc }, { ok: true, value: many }, now, noteRepo, null, allWaiting, self).sections.running
  expect(full.rows.length).toBe(SESSION_LIMIT)
  expect(full.rows[0].name).toBe(mine)
  expect(full.rows.slice(1, 4).map(item => item.name)).toEqual(['other-0', 'other-1', 'other-2'])
  expect(full.total - full.rows.length).toBe(6)
})

test('board-session-scope the panel session keeps its waiting display in the first row', () => {
  const now = new Date('2026-11-05T01:23:10Z'), ms = now.getTime()
  const others = [{ sessionId: 'o1', cwd: noteRoot, title: 'other-1', lastActivityAt: ms - 1000 }, { sessionId: 'o2', cwd: noteRoot, title: 'other-2', lastActivityAt: ms - 2000 }]
  const self = { sessionId: 'me', cwd: noteRoot, title: 'me', lastActivityAt: ms - 120000 }
  const entry = (id: string, at: number) => ({ key: 'waiting:' + id + ':c1', sessionId: id, callId: 'c1', kind: 'question' as const, tool: null, at })
  const rows = buildBoard({ ok: true, value: noteDoc }, { ok: true, value: others }, now, noteRepo, null, [entry('o1', ms - 30000), entry('me', ms - 60000), entry('o2', ms - 20000)], self)
  expect(rows.sections.running.rows.map(item => item.name)).toEqual([SELF_SESSION_LABEL + ' · me', 'other-1', 'other-2'])
  expect(rows.sections.running.rows[0].dot).toBe('warning')
  expect(rows.sections.running.rows[0].right.startsWith('等你回答')).toBe(true)
  expect(rows.waitingCount).toBe(3)
})

test('subviews-8 buildBoard never lists the coordination line in any line list or Session tag', () => {
  const lines = [
    { LineSlug: 'coordination', WorkRoot: linked, CheckpointUpdatedUtc: ago(25 * HOUR), ReportUpdatedUtc: ago(25 * HOUR) },
    { LineSlug: 'line-one', WorkRoot: linked, CheckpointUpdatedUtc: ago(HOUR), CheckpointType: 'design-accepted' }
  ]
  const text = JSON.stringify({ ...doc, lines, dispatch: emptyDispatch() })
  const parsed = parseScriptOutput(text)
  expect(parsed.ok).toBe(true)
  if (!parsed.ok) return
  const sessions = [
    session('s-coordination', { name: 'coordination', cwd: linked, isRunning: true }),
    session('s-linked', { cwd: linked, isRunning: true })
  ]
  const board = buildBoard(parsed, { ok: true, value: sessions }, now, null, new Set<string>(), [], null)
  expect(board.sections.lines.rows.map(item => item.name)).toEqual(['line-one'])
  expect(board.sections.closedLines.rows.map(item => item.name)).not.toContain('coordination')
  expect(board.sections.stalledLines.rows.map(item => item.name)).not.toContain('coordination')
  expect(board.sections.lines.rows.map(item => item.name)).not.toContain('coordination')
  expect(board.sections.running.rows.length).toBe(2)
  for (const item of board.sections.running.rows) {
    expect(item.tag).not.toBe('coordination')
    expect(item.tag).toBe('line-one')
  }
})

test('subviews-7 the executors section says quota data is pending when no quota result is held', () => {
  const document = documentOf({ warnings: ['警示一'] })
  const held = buildBoard({ ok: true, value: document }, { ok: true, value: [] }, now, null, new Set<string>(), [], null, true)
  expect(held.sections.executors.warning).toBe('警示一')
  const pending = buildBoard({ ok: true, value: document }, { ok: true, value: [] }, now, null, new Set<string>(), [], null, false)
  expect(pending.sections.executors.warning).toBe(`${QUOTA_PENDING_TEXT} / 警示一`)
  const bare = buildBoard({ ok: true, value: documentOf() }, { ok: true, value: [] }, now, null, new Set<string>(), [], null, false)
  expect(bare.sections.executors.warning).toBe(QUOTA_PENDING_TEXT)
  expect(bare.sections.quotaAccounts.warning).toBe(QUOTA_PENDING_TEXT)
  expect(pending.sections.quotaAccounts.warning).toBe(QUOTA_PENDING_TEXT)
  expect(held.sections.quotaAccounts.warning).toBe(undefined)
  expect(buildBoard({ ok: true, value: documentOf() }, { ok: true, value: [] }, now).sections.executors.warning).toBe(undefined)
})

test('layout-3 the Session block lists running, waiting, panel and last-24-hour sessions and counts every other one in the total', () => {
  const entry = (id: string) => ({ key: 'waiting:' + id + ':c1', sessionId: id, callId: 'c1', kind: 'question' as const, tool: null, at: nowMs - 5000 })
  const sessions = [
    session('recent', { title: 'recent', lastActivityAt: ago(23 * HOUR) }),
    session('edge', { title: 'edge', lastActivityAt: ago(DAY) }),
    session('older', { title: 'older', lastActivityAt: ago(DAY + 1000) }),
    session('old-running', { title: 'old-running', isRunning: true, lastActivityAt: ago(5 * DAY) }),
    session('old-waiting', { title: 'old-waiting', lastActivityAt: ago(5 * DAY) }),
    session('no-time', { title: 'no-time', lastActivityAt: undefined }),
    session('bad-time', { title: 'bad-time', lastActivityAt: 'not a time' })
  ]
  const board = build(documentOf(), sessions, [entry('old-waiting')])
  expect(board.sections.running.rows.map(item => item.name)).toEqual(['old-waiting', 'old-running', 'recent', 'edge'])
  expect([board.sections.running.rows.length, board.sections.running.total]).toEqual([4, 7])
  const self = session('me', { title: 'me', isRunning: false, lastActivityAt: ago(9 * DAY) })
  const withSelf = buildBoard({ ok: true, value: documentOf() }, { ok: true, value: sessions }, now, null, new Set<string>(), [], self)
  expect(withSelf.sections.running.rows.map(item => item.name)).toEqual([SELF_SESSION_LABEL + ' · me', 'old-running', 'recent', 'edge'])
  expect(withSelf.sections.running.total).toBe(8)
  const allOld = build(documentOf(), [session('old', { lastActivityAt: ago(3 * DAY) })])
  expect([allOld.sections.running.rows.length, allOld.sections.running.total]).toEqual([0, 1])
  expect(sectionTitleParts('running', { shown: 0, total: 1 }, false).suffix).toBe(' 顯示 0 項，共 1 項 ▾')
})
test('layout-3 the row limit still caps the listed sessions while the total counts the older ones', () => {
  const many = Array.from({ length: SESSION_LIMIT + 3 }, (_, index) => session('s' + index, { title: 'many-' + index, lastActivityAt: ago((index + 1) * 1000) }))
  const old = session('old', { title: 'old-idle', lastActivityAt: ago(4 * DAY) })
  const board = build(documentOf(), [...many, old])
  expect([board.sections.running.rows.length, board.sections.running.total]).toEqual([SESSION_LIMIT, SESSION_LIMIT + 4])
})
test('P7 buildBoard carries the cache hit rate and adds the dispatch token segment to listed lines only', () => {
  const tokens = { inputTokens: 1234, cachedInputTokens: 800, outputTokens: 50, incomplete: true }
  const document = documentOf({ lines: [
    { LineSlug: 'with-tokens', WorkRoot: 'C:\\repo', CreatedUtc: ago(HOUR), dispatchTokens: tokens },
    { LineSlug: 'null-tokens', WorkRoot: 'C:\\repo', CreatedUtc: ago(HOUR), dispatchTokens: null },
    { LineSlug: 'missing-tokens', WorkRoot: 'C:\\repo', CreatedUtc: ago(HOUR) },
    { LineSlug: 'bad-tokens', WorkRoot: 'C:\\repo', CreatedUtc: ago(HOUR), dispatchTokens: { inputTokens: 'x' } },
    { LineSlug: 'closed-one', WorkRoot: 'C:\\repo', CreatedUtc: ago(HOUR), HasClosureReport: true, dispatchTokens: tokens }
  ] })
  const board = buildBoard({ ok: true, value: document }, { ok: true, value: [] }, now, null, new Set<string>(), [], null, true, 80)
  expect(board.summary.cacheHitPercent).toBe(80)
  const extraOf = (slug: string) => segmentsText(board.sections.lines.rows.find(item => item.name === slug)?.extra ?? null)
  expect(extraOf('with-tokens')).toBe('派工 token 輸入 1.2k・快取 800・輸出 50（部分執行無用量）')
  expect(extraOf('null-tokens')).toBe('派工 token 無資料')
  expect(extraOf('missing-tokens')).toBe('派工 token 無資料')
  expect(extraOf('bad-tokens')).toBe('派工 token 無資料')
  expect(board.sections.closedLines.rows.map(item => item.extra)).toEqual([undefined])
  expect(buildBoard({ ok: true, value: document }, { ok: true, value: [] }, now).summary.cacheHitPercent).toBe(null)
  expect(errorBoard('boom').summary.cacheHitPercent).toBe(null)
})
