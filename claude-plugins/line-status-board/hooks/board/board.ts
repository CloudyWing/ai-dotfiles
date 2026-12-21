import type { Board, BoardRow, BoardSection, BoardSummary, DotTone, IconId, RowGroupId, SectionId, SectionState, SubviewId } from '../../types'
import { ICON_SIZE, TONE_HEX, clockText, displayWidth, leafName, normalizePath, relativeTime, row, toEpochMs } from './common'
import type { Result } from './common'
import { buildAttention } from './attention'
import { dispatchDetailText, dispatchRow, endedView, isOpenState, latestLineRun, lineDispatchBadge, lineHasOpenReview } from './dispatch'
import { STAGE_LABELS, classifyLines, isLanded, lineOwnerRoots, lineStage, lineTone, mapSessionToLine, mergeLines } from './lines'
import type { LandedContext, MergedLine } from './lines'
import { executorRows, executorSummary, quotaAccountRows } from './quota'
import type { Document } from './script'
import { dispatchTokenSegment, parseDispatchTokens } from './usage'
import { SESSION_LIMIT, SESSION_RECENT_MS, filterSessions, scopedSessions, sessionDisplayName, sessionLink, sessionTone, sortSessionsByActivity, withSelfSession } from './sessions'
import type { Session } from './sessions'
import { scopedWaiting, staleWaitingText, waitingDiagnostics, waitingText } from './waiting'
import type { WaitingEntry } from './waiting'
import { branchText, branchTone, currentLabel, orderWorkRoots, rootDetail, rootTone } from './workroots'
import type { CurrentRepo } from './workroots'

