import { test, expect } from 'claude-code/testing'
import { normalizePath, isUnder, toWindowsPath, toEpochMs, relativeTime, numberTone, QUOTA_OK_FROM, QUOTA_WARN_FROM, STALE_MS, displayWidth, canShowNote } from '../hooks/board/common'
import { lineTone } from '../hooks/board/lines'
import { sortSessionsByActivity, sessionTone } from '../hooks/board/sessions'
import { rootTone } from '../hooks/board/workroots'

const root = 'C:\\Users\\X\\.ai-agents'

test('P5-b1 to b5 time and ordering', () => {
  const now = new Date('2026-11-05T01:23:10Z')
  const ms = now.getTime()
  expect(toEpochMs(now.toISOString())).toBe(ms)
  expect(toEpochMs(String(ms / 1000))).toBe(ms)
  for (const value of [NaN, true, {}, 0, 'bad', '', null, undefined]) expect(toEpochMs(value)).toBe(null)
  for (const [delta, expected] of [[0, '剛剛'], [59000, '剛剛'], [60000, '1 分鐘前'], [720000, '12 分鐘前'], [3600000, '1 小時前'], [86400000, '1 天前'], [STALE_MS, '3 天前'], [-1, '剛剛']] as const) expect(relativeTime(ms - delta, now)).toBe(expected)
  expect(relativeTime('bad', now)).toBe('')
  const input = [{ title: 'old', lastActivityAt: ms - 1000 }, { title: 'new', lastActivityAt: ms }, { title: 'missing' }]
  expect(sortSessionsByActivity(input).map(item => item.title)).toEqual(['new', 'old', 'missing'])
  expect(input[0].title).toBe('old')
})

test('P5-d1 d2 tone rules', () => {
  expect([sessionTone(true), sessionTone(false), sessionTone(undefined)]).toEqual(['success', 'inactive', 'inactive'])
  expect(lineTone({ hasError: true, isRunning: true })).toBe('error')
  expect(lineTone({ hasError: false, isRunning: true })).toBe('success')
  expect(rootTone({ Path: 'x', DirtyCount: 1 })).toBe('warning')
  expect(rootTone({ Path: 'x', MainBehind: 25 })).toBe('warning')
  expect([QUOTA_OK_FROM, QUOTA_WARN_FROM]).toEqual([50, 20])
  expect([numberTone('dirty', 1), numberTone('ahead', 1), numberTone('weekly', 19), numberTone('weekly', 49), numberTone('weekly', 50), numberTone('weekly', null)]).toEqual(['warning', 'normal', 'warning', 'warning', 'normal', 'normal'])
})

test('P6-f display width', () => {
  expect(['abc', '線', '한', 'カ', '／', 'ａ', 'ｱ', 'a線', '', '甲'.repeat(25), '·', '▸'].map(displayWidth)).toEqual([3, 2, 2, 2, 2, 2, 1, 3, 0, 50, 1, 1])
})

test('P6-g note width boundaries', () => {
  expect(canShowNote(28, 'item', 'line-one', '剛剛')).toBe(true)
  expect(canShowNote(27, 'item', 'line-one', '剛剛')).toBe(false)
  expect(canShowNote(40, 'item', '', '剛剛')).toBe(false)
  for (const columns of [undefined, NaN, 0, -1]) {
    expect(canShowNote(columns, 'item', 'line-one', '剛剛')).toBe(true)
    expect(canShowNote(columns, '甲'.repeat(15), 'line-one', '剛剛')).toBe(false)
  }
  expect(canShowNote(28, '甲甲甲甲', 'line-one', '剛剛')).toBe(false)
})

test('P2-a normalizePath', () => {
  expect(normalizePath('C:/Users/X/.ai-agents/')).toBe('c:\\users\\x\\.ai-agents')
})

test('P2-b directory boundary', () => {
  expect(isUnder('C:\\Users\\X\\.ai-agents.wt\\a', root)).toBe(false)
})

test('P4-a1 paths', () => {
  expect(toWindowsPath(' C:/a/b/ ')).toBe('C:\\a\\b')
  expect(toWindowsPath('C:/')).toBe('C:\\')
  expect(toWindowsPath('//server/share/x')).toBe('\\\\server\\share\\x')
})
