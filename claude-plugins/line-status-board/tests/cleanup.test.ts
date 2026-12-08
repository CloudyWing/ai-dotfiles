import { test, expect } from 'claude-code/testing'
import type { CleanupItem } from '../types'
import { CLEANUP_DELETE_TIMEOUT_MS, CLEANUP_LIST_LIMIT, CLEANUP_LIST_TIMEOUT_MS, CLEANUP_REVIEW_LIMIT, cleanupItemDetail, cleanupItemName, formatBytes, groupCleanupItems, parseCleanupOutput, CLEANUP_LINE_LIMIT, closableCleanupLines, closedLineArgument, normalizeClosedLines, toggleClosedLine } from '../hooks/board/cleanup'

const cleanupItem: CleanupItem = { id: 'one', kind: 'worktree', root: 'C:\\root', path: 'C:\\root\\one', name: 'one', lineSlug: 'line-a', category: null, status: 'cleanable', reasons: [], sizeBytes: 1536, fileCount: 3, protectedFileCount: 0, trackedChangeCount: 2, untrackedCount: 4 }
const cleanupDocument = { schema: 'ai-agents.work-overview-cleanup.v1', mode: 'list', generatedAtUtc: '2026-11-08T00:00:00Z', planId: 'plan-id', sessionsKnown: true, items: [cleanupItem], totals: { cleanableCount: 1, cleanableBytes: 1536, needsReviewCount: 0, protectedCount: 0 }, warnings: [], result: null }
const root = 'C:\\Users\\X\\.ai-agents'

test('P7 phase 6 parses cleanup plans and rejects invalid envelopes', () => {
  const parsed = parseCleanupOutput(JSON.stringify({ ...cleanupDocument, items: [cleanupItem, { id: 'invalid' }] }))
  expect(parsed.ok).toBe(true)
  if (parsed.ok) {
    expect(parsed.value.items).toEqual([cleanupItem])
    expect([parsed.value.items[0].trackedChangeCount, parsed.value.items[0].untrackedCount]).toEqual([2, 4])
  }
  for (const invalid of [
    { ...cleanupDocument, schema: 'wrong' }, { ...cleanupDocument, items: {} },
    { ...cleanupDocument, planId: '' }, { ...cleanupDocument, planId: undefined },
    { ...cleanupDocument, totals: null }, { ...cleanupDocument, mode: 'delete' }
  ]) expect(parseCleanupOutput(JSON.stringify(invalid)).ok).toBe(false)
  expect(parseCleanupOutput('not json').ok).toBe(false)
  const done = { ...cleanupDocument, mode: 'delete', result: { deleted: [{ id: 'one', bytes: 1536 }], failed: [], freedBytes: 1536 } }
  expect(parseCleanupOutput(JSON.stringify(done)).ok).toBe(true)
})

test('P7 phase 6 parses the cleanup script ASCII-escaped JSON as emitted', () => {
  const emitted = String.raw`{"schema":"ai-agents.work-overview-cleanup.v1","mode":"list","generatedAtUtc":"2026-11-08T08:03:02Z","planId":"10740312","sessionsKnown":false,"items":[{"id":"worktree:c:\\x\\repo-wt","kind":"worktree","root":"C:\\x\\repo-wt","path":"C:\\x\\repo-wt","name":"repo-wt","lineSlug":"","category":"","status":"needs-review","reasons":["\u672a\u53d6\u5f97 Session \u6e05\u55ae"],"sizeBytes":98,"fileCount":1,"protectedFileCount":0,"trackedChangeCount":0,"untrackedCount":0},{"id":"backup:c:\\x\\b","kind":"backup","root":"C:\\x","path":"C:\\x\\b","name":"20200101_000000","lineSlug":"","category":"","status":"cleanable","reasons":[],"sizeBytes":3,"fileCount":1,"protectedFileCount":0,"trackedChangeCount":null,"untrackedCount":null}],"totals":{"cleanableCount":1,"cleanableBytes":3,"needsReviewCount":1,"protectedCount":0},"warnings":[],"result":null}`
  const parsed = parseCleanupOutput(emitted)
  expect(parsed.ok).toBe(true)
  if (parsed.ok) {
    expect(parsed.value.items.length).toBe(2)
    expect(parsed.value.items[0].reasons).toEqual(['未取得 Session 清單'])
    expect(cleanupItemName(parsed.value.items[1])).toBe('備份 20200101_000000')
    expect(cleanupItemDetail(parsed.value.items[0])).toBe('未 commit 改動 0 個、未追蹤 0 個；未取得 Session 清單')
    expect(groupCleanupItems(parsed.value.items).cleanable.length).toBe(1)
  }
})

