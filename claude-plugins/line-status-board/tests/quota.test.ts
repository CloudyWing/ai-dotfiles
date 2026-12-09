import { test, expect } from 'claude-code/testing'
import { roundPercent } from '../hooks/board/common'
import { agyUsageOf, includesQuota, mergeAgyUsage, mergeQuota, quotaUpdatedText, quotaWindowDetail, quotaTone, quotaDotTone, quotaBarSvg, quotaBarText, loginCommand, loginDisplayMode, lowestPrimary, statusText, normalizeAlertSignature, quotaAlert, QUOTA_ALERT_BELOW, QUOTA_ALERT_KEY, windowLabel } from '../hooks/board/quota'
import type { Quota } from '../hooks/board/quota'
import type { Dispatch } from '../hooks/board/dispatch'

test('P7 phase 3 quota alert thresholds and invalid store values', () => {
  const low = (name: string, value: number, reset = 'T'): Quota => ({ Name: name, State: 'ok', PrimaryRemaining: value, PrimaryResetsAtLocal: reset })
  expect([QUOTA_ALERT_BELOW, QUOTA_ALERT_KEY]).toEqual([20, 'quota-alert'])
  expect(quotaAlert([low('b', 5), low('a', 19.4)], null)).toEqual({ alert: true, signature: 'a@T|b@T', text: 'Codex 5 小時額度：a 剩 19%、b 剩 5%' })
  expect(quotaAlert([low('a', 19.6), low('b', 5)], 'a@T|b@T')).toEqual({ alert: false, signature: null, text: null })
  expect(quotaAlert([low('a', 19.4)], null)).toEqual({ alert: true, signature: 'a@T', text: 'Codex 5 小時額度：a 剩 19%' })
  expect(quotaAlert([], 'a@T')).toEqual({ alert: false, signature: null, text: null })
  for (const value of [null, undefined, 7, {}, '', 'invalid', 'a@T|a@T']) expect(normalizeAlertSignature(value)).toBe(null)
  expect(normalizeAlertSignature('a@|b@*')).toBe('a@|b@*')
})

test('P7 phase 3 quota alert failure classes and uncertain data', () => {
  const low: Quota = { Name: 'a', State: 'ok', PrimaryRemaining: 10, PrimaryResetsAtLocal: 'T' }
  const limit: Quota = { Name: 'b', State: 'unknown', ErrorKind: 'limit-reached' }
  const login: Quota = { Name: 'b', State: 'unknown', ErrorKind: 'auth-expired' }
  const unknown: Quota = { Name: 'b', State: 'unknown', ErrorKind: 'other' }
  expect(quotaAlert([low, limit], null)).toEqual({ alert: true, signature: 'a@T|b@*', text: 'Codex 5 小時額度：a 剩 10%、b 已達上限' })
  expect(quotaAlert([low, login], null)).toEqual({ alert: true, signature: 'a@T|b@*', text: 'Codex 5 小時額度：a 剩 10%、b 登入失效' })
  const allUnavailable = quotaAlert([{ ...limit, Name: 'a' }, login], null)
  expect(allUnavailable).toEqual({ alert: true, signature: 'a@*|b@*', text: 'Codex 5 小時額度：a 已達上限、b 登入失效' })
  expect(/停止|暫停|建議/.test(allUnavailable.text || '')).toBe(false)
  expect(quotaAlert([limit, { ...low, PrimaryRemaining: 20 }], 'old@T')).toEqual({ alert: false, signature: null, text: null })
  for (const item of [unknown, { Name: 'b', State: 'unknown' }, { Name: 'b', State: 'ok', PrimaryRemaining: null }]) {
    expect(quotaAlert([low, item], 'a@T|b@T')).toEqual({ alert: false, signature: 'a@T|b@T', text: null })
  }
  expect(quotaAlert([limit, { ...unknown, Name: 'a' }], 'a@T|b@T')).toEqual({ alert: false, signature: 'a@T|b@T', text: null })
})

