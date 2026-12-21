import { expect, test } from 'claude-code/testing'
import type { Dispatch, DispatchRun } from '../hooks/board/dispatch'
import { COORDINATION_LINE_SLUG, INACTIVE_AFTER_MS, STAGE_LABELS, STALE_CUTOFF_MS, checkpointKind, classifyLines, isLanded, isLine, isListedLine, lineOwnerRoots, lineStage, mergeLines, mapSessionToLine, lineTone, parseFeatureBranches } from '../hooks/board/lines'
import type { Line, MergedLine, StageContext } from '../hooks/board/lines'
import { DETACHED_BRANCH } from '../hooks/board/workroots'
import type { Root } from '../hooks/board/workroots'
import { DIM_AFTER_MS, STALE_MS } from '../hooks/board/common'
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

const now = new Date('2026-12-08T12:00:00Z')
const nowMs = now.getTime()
const iso = (ms: number) => new Date(ms).toISOString()
const ago = (ms: number) => iso(nowMs - ms)
const HOUR = 3600000
const DAY = 24 * HOUR
const line = (slug: string, fields: Partial<Line> = {}): Line => ({ LineSlug: slug, WorkRoot: 'C:\\repo', ...fields })
const dispatchWith = (runs: Partial<DispatchRun>[], history: Dispatch['history'] = undefined): Dispatch => ({ runs: runs.map((run, index) => ({ RunKey: `r${index}`, LineSlug: 'x', State: 'ended', ...run })), history, accounts: [], totalCount: runs.length, warnings: [], error: null })
const merged = (fields: Partial<MergedLine> = {}): MergedLine => ({ slug: 'x', semanticLabel: null, kind: 'workflow', checkpoint: null, checkpointMs: null, hasSummary: false, hasDesign: false, hasClosure: false, lastActivityMs: nowMs, error: null, record: line('x'), ...fields })
const stageContext = (fields: Partial<StageContext> = {}): StageContext => ({ branches: new Set<string>(), latestRun: null, hasOpenReview: false, landed: false, ...fields })
const classify = (lines: Line[], dispatch: Dispatch | null = null, running: string[] = [], landed: string[] = []) => classifyLines(mergeLines(lines, dispatch), { nowMs, running: new Set(running), dispatch, landed: new Set(landed) })

