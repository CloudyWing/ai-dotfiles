import type { BoardRow, DetailSegment, DotTone } from '../../types'

export const REFRESH_MS = 60000
// 額度查詢的週期，以 60 秒計時器的觸發次數計算。
export const QUOTA_REFRESH_MS = 600000
export const QUOTA_EVERY_TICKS = QUOTA_REFRESH_MS / REFRESH_MS
// Session 用量（快取命中率）的查詢週期，以 60 秒計時器的觸發次數計算。
export const USAGE_EVERY_TICKS = 5
export const USAGE_TIMEOUT_MS = 30000
export const BAR_WIDTH = 48
export const BAR_HEIGHT = 4
export const HOVER_BG = '#80808026'
export const STALE_MS = 3 * 24 * 60 * 60 * 1000
export const DIM_AFTER_MS = 24 * 60 * 60 * 1000
export const QUOTA_OK_FROM = 50
export const QUOTA_WARN_FROM = 20
export const TONE_HEX: Record<DotTone, string> = { success: '#3fb950', warning: '#d29922', error: '#f85149', inactive: '#808080' }
export const NAME_SHRINK = 1
export const NOTE_SHRINK = 8
export const CURRENT_BG = '#80808014'
export const TONE_BG: Record<DotTone, string> = { success: '#3fb95018', warning: '#d2992218', error: '#f8514914', inactive: '#80808014' }
// 工作線徽章底色；中性灰供「需要你處理」卡內徽章與 inactive 使用，與 TONE_BG 不共用。
export const NEUTRAL_BADGE_BG = '#80808026'
export const BADGE_BG: Record<DotTone, string> = { success: '#3fb95018', warning: '#d299221f', error: '#f851491f', inactive: NEUTRAL_BADGE_BG }
// 只用於停用的分頁按鈕與停用的「清理…」；其餘輔助文字一律 dimColor。
export const DISABLED_TEXT = '#808080cc'
export const ICON_SIZE = 14
export function roundPercent(value: number | null | undefined): number | null {
  return value == null || !Number.isFinite(value) ? null : Math.min(100, Math.max(0, Math.round(value)))
}
export function toEpochMs(value: unknown): number | null {
  if (typeof value === 'string') {
    if (!value.trim()) return null
    if (/^\d+$/.test(value)) return toEpochMs(Number(value))
    const parsed = Date.parse(value)
    return Number.isNaN(parsed) ? null : parsed
  }
  if (typeof value !== 'number' || !Number.isFinite(value)) return null
  return value >= 1e11 ? value : value >= 1e9 ? value * 1000 : null
}
export function relativeTime(value: unknown, now: Date): string {
  const ts = toEpochMs(value)
  if (ts === null) return ''
  const diff = now.getTime() - ts
  if (diff < 60000) return '剛剛'
  if (diff < 3600000) return `${Math.floor(diff / 60000)} 分鐘前`
  if (diff < 86400000) return `${Math.floor(diff / 3600000)} 小時前`
  return `${Math.floor(diff / 86400000)} 天前`
}
export type NumberTone = 'normal' | 'warning'
export function numberTone(kind: 'dirty' | 'unpushed' | 'behind' | 'ahead' | 'weekly', value: number | null): NumberTone {
  return kind === 'ahead' || kind === 'unpushed' ? 'normal' : kind === 'weekly' ? value !== null && value < QUOTA_OK_FROM ? 'warning' : 'normal' : value !== null && value > 0 ? 'warning' : 'normal'
}
export function segmentsText(segments: DetailSegment[] | null): string { return segments?.map(item => item.text).join('') || '' }
export const DEFAULT_BODY_COLUMNS = 40
export const ROW_RESERVED_COLUMNS = 12
const WIDE_RANGES = [[0x1100, 0x115f], [0x2e80, 0x303e], [0x3041, 0x33ff], [0x3400, 0x4dbf], [0x4e00, 0x9fff], [0xa000, 0xa4cf], [0xac00, 0xd7a3], [0xf900, 0xfaff], [0xfe30, 0xfe4f], [0xff00, 0xff60], [0xffe0, 0xffe6], [0x20000, 0x2fffd], [0x30000, 0x3fffd]]
export function displayWidth(text: string): number {
  return Array.from(text).reduce((width, char) => {
    const code = char.codePointAt(0)!
    return width + (WIDE_RANGES.some(([start, end]) => code >= start && code <= end) ? 2 : 1)
  }, 0)
}
export function canShowNote(columns: number | undefined, name: string, note: string, right: string): boolean {
  if (!note) return false
  const available = columns !== undefined && Number.isFinite(columns) && columns > 0 ? Math.floor(columns) : DEFAULT_BODY_COLUMNS
  return ROW_RESERVED_COLUMNS + displayWidth(name) + displayWidth(note) + displayWidth(right) <= available
}
export type Result<T> = { ok: true; value: T } | { ok: false; error: string }
export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}
export function optional(value: unknown, kind: 'string' | 'number' | 'boolean'): boolean {
  return value == null || (typeof value === kind && (kind !== 'number' || (typeof value === 'number' && Number.isFinite(value))))
}
export function isCount(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0
}
export function normalizePath(path: string): string {
  const value = path.replace(/\//g, '\\').toLowerCase()
  return /^[a-z]:\\+$/.test(value) ? value.slice(0, 3) : value.replace(/\\+$/, '')
}
export function isUnder(path: string, root: string): boolean {
  const p = normalizePath(path)
  const r = normalizePath(root)
  return p === r || p.startsWith(r.endsWith('\\') ? r : r + '\\')
}
export function toWindowsPath(path: string): string {
  const value = path.trim().replace(/\//g, '\\')
  return /^[a-zA-Z]:\\+$/.test(value) ? value.slice(0, 3) : value.replace(/\\+$/, '')
}
export function isAbsoluteWindowsPath(path: string): boolean {
  return /^[a-zA-Z]:\\/.test(path) || path.startsWith('\\\\')
}
export function leafName(path: string): string {
  if (/^[a-zA-Z]:[\\/]+$/.test(path)) return path
  return path.replace(/[\\/]+$/, '').split(/[\\/]/).pop() || path
}
export const row = (name: string, fields: Partial<Omit<BoardRow, 'name'>> = {}): BoardRow => ({ name, tag: '', right: '', rightShrink: false, dot: 'inactive', detail: null, bar: null, tone: 'normal', isCurrent: false, link: null, login: null, ...fields })
export const clip = (value: string, limit: number): string => Array.from(value).length > limit ? Array.from(value).slice(0, limit).join('') + '…' : value
export const time = (value?: string | null): string => {
  if (!value) return '-'
  const date = new Date(value)
  if (Number.isNaN(date.getTime())) return value.replace(/^\d{4}-/, '').slice(0, 11)
  const pad = (v: number) => String(v).padStart(2, '0')
  return `${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`
}
export function durationText(seconds: number | null | undefined): string {
  if (seconds == null || !Number.isFinite(seconds) || seconds < 0) return ''
  if (seconds < 60) return `${Math.floor(seconds)} 秒`
  if (seconds < 3600) return `${Math.floor(seconds / 60)} 分鐘`
  const minutes = Math.floor((seconds % 3600) / 60)
  return `${Math.floor(seconds / 3600)} 小時${minutes ? ` ${minutes} 分` : ''}`
}
const pad2 = (value: number): string => String(value).padStart(2, '0')
// 時間在未來才格式化；已過的時間不顯示，避免把「已過」推論成額度已恢復。回傳「MM/dd HH:mm（約 N 後）」。
export function futureTimeText(value: string | null | undefined, now: Date): string {
  const at = toEpochMs(value)
  if (at === null || at <= now.getTime()) return ''
  const date = new Date(at)
  const diff = at - now.getTime()
  const minutes = Math.max(1, Math.ceil(diff / 60000))
  const hours = Math.round(diff / 3600000)
  // 四捨五入後達到下一個單位的邊界時改用下一個單位，避免「60 分鐘後」「24 小時後」。
  const left = minutes < 60 ? `${minutes} 分鐘後` : hours < 24 ? `${Math.max(1, hours)} 小時後` : `${Math.max(1, Math.round(diff / 86400000))} 天後`
  return `${pad2(date.getMonth() + 1)}/${pad2(date.getDate())} ${pad2(date.getHours())}:${pad2(date.getMinutes())}（約 ${left}）`
}
// 毫秒時間戳轉本地時間的「MM/dd HH:mm」；無法解析時回傳空字串。
export function clockText(ms: number | null | undefined): string {
  if (ms == null || !Number.isFinite(ms)) return ''
  const date = new Date(ms)
  return `${pad2(date.getMonth() + 1)}/${pad2(date.getDate())} ${pad2(date.getHours())}:${pad2(date.getMinutes())}`
}
export const STORE_ID = /^[A-Za-z0-9_-]{1,128}$/
