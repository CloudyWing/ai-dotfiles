import type { BoardRow, DetailSegment, DotTone, ExecutorSummary } from '../../types'
import { BAR_HEIGHT, BAR_WIDTH, QUOTA_OK_FROM, QUOTA_WARN_FROM, TONE_HEX, clip, futureTimeText, isRecord, numberTone, optional, relativeTime, roundPercent, row, time, toEpochMs } from './common'
import { dispatchResultText, findDispatchAccount, isAntigravityAccount } from './dispatch'
import type { Dispatch, DispatchAccount } from './dispatch'

export const QUOTA_ALERT_BELOW = QUOTA_WARN_FROM
export const QUOTA_ALERT_KEY = 'quota-alert'
export const LOGIN_COMMAND_MODE: 'copy' | 'text' = 'copy'
export function quotaTone(percent: number | null): DotTone {
  return percent === null ? 'inactive' : percent >= QUOTA_OK_FROM ? 'inactive' : percent >= QUOTA_WARN_FROM ? 'warning' : 'error'
}
export function quotaDotTone(primary: number | null, secondary: number | null): DotTone {
  const values = [primary, secondary].filter((value): value is number => value !== null)
  return quotaTone(values.length ? Math.min(...values) : null)
}
export function quotaDetail(secondary: number | null, resetText: string | null): DetailSegment[] {
  if (secondary === null) return [{ text: '無週視窗', tone: 'normal' }]
  const result: DetailSegment[] = [{ text: '週 ', tone: 'normal' }, { text: `${secondary}%`, tone: numberTone('weekly', secondary) }]
  if (resetText) result.push({ text: ` · ${resetText} 重置`, tone: 'normal' })
  return result
}
export function quotaBarSvg(percent: number | null, tone: DotTone): string {
  const width = Math.round(BAR_WIDTH * (roundPercent(percent) ?? 0) / 100)
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${BAR_WIDTH}" height="${BAR_HEIGHT}" viewBox="0 0 ${BAR_WIDTH} ${BAR_HEIGHT}"><rect width="${BAR_WIDTH}" height="${BAR_HEIGHT}" rx="2" fill="#80808040"/>${width > 0 ? `<rect width="${width}" height="${BAR_HEIGHT}" rx="2" fill="${TONE_HEX[tone]}"/>` : ''}</svg>`
}
export function quotaBarText(percent: number | null): string {
  const filled = Math.round((roundPercent(percent) ?? 0) / 20)
  return '█'.repeat(filled) + '░'.repeat(5 - filled)
}
export type Quota = { Name: string; State: string; CodexHome?: string | null; Error?: string | null; ErrorKind?: string | null; ErrorReason?: string | null; PrimaryRemaining?: number | null; SecondaryRemaining?: number | null; PrimaryResetsAtLocal?: string | null; SecondaryResetsAtLocal?: string | null; PrimaryWindowMinutes?: number | null }
export function isQuota(value: unknown): value is Quota {
  return isRecord(value) && typeof value.Name === 'string' && typeof value.State === 'string'
    && ['CodexHome', 'Error', 'ErrorKind', 'ErrorReason', 'PrimaryResetsAtLocal', 'SecondaryResetsAtLocal'].every(key => optional(value[key], 'string'))
    && ['PrimaryRemaining', 'SecondaryRemaining', 'PrimaryWindowMinutes'].every(key => optional(value[key], 'number'))
}
const DEFAULT_WINDOW_LABEL = '5 小時'
function isWindowMinutes(minutes: number | null | undefined): minutes is number {
  return typeof minutes === 'number' && Number.isInteger(minutes) && minutes > 0
}
export function windowLabel(minutes: number | null | undefined): string {
  if (!isWindowMinutes(minutes)) return DEFAULT_WINDOW_LABEL
  if (minutes % 1440 === 0) return `${minutes / 1440} 天`
  if (minutes % 60 === 0) return `${minutes / 60} 小時`
  return `${minutes} 分鐘`
}
export function lowestPrimary(quota: Quota[]): number | null {
  const values = quota.filter(account => account.State === 'ok').map(account => roundPercent(account.PrimaryRemaining)).filter((value): value is number => value !== null)
  return values.length ? Math.min(...values) : null
}
export function statusText(running: number | null, lowest: number | null, waiting = 0): string | undefined {
  const parts = [waiting > 0 ? `${waiting} 等你` : '', running === null ? '' : `${running} 執行中`, lowest === null ? '' : `額度 ${lowest}%`].filter(Boolean)
  return parts.length ? parts.join(' · ') : undefined
}
type QuotaAlertAccount = { name: string; kind: 'high' | 'low' | 'limit' | 'login' | 'unknown'; percent: number | null; token: string; window: string | null }
function quotaAlertAccount(account: Quota): QuotaAlertAccount {
  const percent = account.State === 'ok' ? roundPercent(account.PrimaryRemaining) : null
  if (percent !== null) return { name: account.Name, kind: percent >= QUOTA_ALERT_BELOW ? 'high' : 'low', percent, token: account.PrimaryResetsAtLocal ?? '', window: account.State === 'ok' && isWindowMinutes(account.PrimaryWindowMinutes) ? windowLabel(account.PrimaryWindowMinutes) : null }
  if (account.ErrorKind === 'limit-reached') return { name: account.Name, kind: 'limit', percent: null, token: '*', window: null }
  if (account.ErrorKind === 'auth-expired') return { name: account.Name, kind: 'login', percent: null, token: '*', window: null }
  return { name: account.Name, kind: 'unknown', percent: null, token: '', window: null }
}
function parseAlertSignature(value: string): Map<string, string> | null {
  const accounts = new Map<string, string>()
  for (const part of value.split('|')) {
    const separator = part.lastIndexOf('@')
    if (separator < 1) return null
    const name = part.slice(0, separator)
    if (accounts.has(name)) return null
    accounts.set(name, part.slice(separator + 1))
  }
  return accounts.size ? accounts : null
}
export function normalizeAlertSignature(value: unknown): string | null {
  return typeof value === 'string' && parseAlertSignature(value) !== null ? value : null
}
function sameWindow(previous: string, current: string): boolean {
  const before = parseAlertSignature(previous)
  const after = parseAlertSignature(current)
  if (!before || !after || before.size !== after.size) return false
  for (const [name, token] of before) {
    const next = after.get(name)
    if (next === undefined || (token !== next && token !== '*' && next !== '*')) return false
  }
  return true
}
export function quotaAlert(quota: Quota[], previous: string | null): { alert: boolean; signature: string | null; text: string | null } {
  if (!quota.length) return { alert: false, signature: null, text: null }
  const accounts = quota.map(quotaAlertAccount).sort((a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : 0)
  if (accounts.some(account => account.kind === 'high')) return { alert: false, signature: null, text: null }
  if (accounts.some(account => account.kind === 'unknown')) return { alert: false, signature: previous, text: null }
  const current = accounts.map(account => `${account.name}@${account.token}`).join('|')
  if (previous !== null && sameWindow(previous, current)) return { alert: false, signature: previous, text: null }
  const windows = new Set(accounts.map(account => account.window).filter((window): window is string => window !== null))
  const mixed = windows.size > 1
  const details = accounts.map(account => account.kind === 'low' ? `${account.name} 剩 ${account.percent}%${mixed && account.window !== null ? `（${account.window}）` : ''}` : account.kind === 'limit' ? `${account.name} 已達上限` : `${account.name} 登入失效`)
  const label = mixed ? '' : (windows.values().next().value ?? DEFAULT_WINDOW_LABEL)
  return { alert: true, signature: current, text: `Codex ${label}額度：${details.join('、')}` }
}
export function loginCommand(codexHome: unknown): string | null {
  return typeof codexHome === 'string' && /^[A-Za-z]:\\[^"`$;\r\n]+$/.test(codexHome)
    ? `$env:CODEX_HOME = "${codexHome}"; codex login; Remove-Item Env:CODEX_HOME`
    : null
}
export function loginDisplayMode(mode: 'copy' | 'text', command: string | null, shown: boolean): 'invalid' | 'copy' | 'text' | 'copy-and-text' {
  return command === null ? 'invalid' : mode === 'text' ? 'text' : shown ? 'copy-and-text' : 'copy'
}
export function quotaErrorRow(account: Quota): BoardRow {
  const fallback = (account.Error || '').replace(/^exit \d+[：:]\s*/i, '').replace(/^Get-CodexQuota\.ps1 \S+[：:]\s*/i, '').split(/\r?\n/)[0].trim()
  const candidate = account.ErrorReason?.trim() || fallback
  const reason = !candidate || /^exit\s+\d+$/i.test(candidate) ? '原因不明' : candidate
  return row(`${account.Name} · 無法取得：${clip(reason, 40)}`, { tone: 'error', dot: 'error' })
}
export function resetText(value: string | null | undefined, now: Date): string {
  const text = futureTimeText(value, now)
  return text ? `重設 ${text}` : ''
}
// 片段順序：恢復時間（橘字）、上次派工結果（灰字）、不支援的 model（橘字）。
// limitReached 為真時靠右已顯示「已達上限」：恢復時間不加「額度用完 · 」前綴，沒有恢復時間時改取「重設 …」，並省略同因的「被拒絕（額度用完）」上次派工。
export function accountExtra(account: DispatchAccount | undefined, now: Date, limitReached = false): DetailSegment[] | null {
  if (!account) return null
  const parts: DetailSegment[] = []
  // 狀態檔記錄的額度用完恢復時間在未來時優先顯示；出現時不再加「重設」，避免同一列重複。
  const usageLimitTime = futureTimeText(account.UsageLimitUntilUtc, now)
  const usageLimit = usageLimitTime ? `${limitReached ? '' : '額度用完 · '}${account.UsageLimitBasis === 'server-reset' ? '恢復' : '預估恢復'} ${usageLimitTime}` : ''
  const reset = !usageLimit && limitReached && account.LastRejectionKind === 'usage-limit' ? resetText(account.LastLimitResetLocal, now) : ''
  if (usageLimit) parts.push({ text: usageLimit, tone: 'warning' })
  if (reset) parts.push({ text: reset, tone: 'warning' })
  if (account.LastResult) {
    const result = dispatchResultText(account.LastResult, account.LastFailureReason, account.LastRejectionKind)
    if (!(limitReached && result === '被拒絕（額度用完）')) {
      const when = relativeTime(account.LastEndedUtc, now)
      parts.push({ text: `上次派工${result}${when ? ` · ${when}` : ''}`, tone: 'normal' })
    }
  }
  if (account.Unsupported.length) {
    const models = [...new Set(account.Unsupported.map(item => item.Model).filter((item): item is string => !!item))]
    parts.push({ text: models.length && account.Unsupported.every(item => !!item.Model) ? `不支援 ${models.join('、')}` : '有不支援的 model', tone: 'warning' })
  }
  if (!parts.length) return null
  return parts.flatMap((part, index) => index === 0 ? [part] : [{ text: ' · ', tone: 'normal' as const }, part])
}
const AGY_NAME = 'Antigravity'
const AGY_IDLE_TEXT = '尚未派工'
// Antigravity 沒有額度查詢：可用時靠右「可用」、圓點灰色（上次派工失敗或被拒絕只在說明列出，不使圓點變色）；權限設定不符（派工入口會拒絕）時靠右「權限不符」、額度用完時靠右「已達上限」，皆為紅字且圓點紅色。
// 說明依序為恢復時間、上次派工結果與不支援的 model；都沒有時顯示「尚未派工」。
export function antigravityRow(account: DispatchAccount, now: Date): BoardRow {
  const mismatch = account.PermissionStatus === 'mismatch'
  const limited = futureTimeText(account.UsageLimitUntilUtc, now) !== ''
  const dot = mismatch || limited ? 'error' : account.Unsupported.length ? 'warning' : 'inactive'
  const extra = accountExtra(account, now, limited && !mismatch) ?? [{ text: AGY_IDLE_TEXT, tone: 'normal' as const }]
  const abnormal = mismatch ? '權限不符' : limited ? '已達上限' : null
  return row(AGY_NAME, { dot, tone: 'normal', right: abnormal ?? '可用', rightTone: abnormal === null ? undefined : 'error', extra, wrap: true })
}

export type ExecutorAvailability = { id: string; kind: 'codex' | 'antigravity'; usable: boolean; recoveryMs: number | null }
function futureMs(value: string | null | undefined, nowMs: number): number | null {
  const at = toEpochMs(value)
  return at !== null && at > nowMs ? at : null
}
function codexAvailabilityOf(account: Quota, dispatchAccount: DispatchAccount | undefined, nowMs: number): ExecutorAvailability {
  if (account.ErrorKind === 'auth-expired') return { id: account.Name, kind: 'codex', usable: false, recoveryMs: null }
  const until = futureMs(dispatchAccount?.UsageLimitUntilUtc, nowMs)
  if (until !== null) return { id: account.Name, kind: 'codex', usable: false, recoveryMs: until }
  if (account.ErrorKind === 'limit-reached') return { id: account.Name, kind: 'codex', usable: false, recoveryMs: futureMs(dispatchAccount?.LastLimitResetLocal, nowMs) }
  return { id: account.Name, kind: 'codex', usable: true, recoveryMs: null }
}
function antigravityAvailabilityOf(account: DispatchAccount, nowMs: number): ExecutorAvailability {
  if (account.PermissionStatus === 'mismatch') return { id: account.Name, kind: 'antigravity', usable: false, recoveryMs: null }
  const until = futureMs(account.UsageLimitUntilUtc, nowMs)
  return { id: account.Name, kind: 'antigravity', usable: until === null, recoveryMs: until }
}
// 每個執行者的可用性判定，列排序與摘要條共用同一份結果。額度查詢失敗（State 為 unknown 且不屬登入失效或額度上限）的 Codex 帳號視為可用。
export function executorAvailability(quota: Quota[], dispatch: Dispatch | null, now: Date): ExecutorAvailability[] {
  const nowMs = now.getTime()
  return [
    ...quota.map(account => codexAvailabilityOf(account, findDispatchAccount(dispatch, account.Name), nowMs)),
    ...(dispatch?.accounts ?? []).filter(isAntigravityAccount).map(account => antigravityAvailabilityOf(account, nowMs))
  ]
}
const earliest = (values: (number | null)[]): number | null => {
  const known = values.filter((value): value is number => value !== null)
  return known.length ? Math.min(...known) : null
}
// 摘要條的執行者數：Codex 帳號數加 Antigravity（存在時 1）。codexAllDown：有 Codex 帳號且每個都不可用。
// recoveryMs：沒有可用執行者時取全部不可用者的最早恢復時間；仍有可用者但 Codex 全部不可用時取 Codex 的最早恢復時間；其餘為 null。
export function executorSummary(quota: Quota[], dispatch: Dispatch | null, now: Date): ExecutorSummary | null {
  const all = executorAvailability(quota, dispatch, now)
  const codex = all.filter(item => item.kind === 'codex')
  const agy = all.filter(item => item.kind === 'antigravity')
  const total = codex.length + (agy.length ? 1 : 0)
  if (total === 0) return null
  const usable = codex.filter(item => item.usable).length + (agy.length && agy.every(item => item.usable) ? 1 : 0)
  const codexAllDown = codex.length > 0 && codex.every(item => !item.usable)
  const recoveryMs = usable === 0 ? earliest(all.filter(item => !item.usable).map(item => item.recoveryMs)) : codexAllDown ? earliest(codex.map(item => item.recoveryMs)) : null
  return { usable, total, codexAllDown, recoveryMs }
}
// 一個 Codex 帳號的列，依「執行者狀態」呈現：名稱一般色，異常狀態靠右以紅字顯示，說明可折行。
// 登入失效的帳號不附 extra：登入失效時舊的額度用完紀錄與上次派工結果已不代表目前狀態。
export function codexQuotaRow(account: Quota, dispatch: Dispatch | null, now: Date): BoardRow {
  const limitReached = account.State === 'unknown' && account.ErrorKind === 'limit-reached'
  const extra = account.ErrorKind === 'auth-expired' ? null : accountExtra(findDispatchAccount(dispatch, account.Name), now, limitReached)
  if (account.State === 'unknown') {
    if (account.ErrorKind === 'auth-expired') return row(account.Name, { tag: 'Codex', right: '登入失效', rightTone: 'error', dot: 'error', detail: [{ text: '需重新登入才可派工', tone: 'normal' }], login: { account: account.Name, command: loginCommand(account.CodexHome) }, wrap: true })
    if (limitReached) return row(account.Name, { tag: 'Codex', right: '已達上限', rightTone: 'error', dot: 'error', extra, wrap: true })
    return { ...quotaErrorRow(account), tag: 'Codex', extra, wrap: true }
  }
  const primary = roundPercent(account.PrimaryRemaining)
  const secondary = roundPercent(account.SecondaryRemaining)
  const result = row(account.Name, { dot: quotaDotTone(primary, secondary), right: primary === null ? '-' : `剩 ${primary}%`, bar: { percent: primary, tone: quotaTone(primary), window: windowLabel(account.PrimaryWindowMinutes) }, detail: quotaDetail(secondary, account.SecondaryResetsAtLocal ? time(account.SecondaryResetsAtLocal) : null), extra })
  return { ...result, tag: 'Codex', wrap: true }
}
// 可用的執行者在前（維持 Codex 腳本順序後接 Antigravity），不可用者在後並依恢復時間由早到晚，沒有恢復時間者排在有恢復時間者之後，相同者維持原順序。
export function executorRows(quota: Quota[], dispatch: Dispatch | null, now: Date): BoardRow[] {
  const nowMs = now.getTime()
  const entries = [
    ...quota.map(account => ({ row: codexQuotaRow(account, dispatch, now), availability: codexAvailabilityOf(account, findDispatchAccount(dispatch, account.Name), nowMs) })),
    ...(dispatch?.accounts ?? []).filter(isAntigravityAccount).map(account => ({ row: antigravityRow(account, now), availability: antigravityAvailabilityOf(account, nowMs) }))
  ]
  const usable = entries.filter(entry => entry.availability.usable)
  const unusable = entries.filter(entry => !entry.availability.usable).sort((a, b) => (a.availability.recoveryMs ?? Infinity) - (b.availability.recoveryMs ?? Infinity))
  return [...usable, ...unusable].map(entry => entry.row)
}