test('lines checkpointKind strips parenthesized notes and treats empty values as null', () => {
  expect(checkpointKind('developer-collected')).toBe('developer-collected')
  expect(checkpointKind('developer-collected（階段）')).toBe('developer-collected')
  expect(checkpointKind('design-accepted（前一版為 developer-collected）')).toBe('design-accepted')
  expect(checkpointKind('Design-Accepted (note)')).toBe('design-accepted')
  expect(checkpointKind('review-passed')).toBe('other')
  expect(checkpointKind('（只有說明）')).toBe(null)
  expect(checkpointKind('')).toBe(null)
  expect(checkpointKind(null)).toBe(null)
  expect(checkpointKind(undefined)).toBe(null)
})
test('lines stage rule table has one case for every row', () => {
  const branches = new Set(['feature/x'])
  // 1 landed
  expect(lineStage(merged({ checkpoint: 'developer-collected' }), stageContext({ landed: true }))).toBe('closed')
  // 2 adhoc
  expect(lineStage(merged({ kind: 'adhoc', checkpoint: 'developer-collected' }), stageContext())).toBe('adhoc')
  // 3 developer-collected with an open review, or a review newer than the checkpoint
  const collected = merged({ checkpoint: 'developer-collected', checkpointMs: nowMs - 2 * HOUR })
  expect(lineStage(collected, stageContext({ hasOpenReview: true }))).toBe('review')
  expect(lineStage(collected, stageContext({ latestRun: { TaskType: 'review', EndedUtc: ago(HOUR) } }))).toBe('review')
  // 4 developer-collected without a later review
  expect(lineStage(collected, stageContext())).toBe('collected')
  expect(lineStage(collected, stageContext({ latestRun: { TaskType: 'review', EndedUtc: ago(3 * HOUR) } }))).toBe('collected')
  expect(lineStage(collected, stageContext({ latestRun: { TaskType: 'edit', EndedUtc: ago(HOUR) } }))).toBe('collected')
  // 5 design-accepted, or no checkpoint with the feature branch
  expect(lineStage(merged({ checkpoint: 'design-accepted' }), stageContext())).toBe('implement')
  expect(lineStage(merged({ checkpoint: null }), stageContext({ branches }))).toBe('implement')
  expect(lineStage(merged({ checkpoint: null }), stageContext({ branches: null }))).toBe('clarify')
  expect(lineStage(merged({ checkpoint: null, hasSummary: true }), stageContext({ branches: null }))).toBe('design')
  // 6 other checkpoint types
  expect(lineStage(merged({ checkpoint: 'other' }), stageContext({ branches }))).toBe('unknown')
  // 7 summary without a checkpoint
  expect(lineStage(merged({ hasSummary: true }), stageContext())).toBe('design')
  // 8 the rest
  expect(lineStage(merged(), stageContext())).toBe('clarify')
  expect(Object.values(STAGE_LABELS)).toEqual(['釐清中', '設計中', '開發中', '開發完成', '審查中', '單次任務', '已結案', '進行中'])
})
test('lines mergeLines combines roots of one slug and takes the newest signal of each kind', () => {
  const result = mergeLines([
    line('a', { WorkRoot: 'C:\\main', CheckpointType: 'design-accepted', CheckpointUpdatedUtc: ago(5 * DAY), CreatedUtc: ago(9 * DAY), ReportUpdatedUtc: ago(4 * DAY), HasRequirementSummary: true, SemanticLabel: 'first label' }),
    line('a', { WorkRoot: 'C:\\wt', CheckpointType: 'developer-collected', CheckpointUpdatedUtc: ago(2 * DAY), CreatedUtc: ago(9 * DAY), ReportUpdatedUtc: ago(HOUR), HasDesign: true, Kind: 'adhoc', SemanticLabel: 'second label' }),
    line('b', { Error: 'line.json 解析失敗' })
  ], null)
  expect(result.map(item => item.slug)).toEqual(['a', 'b'])
  const a = result[0]
  expect(a.checkpoint).toBe('developer-collected')
  expect(a.checkpointMs).toBe(nowMs - 2 * DAY)
  expect(a.hasSummary).toBe(true)
  expect(a.hasDesign).toBe(true)
  expect(a.kind).toBe('adhoc')
  expect(a.semanticLabel).toBe('first label')
  expect(a.lastActivityMs).toBe(nowMs - HOUR)
  expect(result[1].error).toBe('line.json 解析失敗')
  expect(result[1].lastActivityMs).toBe(null)
  // 檢查點時間相同時優先取沒有 Error 的紀錄。
  const tie = mergeLines([line('t', { WorkRoot: 'C:\\a', CheckpointUpdatedUtc: ago(DAY), Error: 'bad' }), line('t', { WorkRoot: 'C:\\b', CheckpointUpdatedUtc: ago(DAY) })], null)
  expect(tie[0].error).toBe(null)
})
test('lines mergeLines counts dispatch runs and history of the same line as activity', () => {
  const dispatch = dispatchWith([{ LineSlug: 'a', State: 'running', StartedUtc: ago(3 * HOUR), LastEventUtc: ago(10 * 60000) }], [{ RunKey: 'h1', LineSlug: 'a', State: 'ended', EndedUtc: ago(2 * HOUR) }, { RunKey: 'h2', LineSlug: 'other', State: 'ended', EndedUtc: ago(60000) }])
  const result = mergeLines([line('a', { CheckpointUpdatedUtc: ago(5 * DAY) }), line('b', { CheckpointUpdatedUtc: ago(5 * DAY) })], dispatch)
  expect(result.find(item => item.slug === 'a')?.lastActivityMs).toBe(nowMs - 10 * 60000)
  expect(result.find(item => item.slug === 'b')?.lastActivityMs).toBe(nowMs - 5 * DAY)
})
test('lines classification puts recent lines in progress, idle ones in the stalled group, landed ones in the closed group and drops lines past 30 days', () => {
  const result = classify([
    line('summary-only', { HasRequirementSummary: true, CreatedUtc: ago(HOUR) }),
    line('adhoc', { Kind: 'adhoc', CreatedUtc: ago(2 * HOUR) }),
    line('stalled', { CheckpointType: 'design-accepted', CheckpointUpdatedUtc: ago(STALE_MS + HOUR) }),
    line('edge-31', { CheckpointType: 'design-accepted', CheckpointUpdatedUtc: iso(nowMs - STALE_CUTOFF_MS - HOUR) }),
    line('edge-29', { CheckpointType: 'design-accepted', CheckpointUpdatedUtc: iso(nowMs - STALE_CUTOFF_MS + HOUR) }),
    line('no-signal'),
    line('landed', { CheckpointType: 'developer-collected', CheckpointUpdatedUtc: ago(HOUR) })
  ], null, [], ['landed'])
  expect(result.active.map(item => item.slug)).toEqual(['summary-only', 'adhoc'])
  expect(result.closed.map(item => item.slug)).toEqual(['landed'])
  expect(result.stalled.map(item => item.slug)).toEqual(['stalled', 'edge-29', 'no-signal'])
  expect(result.active.concat(result.stalled, result.closed).some(item => item.slug === 'edge-31')).toBe(false)
  expect(result.stalled.find(item => item.slug === 'no-signal')?.lastActivityMs).toBe(null)
})
test('lines classification keeps a line with a running session or an open dispatch in progress even after 40 days', () => {
  const old = { CheckpointType: 'design-accepted', CheckpointUpdatedUtc: ago(40 * DAY) }
  const dispatch = dispatchWith([{ LineSlug: 'with-run', State: 'running', StartedUtc: ago(40 * DAY) }])
  const result = classify([line('with-session', old), line('with-run', old), line('plain', old), line('broken', { Error: 'x', CheckpointUpdatedUtc: ago(40 * DAY) })], dispatch, ['with-session'])
  expect(result.active.map(item => item.slug).sort()).toEqual(['broken', 'with-run', 'with-session'])
  expect(result.stalled).toEqual([])
  expect(result.closed).toEqual([])
})
test('lines classification sorts by last activity and breaks ties by slug', () => {
  const result = classify([line('b', { CreatedUtc: ago(HOUR) }), line('a', { CreatedUtc: ago(HOUR) }), line('c', { CreatedUtc: ago(2 * HOUR) }), line('d', { CreatedUtc: ago(10 * 60000) })])
  expect(result.active.map(item => item.slug)).toEqual(['d', 'a', 'b', 'c'])
})
test('lines has no list limit for lines in progress', () => {
  const lines = Array.from({ length: 24 }, (_, index) => line(`line-${String(index).padStart(2, '0')}`, { CreatedUtc: ago((index + 1) * 60000) }))
  expect(classify(lines).active.length).toBe(24)
})
test('lines isLanded compares the checkpoint kind and ignores bracketed notes', () => {
  const rawLines = [line('x', { WorkRoot: 'C:\\main', CheckpointType: 'developer-collected（階段）' }), line('x', { WorkRoot: 'C:\\wt', CheckpointType: 'developer-collected（階段）' })]
  const context = { rawLines, workRoots: [{ Path: 'C:\\main', IsLinkedWorktree: false }, { Path: 'C:\\wt', IsLinkedWorktree: true }], currentRoots: ['C:\\main', 'C:\\wt'], branches: new Set<string>() }
  expect(isLanded(rawLines[1], context)).toBe(true)
  expect(isLanded({ ...rawLines[1], CheckpointType: 'design-accepted' }, context)).toBe(false)
  expect(isLanded(rawLines[1], { ...context, branches: new Set(['feature/x']) })).toBe(false)
  expect(isLanded(rawLines[1], { ...context, branches: null })).toBe(false)
  expect(DIM_AFTER_MS).toBe(DAY)
})
test('lines parses the new script fields and tolerates records without them', () => {
  expect(isLine({ LineSlug: 'a', WorkRoot: 'C:\\r', CreatedUtc: '2026-12-08T00:00:00Z', HasRequirementSummary: true, HasDesign: false, ReportUpdatedUtc: null, Kind: 'workflow', SemanticLabel: 'x' })).toBe(true)
  expect(isLine({ LineSlug: 'a', WorkRoot: 'C:\\r' })).toBe(true)
  expect(isLine({ LineSlug: 'a', WorkRoot: 'C:\\r', HasDesign: 'yes' })).toBe(false)
  expect(isLine({ LineSlug: 'a', WorkRoot: 'C:\\r', CreatedUtc: 5 })).toBe(false)
})
test('lines Z7-u hasClosure comes from any root and a closed line stays closed before the adhoc and checkpoint rules', () => {
  const merge = (...records: Line[]) => mergeLines(records, null)[0]
  expect(merge(line('a', { WorkRoot: 'C:\\main', HasClosureReport: false }), line('a', { WorkRoot: 'C:\\wt', HasClosureReport: true })).hasClosure).toBe(true)
  expect(merge(line('a', { HasClosureReport: false })).hasClosure).toBe(false)
  expect(merge(line('a')).hasClosure).toBe(false)
  expect(merge(line('a', { HasClosureReport: null })).hasClosure).toBe(false)
  expect(isLine({ LineSlug: 'a', WorkRoot: 'C:\\r', HasClosureReport: true })).toBe(true)
  expect(isLine({ LineSlug: 'a', WorkRoot: 'C:\\r', HasClosureReport: 'yes' })).toBe(false)
  // hasClosure 且不是 landed：階段為已結案，優先於單次任務與檢查點判定。
  expect(lineStage(merged({ hasClosure: true, checkpoint: 'design-accepted' }), stageContext())).toBe('closed')
  expect(lineStage(merged({ hasClosure: true, kind: 'adhoc' }), stageContext())).toBe('closed')
  expect(lineStage(merged({ hasClosure: true, checkpoint: 'developer-collected', checkpointMs: nowMs - HOUR }), stageContext({ hasOpenReview: true }))).toBe('closed')
  expect(STAGE_LABELS.closed).toBe('已結案')
  // landed 與 hasClosure 同時成立仍是已結案；兩者皆無時不受影響。
  expect(lineStage(merged({ hasClosure: true }), stageContext({ landed: true }))).toBe('closed')
  expect(lineStage(merged({ hasClosure: false, checkpoint: 'design-accepted' }), stageContext())).toBe('implement')
})
test('lines Z7-v classification uses the closure report and a 24 hour inactivity limit', () => {
  expect(INACTIVE_AFTER_MS).toBe(DAY)
  const closureOnly = classify([line('closed-fresh', { HasClosureReport: true, ReportUpdatedUtc: ago(HOUR) })])
  expect(closureOnly.closed.map(item => item.slug)).toEqual(['closed-fresh'])
  expect(closureOnly.active).toEqual([])
  expect(closureOnly.stalled).toEqual([])
  // 有 Session 執行中或有開啟中派工：留在進行中。
  const withSession = classify([line('with-session', { HasClosureReport: true, ReportUpdatedUtc: ago(HOUR) })], null, ['with-session'])
  expect(withSession.active.map(item => item.slug)).toEqual(['with-session'])
  const withRun = classify([line('with-run', { HasClosureReport: true, ReportUpdatedUtc: ago(HOUR) })], dispatchWith([{ LineSlug: 'with-run', State: 'running', StartedUtc: ago(HOUR) }]))
  expect(withRun.active.map(item => item.slug)).toEqual(['with-run'])
  // 沒有結案訊號：23 小時前進行中，25 小時前與 2 天前停擺。
  const byAge = classify([line('h23', { CreatedUtc: ago(23 * HOUR) }), line('h25', { CreatedUtc: ago(25 * HOUR) }), line('d2', { CreatedUtc: ago(2 * DAY) })])
  expect(byAge.active.map(item => item.slug)).toEqual(['h23'])
  expect(byAge.stalled.map(item => item.slug)).toEqual(['h25', 'd2'])
  expect(byAge.closed).toEqual([])
  // 已落地或有結案報告的線即使超過 24 小時沒有活動，仍是已結束而不是停擺。
  const oldClosed = classify([line('old-closure', { HasClosureReport: true, ReportUpdatedUtc: ago(5 * DAY) }), line('old-landed', { CheckpointUpdatedUtc: ago(5 * DAY) }), line('old-open', { CheckpointUpdatedUtc: ago(5 * DAY) })], null, [], ['old-landed'])
  expect(oldClosed.closed.map(item => item.slug)).toEqual(['old-closure', 'old-landed'])
  expect(oldClosed.stalled.map(item => item.slug)).toEqual(['old-open'])
  // 沒有活動時間且未結案的線停擺；沒有活動時間但有結案報告的線已結束。
  const noTime = classify([line('no-time-open'), line('no-time-closed', { HasClosureReport: true })])
  expect(noTime.stalled.map(item => item.slug)).toEqual(['no-time-open'])
  expect(noTime.closed.map(item => item.slug)).toEqual(['no-time-closed'])
  // 有結案訊號且超過 30 天不列出；帶 Error 的線留在進行中，不套用結案訊號與時間規則。
  const edge = classify([line('closed-old', { HasClosureReport: true, ReportUpdatedUtc: iso(nowMs - STALE_CUTOFF_MS - HOUR) }), line('broken', { Error: 'x', HasClosureReport: true, CheckpointUpdatedUtc: ago(10 * DAY) })])
  expect(edge.active.map(item => item.slug)).toEqual(['broken'])
  expect(edge.stalled).toEqual([])
  expect(edge.closed).toEqual([])
  // 失敗徽章的時間窗仍是 STALE_MS（3 天），與 24 小時分類門檻不同。
  expect(STALE_MS).toBe(3 * DAY)
})

