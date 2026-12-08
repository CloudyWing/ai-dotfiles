import { test, expect } from 'claude-code/testing'
import { rootAnomalies } from '../hooks/board/workroots'
import { numberTone, segmentsText } from '../hooks/board/common'
import { lineTone } from '../hooks/board/lines'
import { quotaDetail } from '../hooks/board/quota'
import { SCRIPT_BUDGET_MS } from '../hooks/board/script'
import { parseWorktreeList, splitRoots, coversPath, buildWorkRootArgument, buildForceWorkRootArgument, resolveCurrentRepo, orderWorkRoots, currentLabel, remainingBudgetMs, GIT_TIMEOUT_MS, rootTone, rootDetail } from '../hooks/board/workroots'
import type { CurrentRepo } from '../hooks/board/workroots'

const root = 'C:\\Users\\X\\.ai-agents'
const linked = root + '\\worktree'
const profile = 'C:\\Users\\X'
const other: CurrentRepo = { name: 'Other', isGit: true, roots: ['D:\\Work\\Other', 'D:\\Work\\Other.wt\\feat'], forced: ['D:\\Work\\Other', 'D:\\Work\\Other.wt\\feat'] }
const withRoots = (roots: string[]): CurrentRepo => ({ ...other, roots })
const entries = [{ path: 'D:\\Work\\Other', isBare: false }, { path: 'D:\\Work\\Other.wt\\feat', isBare: false }, { path: 'D:\\Work\\Other.wt\\two', isBare: false }]

test('P5-d3 d4 details', () => {
  const detail = rootDetail({ Path: 'x', DirtyCount: 19, UpstreamAhead: 9, MainAhead: 9, MainBehind: 25 })
  expect(segmentsText(detail)).toBe('19 未 commit · 9 未 push · 領先 9 · 落後 25')
  expect(detail?.filter(item => item.tone === 'warning').map(item => item.text)).toEqual(['19 未 commit', '落後 25'])
  expect(rootDetail({ Path: 'x', DirtyCount: 0 })).toBe(null)
  expect(segmentsText(quotaDetail(28, '11-10 13:16'))).toBe('週 28% · 11-10 13:16 重置')
  expect(segmentsText(quotaDetail(null, null))).toBe('無週視窗')
  expect(segmentsText(quotaDetail(null, '11-10 13:16'))).toBe('無週視窗')
})

test('P5 phase 1 remaining tone and detail boundaries', () => {
  expect(lineTone({ hasError: false, isRunning: false })).toBe('inactive')
  expect(rootTone({ Path: 'x', Error: 'x' })).toBe('error')
  expect(rootTone({ Path: 'x', UpstreamAhead: 2 })).toBe('inactive')
  for (const kind of ['dirty', 'behind'] as const) expect([numberTone(kind, 0), numberTone(kind, 1)]).toEqual(['normal', 'warning'])
  expect([numberTone('unpushed', 0), numberTone('unpushed', 1)]).toEqual(['normal', 'normal'])
  expect(segmentsText(rootDetail({ Path: 'x', DirtyCount: 1, UpstreamAhead: 15 }))).toBe('1 未 commit · 15 未 push')
  expect(segmentsText(rootDetail({ Path: 'x', UpstreamAhead: 2, MainAhead: 2, MainBehind: 25 }))).toBe('2 未 push · 領先 2 · 落後 25')
  for (const value of [0, -1, NaN, null]) expect(rootDetail({ Path: 'x', DirtyCount: value })).toBe(null)
  expect(quotaDetail(100, '11-12 01:22').filter(item => item.tone === 'warning')).toEqual([])
  expect(quotaDetail(28, '11-10 13:16').filter(item => item.tone === 'warning').map(item => item.text)).toEqual(['28%'])
})