test('P7 phase 3 quota alert deduplicates windows and rearms', () => {
  const low = (name: string, reset: string): Quota => ({ Name: name, State: 'ok', PrimaryRemaining: 10, PrimaryResetsAtLocal: reset })
  const limit: Quota = { Name: 'a', State: 'unknown', ErrorKind: 'limit-reached' }
  const previous = 'a@T|b@T'
  expect(quotaAlert([low('b', 'T'), low('a', 'T')], previous)).toEqual({ alert: false, signature: previous, text: null })
  expect(quotaAlert([limit, low('b', 'T')], previous)).toEqual({ alert: false, signature: previous, text: null })
  expect(quotaAlert([limit, low('b', 'T2')], previous)).toEqual({ alert: true, signature: 'a@*|b@T2', text: 'Codex 5 小時額度：a 已達上限、b 剩 10%' })
  expect(quotaAlert([low('a', 'T2'), low('b', 'T')], previous)).toEqual({ alert: true, signature: 'a@T2|b@T', text: 'Codex 5 小時額度：a 剩 10%、b 剩 10%' })
  expect(quotaAlert([limit, low('c', 'T')], previous)).toEqual({ alert: true, signature: 'a@*|c@T', text: 'Codex 5 小時額度：a 已達上限、c 剩 10%' })
  expect(quotaAlert([limit, low('b', 'T')], 'a@*|b@T')).toEqual({ alert: false, signature: 'a@*|b@T', text: null })
  expect(quotaAlert([low('a', 'T')], null).alert).toBe(true)
})

test('P7 phase 2 login command validates paths and display mode', () => {
  expect(loginCommand('C:\\Users\\X\\.codex-a')).toBe('$env:CODEX_HOME = "C:\\Users\\X\\.codex-a"; codex login; Remove-Item Env:CODEX_HOME')
  for (const path of ['relative', 'C:\\', 'C:\\bad"x', 'C:\\bad`x', 'C:\\bad$x', 'C:\\bad;x', 'C:\\bad\nx', 'C:\\bad\rx', null]) expect(loginCommand(path)).toBe(null)
  expect([loginDisplayMode('copy', 'cmd', false), loginDisplayMode('copy', 'cmd', true), loginDisplayMode('text', 'cmd', false), loginDisplayMode('copy', null, false)]).toEqual(['copy', 'copy-and-text', 'text', 'invalid'])
})

test('P3-h i quota thresholds', () => {
  expect([50, 100, 49, 20, 19, 0, null].map(quotaTone)).toEqual(['inactive', 'inactive', 'warning', 'warning', 'error', 'error', 'inactive'])
  expect([49.5, 19.5, 19.4].map(x => quotaTone(roundPercent(x)))).toEqual(['inactive', 'warning', 'error'])
  expect([null, undefined, NaN, 150, -5].map(roundPercent)).toEqual([null, null, null, 100, 0])
  expect(quotaDotTone(80, 15)).toBe('error')
  expect(quotaDotTone(null, null)).toBe('inactive')
})

test('P14 quota alert and status text ignore a missing weekly window', () => {
  const base = { Name: 'a', State: 'ok', PrimaryRemaining: 10, PrimaryResetsAtLocal: 'T' }
  const withSecondary = [{ ...base, SecondaryRemaining: 42 }]
  for (const quota of [[base], [{ ...base, SecondaryRemaining: null, SecondaryResetsAtLocal: null }]]) {
    expect(quotaAlert(quota, null)).toEqual(quotaAlert(withSecondary, null))
    expect(quotaAlert(quota, null)).toEqual({ alert: true, signature: 'a@T', text: 'Codex 5 小時額度：a 剩 10%' })
    expect(lowestPrimary(quota)).toBe(lowestPrimary(withSecondary))
    expect(lowestPrimary(quota)).toBe(10)
    expect(statusText(1, lowestPrimary(quota))).toBe(statusText(1, lowestPrimary(withSecondary)))
    expect(statusText(1, lowestPrimary(quota))).toBe('1 執行中 · 額度 10%')
  }
})

test('P14b windowLabel renders the actual window length', () => {
  expect([300, 600, 10080, 43200, 90, 1440, 60, 1].map(windowLabel)).toEqual(['5 小時', '10 小時', '7 天', '30 天', '90 分鐘', '1 天', '1 小時', '1 分鐘'])
  expect([null, undefined, 0, -300, NaN, Infinity, 90.5].map(windowLabel)).toEqual(Array(7).fill('5 小時'))
})