test('P6-a line tones and name age', () => {
  expect(lineTone({ hasError: true, isRunning: true })).toBe('error')
  expect(lineTone({ hasError: false, isRunning: true })).toBe('success')
  expect(lineTone({ hasError: false, isRunning: false })).toBe('inactive')
})

test('P6-b parse branches', () => {
  expect([...parseFeatureBranches('  feature/a\r\n* feature/b\n+ feature/c\n  main\n* (HEAD detached at x)\n')]).toEqual(['feature/a', 'feature/b', 'feature/c'])
  expect([...parseFeatureBranches('')]).toEqual([])
})

test('P6-b2 branch ANSI sequences', () => {
  expect([...parseFeatureBranches('\u001b[32m* feature/x\u001b[m')]).toEqual(['feature/x'])
})

test('P6-c landed conditions', () => {
  const line = { LineSlug: 'a', WorkRoot: linked, CheckpointType: 'developer-collected（階段）' }
  const context = { rawLines: [line, { ...line, WorkRoot: root }], workRoots: doc.workRoots, currentRoots: [root, linked], branches: new Set<string>() }
  expect(isLanded(line, context)).toBe(true)
  expect(isLanded({ ...line, CheckpointType: 'design-accepted' }, context)).toBe(false)
  expect(isLanded(line, { ...context, rawLines: [line] })).toBe(false)
  expect(isLanded(line, { ...context, workRoots: [{ Path: root, IsLinkedWorktree: true }, { Path: linked, IsLinkedWorktree: true }] })).toBe(false)
  expect(isLanded(line, { ...context, workRoots: [{ Path: root, IsLinkedWorktree: null }] })).toBe(false)
  expect(isLanded(line, { ...context, branches: new Set(['feature/a']) })).toBe(false)
  expect(isLanded(line, { ...context, branches: null })).toBe(false)
  expect(isLanded({ ...line, Error: 'x' }, context)).toBe(false)
  expect(isLanded({ ...line, WorkRoot: 'D:\\other' }, context)).toBe(false)
})

