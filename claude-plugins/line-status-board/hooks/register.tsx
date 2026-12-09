import { atom, read, update } from 'claude-code'
import type { Engine, Register, RenderSurface } from 'claude-code'
import type { Board, BoardAttentionItem, BoardBadge, BoardLogin, BoardRow, BoardSection, BoardSummary, CleanupItem, CleanupView, DetailSegment, DispatchView, DotTone, IconId, PaneView, QuotaStatus, RowGroupId, BoardListId, SectionId, SectionState, SubviewId } from '../types'
import { ATTENTION_TITLE, DIVIDER_MODE, DIVIDER_SVG, ICON_ALT, FOOTER_STACK_BELOW_COLUMNS, KPI_CAPTION_MIN_COLUMNS, LIGHT_DIVIDER_SVG, SECTION_ICONS, SECTION_KEY, SUBVIEW_ICONS, SUBVIEW_NAV_IDS, SUBVIEW_TITLES, SUBVIEW_UNITS, buildBoard, dividerText, errorBoard, iconSvg, isCollapsed, kpiText, normalizeSectionState, sectionTitleParts, subviewCountSuffix, toggleSection } from './board/board'
import { PRIMARY_BUTTON, STANDARD_BUTTON, TEXT_BUTTON } from './board/buttons'
import { CLEANUP_DELETE_TIMEOUT_MS, CLEANUP_LIST_TIMEOUT_MS, cleanupItemDetail, cleanupItemName, formatBytes, groupCleanupItems, parseCleanupOutput, closableCleanupLines, closedLineArgument, normalizeClosedLines, toggleClosedLine } from './board/cleanup'
import { BADGE_BG, BAR_HEIGHT, BAR_WIDTH, CURRENT_BG, DISABLED_TEXT, HOVER_BG, ICON_SIZE, NAME_SHRINK, NEUTRAL_BADGE_BG, NOTE_SHRINK, QUOTA_EVERY_TICKS, REFRESH_MS, TONE_BG, canShowNote, REFRESH_MS as CACHE_MAX_AGE_MS } from './board/common'
import type { Result } from './board/common'
import { pageEnded } from './board/dispatch'
import type { EndedFilter } from './board/dispatch'
import { parseFeatureBranches } from './board/lines'
import { agyUsageOf, mergeAgyUsage, quotaBarSvg, quotaBarText, LOGIN_COMMAND_MODE, includesQuota, loginDisplayMode, lowestPrimary, mergeQuota, quotaUpdatedText, statusText, normalizeAlertSignature, quotaAlert, QUOTA_ALERT_KEY, windowLabel } from './board/quota'
import type { AgyUsageState, Quota, QuotaMode } from './board/quota'
import { parseScriptOutput, SCRIPT_BUDGET_MS, SCRIPT_CACHE_KEY, reusableScriptOutput, scriptSignature } from './board/script'
import type { Document } from './board/script'
import { parseSessions, scopedSessions, finishedSessions, finishedToastText, SELF_SESSION_TIMEOUT_MS, SESSION_OPEN_MODE, sessionOpenTarget, parseSelfSession, parseSelfSessionId } from './board/sessions'
import type { Session } from './board/sessions'
import { WAITING_PREFIX, isWaitingExpired, newWaiting, parseWaiting, pickPermissionCall, prunableWaitingKeys, scopedWaiting, waitingKey, waitingKindForTool, waitingSessionPrefix, waitingToastText } from './board/waiting'
import type { PendingCall, WaitingEntry, WaitingKind } from './board/waiting'
import { GIT_TIMEOUT_MS, parseWorktreeList, resolveCurrentRepo, buildWorkRootArgument, buildForceWorkRootArgument, remainingBudgetMs, currentLabel } from './board/workroots'
import type { CurrentRepo, GitProbe } from './board/workroots'

const PANE = 'line-status-board'
const snapshot = atom({ plugin: 'line-status-board', key: 'snapshot' } as const, null as Board | null, { shape: 'snapshot-11' })
const collapsed = atom({ plugin: 'line-status-board', key: 'collapsed' } as const, null as SectionState | null, { shape: 'collapsed-2' })
// 派工歷史的篩選與頁碼只存在於面板 Session，不寫入 store。
const initialDispatchView: DispatchView = { filter: 'all', page: 1 }
const dispatchView = atom({ plugin: 'line-status-board', key: 'dispatchView' } as const, initialDispatchView, { shape: 'dispatchView-1' })
// 面板目前顯示的畫面（總覽或子畫面）；與派工歷史的篩選相同，不寫入 store，背景更新不改它。
const initialPaneView: PaneView = { id: 'overview' }
const paneView = atom({ plugin: 'line-status-board', key: 'view' } as const, initialPaneView, { shape: 'view-1' })
const initialQuotaState: QuotaStatus = { at: null, isQuerying: false }
const quotaState = atom({ plugin: 'line-status-board', key: 'quotaState' } as const, initialQuotaState, { shape: 'quotaState-1' })
const loginShown = atom({ plugin: 'line-status-board', key: 'loginShown' } as const, [] as string[], { shape: 'loginShown-1' })
const initialCleanup: CleanupView = { phase: 'idle', plan: null, message: null }
const cleanup = atom({ plugin: 'line-status-board', key: 'cleanup' } as const, initialCleanup, { shape: 'cleanup-1' })
const cleanupClosedPending = atom({ plugin: 'line-status-board', key: 'cleanupClosedPending' } as const, [] as string[], { shape: 'cleanupClosedPending-1' })
const cleanupClosedApplied = atom({ plugin: 'line-status-board', key: 'cleanupClosedApplied' } as const, [] as string[], { shape: 'cleanupClosedApplied-1' })
const refreshedAt = atom({ plugin: 'line-status-board', key: 'refreshedAt' } as const, null as string | null)
const isRefreshing = atom({ plugin: 'line-status-board', key: 'isRefreshing' } as const, false)
let isBusy = false
let pendingCwd: string | null = null
let lastRunning: Map<string, boolean> | null = null
let quotaSignature: string | null | undefined
// 最近一次額度查詢的結果與時間；沒有查詢額度的更新沿用它。只存在於外掛行程，不寫入 store。
let lastQuota: { quota: Quota[]; at: number; agyUsage: AgyUsageState } | null = null
// 距離上一次額度查詢經過的 60 秒計時次數；只由計時器累加，含額度的執行開始時歸零。
let quotaTicks = 0
let pendingQuota = false
let quotaRunning = false
let cleanupBusy = false
let selfId: string | null = null
// 上一次成功取得的自己的 Session。get_session 還沒回應時先用它發佈，不讓整個面板等。
let lastSelf: Session | null = null
let refreshSeq = 0
const pendingCalls = new Map<string, PendingCall>()
const writtenKeys = new Set<string>()
let sessionStartedAt = 0
let lastWaiting: Set<string> | null = null

type BoardOptions = { workRoots?: string; scriptPath?: string; notifySessionDone?: boolean }

const EMPTY_TEXT: Record<RowGroupId, string> = {
  running: '目前沒有執行中的 Session 或派工，也沒有最近 24 小時有活動的 Session，較舊的 Session 不列出。開始工作或派工後會列在這裡。',
  lines: '最近 24 小時沒有活動的工作線，較早的線列在「停擺的線」與「已結束的線」。',
  stalledLines: '目前沒有停擺的線。',
  executors: '沒有 Codex 帳號資料，請確認派工帳號已登記。',
  quotaAccounts: '沒有 Codex 帳號資料，請確認派工帳號已登記。',
  endedDispatch: '還沒有已結束的派工，派工完成後會列在這裡。',
  closedLines: '最近 30 天內沒有已結束的線。',
  workRoots: '沒有可掃描的工作目錄，請確認「掃描位置」設定。'
}
const SCOPE_UNKNOWN_TEXT = '因狀態查詢失敗而無法判定掃描範圍，恢復後重新整理將自動補齊。'

