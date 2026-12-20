import type { AgyUsageState, Quota } from './board/quota'
import type { Session } from './board/sessions'
import type { PendingCall } from './board/waiting'

// 外掛行程內的可變狀態，只存在於記憶體，不寫入 store。atom 與動作函式在 register.tsx，畫面在 view.tsx。
export type BoardRuntime = {
  isBusy: boolean
  pendingCwd: string | null
  lastRunning: Map<string, boolean> | null
  quotaSignature: string | null | undefined
  // 最近一次額度查詢的結果與時間；沒有查詢額度的更新沿用它。
  lastQuota: { quota: Quota[]; at: number; agyUsage: AgyUsageState } | null
  // 距離上一次額度查詢經過的 60 秒計時次數；只由計時器累加，含額度的執行開始時歸零。
  quotaTicks: number
  pendingQuota: boolean
  quotaRunning: boolean
  cleanupBusy: boolean
  selfId: string | null
  // 上一次成功取得的自己的 Session。get_session 還沒回應時先用它發佈，不讓整個面板等。
  lastSelf: Session | null
  refreshSeq: number
  pendingCalls: Map<string, PendingCall>
  writtenKeys: Set<string>
  sessionStartedAt: number
  lastWaiting: Set<string> | null
  // 距離上一次 Session 用量查詢經過的 60 秒計時次數；只由計時器累加，查詢時歸零。
  usageTicks: number
  // 各 Session 最近一次的快取命中率與 transcript 最後寫入時間，只存在於記憶體，不寫入跨 Session 共用的 store。
  usageBySession: Map<string, { percent: number | null; lastWriteTimeUtc: string | null }>
}

export const runtime: BoardRuntime = {
  isBusy: false,
  pendingCwd: null,
  lastRunning: null,
  quotaSignature: undefined,
  lastQuota: null,
  quotaTicks: 0,
  pendingQuota: false,
  quotaRunning: false,
  cleanupBusy: false,
  selfId: null,
  lastSelf: null,
  refreshSeq: 0,
  pendingCalls: new Map<string, PendingCall>(),
  writtenKeys: new Set<string>(),
  sessionStartedAt: 0,
  lastWaiting: null,
  usageTicks: 0,
  usageBySession: new Map<string, { percent: number | null; lastWriteTimeUtc: string | null }>()
}

/** session.start 開始時重設：記下啟動時間並清掉上一次取得的自己的 Session。 */
export function resetSessionStart(now: number): void {
  runtime.sessionStartedAt = now
  runtime.lastSelf = null
}

/** session.start 開啟面板之後重設額度相關狀態。 */
export function resetQuotaRuntime(): void {
  runtime.lastQuota = null
  runtime.quotaTicks = 0
  runtime.pendingQuota = false
  runtime.quotaRunning = false
}