test('landed external worktree judges by the worktree branch, not by the branch name', () => {
  const external = 'C:\\Users\\X\\.ai-agents\\.claude\\worktrees\\client-annotate-364906'
  const branch = 'feature/client-annotate-364906'
  const ext = { LineSlug: 'client-annotate', WorkRoot: external, CheckpointType: 'developer-collected' }
  const main = { ...ext, WorkRoot: root }
  const rootsWith = (fields: Partial<Root>): Root[] => [{ Path: root, IsLinkedWorktree: false }, { Path: external, IsLinkedWorktree: true, Branch: branch, MainAhead: 0, ...fields }]
  const contextOf = (fields: Partial<Root>, branches: ReadonlySet<string> | null = new Set([branch])) => ({ rawLines: [ext, main], workRoots: rootsWith(fields), currentRoots: [root, external], branches })
  // 分支領先主分支：未落地；落地後工作樹與分支仍在，但 MainAhead 為 0：已落地。
  expect(isLanded(ext, contextOf({ MainAhead: 2 }))).toBe(false)
  expect(isLanded(ext, contextOf({ MainAhead: 0 }))).toBe(true)
  expect(isLanded(ext, contextOf({ MainAhead: 0 }, new Set<string>()))).toBe(true)
  // MainAhead 未知或未在分支上：不算已落地。
  expect(isLanded(ext, contextOf({ MainAhead: null }))).toBe(false)
  expect(isLanded(ext, contextOf({ MainAhead: undefined }))).toBe(false)
  expect(isLanded(ext, contextOf({ Branch: DETACHED_BRANCH, MainAhead: 0 }))).toBe(false)
  // 工作樹查詢失敗（Error，沒有 Branch）：fail-closed，不算已落地；沒有 Error 也沒有 Branch 的舊資料沿用原判定。
  expect(isLanded(ext, contextOf({ Error: 'git failed', Branch: null, MainAhead: null }))).toBe(false)
  expect(isLanded(ext, contextOf({ Error: 'git failed', MainAhead: 0 }))).toBe(false)
  // 原有條件仍適用：沒有主 checkout 的複本、檢查點類型不是 developer-collected、branches 未知。
  expect(isLanded(ext, { ...contextOf({ MainAhead: 0 }), rawLines: [ext] })).toBe(false)
  expect(isLanded({ ...ext, CheckpointType: 'design-accepted' }, contextOf({ MainAhead: 0 }))).toBe(false)
  expect(isLanded(ext, contextOf({ MainAhead: 0 }, null))).toBe(false)
  // 工作樹分支剛好命名為 feature/<slug>：由持有該線的工作樹 checkout 時改以 MainAhead 判定。
  const same = { LineSlug: 'same-name', WorkRoot: external, CheckpointType: 'developer-collected' }
  const sameContext = (fields: Partial<Root>, branches: ReadonlySet<string> = new Set(['feature/same-name'])) => ({ rawLines: [same, { ...same, WorkRoot: root }], workRoots: rootsWith({ Branch: 'feature/same-name', ...fields }), currentRoots: [root, external], branches })
  expect(isLanded(same, sameContext({ MainAhead: 0 }))).toBe(true)
  expect(isLanded(same, sameContext({ MainAhead: 3 }))).toBe(false)
  // feature/<slug> 分支不是持有該線的工作樹所在的分支時，仍視為尚未落地。
  expect(isLanded(same, sameContext({ Branch: 'feature/other-name', MainAhead: 0 }))).toBe(false)
})