const message = (error: unknown): string => String(error instanceof Error ? error.message : error).split(/\r?\n/)[0].slice(0, 120)

async function loadStored($: Engine): Promise<SectionState> {
  try { return normalizeSectionState(await $.store.get(SECTION_KEY)) } catch { return {} }
}
async function toggle($: Engine, id: SectionId): Promise<void> {
  const stored = await loadStored($)
  try {
    const next = await update($, collapsed, previous => toggleSection(previous ?? stored, id))
    await $.store.set(SECTION_KEY, next)
  } catch { /* 狀態更新或儲存失敗時保留原有狀態 */ }
}
async function setView($: Engine, id: PaneView['id']): Promise<void> {
  try { await update($, paneView, () => ({ id })) } catch { /* 更新失敗時保留原有畫面 */ }
}
async function setDispatchView($: Engine, patch: Partial<DispatchView>): Promise<void> {
  try { await update($, dispatchView, previous => ({ ...previous, ...patch })) } catch { /* 更新失敗時保留原有狀態 */ }
}
async function copyLogin($: Engine, login: BoardLogin, surface: RenderSurface): Promise<void> {
  if (login.command === null) return
  let reason: string
  try {
    const result = await $.ui.copy({ text: login.command, surface })
    if (result.isCopied) { $.ui.toast(`已複製 ${login.account} 的登入命令`); return }
    reason = result.reason
  } catch (error) { reason = message(error) }
  await update($, loginShown, previous => previous.includes(login.account) ? previous : [...previous, login.account])
  $.ui.toast(`無法複製（${reason}），已改顯示命令`)
}
async function openSession($: Engine, argv: string[]): Promise<void> {
  try { await $.process.run(argv) } catch { $.ui.toast('無法開啟 Session') }
}

async function runGit($: Engine, cwd: string, args: string[]) {
  return $.process.run(['git', '--no-optional-locks', ...args], { cwd, timeoutMs: GIT_TIMEOUT_MS })
}
async function probeGit($: Engine, cwd: string): Promise<GitProbe> {
  let top
  try { top = await runGit($, cwd, ['rev-parse', '--show-toplevel']) }
  catch { return { kind: 'failed' } }
  const topLevel = top.stdout.split(/\r?\n/)[0].trim()
  if (top.exitCode !== 0 || !topLevel) return { kind: 'notRepo' }
  let worktrees = null
  try {
    const result = await runGit($, cwd, ['worktree', 'list', '--porcelain'])
    if (result.exitCode === 0) worktrees = parseWorktreeList(result.stdout)
  } catch { /* 使用 topLevel */ }
  return { kind: 'repo', topLevel, worktrees }
}
async function locateCurrent($: Engine, cwdHint?: string): Promise<CurrentRepo | null> {
  try {
    const cwd = cwdHint?.trim() ? cwdHint : await $.session.cwd()
    if (!cwd?.trim()) return null
    return resolveCurrentRepo(cwd, await probeGit($, cwd))
  } catch { return null }
}
async function listFeatureBranches($: Engine, current: CurrentRepo | null): Promise<Set<string> | null> {
  if (!current?.isGit) return null
  const cwd = current.forced[0] ?? current.roots[0]
  if (!cwd) return null
  try {
    const result = await runGit($, cwd, ['branch', '--no-color', '--list', 'feature/*'])
    return result.exitCode === 0 ? parseFeatureBranches(result.stdout) : null
  } catch { return null }
}

async function scriptOwner($: Engine): Promise<string> {
  try { return await $.session.id() } catch { return 'unknown' }
}
async function cachedScriptOutput($: Engine, signature: string, owner: string): Promise<{ stdout: string; at: number } | null> {
  try { return reusableScriptOutput(await $.store.get(SCRIPT_CACHE_KEY), signature, owner, Date.now(), CACHE_MAX_AGE_MS) } catch { return null }
}
async function saveScriptOutput($: Engine, signature: string, owner: string, stdout: string): Promise<void> {
  try { await $.store.set(SCRIPT_CACHE_KEY, { signature, owner, at: Date.now(), stdout }) } catch { /* 共用失敗時各 Session 自行執行 */ }
}

