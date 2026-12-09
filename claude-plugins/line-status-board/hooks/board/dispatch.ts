import type { BoardBadge, BoardRow, DetailSegment, DotTone, EndedDispatchView, EndedItem } from '../../types'
import { DIM_AFTER_MS, STALE_MS, durationText, isCount, isRecord, optional, relativeTime, row, toEpochMs } from './common'
import type { WaitingDiagnostic } from './waiting'

export type DispatchRun = { RunKey: string; LineSlug: string; State: string; LimitSource?: string | null; DispatchSlug?: string | null; TaskType?: string | null; ExecutorPlatform?: string | null; Profile?: string | null; Account?: string | null; Model?: string | null; WorkRoot?: string | null; StartedUtc?: string | null; EndedUtc?: string | null; LastEventUtc?: string | null; RecordUpdatedUtc?: string | null; DurationSeconds?: number | null; Result?: string | null; FailureReason?: string | null; RejectionKind?: string | null; TerminatedByEntry?: string | null; OwnerRole?: string | null; OwnerPid?: number | null; OwnerLiveness?: string | null; ChildPid?: number | null; ChildLiveness?: string | null; Error?: string | null }
export type DispatchUnsupported = { Profile?: string | null; Model?: string | null }
// Antigravity 額度視窗：Group 為模型群組名稱，Window 為 5h、weekly 等，RemainingPercent 為 0 至 100，額度全滿時沒有重設時間。
export type AgyUsageBucket = { Group: string; Id?: string | null; Window: string; RemainingPercent: number; ResetsAtUtc?: string | null }
export type DispatchAccount = { Name: string; Platform?: string | null; LastResult?: string | null; LastFailureReason?: string | null; LastRejectionKind?: string | null; LastLimitResetLocal?: string | null; LastEndedUtc?: string | null; Unsupported: DispatchUnsupported[]; UsageLimitUntilUtc?: string | null; UsageLimitBasis?: string | null; PermissionStatus?: string | null; Usage?: AgyUsageBucket[] | null; UsageError?: string | null }
export type DispatchHistoryItem = { RunKey: string; LineSlug: string; State: string; TaskType?: string | null; ExecutorPlatform?: string | null; Account?: string | null; Result?: string | null; FailureReason?: string | null; RejectionKind?: string | null; EndedUtc?: string | null; RecordUpdatedUtc?: string | null; DurationSeconds?: number | null }
export type Dispatch = { runs: DispatchRun[]; history?: DispatchHistoryItem[]; accounts: DispatchAccount[]; totalCount: number; warnings: string[]; error: string | null; errorDetail?: string | null }
function isHistoryItem(value: unknown): value is DispatchHistoryItem {
  return isRecord(value) && typeof value.RunKey === 'string' && typeof value.LineSlug === 'string' && typeof value.State === 'string'
    && optional(value.DurationSeconds, 'number')
    && ['TaskType', 'ExecutorPlatform', 'Account', 'Result', 'FailureReason', 'RejectionKind', 'EndedUtc', 'RecordUpdatedUtc'].every(key => optional(value[key], 'string'))
}
function isDispatchRun(value: unknown): value is DispatchRun {
  return isRecord(value) && typeof value.RunKey === 'string' && typeof value.LineSlug === 'string' && typeof value.State === 'string'
    && optional(value.DurationSeconds, 'number') && optional(value.OwnerPid, 'number') && optional(value.ChildPid, 'number')
    && ['LimitSource', 'DispatchSlug', 'TaskType', 'ExecutorPlatform', 'Profile', 'Account', 'Model', 'WorkRoot', 'StartedUtc', 'EndedUtc', 'LastEventUtc', 'RecordUpdatedUtc', 'Result', 'FailureReason', 'RejectionKind', 'TerminatedByEntry', 'OwnerRole', 'OwnerLiveness', 'ChildLiveness', 'Error'].every(key => optional(value[key], 'string'))
}
function toAgyUsageBucket(value: unknown): AgyUsageBucket | null {
  if (!isRecord(value) || typeof value.Group !== 'string' || typeof value.Window !== 'string') return null
  if (typeof value.RemainingPercent !== 'number' || !Number.isFinite(value.RemainingPercent)) return null
  return { Group: value.Group, Id: typeof value.Id === 'string' ? value.Id : null, Window: value.Window, RemainingPercent: value.RemainingPercent, ResetsAtUtc: typeof value.ResetsAtUtc === 'string' ? value.ResetsAtUtc : null }
}
// 沒有任何有效視窗時視為沒有額度資料。
function toAgyUsage(value: unknown): AgyUsageBucket[] | null {
  const list = Array.isArray(value) ? value : isRecord(value) ? [value] : []
  const buckets = list.map(toAgyUsageBucket).filter((item): item is AgyUsageBucket => item !== null)
  return buckets.length ? buckets : null
}
function toDispatchAccount(value: unknown): DispatchAccount | null {
  if (!isRecord(value) || typeof value.Name !== 'string') return null
  if (!['LastResult', 'LastFailureReason', 'LastRejectionKind', 'LastLimitResetLocal', 'LastEndedUtc'].every(key => optional(value[key], 'string'))) return null
  const text = (item: unknown): string | null => typeof item === 'string' ? item : null
  const list = Array.isArray(value.Unsupported) ? value.Unsupported : isRecord(value.Unsupported) ? [value.Unsupported] : []
  return { Name: value.Name, Platform: text(value.Platform), LastResult: text(value.LastResult), LastFailureReason: text(value.LastFailureReason), LastRejectionKind: text(value.LastRejectionKind), LastLimitResetLocal: text(value.LastLimitResetLocal), LastEndedUtc: text(value.LastEndedUtc),
    Unsupported: list.filter(isRecord).map(item => ({ Profile: text(item.Profile), Model: text(item.Model) })),
    UsageLimitUntilUtc: text(value.UsageLimitUntilUtc), UsageLimitBasis: text(value.UsageLimitBasis), PermissionStatus: text(value.PermissionStatus), Usage: toAgyUsage(value.Usage), UsageError: text(value.UsageError)?.trim() || null }
}
export function parseDispatch(value: unknown): Dispatch | null {
  if (!isRecord(value)) return null
  const runs = Array.isArray(value.runs) ? value.runs.filter(isDispatchRun) : []
  const accounts = Array.isArray(value.accounts) ? value.accounts.map(toDispatchAccount).filter((item): item is DispatchAccount => item !== null) : []
  const result: Dispatch = { runs, accounts, totalCount: isCount(value.totalCount) ? Math.max(value.totalCount, runs.length) : runs.length,
    warnings: Array.isArray(value.warnings) ? value.warnings.filter((item): item is string => typeof item === 'string') : [],
    error: typeof value.error === 'string' && value.error.trim() ? value.error : null,
    errorDetail: typeof value.errorDetail === 'string' && value.errorDetail.trim() ? value.errorDetail : null }
  if (Array.isArray(value.history)) result.history = value.history.filter(isHistoryItem)
  return result
}
const TASK_LABELS: Record<string, string> = { design: '設計', edit: '實作', survey: '取證', review: '審查', test: '測試', factcheck: '事實查核', image: '影像' }
export function dispatchTaskLabel(run: { TaskType?: string | null }): string {
  return (run.TaskType && Object.prototype.hasOwnProperty.call(TASK_LABELS, run.TaskType) && TASK_LABELS[run.TaskType]) || '派工'
}
export function rejectionLabel(kind: string | null | undefined): string {
  return kind === 'usage-limit' ? '額度用完' : kind === 'unauthorized' ? '登入失效' : kind === 'model-not-supported' ? '帳號不支援這個 model' : kind === 'rate-limited' ? '請求過於頻繁' : '服務端拒絕'
}
// 失敗原因的白話文字，涵蓋 Invoke-CodexRun.ps1、Invoke-AgyRun.ps1 與 Write-ClaudeRunRecord.ps1 寫入執行紀錄的值；沒有對應時顯示「原因不明」。
const FAILURE_LABELS: Record<string, string> = {
  'timeout': '超過時限',
  'nonzero-exit': '執行異常結束',
  'no-last-message': '沒有產出結論',
  'response-empty': '沒有產出結論',
  'report-missing': '沒有產出報告',
  'report-empty': '沒有產出報告',
  'launch-failed': '無法啟動',
  'unauthorized': '登入失效',
  'agent-error': '執行時發生錯誤',
  'output-invalid': '輸出內容無法解讀',
  'permission-skipped': '需要的權限被略過',
  'questions-missing': '部分題目沒有回答',
  'source-changed': '唯讀的目標被改動',
  'demo-empty': '沒有產出 Demo 檔',
  'demo-path-invalid': 'Demo 檔的路徑不符規定',
  'demo-locked': 'Demo 目的地正被使用',
  'image-missing': '沒有產出圖片',
  'image-copy-failed': '圖片無法存到目的地',
  'dispatch-changed': '派遣檔在執行中被改動',
  'review-report-invalid': '審查報告格式不符',
}
export function failureLabel(reason: string | null | undefined): string {
  return (typeof reason === 'string' && Object.prototype.hasOwnProperty.call(FAILURE_LABELS, reason) ? FAILURE_LABELS[reason] : null) ?? '原因不明'
}
export function dispatchResultText(result: string | null | undefined, failureReason: string | null | undefined, rejectionKind: string | null | undefined): string {
  if (result === 'success') return '完成'
  if (result === 'rejected') return `被拒絕（${rejectionLabel(rejectionKind || failureReason)}）`
  if (result === 'failed') return `失敗（${failureLabel(failureReason)}）`
  return '結果不明'
}
export function dispatchResultTone(result: string | null | undefined): DotTone {
  return result === 'success' ? 'inactive' : result === 'rejected' ? 'warning' : result === 'failed' ? 'error' : 'inactive'
}
// 結果文字的色調：成功為灰字（normal），被拒絕為橘字，失敗與其他未知結果為紅字。
export function resultTone(result: string | null | undefined): 'normal' | 'warning' | 'error' {
  return result === 'success' ? 'normal' : result === 'rejected' ? 'warning' : 'error'
}
function elapsedSeconds(value: unknown, now: Date): number | null {
  const started = toEpochMs(value)
  return started === null ? null : Math.max(0, (now.getTime() - started) / 1000)
}
export function overdueDetailText(run: DispatchRun, now: Date): string {
  const lastEvent = relativeTime(run.LastEventUtc, now)
  return `超過時限仍沒有結果，可能已中斷${lastEvent ? ` · 最後事件 ${lastEvent}` : ''}`
}
// 派工程式（或 Claude Code）已中斷而紀錄仍無結果：子行程還活著時不可重派，否則一律需整筆重跑。
export function pendingDetailText(run: DispatchRun): string {
  return run.ChildLiveness === 'alive' ? '派工程式已中斷，子行程仍在執行，暫勿重派'
    : run.OwnerRole === 'claude-host' ? 'Claude Code 已結束，結果不明，需收尾後重跑'
    : '派工程式已中斷，結果不明，需整筆重跑'
}
export function dispatchRow(run: DispatchRun, now: Date): BoardRow {
  const name = `${run.LineSlug} · ${dispatchTaskLabel(run)}`
  const account = run.Account || ''
  if (run.State === 'running') {
    // 最後事件的時間只作為資訊顯示；長時間推理期間沒有事件屬正常，不以顏色暗示異常。
    const lastEvent = relativeTime(run.LastEventUtc, now)
    const detail: DetailSegment[] = [{ text: lastEvent ? `最後事件 ${lastEvent}` : '尚無事件', tone: 'normal' }]
    if (run.Model) detail.push({ text: ` · ${run.Model}`, tone: 'normal' })
    const elapsed = durationText(elapsedSeconds(run.StartedUtc, now))
    return row(name, { tag: account, right: elapsed ? `已跑 ${elapsed}` : '執行中', dot: 'success', detail })
  }
  if (run.State === 'overdue') {
    const started = relativeTime(run.StartedUtc, now)
    return row(name, { tag: account, right: started ? `${started}開始` : '', dot: 'error', detail: [{ text: overdueDetailText(run, now), tone: 'warning' }] })
  }
  if (run.State === 'pending') {
    const started = relativeTime(run.StartedUtc, now)
    const text = `待判定：${pendingDetailText(run)}`
    return row(name, { tag: account, right: started ? `${started}開始` : '', dot: 'warning', detail: [{ text, tone: 'warning' }] })
  }
  const updated = toEpochMs(run.EndedUtc) ?? toEpochMs(run.RecordUpdatedUtc)
  const when = relativeTime(updated, now)
  if (run.State !== 'ended') return row(`${run.LineSlug} · 紀錄無法讀取`, { right: when, dot: 'error', tone: 'error' })
  const detail: DetailSegment[] = [{ text: dispatchResultText(run.Result, run.FailureReason, run.RejectionKind), tone: resultTone(run.Result) }]
  const took = durationText(run.DurationSeconds)
  if (took) detail.push({ text: ` · 耗時 ${took}`, tone: 'normal' })
  return row(name, { tag: account, right: when, dot: dispatchResultTone(run.Result), detail, tone: updated !== null && updated < now.getTime() - DIM_AFTER_MS ? 'dim' : 'normal' })
}
export function dispatchDetailText(dispatch: Dispatch | null, waiting: WaitingDiagnostic[] = []): string | null {
  const runs = dispatch?.runs ?? []
  const error = dispatch?.error ?? null
  if (!runs.length && error === null && !waiting.length) return null
  return JSON.stringify({ runs, error, errorDetail: dispatch?.errorDetail ?? null, waiting }, null, 2)
}
export function isAntigravityAccount(account: DispatchAccount): boolean { return account.Platform === 'antigravity' }
export function findDispatchAccount(dispatch: Dispatch | null, name: string): DispatchAccount | undefined {
  return dispatch?.accounts.find(account => !isAntigravityAccount(account) && account.Name.toLowerCase() === name.toLowerCase())
}