test('landed external worktree keeps the build-procedure form working', () => {
  // 建立程序形態：工作樹分支為 feature/<slug>，沒有 Branch 欄位的舊資料沿用原判定。
  const built = { LineSlug: 'a', WorkRoot: linked, CheckpointType: 'developer-collected' }
  const context = { rawLines: [built, { ...built, WorkRoot: root }], workRoots: doc.workRoots, currentRoots: [root, linked], branches: new Set<string>() }
  expect(isLanded(built, context)).toBe(true)
  expect(isLanded(built, { ...context, branches: new Set(['feature/a']) })).toBe(false)
  // 帶 Branch 的工作樹（feature/<slug>）：領先時未落地，歸零後落地。
  const withBranch = (fields: Partial<Root>): Root[] => [{ Path: root, IsLinkedWorktree: false }, { Path: linked, IsLinkedWorktree: true, Branch: 'feature/a', ...fields }]
  expect(isLanded(built, { ...context, workRoots: withBranch({ MainAhead: 1 }), branches: new Set(['feature/a']) })).toBe(false)
  expect(isLanded(built, { ...context, workRoots: withBranch({ MainAhead: 0 }), branches: new Set(['feature/a']) })).toBe(true)
  // 只有主 checkout 持有分支資訊的線不受影響。
  expect(lineOwnerRoots('a', { ...context, workRoots: withBranch({}) }).map(item => item.Path)).toEqual([linked])
  expect(lineOwnerRoots('zzz', context)).toEqual([])
  expect(lineOwnerRoots('a', { ...context, currentRoots: [root] })).toEqual([])
})