export const DIVIDER_MODE: 'svg' | 'text' = 'svg'
const ICON_PATHS: Record<IconId, string> = {
  sessions: '<path d="M3 2h8a1.5 1.5 0 0 1 1.5 1.5V8A1.5 1.5 0 0 1 11 9.5H7L4.5 12V9.5H3A1.5 1.5 0 0 1 1.5 8V3.5A1.5 1.5 0 0 1 3 2z"/>',
  dispatch: '<path d="M1.5 6.5l11-4.5-4 10.5-2-4.5z"/><path d="M6.5 8l6-6"/>',
  quota: '<path d="M2 10a5 5 0 0 1 10 0"/><path d="M7 10l2.5-3.5"/><circle cx="7" cy="10" r="0.8"/>',
  lines: '<circle cx="4" cy="3.5" r="1.5"/><circle cx="4" cy="10.5" r="1.5"/><circle cx="10" cy="5.5" r="1.5"/><path d="M4 5v4M10 7c0 2.2-2 2.8-5 2.9"/>',
  workRoots: '<path d="M1.5 3.5a1 1 0 0 1 1-1h3L7 4h4.5a1 1 0 0 1 1 1v6a1 1 0 0 1-1 1h-9a1 1 0 0 1-1-1z"/>',
  attention: '<path d="M7 1.8l5.5 10.2H1.5z"/><path d="M7 5.5v3"/><circle cx="7" cy="10.2" r="0.6"/>'
}
export const ICON_ALT: Record<IconId, string> = { sessions: 'Session 圖示', dispatch: '派工圖示', quota: '額度圖示', lines: '工作線圖示', workRoots: '工作目錄圖示', attention: '需要你處理圖示' }
// 描邊色預設為 inactive；只有 attention 圖示依 tone 取色。
export function iconSvg(id: IconId, tone: DotTone = 'inactive'): string {
  const stroke = id === 'attention' ? TONE_HEX[tone] : TONE_HEX.inactive
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${ICON_SIZE}" height="${ICON_SIZE}" viewBox="0 0 ${ICON_SIZE} ${ICON_SIZE}" fill="none" stroke="${stroke}" stroke-width="1.2" stroke-linecap="round" stroke-linejoin="round">${ICON_PATHS[id]}</svg>`
}
// 區塊標題的計數文字：兩數相同只顯示「N 單位」，不同時為「顯示 N 單位，共 M 單位」。
export function countText(unit: string, shown: number, total: number): string {
  return shown === total ? `${total} ${unit}` : `顯示 ${shown} ${unit}，共 ${total} ${unit}`
}
export const DIVIDER_SVG = '<svg xmlns="http://www.w3.org/2000/svg" width="1000" height="1" viewBox="0 0 1000 1" preserveAspectRatio="none"><rect width="1000" height="1" fill="#80808059"/></svg>'
// 預設展開的區塊之間的淡分隔線，與區塊群組之間的主分隔線區分層級。
export const LIGHT_DIVIDER_SVG = '<svg xmlns="http://www.w3.org/2000/svg" width="1000" height="1" viewBox="0 0 1000 1" preserveAspectRatio="none"><rect width="1000" height="1" fill="#80808026"/></svg>'
export function dividerText(columns: number | undefined): string { return '─'.repeat(Math.min(200, Math.max(10, Math.floor(columns ?? 40)))) }
// 主畫面區塊由上而下的順序。
export const SECTION_IDS: SectionId[] = ['executors', 'running', 'lines', 'stalledLines']
export const SECTION_ORDER: SectionId[] = SECTION_IDS
export const SECTION_KEY = 'section-state'
export const SECTION_DEFAULT_COLLAPSED: Record<SectionId, boolean> = { running: false, lines: false, stalledLines: false, executors: false }
export const SECTION_TITLES: Record<SectionId, string> = { running: 'Session 與派工', lines: '進行中的工作線', stalledLines: '停擺的線', executors: '執行者狀態' }
export const SECTION_UNITS: Record<SectionId, string> = { running: '項', lines: '條', stalledLines: '條', executors: '個' }
// 主畫面導覽列依序列出的子畫面；額度子畫面由執行者狀態區標題旁的「查看額度」進入。
export const SUBVIEW_NAV_IDS: Exclude<SubviewId, 'quota'>[] = ['dispatchHistory', 'closedLines', 'workRoots']
export const SUBVIEW_TITLES: Record<SubviewId, string> = { quota: '執行者額度', dispatchHistory: '派工歷史', closedLines: '已結束的線', workRoots: '工作目錄' }
export const SUBVIEW_UNITS: Record<SubviewId, string> = { quota: '個', dispatchHistory: '筆', closedLines: '條', workRoots: '個' }
export const SUBVIEW_ICONS: Record<Exclude<SubviewId, 'quota'>, IconId> = { dispatchHistory: 'dispatch', closedLines: 'lines', workRoots: 'workRoots' }
// 導覽列按鈕標題後的計數與箭頭；數量未知（區塊讀取失敗）時只留箭頭。
export function subviewCountSuffix(id: SubviewId, count: number | null): string {
  return count === null ? ' ›' : ` ${count} ${SUBVIEW_UNITS[id]} ›`
}
export const ATTENTION_TITLE = '需要你處理'
// 面板欄數低於此值時，三格摘要條省略說明列（窄版三欄寬度不足）；初值待實機調整。
export const KPI_CAPTION_MIN_COLUMNS = 36
// 頁尾單列所需的欄數：最後更新（含更新中）、三個按鈕的標籤寬度、每顆按鈕的左右內距與邊框、元素之間的間距。
// 面板欄數低於此值時，頁尾改為兩列（第一列最後更新，第二列按鈕）。以最寬的情況估算，使更新中的切換不改變版面。
export const FOOTER_BUTTON_CHROME_COLUMNS = 4
export const FOOTER_STACK_BELOW_COLUMNS = displayWidth('最後更新 00:00:00 更新中…') + ['複製派工診斷', '清理…', '重新整理'].reduce((sum, label) => sum + displayWidth(label) + FOOTER_BUTTON_CHROME_COLUMNS, 0) + 3
// 各區塊的預設圖示；列自帶 icon 時以列為準。
export const SECTION_ICONS: Record<RowGroupId, IconId> = { running: 'sessions', lines: 'lines', stalledLines: 'lines', executors: 'quota', quotaAccounts: 'quota', endedDispatch: 'dispatch', closedLines: 'lines', workRoots: 'workRoots' }
export const QUOTA_PENDING_TEXT = '尚未取得額度資料，稍後自動查詢。'
export const CLOSED_LINES_NOTE = '超過 30 天沒有活動的線不列出'
export function normalizeSectionState(value: unknown): SectionState {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return {}
  const record = value as Record<string, unknown>
  const result: SectionState = {}
  for (const id of SECTION_IDS) if (typeof record[id] === 'boolean') result[id] = record[id] as boolean
  return result
}
export function isCollapsed(state: SectionState | null | undefined, id: SectionId): boolean {
  return state?.[id] ?? SECTION_DEFAULT_COLLAPSED[id]
}
// 只寫入被點擊區塊的明確布林值，使「從未設定」與「使用者明確展開」可區分。
export function toggleSection(state: SectionState | null | undefined, id: SectionId): SectionState {
  return { ...normalizeSectionState(state), [id]: !isCollapsed(state, id) }
}
export type SectionCounts = { shown: number; total: number; active?: number }
// 標題拆成名稱段與後綴段（計數與箭頭）：名稱以一般色顯示，後綴為 dimColor。
// Session 與派工區帶 active（執行中數）時，計數為「N 執行中 · 共 M 項」；N 為 0 或沒有帶入時沿用 countText。
export function sectionTitleParts(id: SectionId, counts: SectionCounts | null, collapsed: boolean): { name: string; suffix: string } {
  const unit = SECTION_UNITS[id]
  const countPart = !counts ? '' : id === 'running' && (counts.active ?? 0) > 0
    ? (counts.shown === counts.total ? `${counts.active} 執行中 · 共 ${counts.total} ${unit}` : `${counts.active} 執行中 · 顯示 ${counts.shown} ${unit}，共 ${counts.total} ${unit}`)
    : countText(unit, counts.shown, counts.total)
  return { name: SECTION_TITLES[id], suffix: `${countPart ? ' ' + countPart : ''} ${collapsed ? '▸' : '▾'}` }
}
export function sectionTitleText(id: SectionId, counts: SectionCounts | null, collapsed: boolean): string {
  const parts = sectionTitleParts(id, counts, collapsed)
  return parts.name + parts.suffix
}
// tone 為 null 表示一般色（數值不上色）；muted 為真時數值淡化（dimColor）。
export type KpiCell = { label: string; value: string; caption: string; tone: DotTone | null; muted: boolean }
export function kpiText(summary: BoardSummary): { cells: KpiCell[] } {
  const running = summary.runningSessions + summary.runningDispatches
  const executors = summary.executors
  const recovery = executors !== null && executors.recoveryMs !== null ? ` · 恢復 ${clockText(executors.recoveryMs)}` : ''
  const executorCaption = executors === null ? '沒有帳號資料'
    : executors.usable === 0 ? `派工暫停${recovery}`
    : executors.codexAllDown ? `Codex 暫停${recovery}`
    : executors.usable < executors.total ? '部分可用' : '全部可用'
  const executorTone: DotTone | null = executors === null ? null : executors.usable === 0 || executors.codexAllDown ? 'error' : executors.usable < executors.total ? 'warning' : null
  return {
    cells: [
      { label: '待處理', value: String(summary.attention), caption: summary.attention > 0 ? '需你介入' : '沒有待處理', tone: summary.attention > 0 ? (summary.attentionTone === 'error' ? 'error' : 'warning') : null, muted: summary.attention === 0 },
      { label: '執行中', value: String(running), caption: `${summary.runningSessions} Session · ${summary.runningDispatches} 派工`, tone: running > 0 ? 'success' : null, muted: running === 0 },
      { label: '執行者', value: executors === null ? '-' : `${executors.usable} / ${executors.total}`, caption: executorCaption, tone: executorTone, muted: executors === null },
      { label: '快取命中', value: typeof summary.cacheHitPercent === 'number' ? `${summary.cacheHitPercent.toFixed(1)}%` : '無資料', caption: '目前 Session', tone: null, muted: typeof summary.cacheHitPercent !== 'number' }
    ]
  }
}
const emptySection = (errorMessage: string | null = null): BoardSection => ({ rows: [], total: 0, errorMessage })
const sectionOf = (rows: BoardRow[], limit = rows.length): BoardSection => ({ rows: rows.slice(0, limit), total: rows.length, errorMessage: null })
export function errorBoard(message: string, label: string | null = null): Board {
  return {
    summary: { attention: 0, attentionTone: null, runningSessions: 0, runningDispatches: 0, executors: null, cacheHitPercent: null },
    attention: [],
    sections: { running: emptySection(message), lines: emptySection(message), stalledLines: emptySection(message), executors: emptySection(message), quotaAccounts: emptySection(message), closedLines: emptySection(message), workRoots: emptySection(message) },
    ended: { items: [], totalRuns: 0, abnormalRuns: 0, note: null, errorMessage: message },
    currentLabel: label,
    scannedRoots: [],
    waitingCount: 0,
    dispatchDetail: null,
    errorMessage: message
  }
}
export function buildBoard(script: Result<Document>, sessions: Result<Session[]>, now: Date, current: CurrentRepo | null = null, branches: ReadonlySet<string> | null = null, waiting: WaitingEntry[] = [], self: Session | null = null, quotaKnown = true, cacheHitPercent: number | null = null): Board {
  if (!script.ok) return errorBoard(script.error, currentLabel(current))
  const data = script.value
  const nowMs = now.getTime()
  const dispatch = data.dispatch ?? null
  const filtered = sessions.ok ? filterSessions(sessions.value, data.scannedRoots) : []
  const shown = scopedSessions(script, sessions, current, self) ?? []
  // 面板自身的 Session 不在 list_sessions 的結果裡，執行中時另併入。
  const runningSessionList = self !== null && self.isRunning === true ? withSelfSession(filtered, self) : filtered
  const running = new Set(runningSessionList.filter(session => session.isRunning === true).map(session => mapSessionToLine(session, data)).filter((slug): slug is string => slug !== null))
  const waitingItems = sessions.ok ? scopedWaiting(shown, waiting, nowMs) : []
  const activeWaiting = waitingItems.filter(item => item.state === 'active')
  const waitingBySession = new Map(waitingItems.map(item => [item.entry.sessionId, item]))
  const activeIds = new Set(activeWaiting.map(item => item.entry.sessionId))
  const isSelf = (session: Session) => self !== null && self.sessionId !== undefined && session.sessionId === self.sessionId
  const displayTitle = (session: Session) => sessionDisplayName(session.title || session.name || session.sessionId || '-', isSelf(session))
  // 面板所在的 Session 固定排第一列，其後是等你的列，再來是執行中的列，最後是閒置的列。
  const others = shown.filter(session => !isSelf(session) && !(session.sessionId && activeIds.has(session.sessionId)))
  const byActivity = sortSessionsByActivity(others)
  const orderedSessions = [...shown.filter(isSelf), ...activeWaiting.map(item => item.session).filter(session => !isSelf(session)), ...byActivity.filter(session => session.isRunning === true), ...byActivity.filter(session => session.isRunning !== true)]
  // 主畫面只列面板自己、等你的、執行中的，以及最近 24 小時有活動的 Session；較舊或無法判定活動時間的閒置 Session 只計入總數。
  const isListed = (session: Session) => isSelf(session) || (session.sessionId !== undefined && activeIds.has(session.sessionId)) || session.isRunning === true || isRecent(session)
  const isRecent = (session: Session) => { const at = toEpochMs(session.lastActivityAt); return at !== null && nowMs - at <= SESSION_RECENT_MS }
  const sessionRows = orderedSessions.filter(isListed).map(session => ({ ...sessionRow(session), icon: 'sessions' as const }))
  function sessionRow(session: Session): BoardRow {
    const tag = mapSessionToLine(session, data) || ''
    const item = session.sessionId ? waitingBySession.get(session.sessionId) : undefined
    if (item?.state === 'active') return row(displayTitle(session), { dot: 'warning', tag, right: `${waitingText(item.entry)} · ${relativeTime(item.entry.at, now)}`, rightShrink: true, link: sessionLink(session) })
    if (item?.state === 'stale') return row(displayTitle(session), { dot: 'inactive', tag, right: staleWaitingText(item.entry, now), rightShrink: true, link: sessionLink(session) })
    return row(displayTitle(session), { dot: sessionTone(session.isRunning), tag, right: relativeTime(session.lastActivityAt, now), link: sessionLink(session) })
  }
  const openRuns = (dispatch?.runs ?? []).filter(run => isOpenState(run.State))
  const runningSessions = shown.filter(session => session.isRunning === true).length
  const runningDispatches = openRuns.filter(run => run.State === 'running').length
  const runningSection: BoardSection = { rows: [...sessionRows.slice(0, SESSION_LIMIT), ...openRuns.map(run => ({ ...dispatchRow(run, now), icon: 'dispatch' as const }))], total: orderedSessions.length + openRuns.length, errorMessage: sessions.ok ? null : sessions.error, active: runningSessions + runningDispatches }
  if (dispatch?.warnings.length) runningSection.warning = dispatch.warnings.join(' / ')

  const merged = mergeLines(data.lines, dispatch)
  const landedContext: LandedContext = { rawLines: data.lines, workRoots: data.workRoots, currentRoots: current?.roots ?? [], branches }
  const landed = new Set(merged.filter(line => isLanded(line.record, landedContext)).map(line => line.slug))
  const classified = classifyLines(merged, { nowMs, running, dispatch, landed })
  const lineRow = (line: MergedLine, withTokens = false): BoardRow => {
    if (line.error) return row(`${line.slug} · ${line.error}`, { tone: 'error', dot: 'error' })
    const stage = lineStage(line, { branches, latestRun: latestLineRun(line.slug, dispatch), hasOpenReview: lineHasOpenReview(line.slug, dispatch), landed: landed.has(line.slug), ownerRoots: lineOwnerRoots(line.slug, landedContext) })
    const when = relativeTime(line.lastActivityMs, now)
    return row(line.slug, {
      dot: lineTone({ hasError: false, isRunning: running.has(line.slug) }),
      right: when ? `${STAGE_LABELS[stage]} · ${when}` : STAGE_LABELS[stage],
      detail: line.semanticLabel ? [{ text: line.semanticLabel, tone: 'normal' }] : null,
      badge: lineDispatchBadge(line.slug, dispatch, now),
      ...(withTokens ? { extra: [dispatchTokenSegment(parseDispatchTokens(line.record.dispatchTokens))] } : {})
    })
  }
  const roots = orderWorkRoots(data.workRoots, current).map(root => {
    const name = leafName(root.Path)
    const isCurrent = current !== null && current.roots.some(path => normalizePath(path) === normalizePath(root.Path))
    if (root.Error) return row(`${name} · ${root.Error}`, { tone: 'error', dot: 'error', isCurrent })
    return row(name, { dot: rootTone(root), right: branchText(root), rightTone: branchTone(root) ?? undefined, rightShrink: true, detail: rootDetail(root), isCurrent })
  })
  const executors = sectionOf(executorRows(data.quota, dispatch, now))
  const executorWarnings = quotaKnown ? data.warnings : [QUOTA_PENDING_TEXT, ...data.warnings]
  if (executorWarnings.length) executors.warning = executorWarnings.join(' / ')
  const quotaAccounts = sectionOf(quotaAccountRows(data.quota, dispatch, now))
  // 筆數以執行者計，與主畫面「執行者狀態」一致；Antigravity 依群組列出多列時仍算一個執行者。
  quotaAccounts.total = executors.total
  if (!quotaKnown) quotaAccounts.warning = QUOTA_PENDING_TEXT
  const closedLines = sectionOf(classified.closed.map(line => lineRow(line)))
  closedLines.note = CLOSED_LINES_NOTE
  const attention = buildAttention({
    waiting: activeWaiting.map(item => ({ item, title: displayTitle(item.session), link: sessionLink(item.session), lineSlug: mapSessionToLine(item.session, data) })),
    dispatch, quota: data.quota, roots: orderWorkRoots(data.workRoots, current), now
  })
  return {
    summary: { attention: attention.length, attentionTone: attention.some(item => item.tone === 'error') ? 'error' : attention.length > 0 ? 'warning' : null, runningSessions, runningDispatches, executors: executorSummary(data.quota, dispatch, now), cacheHitPercent },
    attention,
    sections: { running: runningSection, lines: sectionOf(classified.active.map(line => lineRow(line, true))), stalledLines: sectionOf(classified.stalled.map(line => lineRow(line, true))), executors, quotaAccounts, closedLines, workRoots: sectionOf(roots) },
    ended: endedView(dispatch, now),
    currentLabel: currentLabel(current),
    scannedRoots: data.scannedRoots,
    waitingCount: activeWaiting.length,
    dispatchDetail: dispatchDetailText(dispatch, waitingDiagnostics(waiting, sessions.ok ? sessions.value : [], nowMs)),
    errorMessage: null
  }
}