test('P14b quota alert text follows the window label of the accounts', () => {
  const low = (name: string, value: number, minutes?: number | null): Quota => ({ Name: name, State: 'ok', PrimaryRemaining: value, PrimaryResetsAtLocal: 'T', PrimaryWindowMinutes: minutes })
  const limit: Quota = { Name: 'c', State: 'unknown', ErrorKind: 'limit-reached' }
  const login: Quota = { Name: 'd', State: 'unknown', ErrorKind: 'auth-expired' }
  expect(quotaAlert([low('a', 10, 43200), low('b', 5, 43200)], null)).toEqual({ alert: true, signature: 'a@T|b@T', text: 'Codex 30 天額度：a 剩 10%、b 剩 5%' })
  expect(quotaAlert([low('a', 10, 300), low('b', 5, 300)], null).text).toBe('Codex 5 小時額度：a 剩 10%、b 剩 5%')
  expect(quotaAlert([low('a', 19.4, 300), low('b', 5, 43200)], null)).toEqual({ alert: true, signature: 'a@T|b@T', text: 'Codex 額度：a 剩 19%（5 小時）、b 剩 5%（30 天）' })
  expect(quotaAlert([low('a', 19.4, 300), low('b', 5, 43200), limit, login], null).text).toBe('Codex 額度：a 剩 19%（5 小時）、b 剩 5%（30 天）、c 已達上限、d 登入失效')
  expect(quotaAlert([low('a', 10, 43200), limit], null).text).toBe('Codex 30 天額度：a 剩 10%、c 已達上限')
  expect(quotaAlert([low('a', 10, 43200), low('b', 10)], null).text).toBe('Codex 30 天額度：a 剩 10%、b 剩 10%')
  expect(quotaAlert([low('a', 10), low('b', 5, null)], null).text).toBe('Codex 5 小時額度：a 剩 10%、b 剩 5%')
  expect(quotaAlert([low('a', 10, 43200), low('b', 5, 300)], 'a@T|b@T')).toEqual({ alert: false, signature: 'a@T|b@T', text: null })
  expect(quotaAlert([{ ...low('a', 10, 43200), State: 'unknown', ErrorKind: 'limit-reached' }, login], null).text).toBe('Codex 5 小時額度：a 已達上限、d 登入失效')
})

test('P3-k bars', () => {
  const svg = quotaBarSvg(50, 'inactive')
  expect(svg.includes('width="24"')).toBe(true)
  expect((svg.match(/<rect/g) || []).length).toBe(2)
  expect(quotaBarSvg(100, 'inactive').includes('width="48"')).toBe(true)
  expect(quotaBarSvg(150, 'inactive').includes('width="48"')).toBe(true)
  expect((quotaBarSvg(0, 'error').match(/<rect/g) || []).length).toBe(1)
  expect((quotaBarSvg(null, 'inactive').match(/<rect/g) || []).length).toBe(1)
  expect(svg.startsWith('<svg')).toBe(true)
  expect(svg.endsWith('</svg>')).toBe(true)
  expect(svg.includes('xmlns')).toBe(true)
  expect(quotaBarText(50)).toBe('███░░')
  expect(quotaBarText(null)).toBe('░'.repeat(5))
})

test('subviews-7 includesQuota follows the mode', () => {
  expect([true, false].map(has => includesQuota('force', has))).toEqual([true, true])
  expect([true, false].map(has => includesQuota('auto', has))).toEqual([false, true])
  expect([true, false].map(has => includesQuota('skip', has))).toEqual([false, false])
})

test('subviews-7 mergeQuota keeps listed Codex accounts and drops removed ones', () => {
  const previous: Quota[] = [{ Name: 'a', State: 'ok', PrimaryRemaining: 50 }, { Name: 'B', State: 'unknown', ErrorKind: 'limit-reached' }, { Name: 'gone', State: 'ok', PrimaryRemaining: 1 }]
  const dispatch = (fields: Partial<Dispatch> = {}): Dispatch => ({ runs: [], accounts: [{ Name: 'a', Platform: 'codex', Unsupported: [] }, { Name: 'b', Platform: 'codex', Unsupported: [] }, { Name: 'gone', Platform: 'antigravity', Unsupported: [] }], totalCount: 0, warnings: [], error: null, ...fields })
  expect(mergeQuota(previous, dispatch()).map(account => account.Name)).toEqual(['a', 'B'])
  expect(mergeQuota(previous, dispatch({ accounts: [] }))).toEqual([])
  expect(mergeQuota(previous, null)).toBe(previous)
  expect(mergeQuota(previous, dispatch({ error: 'dispatch failed' }))).toBe(previous)
  expect(mergeQuota([], dispatch())).toEqual([])
})