test('lines stage infers implement from the external worktree branch being ahead of the main branch', () => {
  const owner = (fields: Partial<Root>): Root => ({ Path: 'C:\\wt', IsLinkedWorktree: true, Branch: 'feature/client-annotate-364906', ...fields })
  expect(lineStage(merged({ checkpoint: null }), stageContext({ ownerRoots: [owner({ MainAhead: 2 })] }))).toBe('implement')
  expect(lineStage(merged({ checkpoint: null }), stageContext({ branches: null, ownerRoots: [owner({ MainAhead: 2 })] }))).toBe('implement')
  expect(lineStage(merged({ checkpoint: null }), stageContext({ ownerRoots: [owner({ MainAhead: 0 })] }))).toBe('clarify')
  expect(lineStage(merged({ checkpoint: null }), stageContext({ ownerRoots: [owner({ Branch: DETACHED_BRANCH, MainAhead: 2 })] }))).toBe('clarify')
  expect(lineStage(merged({ checkpoint: null }), stageContext({ ownerRoots: [owner({ MainAhead: null })] }))).toBe('clarify')
  expect(lineStage(merged({ checkpoint: null, hasSummary: true }), stageContext({ ownerRoots: [owner({ MainAhead: 0 })] }))).toBe('design')
  // 有檢查點時仍依檢查點判定，未傳入 ownerRoots 的呼叫端行為不變。
  expect(lineStage(merged({ checkpoint: 'other' }), stageContext({ ownerRoots: [owner({ MainAhead: 2 })] }))).toBe('unknown')
  expect(lineStage(merged({ checkpoint: null }), stageContext())).toBe('clarify')
})