test('P4-a2 worktree porcelain', () => {
  expect(parseWorktreeList('worktree D:/Main\nHEAD a\nbranch refs/heads/main\n\nworktree D:/one\ndetached\n\nworktree D:/two\nlocked reason')).toEqual([{ path: 'D:\\Main', isBare: false }, { path: 'D:\\one', isBare: false }, { path: 'D:\\two', isBare: false }])
})

test('P4-a3 invalid, bare, Unicode and CRLF', () => {
  const value = 'worktree D:/中文 空白\nbare\nworktree \nworktree relative/path'
  expect(parseWorktreeList(value)).toEqual([{ path: 'D:\\中文 空白', isBare: true }])
  expect(parseWorktreeList(value.replace(/\n/g, '\r\n'))).toEqual(parseWorktreeList(value))
  expect(parseWorktreeList('')).toEqual([])
})

test('P4-b1 split', () => {
  expect(splitRoots('a; b ;;c')).toEqual(['a', 'b', 'c'])
  for (const value of ['', '  ', undefined]) expect(splitRoots(value)).toEqual([])
})

test('P4-c1 exact and direct children', () => {
  expect(coversPath('D:/FOO/', 'd:\\foo')).toBe(true)
  expect(coversPath(profile + '\\.ai-agents.wt\\*', 'c:/users/x/.AI-AGENTS.wt/foo')).toBe(true)
  expect(coversPath('C:\\*', 'C:\\foo')).toBe(true)
})

test('P4-c2 wildcard boundaries', () => {
  const entry = profile + '\\.ai-agents.wt\\*'
  for (const path of [profile + '\\.ai-agents.wt\\foo\\bar', profile + '\\.ai-agents.wt2\\foo']) expect(coversPath(entry, path)).toBe(false)
  expect(coversPath('X:\\*\\y', 'X:\\a\\y')).toBe(false)
  expect(coversPath('X:\\a*', 'X:\\abc')).toBe(false)
  expect(coversPath('X:\\a*', 'x:\\A*')).toBe(true)
})

test('P4-d1 default base asks the script for its default list', () => expect(buildWorkRootArgument('', other)).toEqual({ roots: other.roots.join(';'), includeDefaults: true }))

test('P4-d2 configured base', () => expect(buildWorkRootArgument('D:\\a;D:\\b', other)).toEqual({ roots: 'D:\\a;D:\\b;' + other.roots.join(';'), includeDefaults: false }))

test('P4-d3 deduplication', () => expect(buildWorkRootArgument('D:/work/other/', withRoots([...other.roots, 'd:/WORK/other.wt/feat/']))).toEqual({ roots: 'D:/work/other/;D:\\Work\\Other.wt\\feat', includeDefaults: false }))

test('P4-d4 covered by configured entries', () => expect(buildWorkRootArgument('D:\\Work\\Other.wt\\*;D:\\Work\\Other', other)).toEqual({ roots: 'D:\\Work\\Other.wt\\*;D:\\Work\\Other', includeDefaults: false }))

test('P4-d5 uncovered children', () => expect(buildWorkRootArgument('D:\\Work\\Other.wt\\*', withRoots(['D:\\Work\\Other.wt\\foo\\bar', 'D:\\Work\\Other.wt2\\foo']))).toEqual({ roots: 'D:\\Work\\Other.wt\\*;D:\\Work\\Other.wt\\foo\\bar;D:\\Work\\Other.wt2\\foo', includeDefaults: false }))

test('P4-d6 absent current', () => {
  expect(buildWorkRootArgument('', null)).toEqual({ roots: null, includeDefaults: false })
  expect(buildWorkRootArgument(' D:\\a ; D:\\b ', null)).toEqual({ roots: 'D:\\a ; D:\\b', includeDefaults: false })
  expect(buildWorkRootArgument(' D:\\a ; D:\\b ', withRoots([]))).toEqual({ roots: 'D:\\a ; D:\\b', includeDefaults: false })
  expect(buildWorkRootArgument('', withRoots([]))).toEqual({ roots: null, includeDefaults: false })
})