test('subviews-8 agyUsageOf and mergeAgyUsage carry the last Antigravity result over a refresh without quota', () => {
  const usage = [{ Group: 'Gemini Models', Window: '5h', RemainingPercent: 98.4, ResetsAtUtc: '2026-12-09T09:30:30Z' }]
  const fresh = (accounts: Dispatch['accounts'], fields: Partial<Dispatch> = {}): Dispatch => ({ runs: [], accounts, totalCount: 0, warnings: [], error: null, errorDetail: null, ...fields })
  const queried = fresh([{ Name: 'a', Platform: 'codex', Unsupported: [] }, { Name: 'agy', Platform: 'antigravity', Unsupported: [], Usage: usage }])
  expect(agyUsageOf(queried)).toEqual({ usage, error: null })
  expect(agyUsageOf(fresh([{ Name: 'agy', Platform: 'antigravity', Unsupported: [], Usage: null, UsageError: '結束碼 3' }]))).toEqual({ usage: null, error: '結束碼 3' })
  expect(agyUsageOf(fresh([{ Name: 'agy', Platform: 'antigravity', Unsupported: [], Usage: null }]))).toEqual({ usage: null, error: null })
  expect(agyUsageOf(fresh([{ Name: 'a', Platform: 'codex', Unsupported: [] }]))).toEqual({ usage: null, error: null })
  expect(agyUsageOf(null)).toEqual({ usage: null, error: null })
  const skipped = fresh([{ Name: 'a', Platform: 'codex', Unsupported: [] }, { Name: 'agy', Platform: 'antigravity', Unsupported: [], Usage: null }, { Name: 'agy', Platform: 'codex', Unsupported: [] }])
  const merged = mergeAgyUsage({ usage, error: null }, skipped)
  expect(merged?.accounts.map(account => [account.Name, account.Platform, account.Usage ?? null, account.UsageError ?? null])).toEqual([['a', 'codex', null, null], ['agy', 'antigravity', usage, null], ['agy', 'codex', null, null]])
  expect(skipped.accounts[1].Usage).toBe(null)
  // 上一次查詢失敗時，失敗原因同樣沿用，直到下一次額度查詢取代。
  const retainedError = mergeAgyUsage({ usage: null, error: '查詢逾時（10 秒）' }, skipped)
  expect(retainedError?.accounts[1].Usage ?? null).toBe(null)
  expect(retainedError?.accounts[1].UsageError).toBe('查詢逾時（10 秒）')
  // 本次已查到額度或失敗原因時以本次為準；沒有可沿用的結果、沒有派工資料或派工彙整失敗時原樣回傳。
  const newer = [{ Group: 'Gemini Models', Window: '5h', RemainingPercent: 50, ResetsAtUtc: null }]
  expect(mergeAgyUsage({ usage, error: null }, fresh([{ Name: 'agy', Platform: 'antigravity', Unsupported: [], Usage: newer }]))?.accounts[0].Usage).toBe(newer)
  expect(mergeAgyUsage({ usage, error: null }, fresh([{ Name: 'agy', Platform: 'antigravity', Unsupported: [], Usage: null, UsageError: '結束碼 3' }]))?.accounts[0].UsageError).toBe('結束碼 3')
  expect(mergeAgyUsage(null, skipped)).toBe(skipped)
  expect(mergeAgyUsage({ usage: null, error: null }, skipped)).toBe(skipped)
  expect(mergeAgyUsage({ usage, error: null }, null)).toBe(null)
  const failed = fresh([], { error: 'dispatch failed' })
  expect(mergeAgyUsage({ usage, error: null }, failed)).toBe(failed)
})
test('subviews-3 quotaWindowDetail formats the primary window, reset time and weekly window', () => {
  const text = (account: Quota) => quotaWindowDetail(account).map(item => item.text).join('')
  expect(text({ Name: 'a', State: 'ok', PrimaryRemaining: 68, PrimaryWindowMinutes: 300, PrimaryResetsAtLocal: '2026-12-09T05:30:00', SecondaryRemaining: 38, SecondaryResetsAtLocal: '2026-12-14T09:00:00' })).toBe('5 小時 · 12-09 05:30 重置 · 週 38%（12-14 09:00 重置）')
  expect(text({ Name: 'a', State: 'ok', PrimaryRemaining: 40, PrimaryWindowMinutes: 43200, PrimaryResetsAtLocal: '2026-01-08T01:13:00' })).toBe('30 天 · 01-08 01:13 重置 · 無週視窗')
  expect(text({ Name: 'a', State: 'ok', PrimaryRemaining: 40 })).toBe('5 小時 · 無週視窗')
  expect(text({ Name: 'a', State: 'ok', PrimaryRemaining: 40, SecondaryRemaining: 38 })).toBe('5 小時 · 週 38%')
  expect(quotaWindowDetail({ Name: 'a', State: 'ok', SecondaryRemaining: 38, SecondaryResetsAtLocal: '2026-12-14T09:00:00' }).filter(item => item.tone === 'warning').map(item => item.text)).toEqual(['38%'])
})

test('subviews-3 quotaUpdatedText', () => {
  const now = new Date('2026-12-09T10:00:00Z')
  expect(quotaUpdatedText(now.getTime() - 3 * 60000, now)).toBe('額度更新於 3 分鐘前 · 每 10 分鐘自動更新')
  expect(quotaUpdatedText(null, now)).toBe('尚未取得額度 · 每 10 分鐘自動更新')
})