type ScriptOutcome = { result: Result<Document>; dataAt: number | null }
async function scriptResult($: Engine, options: { workRoots?: string; scriptPath?: string }, current: CurrentRepo | null, startedAt: number, useCache = false, includeQuota = true): Promise<ScriptOutcome> {
  try {
    let path = options.scriptPath?.trim()
    if (!path) {
      const local = $.plugin.root + '\\..\\..\\scripts\\Get-LineStatus.ps1'
      if (await scriptFileExists($, local)) path = local
      else {
        const profile = await $.env.get('USERPROFILE')
        if (profile) {
          const fallback = profile + '\\.ai-agents\\scripts\\Get-LineStatus.ps1'
          if (await scriptFileExists($, fallback)) path = fallback
        }
      }
    }
    if (!path) throw new Error('找不到 Get-LineStatus.ps1')
    const argv = ['pwsh', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', path, '-AsJson']
    const workRoot = buildWorkRootArgument(options.workRoots, current)
    if (workRoot.roots !== null) argv.push('-WorkRoot', workRoot.roots)
    if (workRoot.includeDefaults) argv.push('-IncludeDefaultWorkRoot')
    const forced = buildForceWorkRootArgument(current)
    if (forced !== null) argv.push('-ForceWorkRoot', forced)
    if (!includeQuota) argv.push('-SkipQuota')
    const signature = scriptSignature(argv)
    const owner = await scriptOwner($)
    const cached = useCache ? await cachedScriptOutput($, signature, owner) : null
    if (cached !== null) {
      const reused = parseScriptOutput(cached.stdout)
      if (reused.ok) return { result: reused, dataAt: cached.at }
    }
    const result = await $.process.run(argv, { timeoutMs: remainingBudgetMs(SCRIPT_BUDGET_MS, Date.now() - startedAt) })
    if (result.exitCode !== 0) throw new Error(result.stderr || `exit ${result.exitCode}`)
    const parsed = parseScriptOutput(result.stdout)
    if (parsed.ok && !result.isStdoutTruncated) await saveScriptOutput($, signature, owner, result.stdout)
    return { result: parsed, dataAt: null }
  } catch (error) { return { result: { ok: false, error: message(error) }, dataAt: null } }
}

async function sessionResult($: Engine): Promise<Result<Session[]>> {
  try { return parseSessions(await $.mcp.call('ccd_session_mgmt', 'list_sessions', { limit: 200 })) }
  catch (error) { return { ok: false, error: message(error) } }
}

// 面板所在的 Session 不在 list_sessions 內，每次更新都取一次最新狀態；失敗或逾時時只是不顯示自己。
async function selfSession($: Engine): Promise<Session | null> {
  let timer: { cancel: () => void } | null = null
  try {
    const timeout = new Promise<null>(resolve => { timer = $.clock.after(SELF_SESSION_TIMEOUT_MS, () => resolve(null)) })
    const answer = $.mcp.call('ccd_session_mgmt', 'get_session', { session_id: 'self' })
    answer.catch(() => undefined)
    const session = parseSelfSession(await Promise.race([answer, timeout]))
    if (session?.sessionId && selfId === null) selfId = session.sessionId
    return session
  } catch { return null }
  finally { try { (timer as { cancel: () => void } | null)?.cancel() } catch { /* 計時器已結束 */ } }
}
async function resolveSelfId($: Engine): Promise<string | null> {
  if (selfId !== null) return selfId
  try { selfId = parseSelfSessionId(await $.mcp.call('ccd_session_mgmt', 'get_session', { session_id: 'self' })) } catch { selfId = null }
  return selfId
}
// 等待標示以工具呼叫為單位各自寫入與清除；寫入在背景進行，寫完時該呼叫已結束就立即刪除，避免留下殘留。
async function markWaiting($: Engine, callId: string, kind: WaitingKind, tool: string | null): Promise<void> {
  try {
    const at = Date.now()
    const id = await resolveSelfId($)
    if (id === null || !pendingCalls.has(callId)) return
    const key = waitingKey(id, callId)
    if (key === null) return
    await $.store.set(key, { kind, tool, at })
    writtenKeys.add(key)
    if (!pendingCalls.has(callId)) await clearKeys($, [key])
  } catch { /* 寫入失敗時面板不顯示這筆等待 */ }
}
async function clearKeys($: Engine, keys: string[]): Promise<void> {
  for (const key of keys) {
    try {
      await $.store.delete(key)
      writtenKeys.delete(key)
    } catch { /* 下次事件再清除 */ }
  }
}
async function clearCall($: Engine, callId: string): Promise<void> {
  const keys = [...writtenKeys].filter(key => key.endsWith(':' + callId))
  if (keys.length) await clearKeys($, keys)
}
async function clearAllWaiting($: Engine): Promise<void> {
  if (writtenKeys.size) await clearKeys($, [...writtenKeys])
}
// 只刪除本次啟動之前留下的鍵；取得 Session id 期間新寫入的有效等待以寫入時間與 writtenKeys 區分，不會被刪除。
async function clearOwnWaiting($: Engine, startedAt: number): Promise<void> {
  try {
    const id = await resolveSelfId($)
    if (id === null) return
    const prefix = waitingSessionPrefix(id)
    const stale: string[] = []
    for (const key of await $.store.keys()) {
      if (!key.startsWith(prefix) || writtenKeys.has(key)) continue
      const entry = parseWaiting(key, await $.store.get(key))
      if (entry === null || entry.at < startedAt) stale.push(key)
    }
    if (stale.length) await clearKeys($, stale)
  } catch { /* 下次啟動再清除 */ }
}
async function pruneWaiting($: Engine, waiting: WaitingEntry[], sessions: Result<Session[]>): Promise<void> {
  if (!sessions.ok || selfId === null) return
  const keys = prunableWaitingKeys(waiting, sessions.value, selfId, Date.now())
  if (keys.length) await clearKeys($, keys)
}
function forgetPendingCalls(): void {
  pendingCalls.clear()
}
async function startCall($: Engine, callId: string | undefined, tool: string): Promise<void> {
  if (!callId) return
  pendingCalls.set(callId, { tool, asked: false, marked: false })
  const kind = waitingKindForTool(tool)
  if (kind !== null) {
    pendingCalls.set(callId, { tool, asked: false, marked: true })
    void markWaiting($, callId, kind, null)
  }
}
async function endCall($: Engine, callId: string | undefined): Promise<void> {
  if (!callId) return
  pendingCalls.delete(callId)
  await clearCall($, callId)
}
function noteAsk(callId: string | undefined, decision: unknown): void {
  const call = callId ? pendingCalls.get(callId) : undefined
  if (call && decision === 'ask') call.asked = true
}
function markPermission($: Engine, tool: string): void {
  const callId = pickPermissionCall(pendingCalls, tool)
  const call = callId ? pendingCalls.get(callId) : undefined
  if (!callId || !call) return
  call.marked = true
  void markWaiting($, callId, 'permission', tool)
}
async function endSessionWaiting($: Engine): Promise<void> {
  pendingCalls.clear()
  await clearAllWaiting($)
  selfId = null
  lastSelf = null
}
async function readWaiting($: Engine): Promise<WaitingEntry[]> {
  try {
    const entries: WaitingEntry[] = []
    const expired: string[] = []
    const now = Date.now()
    for (const key of await $.store.keys()) {
      if (!key.startsWith(WAITING_PREFIX)) continue
      const entry = parseWaiting(key, await $.store.get(key))
      if (entry === null || isWaitingExpired(entry, now)) expired.push(key)
      else entries.push(entry)
    }
    if (expired.length) void clearKeys($, expired)
    return entries
  } catch { return [] }
}
async function copyDispatchDetail($: Engine, text: string | null, surface: RenderSurface, successText = '已複製派工明細'): Promise<void> {
  if (text === null) return
  try {
    const result = await $.ui.copy({ text, surface })
    $.ui.toast(result.isCopied ? successText : `無法複製（${result.reason}）`)
  } catch (error) { $.ui.toast(`無法複製（${message(error)}）`) }
}

async function scriptFileExists($: Engine, path: string): Promise<boolean> {
  try { await $.fs.stat(path); return true } catch { return false }
}

async function cleanupScriptPath($: Engine, options: BoardOptions): Promise<string> {
  const filename = 'Invoke-WorkOverviewCleanup.ps1'
  const configured = options.scriptPath?.trim()
  if (configured) {
    const separator = Math.max(configured.lastIndexOf('\\'), configured.lastIndexOf('/'))
    const path = configured.slice(0, separator + 1) + filename
    if (await scriptFileExists($, path)) return path
    throw new Error(`找不到 ${filename}`)
  }
  const local = $.plugin.root + '\\..\\..\\scripts\\' + filename
  if (await scriptFileExists($, local)) return local
  try {
    const profile = await $.env.get('USERPROFILE')
    if (profile) {
      const fallback = profile + '\\.ai-agents\\scripts\\' + filename
      if (await scriptFileExists($, fallback)) return fallback
    }
  } catch { /* 路徑不存在 */ }
  throw new Error(`找不到 ${filename}`)
}

async function runCleanup($: Engine, options: BoardOptions, confirm: boolean, reset = false): Promise<void> {
  if (cleanupBusy) return
  cleanupBusy = true
  try {
    if (reset) {
      await update($, cleanupClosedPending, () => [])
      await update($, cleanupClosedApplied, () => [])
    }
    const previous = await read($, cleanup)
    if (confirm && (previous.phase !== 'listed' || !previous.plan || previous.plan.totals.cleanableCount === 0)) return
    const planId = confirm ? previous.plan?.planId : undefined
    await update($, cleanup, () => ({ phase: confirm ? 'deleting' : 'listing', plan: previous.plan, message: null }))
    const current = await read($, snapshot)
    if (!current?.scannedRoots.length) throw new Error('尚未取得掃描範圍，請先重新整理')
    const path = await cleanupScriptPath($, options)
    const sessions = await sessionResult($)
    const stdin = JSON.stringify({ sessions: sessions.ok ? sessions.value.filter(item => item.isArchived !== true).map(item => ({ cwd: item.cwd, name: item.name, title: item.title })) : null })
    const closed = normalizeClosedLines(confirm ? await read($, cleanupClosedApplied) : await read($, cleanupClosedPending))
    const closedArgument = closedLineArgument(closed)
    const argv = ['pwsh', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', path, '-Root', current.scannedRoots.join(';'), '-SessionsFromStdin', '-AsJson']
    if (closedArgument !== null) argv.push('-ClosedLine', closedArgument)
    if (planId) argv.push('-ConfirmPlan', planId)
    const result = await $.process.run(argv, { stdin, timeoutMs: confirm ? CLEANUP_DELETE_TIMEOUT_MS : CLEANUP_LIST_TIMEOUT_MS })
    if (result.exitCode === 3) throw new Error('清單已變更，請重新列出')
    if (result.exitCode !== 0 && !(confirm && result.exitCode === 2)) throw new Error(result.stderr || `exit ${result.exitCode}`)
    if (result.isStdoutTruncated) throw new Error('清理清單輸出不完整，請重新列出')
    const parsed = parseCleanupOutput(result.stdout)
    if (!parsed.ok) throw new Error(parsed.error)
    if (parsed.value.mode !== (confirm ? 'delete' : 'list')) throw new Error('清理腳本回傳的模式不正確')
    if (!confirm && parsed.value.items.filter(item => item.status === 'cleanable').length !== parsed.value.totals.cleanableCount) throw new Error('清理清單資料不完整，請重新列出')
    if (!confirm) await update($, cleanupClosedApplied, () => closed)
    await update($, cleanup, () => ({ phase: confirm ? 'done' : 'listed', plan: parsed.value, message: null }))
    if (confirm) {
      try { await refresh($, options) } catch { /* 清理已完成，更新失敗不改變結果 */ }
    }
  } catch (error) {
    await update($, cleanup, () => ({ phase: 'error', plan: null, message: message(error) }))
  } finally {
    cleanupBusy = false
  }
}

async function closeCleanup($: Engine): Promise<void> {
  if (cleanupBusy) return
  await update($, cleanup, () => initialCleanup)
  await update($, cleanupClosedPending, () => [])
  await update($, cleanupClosedApplied, () => [])
}

async function toggleClosedLineSelection($: Engine, slug: string): Promise<void> {
  if (cleanupBusy) return
  await update($, cleanupClosedPending, previous => toggleClosedLine(previous, slug))
}

export async function notify($: Engine, options: BoardOptions, script: Result<Document>, sessions: Result<Session[]>, waiting: WaitingEntry[] = [], current: CurrentRepo | null = null, quotaFetched = true): Promise<void> {
  try {
    const listed = scopedSessions(script, sessions, current)
    if (listed !== null && sessions.ok) {
      // 自己就在這個 Session 內，跑完與等你的提醒是雜訊。
      const scoped = listed.filter(session => session.sessionId !== selfId)
      // 比對基準涵蓋清單內所有 Session，只有提醒限於目前範圍；切換 repo 再切回時，同一筆狀態不會被當成新的。
      const everyone = sessions.value.filter(session => session.isArchived !== true && session.sessionId !== selfId)
      const now = Date.now()
      const finished = finishedSessions(lastRunning, scoped).finished
      lastRunning = finishedSessions(lastRunning, everyone).next
      if (options.notifySessionDone !== false && finished.length) $.ui.toast(finishedToastText(finished))
      const added = newWaiting(lastWaiting, scopedWaiting(scoped, waiting, now)).added
      lastWaiting = newWaiting(lastWaiting, scopedWaiting(everyone, waiting, now)).next
      if (options.notifySessionDone !== false && added.length) $.ui.toast(waitingToastText(added))
    }
  } catch { /* Session 提醒失敗不影響更新 */ }
  try {
    if (!script.ok || !quotaFetched) return
    if (quotaSignature === undefined) {
      try { quotaSignature = normalizeAlertSignature(await $.store.get(QUOTA_ALERT_KEY)) }
      catch { quotaSignature = null }
    }
    const previous = quotaSignature
    const result = quotaAlert(script.value.quota, previous)
    quotaSignature = result.signature
    if (result.signature !== previous) {
      try { await $.store.set(QUOTA_ALERT_KEY, result.signature) } catch { /* 保留記憶體中的簽章 */ }
    }
    if (result.alert && result.text !== null) $.ui.toast(result.text)
  } catch { /* 額度提醒失敗不影響更新 */ }
}

async function refresh($: Engine, options: BoardOptions, cwd?: string, isCwdChange = false, useCache = false, quota: QuotaMode = 'auto'): Promise<void> {
  if (isBusy) {
    if (isCwdChange && cwd) pendingCwd = cwd
    if (quota === 'force' && !quotaRunning) {
      pendingQuota = true
      try { await update($, quotaState, previous => ({ ...previous, isQuerying: true })) } catch { /* 查詢中標示失敗時仍會在補執行時更新 */ }
    }
    return
  }
  isBusy = true
  const includeQuota = includesQuota(quota, lastQuota !== null)
  try {
    if (includeQuota) {
      quotaTicks = 0
      pendingQuota = false
      quotaRunning = true
      await update($, quotaState, previous => ({ ...previous, isQuerying: true }))
    }
    const now = new Date()
    await update($, refreshedAt, () => now.toISOString())
    await update($, isRefreshing, () => true)
    const startedAt = Date.now()
    const located: { current: CurrentRepo | null; branches: Set<string> | null; dataAt: number | null } = { current: null, branches: null, dataAt: null }
    const generation = ++refreshSeq
    const selfAnswer = selfSession($).then(value => { if (value !== null) lastSelf = value; return value })
    const [fetched, sessions] = await Promise.all([
      (async () => {
        located.current = await locateCurrent($, cwd)
        const [outcome, branches] = await Promise.all([scriptResult($, options, located.current, startedAt, useCache, includeQuota), listFeatureBranches($, located.current)])
        located.branches = branches
        located.dataAt = outcome.dataAt
        return outcome.result
      })(),
      sessionResult($)
    ])
    // 不等 get_session：已回應就用新的，否則用上一次的；回應較晚時，發佈後再補上。
    const self = lastSelf
    if (located.dataAt !== null) await update($, refreshedAt, () => new Date(located.dataAt as number).toISOString())
    if (fetched.ok && includeQuota) lastQuota = { quota: fetched.value.quota, at: located.dataAt ?? Date.now(), agyUsage: agyUsageOf(fetched.value.dispatch ?? null) }
    // 沒有查詢額度的更新沿用最近一次的額度結果（Codex 與 Antigravity）；之後的建置、提醒、狀態列與補上自己都使用替換後的資料。
    const script: Result<Document> = fetched.ok && !includeQuota
      ? { ok: true, value: { ...fetched.value, quota: mergeQuota(lastQuota?.quota ?? [], fetched.value.dispatch ?? null), dispatch: mergeAgyUsage(lastQuota?.agyUsage ?? null, fetched.value.dispatch ?? null) } }
      : fetched
    const waiting = await readWaiting($)
    void pruneWaiting($, waiting, sessions)
    let next: Board
    try { next = buildBoard(script, sessions, new Date(), located.current, located.branches, waiting, self, includeQuota || lastQuota !== null) }
    catch (error) { next = errorBoard(message(error), currentLabel(located.current)) }
    await update($, snapshot, () => next)
    await notify($, options, script, sessions, waiting, located.current, includeQuota && script.ok)
    try {
      const scoped = scopedSessions(script, sessions, located.current, self)
      const running = scoped === null ? null : scoped.filter(session => session.isRunning === true).length
      $.ui.status(statusText(running, script.ok ? lowestPrimary(script.value.quota) : null, next.waitingCount))
    } catch { /* 狀態列失敗不影響面板更新 */ }
    void selfAnswer.then(late => lateSelf($, generation, late, self, { script, sessions, waiting, current: located.current, branches: located.branches, quotaKnown: includeQuota || lastQuota !== null }))
  } finally {
    try {
      if (includeQuota) {
        quotaRunning = false
        try { await update($, quotaState, () => ({ at: lastQuota?.at ?? null, isQuerying: pendingQuota })) } catch { /* 狀態更新失敗時保留原有狀態 */ }
      }
      await update($, isRefreshing, () => false)
    } finally {
      isBusy = false
      const nextCwd = pendingCwd
      const nextQuota = pendingQuota
      pendingCwd = null
      pendingQuota = false
      if (nextCwd || nextQuota) void refresh($, options, nextCwd ?? undefined, nextCwd !== null, false, nextQuota ? 'force' : 'auto')
    }
  }
}
type PublishedInput = { script: Result<Document>; sessions: Result<Session[]>; waiting: WaitingEntry[]; current: CurrentRepo | null; branches: Set<string> | null; quotaKnown: boolean }
function sameSelf(a: Session | null, b: Session | null): boolean {
  return a === b || (a !== null && b !== null && a.sessionId === b.sessionId && a.isRunning === b.isRunning && a.lastActivityAt === b.lastActivityAt && a.title === b.title && a.name === b.name)
}
// 發佈之後才取得的自己：與發佈時用的不同就用同一批資料重建面板資料，不重跑腳本、不發提醒；期間已有新的更新時不覆寫。
async function lateSelf($: Engine, generation: number, late: Session | null, used: Session | null, input: PublishedInput): Promise<void> {
  try {
    if (late === null || generation !== refreshSeq || sameSelf(late, used)) return
    const next = buildBoard(input.script, input.sessions, new Date(), input.current, input.branches, input.waiting, late, input.quotaKnown)
    await update($, snapshot, () => next)
    const scoped = scopedSessions(input.script, input.sessions, input.current, late)
    const running = scoped === null ? null : scoped.filter(session => session.isRunning === true).length
    $.ui.status(statusText(running, input.script.ok ? lowestPrimary(input.script.value.quota) : null, next.waitingCount))
  } catch { /* 補上自己失敗時維持已發佈的快照 */ }
}
async function refreshIfPlaced($: Engine, options: BoardOptions, cwd?: string, isCwdChange = false, useCache = false, quota: QuotaMode = 'auto'): Promise<void> {
  try {
    const panes = await $.ui.panes()
    if (panes.some(pane => pane.id === PANE && pane.isPlaced)) void refresh($, options, cwd, isCwdChange, useCache, quota)
  } catch { /* 取不到 Pane 狀態時不更新 */ }
}

export const register: Register = (on, pluginOptions = {}) => {
  const options: BoardOptions = {
    workRoots: typeof pluginOptions.workRoots === 'string' ? pluginOptions.workRoots : undefined,
    scriptPath: typeof pluginOptions.scriptPath === 'string' ? pluginOptions.scriptPath : undefined,
    notifySessionDone: pluginOptions.notifySessionDone !== false
  }
  on('session.start', async ($, e, next) => {
    const result = await next(e)
    sessionStartedAt = Date.now()
    lastSelf = null
    void clearOwnWaiting($, sessionStartedAt)
    const opened = await $.ui.open({ id: PANE, title: '工作總覽' })
    lastQuota = null
    quotaTicks = 0
    pendingQuota = false
    quotaRunning = false
    if (opened.isPlaced) void refresh($, options, undefined, false, false, 'force')
    $.clock.every(REFRESH_MS, async () => {
      quotaTicks += 1
      void refreshIfPlaced($, options, undefined, false, true, quotaTicks >= QUOTA_EVERY_TICKS ? 'force' : 'auto')
    })
    return result
  })
  on('classic.PermissionRequest', async ($, e, next) => {
    markPermission($, e.tool_name)
    return next(e)
  })
  on('tool.check', async ($, e, next) => {
    const verdict = await next(e)
    noteAsk(e.tool_use_id, verdict.decision)
    return verdict
  })
  on('tool.call', async ($, e, next) => {
    await startCall($, e.tool_use_id, e.tool)
    let result
    try { result = await next(e) } finally { await endCall($, e.tool_use_id) }
    return result
  })
  on('prompt.submit', async ($, e, next) => {
    forgetPendingCalls()
    await clearAllWaiting($)
    return next(e)
  })
  on('turn.complete', async ($, e, next) => {
    const result = await next(e)
    if (e.agentId === undefined) forgetPendingCalls()
    if (e.agentId === undefined) await clearAllWaiting($)
    return result
  })
  on('session.end', async ($, e, next) => {
    await endSessionWaiting($)
    return next(e)
  })
  on('session.attach', async ($, e, next) => {
    if (e.surface === 'desktop') void refresh($, options)
    return next(e)
  })
  on('classic.CwdChanged', async ($, e, next) => {
    const result = await next(e)
    void refreshIfPlaced($, options, e.new_cwd, true)
    return result
  })
  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const { Box, Text, Button, Link } = $.ui.resolve(e)
    const Svg = e.surface === 'desktop' ? $.ui.resolve(e).Svg : undefined
    const board = await read($, snapshot)
    const updated = await read($, refreshedAt)
    const busy = await read($, isRefreshing)
    const sectionState = await read($, collapsed) ?? await loadStored($)
    const view = await read($, dispatchView)
    const pane = await read($, paneView)
    const quotaStatus = await read($, quotaState)
    const shownLogins = await read($, loginShown)
    const storedCleanup = await read($, cleanup)
    const cleanupView = !cleanupBusy && (storedCleanup.phase === 'listing' || storedCleanup.phase === 'deleting') ? initialCleanup : storedCleanup
    const pendingClosed = normalizeClosedLines(await read($, cleanupClosedPending))
    const appliedClosed = normalizeClosedLines(await read($, cleanupClosedApplied))
    const closedChanged = pendingClosed.join(',') !== appliedClosed.join(',')
    const columns = e.props.bodyColumns
    const renderLogin = (login: BoardLogin) => {
      const mode = loginDisplayMode(LOGIN_COMMAND_MODE, login.command, shownLogins.includes(login.account))
      return <Box flexDirection="column">
        {mode === 'invalid' && <Text size="caption" dimColor>CodexHome 路徑含特殊字元，請手動登入</Text>}
        {(mode === 'copy' || mode === 'copy-and-text') && <Button key={`copy-login-${login.account}`} label="複製登入命令" {...STANDARD_BUTTON} onPress={press => copyLogin($, login, press.surface)} />}
        {(mode === 'text' || mode === 'copy-and-text') && <Text mono>{login.command}</Text>}
      </Box>
    }
    // 工作線徽章：底色依 tone；只承載需要注意或進行中的派工狀態。
    const renderBadge = (badge: BoardBadge) => <Box flexShrink={0} paddingX="xs" backgroundColor={BADGE_BG[badge.tone]}><Text size="caption" color={badge.tone}>{badge.text}</Text></Box>
    // 「需要你處理」卡內徽章：中性灰底加 dimColor，只承載原因分類，嚴重度由圓點與卡片底色表達。
    const renderNeutralBadge = (text: string) => <Box flexShrink={0} paddingX="xs" backgroundColor={NEUTRAL_BADGE_BG}><Text size="caption" dimColor>{text}</Text></Box>
    const renderSegments = (segments: DetailSegment[], wrap: boolean) => <Text size="caption" wrap={wrap ? undefined : 'truncate-end'}>{segments.map((segment, i) => <Text key={String(i)} color={segment.tone === 'warning' ? 'warning' : segment.tone === 'error' ? 'error' : undefined} dimColor={segment.tone === 'normal'}>{segment.text}</Text>)}</Text>
    const renderRow = (sectionId: RowGroupId, item: BoardRow, index: number) => {
      const iconId: IconId = item.icon ?? SECTION_ICONS[sectionId]
      const target = Svg && iconId === 'sessions' ? sessionOpenTarget(SESSION_OPEN_MODE, item.link) : null
      return <Box key={`row-${sectionId}-${index}`} flexDirection="row" gap="xs" paddingX="xs" paddingY="xs" backgroundColor={item.isCurrent ? CURRENT_BG : undefined} hover={{ backgroundColor: HOVER_BG }}>
        <Box flexDirection="row" flexShrink={0} height={1} alignSelf="flex-start" alignItems="center" gap="xs">
          {Svg && <Svg source={iconSvg(iconId)} alt={ICON_ALT[iconId]} width={ICON_SIZE} height={ICON_SIZE} />}
          <Text color={item.dot}>●</Text>
        </Box>
        <Box flexDirection="column" flexGrow={1} flexShrink={1} minWidth={0}>
          <Box flexDirection="row" gap="xs">
            <Box flexDirection="row" flexGrow={1} flexShrink={1} minWidth={0} gap="xs">
              <Box flexShrink={NAME_SHRINK} minWidth={0}>
                {target?.kind === 'process'
                  ? <Button key={`session-open-${index}`} label={item.name} {...TEXT_BUTTON} onPress={() => openSession($, target.argv)}><Text wrap="truncate-end">{item.name}</Text></Button>
                  : <Text wrap="truncate-end" color={item.tone === 'error' ? 'error' : undefined} dimColor={item.tone === 'dim'}>{target?.kind === 'link' ? <Link href={target.href}>{item.name}</Link> : item.name}</Text>}
              </Box>
              {canShowNote(columns, item.name, item.tag, item.right) && <Box flexShrink={NOTE_SHRINK} minWidth={0}><Text size="footnote" dimColor wrap="truncate-end">{item.tag}</Text></Box>}
            </Box>
            {(item.badge || item.right || item.bar) && <Box flexDirection="row" alignItems="center" gap="xs" minWidth={0} flexShrink={item.rightShrink ? NOTE_SHRINK : 0}>
              {item.badge && renderBadge(item.badge)}
              {item.right && <Text size="footnote" color={item.rightTone ?? (item.tone === 'error' ? 'error' : undefined)} dimColor={item.rightTone === undefined && item.tone !== 'error'} wrap="truncate-end">{item.right}</Text>}
              {item.bar && (Svg ? <Svg source={quotaBarSvg(item.bar.percent, item.bar.tone)} alt={`${item.bar.window ?? windowLabel(null)}${item.bar.percent === null ? '剩餘量未知' : `剩餘 ${item.bar.percent}%`}`} width={BAR_WIDTH} height={BAR_HEIGHT} /> : <Text color={item.bar.tone}>{quotaBarText(item.bar.percent)}</Text>)}
            </Box>}
          </Box>
          {item.detail && renderSegments(item.detail, item.wrap === true)}
          {item.extra && renderSegments(item.extra, item.wrap === true)}
          {item.login && renderLogin(item.login)}
        </Box>
      </Box>
    }
    const renderSection = (id: SectionId, counts: { shown: number; total: number; active?: number } | null, content: unknown, trailing: unknown = null) => {
      const isClosed = isCollapsed(sectionState, id)
      const parts = sectionTitleParts(id, counts, isClosed)
      const toggleButton = <Button key={`toggle-${id}`} label={parts.name + parts.suffix} {...TEXT_BUTTON} onPress={() => void toggle($, id)}><Text size="footnote" weight="medium">{parts.name}<Text dimColor>{parts.suffix}</Text></Text></Button>
      return <Box key={`section-${id}`} flexDirection="column" gap="xs" paddingY="sm">
        {trailing === null ? toggleButton : <Box flexDirection="row" justifyContent="space-between" alignItems="center">{toggleButton}{trailing}</Box>}
        {!isClosed && <Box flexDirection="column" paddingLeft="xs">{content}</Box>}
      </Box>
    }
    const renderEmpty = (text: string) => <Text size="caption" dimColor>{text}</Text>
    const renderRows = (id: BoardListId, section: BoardSection, forcedMessage: string | null = null) => <>
      {(forcedMessage ?? section.errorMessage) && <Text size="caption" color="error">{forcedMessage ?? section.errorMessage}</Text>}
      {!section.errorMessage && !forcedMessage && section.rows.length === 0 && renderEmpty(EMPTY_TEXT[id] + (section.warning ? ' ' + section.warning : ''))}
      {!forcedMessage && section.rows.map((item, index) => renderRow(id, item, index))}
      {!forcedMessage && section.rows.length > 0 && section.warning && <Box paddingX="xs"><Text size="caption" dimColor>{section.warning}</Text></Box>}
      {!forcedMessage && section.note && <Box paddingX="xs"><Text size="caption" dimColor>{section.note}</Text></Box>}
    </>
    // 可點擊的分頁按鈕為一般色；停用的以 DISABLED_TEXT 與可點擊者區分，靜態頁碼維持 dimColor。
    const renderPageButton = (key: string, label: string, enabled: boolean, onPress: () => void) => enabled
      ? <Button key={key} label={label} {...TEXT_BUTTON} onPress={onPress}><Text size="caption">{label}</Text></Button>
      : <Text key={key} size="caption" color={DISABLED_TEXT}>{label}</Text>
    const renderEnded = (data: Board) => {
      const ended = data.ended
      if (ended.errorMessage) return <Text size="caption" color="error">{ended.errorMessage}</Text>
      if (ended.items.length === 0) return renderEmpty(EMPTY_TEXT.endedDispatch)
      const page = pageEnded(ended, view.filter, view.page)
      const tab = (key: string, label: string, active: boolean, filter: EndedFilter) => <Button key={key} label={label} {...TEXT_BUTTON} onPress={() => void setDispatchView($, { filter, page: 1 })}><Text size="caption" weight={active ? 'medium' : undefined} dimColor={!active}>{label}</Text></Button>
      return <>
        <Box flexDirection="row" gap="xs" paddingX="xs" paddingY="xs">
          {tab('ended-filter-all', `全部（${ended.totalRuns} 筆）`, view.filter === 'all', 'all')}
          {tab('ended-filter-abnormal', `僅失敗（${ended.abnormalRuns} 筆）`, view.filter === 'abnormal', 'abnormal')}
        </Box>
        {page.items.length === 0 && <Box paddingX="xs">{renderEmpty('沒有失敗的派工紀錄。')}</Box>}
        {page.items.map((item, index) => renderRow('endedDispatch', item.row, index))}
        {page.pageCount > 1 && <Box flexDirection="row" gap="xs" alignItems="center" paddingX="xs" paddingY="xs">
          {renderPageButton('ended-page-first', '第一頁', page.page > 1, () => void setDispatchView($, { page: 1 }))}
          {renderPageButton('ended-page-prev', '上一頁', page.page > 1, () => void setDispatchView($, { page: page.page - 1 }))}
          <Text size="caption" dimColor>{`第 ${page.page} / ${page.pageCount} 頁`}</Text>
          {renderPageButton('ended-page-next', '下一頁', page.page < page.pageCount, () => void setDispatchView($, { page: page.page + 1 }))}
          {renderPageButton('ended-page-last', '最末頁', page.page < page.pageCount, () => void setDispatchView($, { page: page.pageCount }))}
        </Box>}
        {ended.note && <Box paddingX="xs"><Text size="caption" dimColor>{ended.note}</Text></Box>}
      </>
    }
    const renderAttention = (item: BoardAttentionItem) => {
      const target = Svg && item.link ? sessionOpenTarget(SESSION_OPEN_MODE, item.link) : null
      return <Box key={`attention-${item.id}`} flexDirection="row" gap="xs">
        <Text color={item.tone}>●</Text>
        <Box flexDirection="column" flexGrow={1} flexShrink={1} minWidth={0}>
          <Box flexDirection="row" gap="xs">
            <Box flexGrow={1} flexShrink={1} minWidth={0}><Text wrap="truncate-end">{item.title}</Text></Box>
            {renderNeutralBadge(item.badge)}
            {item.when && <Text size="footnote" dimColor wrap="truncate-end">{item.when}</Text>}
          </Box>
          <Text size="caption" dimColor>{item.detail}</Text>
          {target?.kind === 'process' && <Button key={`attention-open-${item.id}`} label="前往 Session" {...STANDARD_BUTTON} onPress={() => openSession($, target.argv)} />}
          {target?.kind === 'link' && <Text size="caption"><Link href={target.href}>前往 Session</Link></Text>}
          {item.login && renderLogin(item.login)}
        </Box>
      </Box>
    }
    const renderAttentionCard = (items: BoardAttentionItem[]) => {
      const worst: DotTone = items.some(item => item.tone === 'error') ? 'error' : 'warning'
      return <Box key="attention" flexDirection="column" gap="xs" paddingX="xs" paddingY="xs" backgroundColor={TONE_BG[worst]}>
        <Box flexDirection="row" gap="xs" alignItems="center">
          {Svg && <Svg source={iconSvg('attention', worst)} alt={ICON_ALT.attention} width={ICON_SIZE} height={ICON_SIZE} />}
          <Text size="footnote" weight="medium" color={worst}>{`${ATTENTION_TITLE} ${items.length} 項`}</Text>
        </Box>
        {items.map(renderAttention)}
      </Box>
    }
    const renderKpi = (summary: BoardSummary) => {
      const { cells } = kpiText(summary)
      const showCaption = columns === undefined || !Number.isFinite(columns) || columns >= KPI_CAPTION_MIN_COLUMNS
      return <Box key="kpi" flexDirection="row" gap="xs">
        {cells.map(cell => <Box key={`kpi-${cell.label}`} flexDirection="column" flexGrow={1} flexShrink={1} minWidth={0} paddingX="xs" paddingY="xs" backgroundColor={CURRENT_BG}>
          <Text size="footnote" dimColor wrap="truncate-end">{cell.label}</Text>
          <Text size="heading" color={cell.muted || cell.tone === null ? undefined : cell.tone} dimColor={cell.muted} wrap="truncate-end">{cell.value}</Text>
          {showCaption && <Text size="caption" dimColor>{cell.caption}</Text>}
        </Box>)}
      </Box>
    }
    const renderDivider = () => Svg && DIVIDER_MODE === 'svg' ? <Svg key="divider" source={DIVIDER_SVG} alt="分隔線" height={1} /> : <Text key="divider" dimColor wrap="truncate-end">{dividerText(columns)}</Text>
    // 預設展開的區塊之間的淡分隔線，只在桌面（有 Svg）渲染。
    const renderLightDivider = (key: string) => Svg && DIVIDER_MODE === 'svg' ? <Svg key={key} source={LIGHT_DIVIDER_SVG} alt="分隔線" height={1} /> : null
    const renderLoading = () => <Box key="loading" flexDirection="column" gap="xs" paddingX="xs" paddingY="xs" backgroundColor={CURRENT_BG}>
      <Text weight="medium">正在取得工作總覽資料…</Text>
      {Svg ? <Svg source={quotaBarSvg(null, 'inactive')} alt="載入中" width={BAR_WIDTH} height={BAR_HEIGHT} /> : <Text dimColor>{quotaBarText(null)}</Text>}
      <Text size="caption" dimColor>正在掃描執行中的 Session、工作線、派工紀錄與執行者額度。</Text>
    </Box>
    const renderError = (data: Board) => <Box key="error" flexDirection="column" gap="xs" paddingX="xs" paddingY="xs" backgroundColor={TONE_BG.error}>
      <Box flexDirection="row" gap="xs" alignItems="center">
        {Svg && <Svg source={iconSvg('attention', 'error')} alt={ICON_ALT.attention} width={ICON_SIZE} height={ICON_SIZE} />}
        <Text weight="medium" color="error">無法取得工作總覽資料</Text>
      </Box>
      <Text size="caption" dimColor>狀態查詢未能完成，目前無法顯示工作線、派工與執行者額度。請按「重新整理」再試一次；若持續失敗，可複製診斷明細檢查本機腳本路徑與 PowerShell 7 環境。</Text>
      <Box flexDirection="row" gap="xs">
        <Button key="refresh" label={busy ? '重新查詢中…' : '重新整理'} {...PRIMARY_BUTTON} onPress={() => void refresh($, options)} />
        <Button key="copy-diagnostic" label="複製診斷明細" {...STANDARD_BUTTON} onPress={press => copyDispatchDetail($, JSON.stringify({ error: data.errorMessage }, null, 2), press.surface, '已複製診斷明細')} />
      </Box>
    </Box>
    const renderCleanupRow = (item: CleanupItem, index: number) => <Box key={`cleanup-${item.status}-${index}`} flexDirection="row" gap="xs" paddingX="xs">
      <Text color={item.status === 'needs-review' ? 'warning' : 'inactive'}>●</Text>
      <Box flexDirection="column" flexGrow={1} flexShrink={1} minWidth={0}>
        <Box flexDirection="row" justifyContent="space-between" gap="xs">
          <Text wrap="truncate-end">{cleanupItemName(item)}</Text>
          <Text size="footnote" dimColor>{formatBytes(item.sizeBytes)}</Text>
        </Box>
        <Text size="caption" dimColor>{cleanupItemDetail(item)}</Text>
      </Box>
    </Box>
    const renderCleanup = () => {
      if (cleanupView.phase === 'idle') return null
      const plan = cleanupView.plan
      const groups = plan ? groupCleanupItems(plan.items) : null
      const summary = plan?.totals
      const closable = plan ? closableCleanupLines(plan.items, pendingClosed) : { shown: [], hidden: 0 }
      return <Box flexDirection="column" paddingY="xs">
        <Text size="footnote" weight="medium" dimColor>清理</Text>
        {cleanupView.phase === 'listing' && <Text size="caption" dimColor>正在列出清理清單…</Text>}
        {cleanupView.phase === 'deleting' && <Text size="caption" dimColor>正在清理…</Text>}
        {cleanupView.phase === 'listed' && plan && summary && groups && <Box flexDirection="column" paddingLeft="xs">
          <Text>可清理 {summary.cleanableCount} 項（{formatBytes(summary.cleanableBytes)}）· 待確認 {summary.needsReviewCount} 項 · 保留 {summary.protectedCount} 項</Text>
          {summary.cleanableCount === 0 && <Text size="caption" dimColor>沒有可清理項目</Text>}
          {groups.cleanable.map(renderCleanupRow)}
          {groups.cleanableHidden > 0 && <Text size="caption" dimColor>另 {groups.cleanableHidden} 項未顯示</Text>}
          {groups.review.map(renderCleanupRow)}
          {groups.reviewHidden > 0 && <Text size="caption" dimColor>另 {groups.reviewHidden} 項待確認未顯示</Text>}
          {groups.protected.length > 0 && <Text size="caption" dimColor>保留 {summary.protectedCount} 項：{groups.protected.map(item => `${item.reason} ${item.count} 項`).join('、')}</Text>}
          {plan.warnings.map((warning, index) => <Text key={`cleanup-warning-${index}`} color="warning">{warning}</Text>)}
          {(pendingClosed.length > 0 || closable.shown.length > 0) && <Box flexDirection="column" paddingY="xs">
            <Text size="footnote" weight="medium" dimColor>手動指定已結案的線（僅影響這次清理）</Text>
            {pendingClosed.map(slug => <Box key={`cleanup-closed-${slug}`} flexDirection="row" gap="xs">
              <Text wrap="truncate-end">{slug}</Text>
              <Button key={`cleanup-unmark-${slug}`} label="取消指定" {...STANDARD_BUTTON} onPress={() => toggleClosedLineSelection($, slug)} />
            </Box>)}
            {closedChanged && <Text color="warning">指定已變更，需重新列出後才能確認刪除</Text>}
            {closable.shown.map(line => <Box key={`cleanup-closable-${line.slug}`} flexDirection="row" gap="xs">
              <Text wrap="truncate-end">{line.slug}</Text>
              <Text size="caption" dimColor wrap="truncate-end">{line.reason}</Text>
              <Button key={`cleanup-mark-${line.slug}`} label="指定已結案" {...STANDARD_BUTTON} onPress={() => toggleClosedLineSelection($, line.slug)} />
            </Box>)}
            {closable.hidden > 0 && <Text size="caption" dimColor>另 {closable.hidden} 條線未顯示</Text>}
          </Box>}
          <Box flexDirection="row" gap="xs">
            {summary.cleanableCount > 0 && !closedChanged && <Button key="cleanup-confirm" label={`確認刪除 ${summary.cleanableCount} 項（${formatBytes(summary.cleanableBytes)}）`} {...PRIMARY_BUTTON} onPress={() => runCleanup($, options, true)} />}
            {closedChanged && <Button key="cleanup-relist" label="重新列出" {...STANDARD_BUTTON} onPress={() => runCleanup($, options, false)} />}
            <Button key="cleanup-cancel" label="取消" {...STANDARD_BUTTON} onPress={() => closeCleanup($)} />
          </Box>
        </Box>}
        {cleanupView.phase === 'done' && plan?.result && <Box flexDirection="column" paddingLeft="xs">
          <Text>已刪除 {plan.result.deleted.length} 項，釋出 {formatBytes(plan.result.freedBytes)}；失敗 {plan.result.failed.length} 項</Text>
          <Button key="cleanup-close" label="關閉" {...STANDARD_BUTTON} onPress={() => closeCleanup($)} />
        </Box>}
        {cleanupView.phase === 'error' && <Box flexDirection="column" paddingLeft="xs">
          <Text color="error">{cleanupView.message}</Text>
          <Box flexDirection="row" gap="xs">
            {cleanupView.message === '清單已變更，請重新列出' && <Button key="cleanup-retry" label="重新列出" {...STANDARD_BUTTON} onPress={() => runCleanup($, options, false)} />}
            <Button key="cleanup-close" label="關閉" {...STANDARD_BUTTON} onPress={() => closeCleanup($)} />
          </Box>
        </Box>}
      </Box>
    }
    const canCleanup = board !== null && board.errorMessage === null && board.scannedRoots.length > 0
    const body = () => {
      if (board === null) return renderLoading()
      if (board.errorMessage) return <>
        {renderError(board)}
        {renderSection('running', null, renderRows('running', board.sections.running, SCOPE_UNKNOWN_TEXT))}
      </>
      const sections = board.sections
      const counts = (section: BoardSection) => section.errorMessage ? null : { shown: section.rows.length, total: section.total, active: section.active }
      return <>
        {renderKpi(board.summary)}
        {board.attention.length > 0 && renderAttentionCard(board.attention)}
        {renderSection('executors', counts(sections.executors), renderRows('executors', sections.executors), <Button key="open-quota" label="查看額度 ›" {...TEXT_BUTTON} onPress={() => void setView($, 'quota')}><Text size="caption">查看額度 ›</Text></Button>)}
        {renderLightDivider('divider-executors')}
        {renderSection('running', counts(sections.running), renderRows('running', sections.running))}
        {renderLightDivider('divider-running')}
        {renderSection('lines', counts(sections.lines), renderRows('lines', sections.lines))}
        {sections.stalledLines.rows.length > 0 && renderLightDivider('divider-lines')}
        {sections.stalledLines.rows.length > 0 && renderSection('stalledLines', counts(sections.stalledLines), renderRows('stalledLines', sections.stalledLines))}
        {renderDivider()}
        {renderNav(board)}
      </>
    }
    const subviewCount = (id: SubviewId, data: Board): number | null => {
      if (id === 'dispatchHistory') return data.ended.errorMessage ? null : data.ended.totalRuns
      const section = id === 'quota' ? data.sections.quotaAccounts : data.sections[id]
      return section.errorMessage ? null : section.total
    }
    // 事後查閱用的子畫面入口，依序列出並附筆數。
    const renderNav = (data: Board) => SUBVIEW_NAV_IDS.map(id => {
      const iconId = SUBVIEW_ICONS[id]
      const suffix = subviewCountSuffix(id, subviewCount(id, data))
      return <Box key={`nav-${id}`} flexDirection="row" gap="xs" paddingX="xs">
        {Svg && <Svg source={iconSvg(iconId)} alt={ICON_ALT[iconId]} width={ICON_SIZE} height={ICON_SIZE} />}
        <Button key={`open-${id}`} label={SUBVIEW_TITLES[id] + suffix} {...TEXT_BUTTON} onPress={() => void setView($, id)}><Text size="footnote">{SUBVIEW_TITLES[id]}<Text dimColor>{suffix}</Text></Text></Button>
      </Box>
    })
    const renderSubview = (id: SubviewId) => {
      const count = board === null ? null : subviewCount(id, board)
      const content = (data: Board) => id === 'quota' ? renderRows('quotaAccounts', data.sections.quotaAccounts)
        : id === 'dispatchHistory' ? renderEnded(data)
        : renderRows(id, data.sections[id])
      return <>
        <Box key="subview-top" flexDirection="row" justifyContent="space-between" alignItems="center" gap="xs">
          <Button key="back-overview" label="← 返回總覽" {...STANDARD_BUTTON} onPress={() => void setView($, 'overview')} />
          {id === 'quota' && <Button key="quota-requery" label={quotaStatus.isQuerying ? '查詢中…' : '重新查詢'} {...PRIMARY_BUTTON} onPress={() => { if (!quotaStatus.isQuerying) void refresh($, options, undefined, false, false, 'force') }} />}
        </Box>
        <Box key="subview-title" flexDirection="column" paddingX="xs">
          <Text size="footnote" weight="medium">{SUBVIEW_TITLES[id]}{count === null ? null : <Text dimColor>{` ${count} ${SUBVIEW_UNITS[id]}`}</Text>}</Text>
          {id === 'quota' && <Text size="caption" dimColor>{quotaUpdatedText(quotaStatus.at, new Date())}</Text>}
          {id === 'quota' && quotaStatus.isQuerying && <Text size="caption" dimColor>正在查詢各帳號額度，完成後自動更新畫面。</Text>}
        </Box>
        {board === null ? renderLoading() : <Box key="subview-content" flexDirection="column" paddingLeft="xs">{content(board)}</Box>}
      </>
    }
    if (pane.id !== 'overview') return <Box flexDirection="column" gap="sm">{renderSubview(pane.id)}</Box>
    // 頁尾：最後更新與三顆一般層級按鈕；窄版時按鈕移到第二列。
    const renderFooter = () => {
      const stacked = columns !== undefined && Number.isFinite(columns) && columns < FOOTER_STACK_BELOW_COLUMNS
      const updatedText = <Text size="caption" dimColor>最後更新 {updated ? new Date(updated).toLocaleTimeString('zh-TW', { hour12: false }) : '-'}{busy ? ' 更新中…' : ''}</Text>
      const buttons = <Box flexDirection="row" gap="xs">
        {board !== null && board.errorMessage === null && board.dispatchDetail !== null && <Button key="copy-dispatch" label="複製派工診斷" {...STANDARD_BUTTON} onPress={press => copyDispatchDetail($, board.dispatchDetail, press.surface)} />}
        {cleanupView.phase === 'idle' && (canCleanup
          ? <Button key="cleanup-open" label="清理…" {...STANDARD_BUTTON} onPress={() => runCleanup($, options, false, true)} />
          : <Text size="caption" color={DISABLED_TEXT}>清理…</Text>)}
        {!(board !== null && board.errorMessage) && <Button key="refresh" label={busy ? '更新中…' : '重新整理'} {...STANDARD_BUTTON} onPress={() => void refresh($, options, undefined, false, false, 'skip')} />}
      </Box>
      return stacked
        ? <Box flexDirection="column" gap="xs" paddingTop="xs">{updatedText}{buttons}</Box>
        : <Box flexDirection="row" justifyContent="space-between" paddingTop="xs">{updatedText}{buttons}</Box>
    }
    return (
      <Box flexDirection="column" gap="sm">
        <Box flexDirection="row" justifyContent="space-between" alignItems="center" gap="xs">
          <Box flexGrow={1} flexShrink={1} minWidth={0}>{board?.currentLabel && <Text size="footnote" dimColor wrap="truncate-end">{board.currentLabel}</Text>}</Box>
        </Box>
        {body()}
        {renderCleanup()}
        {renderFooter()}
        {cleanupView.phase === 'idle' && !canCleanup && <Text size="caption" dimColor>尚未取得掃描範圍，暫不可清理</Text>}
      </Box>
    )
  })
}
