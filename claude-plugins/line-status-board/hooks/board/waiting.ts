import { DIM_AFTER_MS, REFRESH_MS, STORE_ID, clip, isRecord, relativeTime, toEpochMs } from './common'
import type { Session } from './sessions'

export const WAITING_PREFIX = 'waiting:'
// 等待標示最多保留 24 小時，與淡化舊資料的門檻相同；超過即視為失效並由讀取端刪除。
export const WAITING_MAX_AGE_MS = DIM_AFTER_MS
// 寫入時間晚於讀取時間超過一個更新週期，視為時鐘不一致而不採信。
export const WAITING_FUTURE_TOLERANCE_MS = REFRESH_MS
export const WAITING_TOOL_NAMES = ['Bash', 'PowerShell', 'Write', 'Edit', 'NotebookEdit', 'Read', 'Glob', 'Grep', 'WebFetch', 'WebSearch', 'Agent', 'Skill']
export type WaitingKind = 'permission' | 'question' | 'plan'
export type WaitingEntry = { key: string; sessionId: string; callId: string; kind: WaitingKind; tool: string | null; at: number }
export function waitingSessionPrefix(sessionId: string): string { return `${WAITING_PREFIX}${sessionId}:` }
export function waitingKey(sessionId: string, callId: string): string | null {
  return STORE_ID.test(sessionId) && STORE_ID.test(callId) ? waitingSessionPrefix(sessionId) + callId : null
}
export function parseWaiting(key: string, value: unknown): WaitingEntry | null {
  if (!key.startsWith(WAITING_PREFIX) || !isRecord(value)) return null
  const rest = key.slice(WAITING_PREFIX.length)
  const separator = rest.indexOf(':')
  if (separator < 1) return null
  const sessionId = rest.slice(0, separator)
  const callId = rest.slice(separator + 1)
  if (!STORE_ID.test(sessionId) || !STORE_ID.test(callId)) return null
  if (value.kind !== 'permission' && value.kind !== 'question' && value.kind !== 'plan') return null
  if (typeof value.at !== 'number' || !Number.isFinite(value.at) || value.at <= 0 || value.at > MAX_DATE_MS) return null
  return { key, sessionId, callId, kind: value.kind, tool: typeof value.tool === 'string' && WAITING_TOOL_NAMES.includes(value.tool) ? value.tool : null, at: value.at }
}
export function waitingText(entry: WaitingEntry): string {
  return entry.kind === 'question' ? '等你回答' : entry.kind === 'plan' ? '等你核准計畫' : `等你同意${entry.tool ? `：${entry.tool}` : ''}`
}
export function waitingKindForTool(tool: string): WaitingKind | null { return tool === 'ExitPlanMode' ? 'plan' : tool === 'AskUserQuestion' ? 'question' : null }
// Date 可表示的最大毫秒數；超過時無法轉成時間字串。
const MAX_DATE_MS = 8.64e15
export function isWaitingExpired(entry: WaitingEntry, nowMs: number): boolean {
  return nowMs - entry.at > WAITING_MAX_AGE_MS
}
// 外掛取不到「使用者已同意權限」的訊號。超過這段時間後，無法分辨是仍在等待，還是已同意而工具仍在執行，因此改為只陳述曾有請求。
export const PERMISSION_ACTIVE_MS = 5 * 60 * 1000
// 寫入時間與 lastActivityAt 由不同行程取得，同回合的其他工具結果也可能稍後寫入；一個更新週期內的活動視為同一次請求的前後。
export const ACTIVITY_TOLERANCE_MS = REFRESH_MS
export type WaitingState = 'active' | 'stale' | 'hidden'
export type WaitingReason = 'ok' | 'stale-permission' | 'archived' | 'no-activity-time' | 'activity-after' | 'future' | 'expired' | 'not-running' | 'not-listed'
export type WaitingVerdict = { state: WaitingState; reason: WaitingReason }
const PRUNE_REASONS: WaitingReason[] = ['archived', 'activity-after', 'expired', 'not-running']
// 顯示與否只看寫入時間、Session 是否在清單內且未封存、寫入後有沒有新活動。isRunning 的語意未經驗證，只用來提早移除已超過 PERMISSION_ACTIVE_MS 的權限請求。
export function waitingVerdict(session: Session | undefined, entry: WaitingEntry, nowMs: number): WaitingVerdict {
  if (!session) return { state: 'hidden', reason: 'not-listed' }
  if (session.isArchived === true) return { state: 'hidden', reason: 'archived' }
  if (entry.at - nowMs > WAITING_FUTURE_TOLERANCE_MS) return { state: 'hidden', reason: 'future' }
  if (isWaitingExpired(entry, nowMs)) return { state: 'hidden', reason: 'expired' }
  const activity = toEpochMs(session.lastActivityAt)
  if (activity === null) return { state: 'hidden', reason: 'no-activity-time' }
  if (activity > entry.at + ACTIVITY_TOLERANCE_MS) return { state: 'hidden', reason: 'activity-after' }
  if (entry.kind === 'permission' && nowMs - entry.at > PERMISSION_ACTIVE_MS) {
    return session.isRunning === false ? { state: 'hidden', reason: 'not-running' } : { state: 'stale', reason: 'stale-permission' }
  }
  return { state: 'active', reason: 'ok' }
}
export type WaitingItem = { session: Session; entry: WaitingEntry; state: 'active' | 'stale' }
export function scopedWaiting(sessions: Session[], waiting: WaitingEntry[], nowMs: number): WaitingItem[] {
  const result: WaitingItem[] = []
  for (const session of sessions) {
    if (!session.sessionId) continue
    const judged = waiting.filter(item => item.sessionId === session.sessionId).map(entry => ({ entry, state: waitingVerdict(session, entry, nowMs).state })).sort((a, b) => a.entry.at - b.entry.at)
    const pick = judged.find(item => item.state === 'active') ?? judged.find(item => item.state === 'stale')
    if (pick && pick.state !== 'hidden') result.push({ session, entry: pick.entry, state: pick.state })
  }
  return result.sort((a, b) => a.entry.at - b.entry.at)
}
export function staleWaitingText(entry: WaitingEntry, now: Date): string {
  const when = relativeTime(entry.at, now)
  return `同意請求 ${when}${entry.tool ? `：${entry.tool}` : ''}`
}
// 讀取端可刪除的鍵：該 Session 已封存、寫入後已有新活動、逾時、權限請求超過 PERMISSION_ACTIVE_MS 且已不在執行中。不在 Session 清單內的鍵不刪除，清單可能不完整，留到逾時由讀取時移除。自己的鍵交給寫入端處理。
export function prunableWaitingKeys(waiting: WaitingEntry[], sessions: Session[], selfId: string | null, nowMs: number): string[] {
  const byId = new Map(sessions.filter(session => typeof session.sessionId === 'string').map(session => [session.sessionId as string, session]))
  return waiting.filter(entry => {
    if (entry.sessionId === selfId) return false
    const session = byId.get(entry.sessionId)
    if (!session) return false
    return PRUNE_REASONS.includes(waitingVerdict(session, entry, nowMs).reason)
  }).map(entry => entry.key)
}
export type WaitingDiagnostic = { sessionId: string; title: string | null; kind: WaitingKind; tool: string | null; writtenAt: string; ageSeconds: number; state: WaitingState; reason: WaitingReason; isRunning: unknown; lastActivityAt: unknown }
export function waitingDiagnostics(waiting: WaitingEntry[], sessions: Session[], nowMs: number): WaitingDiagnostic[] {
  const byId = new Map(sessions.filter(session => typeof session.sessionId === 'string').map(session => [session.sessionId as string, session]))
  return [...waiting].sort((a, b) => a.at - b.at).map(entry => {
    const session = byId.get(entry.sessionId)
    const verdict = waitingVerdict(session, entry, nowMs)
    return { sessionId: entry.sessionId, title: session?.title || session?.name || null, kind: entry.kind, tool: entry.tool, writtenAt: new Date(entry.at).toISOString(), ageSeconds: Math.round((nowMs - entry.at) / 1000), state: verdict.state, reason: verdict.reason, isRunning: session ? session.isRunning ?? null : null, lastActivityAt: session ? session.lastActivityAt ?? null : null }
  })
}
export function newWaiting(previous: ReadonlySet<string> | null, current: { session: Session; entry: WaitingEntry; state?: 'active' | 'stale' }[]): { next: Set<string>; added: { title: string; text: string }[] } {
  const next = new Set<string>()
  const added: { title: string; text: string }[] = []
  for (const item of current) {
    if (item.state === 'stale') continue
    const signature = `${item.entry.key}@${item.entry.at}`
    next.add(signature)
    if (previous !== null && !previous.has(signature)) added.push({ title: item.session.title || item.session.name || item.entry.sessionId, text: waitingText(item.entry) })
  }
  return { next, added }
}
export function waitingToastText(added: { title: string; text: string }[]): string {
  if (added.length === 1) return `「${clip(added[0].title, 30)}」${added[0].text}`
  return `${added.length} 個 Session 在等你：${added.slice(0, 3).map(item => clip(item.title, 30)).join('、')}${added.length > 3 ? '…' : ''}`
}
export type PendingCall = { tool: string; asked: boolean; marked: boolean }
// PermissionRequest 不帶工具呼叫識別，依工具名稱對應到進行中且尚未標示的呼叫，tool.check 已判為需要詢問者優先。
// 同一優先層有兩筆以上而無法分辨時不對應，寧可不顯示這次等待，也不寫到錯的呼叫上。
export function pickPermissionCall(calls: ReadonlyMap<string, PendingCall>, tool: string): string | null {
  if (waitingKindForTool(tool) !== null) return null
  const asked: string[] = []
  const others: string[] = []
  for (const [id, call] of calls) {
    if (call.tool !== tool || call.marked) continue
    if (call.asked) asked.push(id)
    else others.push(id)
  }
  if (asked.length) return asked.length === 1 ? asked[0] : null
  return others.length === 1 ? others[0] : null
}
