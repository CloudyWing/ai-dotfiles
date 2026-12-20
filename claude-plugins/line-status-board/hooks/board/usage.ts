import type { DetailSegment } from '../../types'
import { isRecord } from './common'

// Session 用量與各線派工 token 只供顯示，不參與任何派工判定。
export type SessionUsage = { status: string; inputTokens: number | null; cacheWriteTokens: number | null; cacheReadTokens: number | null; lastWriteTimeUtc: string | null; unchanged: boolean }
export type DispatchTokens = { inputTokens: number; cachedInputTokens: number; outputTokens: number; incomplete: boolean }

// 數字欄位為 `unknown` 或不是非負整數時視為沒有資料。
function tokenValue(raw: string | undefined): number | null {
  return raw !== undefined && /^\d+$/.test(raw) ? Number(raw) : null
}
// 解析 Get-ClaudeSessionUsage.ps1 的 key=value 輸出；沒有 transcript 或 session_id 的輸出視為無效。
export function parseSessionUsage(stdout: string): SessionUsage | null {
  const values = new Map<string, string>()
  for (const line of stdout.split(/\r?\n/)) {
    const index = line.indexOf('=')
    if (index > 0) values.set(line.slice(0, index).trim(), line.slice(index + 1).trim())
  }
  if (values.has('error') || !values.has('transcript') || !values.has('session_id')) return null
  return {
    status: values.get('main_status') ?? '',
    inputTokens: tokenValue(values.get('main_input_tokens')),
    cacheWriteTokens: tokenValue(values.get('main_cache_write_tokens')),
    cacheReadTokens: tokenValue(values.get('main_cache_read_tokens')),
    lastWriteTimeUtc: values.get('last_write_time_utc') ?? null,
    unchanged: values.get('unchanged') === 'true'
  }
}
// 命中率 = 快取讀取 / (輸入 + 快取寫入 + 快取讀取)，只算主對話，四捨五入到小數一位。
export function cacheHitPercent(usage: SessionUsage | null): number | null {
  if (usage === null || usage.status !== 'ok' || usage.inputTokens === null || usage.cacheWriteTokens === null || usage.cacheReadTokens === null) return null
  const denominator = usage.inputTokens + usage.cacheWriteTokens + usage.cacheReadTokens
  return denominator > 0 ? Math.round(usage.cacheReadTokens / denominator * 1000) / 10 : null
}
export function formatTokenCount(value: number): string {
  if (value < 1000) return String(value)
  return value < 1000000 ? `${(value / 1000).toFixed(1)}k` : `${(value / 1000000).toFixed(1)}M`
}
export function parseDispatchTokens(value: unknown): DispatchTokens | null {
  if (!isRecord(value)) return null
  const { inputTokens, cachedInputTokens, outputTokens, incomplete } = value
  const isCount = (item: unknown): item is number => typeof item === 'number' && Number.isFinite(item) && item >= 0
  return isCount(inputTokens) && isCount(cachedInputTokens) && isCount(outputTokens) ? { inputTokens, cachedInputTokens, outputTokens, incomplete: incomplete === true } : null
}
export function dispatchTokenSegment(tokens: DispatchTokens | null | undefined): DetailSegment {
  if (!tokens) return { text: '派工 token 無資料', tone: 'normal' }
  const text = `派工 token 輸入 ${formatTokenCount(tokens.inputTokens)}・快取 ${formatTokenCount(tokens.cachedInputTokens)}・輸出 ${formatTokenCount(tokens.outputTokens)}`
  return { text: tokens.incomplete ? `${text}（部分執行無用量）` : text, tone: 'normal' }
}
const GUID = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
// GUID 為 CLI Session，`local_<GUID>` 為桌面版 Session；其他格式無法對應 transcript，回傳 null。
export function usageSessionArguments(sessionId: string | null | undefined): string[] | null {
  if (!sessionId) return null
  if (new RegExp(`^${GUID}$`).test(sessionId)) return ['-SessionId', sessionId]
  if (new RegExp(`^local_${GUID}$`).test(sessionId)) return ['-DesktopSessionId', sessionId]
  return null
}