test('P2-d named line', () => {
  expect(mapSessionToLine({ cwd: root, name: 'line-one' }, doc)).toBe('line-one')
})

test('P2-e unique linked line', () => {
  expect(mapSessionToLine({ cwd: linked + '\\child' }, doc)).toBe('line-one')
})

test('P2-f ambiguous and main worktree', () => {
  expect(mapSessionToLine({ cwd: root, name: 'cost-reduction' }, doc)).toBe(null)
  expect(mapSessionToLine({ cwd: linked }, { ...doc, lines: [...doc.lines, { LineSlug: 'other', WorkRoot: linked }] })).toBe(null)
})

test('subviews-8 isListedLine rejects only the reserved slug', () => {
  expect(COORDINATION_LINE_SLUG).toBe('coordination')
  expect(isListedLine(line('coordination'))).toBe(false)
  expect(isListedLine(line('Coordination'))).toBe(true)
  expect(isListedLine(line('coordination-notes'))).toBe(true)
  expect(isListedLine(line('line-one'))).toBe(true)
})
test('P7 isLine accepts dispatchTokens as an object, null or missing and rejects other types', () => {
  expect(isLine(line('a'))).toBe(true)
  expect(isLine(line('a', { dispatchTokens: null }))).toBe(true)
  expect(isLine(line('a', { dispatchTokens: { inputTokens: 1, cachedInputTokens: 2, outputTokens: 3, incomplete: false } }))).toBe(true)
  expect(isLine({ ...line('a'), dispatchTokens: 'x' })).toBe(false)
  expect(isLine({ ...line('a'), dispatchTokens: 5 })).toBe(false)
})