test('P4-d7 no usable current roots leave the script defaults alone', () => expect(buildWorkRootArgument('', withRoots(['D:\\x;y']))).toEqual({ roots: null, includeDefaults: false }))

test('P4-d8 non Git', () => expect(buildWorkRootArgument('', { name: 'Notes', isGit: false, roots: ['E:\\Temp\\Notes'], forced: ['E:\\Temp\\Notes'] })).toEqual({ roots: 'E:\\Temp\\Notes', includeDefaults: true }))

test('P4-d9 special characters', () => {
  expect(buildWorkRootArgument('D:\\a', withRoots(['D:\\x;y', 'D:\\Work\\a[1]', 'd:\\work\\A[1]']))).toEqual({ roots: 'D:\\a;D:\\Work\\a`[1`]', includeDefaults: false })
  expect(buildWorkRootArgument('', withRoots(['D:\\Work\\a[1]']))).toEqual({ roots: 'D:\\Work\\a`[1`]', includeDefaults: true })
})

test('P4-d10 extra limit', () => {
  const roots = Array.from({ length: 70 }, (_, i) => `D:\\r${i}`)
  expect(buildWorkRootArgument('D:\\a', withRoots(roots)).roots?.split(';').length).toBe(65)
  expect(buildWorkRootArgument('', withRoots(roots)).roots?.split(';').length).toBe(64)
})

test('P4-j1 forced paths', () => {
  expect(buildForceWorkRootArgument(other)).toBe(other.forced.join(';'))
  expect(buildForceWorkRootArgument({ ...other, forced: [other.forced[0]] })).toBe(other.forced[0])
})

test('P4-j2 forced special and duplicate', () => expect(buildForceWorkRootArgument({ ...other, forced: ['D:\\a[1]', 'd:\\A[1]', 'D:\\x;y'] })).toBe('D:\\a[1]'))

test('P4-j3 no forced paths', () => {
  expect(buildForceWorkRootArgument(null)).toBe(null)
  expect(buildForceWorkRootArgument({ ...other, forced: [] })).toBe(null)
  expect(buildForceWorkRootArgument({ ...other, forced: ['D:\\x;y'] })).toBe(null)
})

test('P4-j4 forced covered path', () => expect(buildForceWorkRootArgument({ ...other, forced: [profile + '\\.ai-agents.wt\\foo'] })).toBe(profile + '\\.ai-agents.wt\\foo'))

test('P4-e1 main repo', () => expect(resolveCurrentRepo(entries[0].path, { kind: 'repo', topLevel: entries[0].path, worktrees: entries })).toEqual({ name: 'Other', isGit: true, roots: entries.map(x => x.path), forced: [entries[0].path] }))

test('P4-e2 linked repo', () => expect(resolveCurrentRepo(entries[1].path, { kind: 'repo', topLevel: entries[1].path, worktrees: entries })).toEqual({ name: 'Other', isGit: true, roots: entries.map(x => x.path), forced: [entries[0].path, entries[1].path] }))

test('P4-e3 missing and bare worktrees', () => {
  for (const trees of [null, []]) expect(resolveCurrentRepo(entries[1].path, { kind: 'repo', topLevel: entries[1].path, worktrees: trees })).toEqual({ name: 'feat', isGit: true, roots: [entries[1].path], forced: [entries[1].path] })
  expect(resolveCurrentRepo(entries[1].path, { kind: 'repo', topLevel: entries[1].path, worktrees: [{ ...entries[0], isBare: true }] })).toEqual({ name: 'Other', isGit: true, roots: [entries[1].path], forced: [entries[1].path] })
  expect(resolveCurrentRepo(entries[1].path, { kind: 'repo', topLevel: entries[1].path, worktrees: [entries[0]] })?.roots).toEqual([entries[0].path, entries[1].path])
})

