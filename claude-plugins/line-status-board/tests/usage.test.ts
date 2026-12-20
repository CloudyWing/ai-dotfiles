import { expect, test } from 'claude-code/testing'
import { cacheHitPercent, dispatchTokenSegment, formatTokenCount, parseDispatchTokens, parseSessionUsage, usageSessionArguments } from '../hooks/board/usage'

const output = (fields: Record<string, string>) => ['transcript=C:\\x\\a.jsonl', 'session_id=s1', 'last_write_time_utc=2026-12-20T01:02:03.0000000Z', ...Object.entries(fields).map(([key, value]) => `${key}=${value}`)].join('\r\n')
const okFields = { main_status: 'ok', main_input_tokens: '100', main_cache_write_tokens: '100', main_cache_read_tokens: '800', main_output_tokens: '5' }

test('usage cacheHitPercent is cache read over input, cache write and cache read, rounded to one decimal', () => {
  expect(cacheHitPercent(parseSessionUsage(output(okFields)))).toBe(80)
  expect((cacheHitPercent(parseSessionUsage(output({ ...okFields, main_input_tokens: '1', main_cache_write_tokens: '1', main_cache_read_tokens: '1' }))) as number).toFixed(1)).toBe('33.3')
  expect((cacheHitPercent(parseSessionUsage(output(okFields))) as number).toFixed(1)).toBe('80.0')
})
test('usage cacheHitPercent is null for partial status, unknown fields, a zero denominator and invalid output', () => {
  expect(cacheHitPercent(parseSessionUsage(output({ ...okFields, main_status: 'partial' })))).toBe(null)
  expect(cacheHitPercent(parseSessionUsage(output({ ...okFields, main_status: 'unknown' })))).toBe(null)
  expect(cacheHitPercent(parseSessionUsage(output({ ...okFields, main_cache_read_tokens: 'unknown' })))).toBe(null)
  expect(cacheHitPercent(parseSessionUsage(output({ ...okFields, main_input_tokens: '0', main_cache_write_tokens: '0', main_cache_read_tokens: '0' })))).toBe(null)
  expect(cacheHitPercent(parseSessionUsage('error=desktop-session-not-found'))).toBe(null)
  expect(parseSessionUsage('')).toBe(null)
  expect(cacheHitPercent(null)).toBe(null)
})
test('usage parseSessionUsage reads the unchanged marker and the last write time', () => {
  const unchanged = parseSessionUsage(output({ unchanged: 'true' }))
  expect(unchanged).toMatchObject({ unchanged: true, lastWriteTimeUtc: '2026-12-20T01:02:03.0000000Z', inputTokens: null })
  expect(cacheHitPercent(unchanged)).toBe(null)
  expect(parseSessionUsage(output(okFields))?.unchanged).toBe(false)
})
test('usage formatTokenCount keeps small numbers and abbreviates thousands and millions', () => {
  expect(formatTokenCount(999)).toBe('999')
  expect(formatTokenCount(0)).toBe('0')
  expect(formatTokenCount(1234)).toBe('1.2k')
  expect(formatTokenCount(1234567)).toBe('1.2M')
})
test('usage dispatchTokenSegment shows the three counts, the incomplete note and the no-data text', () => {
  expect(dispatchTokenSegment({ inputTokens: 1234, cachedInputTokens: 999, outputTokens: 1234567, incomplete: false }).text).toBe('派工 token 輸入 1.2k・快取 999・輸出 1.2M')
  expect(dispatchTokenSegment({ inputTokens: 1, cachedInputTokens: 2, outputTokens: 3, incomplete: true }).text).toBe('派工 token 輸入 1・快取 2・輸出 3（部分執行無用量）')
  expect(dispatchTokenSegment(null).text).toBe('派工 token 無資料')
  expect(dispatchTokenSegment(undefined).text).toBe('派工 token 無資料')
})
test('usage parseDispatchTokens requires three non-negative numbers', () => {
  expect(parseDispatchTokens({ inputTokens: 1, cachedInputTokens: 2, outputTokens: 3, incomplete: true })).toEqual({ inputTokens: 1, cachedInputTokens: 2, outputTokens: 3, incomplete: true })
  expect(parseDispatchTokens({ inputTokens: 1, cachedInputTokens: 2, outputTokens: 3 })?.incomplete).toBe(false)
  expect(parseDispatchTokens({ inputTokens: 1, cachedInputTokens: null, outputTokens: 3, incomplete: false })).toBe(null)
  expect(parseDispatchTokens({ inputTokens: -1, cachedInputTokens: 2, outputTokens: 3 })).toBe(null)
  expect(parseDispatchTokens(null)).toBe(null)
  expect(parseDispatchTokens(undefined)).toBe(null)
})
test('usage usageSessionArguments picks the parameter by the session id format', () => {
  const guid = '0123abcd-4567-89ab-cdef-0123456789ab'
  expect(usageSessionArguments(guid)).toEqual(['-SessionId', guid])
  expect(usageSessionArguments(`local_${guid}`)).toEqual(['-DesktopSessionId', `local_${guid}`])
  expect(usageSessionArguments('session-1')).toBe(null)
  expect(usageSessionArguments(`local_${guid}x`)).toBe(null)
  expect(usageSessionArguments(null)).toBe(null)
})