export const DISPATCH_PAGE_SIZE = 10
export type EndedGroupKind = 'success' | 'failed' | 'rejected' | 'invalid'
export type EndedGroup = { key: string; lineSlug: string; taskType: string | null; kind: EndedGroupKind; count: number; latestMs: number | null; latest: DispatchHistoryItem; averageSeconds: number | null }
// 已結束紀錄的時間欄位：EndedUtc 缺值（invalid 紀錄）時回退 RecordUpdatedUtc，與腳本排序鍵一致。
export function endedTimeMs(item: { EndedUtc?: string | null; RecordUpdatedUtc?: string | null }): number | null {
  return toEpochMs(item.EndedUtc) ?? toEpochMs(item.RecordUpdatedUtc)
}
export function endedSource(dispatch: Dispatch | null): DispatchHistoryItem[] {
  if (dispatch === null) return []
  const isClosed = (item: { State: string }) => item.State === 'ended' || item.State === 'invalid'
  if (dispatch.history && dispatch.history.length) return dispatch.history.filter(isClosed)
  return dispatch.runs.filter(isClosed)
}
// 未知的已結束結果（Result 缺值或不是 success、failed、rejected）一律歸為失敗，使它出現在「僅失敗」。
export function endedKind(item: DispatchHistoryItem): EndedGroupKind {
  return item.State === 'invalid' ? 'invalid' : item.Result === 'success' ? 'success' : item.Result === 'rejected' ? 'rejected' : 'failed'
}
export function mergeEndedRuns(items: DispatchHistoryItem[]): EndedGroup[] {
  const groups = new Map<string, EndedGroup & { seconds: number[] }>()
  for (const item of items) {
    const kind = endedKind(item)
    const taskType = item.TaskType ?? null
    const key = kind === 'success' ? `success|${item.LineSlug}|${taskType ?? ''}` : kind === 'rejected' ? `rejected|${item.LineSlug}|${taskType ?? ''}|${item.RejectionKind || ''}` : `${kind}|${item.RunKey}`
    const ms = endedTimeMs(item)
    const group = groups.get(key)
    if (!group) {
      groups.set(key, { key, lineSlug: item.LineSlug, taskType, kind, count: 1, latestMs: ms, latest: item, averageSeconds: null, seconds: typeof item.DurationSeconds === 'number' ? [item.DurationSeconds] : [] })
      continue
    }
    group.count += 1
    if (typeof item.DurationSeconds === 'number') group.seconds.push(item.DurationSeconds)
    if (ms !== null && (group.latestMs === null || ms > group.latestMs)) { group.latestMs = ms; group.latest = item }
  }
  return [...groups.values()]
    .map(({ seconds, ...group }) => ({ ...group, averageSeconds: seconds.length ? seconds.reduce((sum, value) => sum + value, 0) / seconds.length : null }))
    .sort((a, b) => (b.latestMs ?? -Infinity) - (a.latestMs ?? -Infinity))
}
// 執行者短標籤；Codex 的帳號名稱另放在副標（executorAccount）。
export function executorTag(item: { ExecutorPlatform?: string | null }): string {
  return item.ExecutorPlatform === 'codex' ? 'Codex' : item.ExecutorPlatform === 'antigravity' ? 'Antigravity' : item.ExecutorPlatform === 'claude' ? 'Claude' : ''
}
export function executorAccount(item: { ExecutorPlatform?: string | null; Account?: string | null }): string {
  return item.ExecutorPlatform === 'codex' && item.Account ? item.Account : ''
}
const SEPARATOR: DetailSegment = { text: ' · ', tone: 'normal' }
function endedItem(group: EndedGroup, now: Date): EndedItem {
  const label = dispatchTaskLabel({ TaskType: group.taskType })
  const when = relativeTime(group.latestMs, now)
  const tag = executorTag(group.latest)
  const account = executorAccount(group.latest)
  const rowTone = group.latestMs !== null && group.latestMs < now.getTime() - DIM_AFTER_MS ? 'dim' : 'normal'
  const name = `${group.lineSlug} · ${label}`
  // 副標：帳號名稱（灰字）後接結果片段；結果片段的色調決定圓點以外的文字色。
  const detailOf = (segments: DetailSegment[]): DetailSegment[] => account ? [{ text: account, tone: 'normal' }, SEPARATOR, ...segments] : segments
  if (group.kind === 'invalid') return { row: row(name, { tag, right: when, dot: 'error', detail: detailOf([{ text: '紀錄無法讀取', tone: 'error' }]), tone: rowTone }), abnormal: true, runCount: group.count }
  if (group.kind === 'success') {
    const took = durationText(group.averageSeconds)
    const text = group.count > 1 ? `完成 ${group.count} 次${took ? ` · 平均耗時 ${took}` : ''}` : `完成${took ? ` · 耗時 ${took}` : ''}`
    return { row: row(name, { tag, right: group.count > 1 && when ? `最近 ${when}` : when, dot: 'inactive', detail: detailOf([{ text, tone: 'normal' }]), tone: rowTone }), abnormal: false, runCount: group.count }
  }
  const latest = group.latest
  if (group.kind === 'rejected') {
    const reason = rejectionLabel(latest.RejectionKind || latest.FailureReason)
    const text = group.count > 1 ? `被拒絕 ${group.count} 次（${reason}）` : dispatchResultText(latest.Result, latest.FailureReason, latest.RejectionKind)
    return { row: row(name, { tag, right: group.count > 1 && when ? `最近 ${when}` : when, dot: 'warning', detail: detailOf([{ text, tone: 'warning' }]), tone: rowTone }), abnormal: false, runCount: group.count }
  }
  return { row: row(name, { tag, right: when, dot: 'error', detail: detailOf([{ text: dispatchResultText(latest.Result, latest.FailureReason, latest.RejectionKind), tone: 'error' }]), tone: rowTone }), abnormal: true, runCount: group.count }
}
const ENDED_UNAVAILABLE = '狀態腳本沒有提供派工資料，請更新腳本後重新整理'
const ENDED_ERROR = '派工紀錄無法彙整，請按「重新整理」再試一次'
export function endedView(dispatch: Dispatch | null, now: Date): EndedDispatchView {
  if (dispatch === null) return { items: [], totalRuns: 0, abnormalRuns: 0, note: null, errorMessage: ENDED_UNAVAILABLE }
  if (dispatch.error !== null) return { items: [], totalRuns: 0, abnormalRuns: 0, note: null, errorMessage: ENDED_ERROR }
  const source = endedSource(dispatch)
  const items = mergeEndedRuns(source).map(group => endedItem(group, now))
  // totalCount 含開啟中與其他無法歸入已結束的紀錄，扣除開啟中後仍大於已列出筆數時才提示。
  const open = dispatch.runs.filter(run => run.State !== 'ended' && run.State !== 'invalid').length
  const total = dispatch.totalCount - open
  return {
    items,
    totalRuns: items.reduce((sum, item) => sum + item.runCount, 0),
    abnormalRuns: items.filter(item => item.abnormal).reduce((sum, item) => sum + item.runCount, 0),
    note: total > source.length ? `僅列出最近 ${source.length} 筆（共 ${total} 筆紀錄）` : null,
    errorMessage: null
  }
}
export type EndedFilter = 'all' | 'abnormal'
export function pageEnded(view: EndedDispatchView, filter: EndedFilter, page: number): { items: EndedItem[]; page: number; pageCount: number; rowCount: number; runCount: number } {
  const filtered = filter === 'abnormal' ? view.items.filter(item => item.abnormal) : view.items
  const pageCount = Math.max(1, Math.ceil(filtered.length / DISPATCH_PAGE_SIZE))
  const current = Math.min(pageCount, Math.max(1, Number.isFinite(page) ? Math.floor(page) : 1))
  return { items: filtered.slice((current - 1) * DISPATCH_PAGE_SIZE, current * DISPATCH_PAGE_SIZE), page: current, pageCount, rowCount: filtered.length, runCount: filtered.reduce((sum, item) => sum + item.runCount, 0) }
}
type LineRun = DispatchRun | DispatchHistoryItem
export function runActivityMs(run: { StartedUtc?: string | null; EndedUtc?: string | null; LastEventUtc?: string | null; RecordUpdatedUtc?: string | null }): number | null {
  const values = [run.StartedUtc, run.EndedUtc, run.LastEventUtc, run.RecordUpdatedUtc].map(toEpochMs).filter((value): value is number => value !== null)
  return values.length ? Math.max(...values) : null
}
export function isOpenState(state: string): boolean { return state === 'running' || state === 'overdue' || state === 'pending' }
// 該線 runs 與 history 的全部紀錄（同一 RunKey 以 runs 為準）。
export function lineRuns(slug: string, dispatch: Dispatch | null): LineRun[] {
  if (dispatch === null) return []
  const runs = dispatch.runs.filter(run => run.LineSlug === slug)
  const keys = new Set(runs.map(run => run.RunKey))
  return [...runs, ...(dispatch.history ?? []).filter(item => item.LineSlug === slug && !keys.has(item.RunKey))]
}
export function lineHasOpenDispatch(slug: string, dispatch: Dispatch | null): boolean {
  return (dispatch?.runs ?? []).some(run => run.LineSlug === slug && isOpenState(run.State))
}
export function lineHasOpenReview(slug: string, dispatch: Dispatch | null): boolean {
  return (dispatch?.runs ?? []).some(run => run.LineSlug === slug && isOpenState(run.State) && run.TaskType === 'review')
}
// 該線活動時間最新的一筆派工紀錄（含開啟中與已結束）。
export function latestLineRun(slug: string, dispatch: Dispatch | null): LineRun | null {
  let best: LineRun | null = null
  let bestMs = -Infinity
  for (const run of lineRuns(slug, dispatch)) {
    const ms = runActivityMs(run) ?? -Infinity
    if (best === null || ms > bestMs) { best = run; bestMs = ms }
  }
  return best
}
// 工作線列的派工徽章，依優先序取一個：待判定、逾時、派工中、近期失敗或被拒絕的結果；成功不顯示。
export function lineDispatchBadge(slug: string, dispatch: Dispatch | null, now: Date): BoardBadge | null {
  if (dispatch === null) return null
  const open = dispatch.runs.filter(run => run.LineSlug === slug)
  const newest = (runs: DispatchRun[]) => [...runs].sort((a, b) => (toEpochMs(b.StartedUtc) ?? -Infinity) - (toEpochMs(a.StartedUtc) ?? -Infinity))[0]
  const pending = open.filter(run => run.State === 'pending')
  if (pending.length) return { text: '待判定', tone: 'warning' }
  const overdue = open.filter(run => run.State === 'overdue')
  if (overdue.length) return { text: `逾時 · ${dispatchTaskLabel(newest(overdue))}`, tone: 'error' }
  const running = open.filter(run => run.State === 'running')
  if (running.length) return { text: `派工中 · ${dispatchTaskLabel(newest(running))}`, tone: 'success' }
  const ended = lineRuns(slug, dispatch).filter(run => run.State === 'ended')
  let latest: LineRun | null = null
  let latestMs = -Infinity
  for (const run of ended) {
    const ms = endedTimeMs(run)
    if (ms !== null && ms > latestMs) { latest = run; latestMs = ms }
  }
  if (latest === null || now.getTime() - latestMs > STALE_MS) return null
  const label = dispatchTaskLabel(latest)
  const kind = endedKind(latest)
  // 成功的結果不需要使用者介入，不顯示徽章；只列近期的被拒絕與失敗。
  return kind === 'success' ? null : kind === 'rejected' ? { text: `${label}被拒絕`, tone: 'warning' } : { text: `${label}失敗`, tone: 'error' }
}
