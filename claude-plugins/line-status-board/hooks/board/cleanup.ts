import type { CleanupItem, CleanupPlan } from '../../types'
import { isCount, isRecord } from './common'
import type { Result } from './common'

export const CLEANUP_LIST_TIMEOUT_MS = 300000
export const CLEANUP_DELETE_TIMEOUT_MS = 600000
export const CLEANUP_LIST_LIMIT = 30
export const CLEANUP_REVIEW_LIMIT = 15
export const CLEANUP_LINE_LIMIT = 30
function isCleanupItem(value: unknown): value is CleanupItem {
  if (!isRecord(value)) return false
  return typeof value.id === 'string' && ['worktree', 'lineArtifacts', 'backup'].includes(String(value.kind))
    && typeof value.root === 'string' && typeof value.path === 'string' && typeof value.name === 'string'
    && (value.lineSlug === null || typeof value.lineSlug === 'string') && (value.category === null || typeof value.category === 'string')
    && ['cleanable', 'needs-review', 'protected'].includes(String(value.status))
    && Array.isArray(value.reasons) && value.reasons.every(reason => typeof reason === 'string')
    && isCount(value.sizeBytes) && isCount(value.fileCount) && isCount(value.protectedFileCount)
    && (value.trackedChangeCount == null || isCount(value.trackedChangeCount))
    && (value.untrackedCount == null || isCount(value.untrackedCount))
}
function isCleanupTotals(value: unknown): value is CleanupPlan['totals'] {
  return isRecord(value) && isCount(value.cleanableCount) && isCount(value.cleanableBytes)
    && isCount(value.needsReviewCount) && isCount(value.protectedCount)
}
function isCleanupResult(value: unknown): value is NonNullable<CleanupPlan['result']> {
  return isRecord(value) && isCount(value.freedBytes)
    && Array.isArray(value.deleted) && value.deleted.every(item => isRecord(item) && typeof item.id === 'string' && isCount(item.bytes))
    && Array.isArray(value.failed) && value.failed.every(item => isRecord(item) && typeof item.id === 'string' && typeof item.reason === 'string')
}
export function parseCleanupOutput(stdout: string): Result<CleanupPlan> {
  try {
    const value: unknown = JSON.parse(stdout)
    if (!isRecord(value) || value.schema !== 'ai-agents.work-overview-cleanup.v1' || !Array.isArray(value.items)
      || typeof value.planId !== 'string' || !value.planId || (value.mode !== 'list' && value.mode !== 'delete')
      || typeof value.generatedAtUtc !== 'string' || typeof value.sessionsKnown !== 'boolean' || !isCleanupTotals(value.totals)
      || !Array.isArray(value.warnings) || !value.warnings.every(item => typeof item === 'string')
      || (value.result !== null && !isCleanupResult(value.result)) || (value.mode === 'delete' && value.result === null)) {
      throw new Error('清理腳本資料格式錯誤')
    }
    return { ok: true, value: { schema: value.schema, mode: value.mode, generatedAtUtc: value.generatedAtUtc, planId: value.planId,
      sessionsKnown: value.sessionsKnown, items: value.items.filter(isCleanupItem), totals: value.totals, warnings: value.warnings, result: value.result } }
  } catch (error) {
    return { ok: false, error: String(error instanceof Error ? error.message : error).split(/\r?\n/)[0].slice(0, 120) }
  }
}
export function formatBytes(value: number): string {
  let size = value
  for (const unit of ['B', 'KB', 'MB']) {
    const rounded = Math.round(size)
    if (rounded < 1024) return `${rounded} ${unit}`
    size /= 1024
  }
  return `${size.toFixed(1)} GB`
}
export function groupCleanupItems(items: CleanupItem[]): { cleanable: CleanupItem[]; cleanableHidden: number; review: CleanupItem[]; reviewHidden: number; protected: { reason: string; count: number }[] } {
  const cleanable = items.filter(item => item.status === 'cleanable').sort((a, b) => b.sizeBytes - a.sizeBytes)
  const review = items.filter(item => item.status === 'needs-review')
  const reasons = new Map<string, number>()
  for (const item of items) {
    if (item.status === 'protected') {
      const reason = item.reasons[0] || '未提供原因'
      reasons.set(reason, (reasons.get(reason) ?? 0) + 1)
    }
  }
  return { cleanable: cleanable.slice(0, CLEANUP_LIST_LIMIT), cleanableHidden: Math.max(0, cleanable.length - CLEANUP_LIST_LIMIT),
    review: review.slice(0, CLEANUP_REVIEW_LIMIT), reviewHidden: Math.max(0, review.length - CLEANUP_REVIEW_LIMIT),
    protected: [...reasons].map(([reason, count]) => ({ reason, count })) }
}
const LINE_SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/
export function normalizeClosedLines(value: unknown): string[] {
  if (!Array.isArray(value)) return []
  return [...new Set(value.filter((item): item is string => typeof item === 'string' && LINE_SLUG.test(item)))].sort()
}
export function toggleClosedLine(lines: string[], slug: string): string[] {
  const current = normalizeClosedLines(lines)
  if (!LINE_SLUG.test(slug)) return current
  return current.includes(slug) ? current.filter(item => item !== slug) : normalizeClosedLines([...current, slug])
}
export function closedLineArgument(lines: string[]): string | null {
  const normalized = normalizeClosedLines(lines)
  return normalized.length ? normalized.join(',') : null
}
export function closableCleanupLines(items: CleanupItem[], designated: string[]): { shown: { slug: string; reason: string }[]; hidden: number } {
  const chosen = new Set(designated)
  const seen = new Set<string>()
  const lines: { slug: string; reason: string }[] = []
  for (const item of items) {
    if (item.kind !== 'lineArtifacts' || item.category !== 'all' || item.status !== 'protected' || !item.lineSlug) continue
    if (!LINE_SLUG.test(item.lineSlug) || chosen.has(item.lineSlug) || seen.has(item.lineSlug)) continue
    if (item.reasons.some(reason => reason.includes('Session'))) continue
    seen.add(item.lineSlug)
    lines.push({ slug: item.lineSlug, reason: item.reasons[0] || '未提供原因' })
  }
  lines.sort((a, b) => a.slug.localeCompare(b.slug))
  return { shown: lines.slice(0, CLEANUP_LINE_LIMIT), hidden: Math.max(0, lines.length - CLEANUP_LINE_LIMIT) }
}
export function cleanupItemName(item: CleanupItem): string {
  if (item.kind === 'worktree') return `工作目錄 ${item.name}`
  if (item.kind === 'backup') return `備份 ${item.name}`
  const label = item.category === 'history' ? '歷史' : item.category === 'handoff-extras' ? '交接暫存' : item.category === 'report-logs' ? '報告大檔' : '工作線'
  return `${item.lineSlug || item.name} · ${label}`
}
export function cleanupItemDetail(item: CleanupItem): string {
  const parts: string[] = []
  if (item.kind === 'worktree') {
    parts.push(item.trackedChangeCount == null || item.untrackedCount == null ? '改動數無法取得' : `未 commit 改動 ${item.trackedChangeCount} 個、未追蹤 ${item.untrackedCount} 個`)
  }
  parts.push(item.reasons.length ? item.reasons.join('；') : `${item.fileCount} 個檔案`)
  return parts.join('；')
}
