export type DetailSegment = { text: string; tone: 'normal' | 'warning' | 'error' }
export type DotTone = 'success' | 'warning' | 'error' | 'inactive'
export type BoardBar = { percent: number | null; tone: DotTone; window?: string }
export type BoardLogin = { account: string; command: string | null }
export type IconId = 'sessions' | 'dispatch' | 'quota' | 'lines' | 'workRoots' | 'attention'
export type DispatchView = { filter: 'all' | 'abnormal'; page: number }
export type BoardBadge = { text: string; tone: DotTone }
export type BoardRow = { name: string; tag: string; right: string; rightShrink: boolean; dot: DotTone; detail: DetailSegment[] | null; bar: BoardBar | null; tone: 'normal' | 'error' | 'dim'; isCurrent: boolean; link: string | null; login: BoardLogin | null; extra?: DetailSegment[] | null; badge?: BoardBadge | null; icon?: IconId; wrap?: boolean; rightTone?: 'warning' | 'error' }
export type QuotaStatus = { at: number | null; isQuerying: boolean }
// 主畫面可收合的區塊。
export type SectionId = 'running' | 'lines' | 'stalledLines' | 'executors'
// 以子畫面呈現的查閱清單。
export type SubviewId = 'quota' | 'dispatchHistory' | 'closedLines' | 'workRoots'
export type BoardListId = SectionId | 'quotaAccounts' | 'closedLines' | 'workRoots'
// 列的 key 前綴與預設圖示的來源。
export type RowGroupId = BoardListId | 'endedDispatch'
export type PaneView = { id: 'overview' | SubviewId }
export type SectionState = Partial<Record<SectionId, boolean>>
export type BoardSection = { rows: BoardRow[]; total: number; errorMessage: string | null; warning?: string; note?: string; active?: number }
export type EndedItem = { row: BoardRow; abnormal: boolean; runCount: number }
export type EndedDispatchView = { items: EndedItem[]; totalRuns: number; abnormalRuns: number; note: string | null; errorMessage?: string | null }
export type ExecutorSummary = { usable: number; total: number; codexAllDown: boolean; recoveryMs: number | null }
export type BoardSummary = { attention: number; attentionTone: 'warning' | 'error' | null; runningSessions: number; runningDispatches: number; executors: ExecutorSummary | null; cacheHitPercent: number | null }
export type BoardAttentionItem = {
  id: string
  category: 'Session' | '派工' | '帳號' | '權限' | '目錄'
  tone: 'warning' | 'error'
  title: string
  badge: string
  when: string
  detail: string
  link: string | null
  login: BoardLogin | null
}
export type Board = {
  summary: BoardSummary
  attention: BoardAttentionItem[]
  sections: Record<BoardListId, BoardSection>
  ended: EndedDispatchView
  currentLabel: string | null
  scannedRoots: string[]
  waitingCount: number
  dispatchDetail: string | null
  errorMessage: string | null
}
export type CleanupItem = {
  id: string
  kind: 'worktree' | 'lineArtifacts' | 'backup'
  root: string
  path: string
  name: string
  lineSlug: string | null
  category: string | null
  status: 'cleanable' | 'needs-review' | 'protected'
  reasons: string[]
  sizeBytes: number
  fileCount: number
  protectedFileCount: number
  trackedChangeCount?: number | null
  untrackedCount?: number | null
}
export type CleanupPlan = {
  schema: 'ai-agents.work-overview-cleanup.v1'
  mode: 'list' | 'delete'
  generatedAtUtc: string
  planId: string
  sessionsKnown: boolean
  items: CleanupItem[]
  totals: { cleanableCount: number; cleanableBytes: number; needsReviewCount: number; protectedCount: number }
  warnings: string[]
  result: { deleted: { id: string; bytes: number }[]; failed: { id: string; reason: string }[]; freedBytes: number } | null
}
export type CleanupView = { phase: 'idle' | 'listing' | 'listed' | 'deleting' | 'done' | 'error'; plan: CleanupPlan | null; message: string | null }

declare module 'claude-code' {
  interface PluginState {
    'line-status-board': {
      snapshot: Shaped<Board | null>
      collapsed: Shaped<SectionState | null>
      dispatchView: Shaped<DispatchView>
      view: Shaped<PaneView>
      quotaState: Shaped<QuotaStatus>
      loginShown: Shaped<string[]>
      cleanup: Shaped<CleanupView>
      cleanupClosedPending: Shaped<string[]>
      cleanupClosedApplied: Shaped<string[]>
      refreshedAt: string | null
      isRefreshing: boolean
    }
  }
}