test('P7 review round 2 closed line helpers validate, dedupe, and build one argument', () => {
  expect(normalizeClosedLines(['b-line', 'a-line', 'a-line', 'Bad Slug', '', '-x', 'c;d', 7, null])).toEqual(['a-line', 'b-line'])
  expect(normalizeClosedLines('a-line')).toEqual([])
  expect(closedLineArgument([])).toBe(null)
  expect(closedLineArgument(['b-line', 'a-line'])).toBe('a-line,b-line')
  expect(closedLineArgument(['not valid'])).toBe(null)
  expect(toggleClosedLine([], 'a-line')).toEqual(['a-line'])
  expect(toggleClosedLine(['a-line'], 'b-line')).toEqual(['a-line', 'b-line'])
  expect(toggleClosedLine(['a-line', 'b-line'], 'a-line')).toEqual(['b-line'])
  expect(toggleClosedLine(['a-line'], 'bad slug')).toEqual(['a-line'])
})

test('P7 review round 2 only offers unclosed lines that a designation can release', () => {
  const open = (slug: string, reasons = ['缺少結案檢查點']): CleanupItem => ({ ...cleanupItem, id: `line:${slug}`, kind: 'lineArtifacts', name: slug, lineSlug: slug, category: 'all', status: 'protected', reasons })
  const items: CleanupItem[] = [
    open('beta'), open('alpha'), open('alpha'), open('busy', ['同名 Session 使用中']), open('unknown', ['未取得 Session 清單']),
    open('chosen'), open('Bad Slug'), { ...open('history-only'), category: 'history' }, { ...open('review-only'), status: 'needs-review' }, { ...cleanupItem, lineSlug: null }
  ]
  const result = closableCleanupLines(items, ['chosen'])
  expect(result.shown).toEqual([{ slug: 'alpha', reason: '缺少結案檢查點' }, { slug: 'beta', reason: '缺少結案檢查點' }])
  expect(result.hidden).toBe(0)
  const many = Array.from({ length: CLEANUP_LINE_LIMIT + 5 }, (_, index) => open(`line-${String(index).padStart(3, '0')}`))
  const limited = closableCleanupLines(many, [])
  expect(limited.shown.length).toBe(CLEANUP_LINE_LIMIT)
  expect(limited.hidden).toBe(5)
})

test('P7 phase 6 cleanup formats sizes, names, and change counts', () => {
  expect([0, 1536, 1024 ** 2, 1024 ** 3].map(formatBytes)).toEqual(['0 B', '2 KB', '1 MB', '1.0 GB'])
  expect([1023, 1024, 1048575, 1048576, 1073741823, 1073741824].map(formatBytes)).toEqual(['1023 B', '1 KB', '1 MB', '1 MB', '1.0 GB', '1.0 GB'])
  expect(cleanupItemName(cleanupItem)).toBe('工作目錄 one')
  expect(cleanupItemDetail(cleanupItem)).toBe('未 commit 改動 2 個、未追蹤 4 個；3 個檔案')
  expect(cleanupItemDetail({ ...cleanupItem, trackedChangeCount: null })).toContain('改動數無法取得')
  expect(cleanupItemDetail({ ...cleanupItem, untrackedCount: undefined })).toContain('改動數無法取得')
  expect(cleanupItemName({ ...cleanupItem, kind: 'lineArtifacts', category: 'history', lineSlug: '', name: 'x' })).toBe('x · 歷史')
  expect(cleanupItemName({ ...cleanupItem, kind: 'backup' })).toBe('備份 one')
  expect(cleanupItemName({ ...cleanupItem, kind: 'lineArtifacts', category: 'handoff-extras' })).toBe('line-a · 交接暫存')
  expect([CLEANUP_LIST_TIMEOUT_MS, CLEANUP_DELETE_TIMEOUT_MS]).toEqual([300000, 600000])
})

test('P7 phase 6 groups and limits cleanup lists', () => {
  const cleanable = Array.from({ length: 33 }, (_, index) => ({ ...cleanupItem, id: `c${index}`, sizeBytes: index }))
  const review: CleanupItem[] = Array.from({ length: 17 }, (_, index) => ({ ...cleanupItem, id: `r${index}`, status: 'needs-review', reasons: ['使用中'] }))
  const protectedItems: CleanupItem[] = [
    { ...cleanupItem, id: 'p1', status: 'protected', reasons: ['未結案'] },
    { ...cleanupItem, id: 'p2', status: 'protected', reasons: ['未結案', '被引用'] },
    { ...cleanupItem, id: 'p3', status: 'protected', reasons: ['被引用'] }
  ]
  const groups = groupCleanupItems([...cleanable, ...review, ...protectedItems])
  expect([groups.cleanable.length, groups.cleanableHidden, groups.review.length, groups.reviewHidden]).toEqual([CLEANUP_LIST_LIMIT, 3, CLEANUP_REVIEW_LIMIT, 2])
  expect(groups.cleanable.map(item => item.sizeBytes)).toEqual(Array.from({ length: 30 }, (_, index) => 32 - index))
  expect(groups.protected).toEqual([{ reason: '未結案', count: 2 }, { reason: '被引用', count: 1 }])
})