test('P4-e4 non Git', () => {
  expect(resolveCurrentRepo('E:/Temp/Notes/', { kind: 'notRepo' })).toEqual({ name: 'Notes', isGit: false, roots: ['E:\\Temp\\Notes'], forced: ['E:\\Temp\\Notes'] })
  expect(resolveCurrentRepo('D:\\', { kind: 'notRepo' })?.name).toBe('D:\\')
})

test('P4-e5 invalid probes', () => {
  for (const cwd of [null, '', 'relative']) expect(resolveCurrentRepo(cwd, { kind: 'notRepo' })).toBe(null)
  expect(resolveCurrentRepo('D:\\x', { kind: 'failed' })).toBe(null)
  expect(resolveCurrentRepo('D:\\x', { kind: 'repo', topLevel: 'relative', worktrees: [] })).toBe(null)
})

test('P4-f1 ordering', () => {
  const rows = [{ Path: 'A' }, { Path: entries[1].path }, { Path: 'B' }, { Path: entries[0].path }]
  expect(orderWorkRoots(rows, other).map(x => x.Path)).toEqual([entries[0].path, entries[1].path, 'A', 'B'])
  expect(rows[0].Path).toBe('A')
})

test('P4-f2 case and error', () => expect(orderWorkRoots([{ Path: 'A' }, { Path: 'd:/work/other', Error: 'x' }], other)[0].Path).toBe('d:/work/other'))

test('P4-f3 no match', () => {
  const rows = [{ Path: 'A' }, { Path: 'B' }]
  expect(orderWorkRoots(rows, null)).toEqual(rows)
  expect(orderWorkRoots(rows, other)).toEqual(rows)
  expect(rows).toEqual([{ Path: 'A' }, { Path: 'B' }])
})

test('P4-g1 labels', () => {
  expect(currentLabel(other)).toBe('目前：Other')
  expect(currentLabel({ ...other, name: 'Notes', isGit: false })).toBe('目前：Notes（非 Git）')
  expect(currentLabel(null)).toBe(null)
})

test('P4-h budget', () => expect([0, 6000, 39500, 90000, -5].map(x => remainingBudgetMs(40000, x))).toEqual([40000, 34000, 1000, 1000, 40000]))

test('P4-i budget total', () => expect(GIT_TIMEOUT_MS * 2 + remainingBudgetMs(SCRIPT_BUDGET_MS, GIT_TIMEOUT_MS * 2)).toBe(SCRIPT_BUDGET_MS))

test('Z7-l work root tone follows the anomalies and only attention segments are coloured', () => {
  const cases: [Record<string, unknown>, string][] = [
    [{ DirtyCount: 2 }, 'warning'],
    [{ MainBehind: 4 }, 'warning'],
    [{ Branch: '(detached)' }, 'warning'],
    [{ UpstreamAhead: 3 }, 'inactive'],
    [{ MainAhead: 3 }, 'inactive'],
    [{}, 'inactive'],
    [{ Error: 'x' }, 'error'],
    [{ Error: 'x', DirtyCount: 2 }, 'error']
  ]
  for (const [fields, expected] of cases) {
    const root = { Path: 'x', ...fields }
    expect(rootTone(root)).toBe(expected)
    if (expected !== 'error') expect(rootTone(root) === 'warning').toBe(rootAnomalies(root).length > 0)
  }
  expect([numberTone('unpushed', 3), numberTone('dirty', 3), numberTone('behind', 3), numberTone('ahead', 3)]).toEqual(['normal', 'warning', 'warning', 'normal'])
  const detail = rootDetail({ Path: 'x', DirtyCount: 19, UpstreamAhead: 9, MainAhead: 7, MainBehind: 25 })
  expect(detail?.find(item => item.text === '9')?.tone).toBe('normal')
  expect(detail?.filter(item => item.tone === 'warning').map(item => item.text)).toEqual(['19 未 commit', '落後 25'])
  expect(detail?.some(item => item.tone === 'normal' && item.text === '7')).toBe(true)
})
