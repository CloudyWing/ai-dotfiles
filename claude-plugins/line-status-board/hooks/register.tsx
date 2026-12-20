import { atom, read, update } from 'claude-code'
import type { Engine, Register, RenderSurface } from 'claude-code'
import type { Board, BoardLogin, CleanupView, DispatchView, PaneView, QuotaStatus, SectionId, SectionState } from '../types'
import { SECTION_KEY, buildBoard, errorBoard, normalizeSectionState, toggleSection } from './board/board'
import { CLEANUP_DELETE_TIMEOUT_MS, CLEANUP_LIST_TIMEOUT_MS, parseCleanupOutput, closedLineArgument, normalizeClosedLines, toggleClosedLine } from './board/cleanup'
import { QUOTA_EVERY_TICKS, REFRESH_MS, REFRESH_MS as CACHE_MAX_AGE_MS, USAGE_EVERY_TICKS, USAGE_TIMEOUT_MS } from './board/common'
import type { Result } from './board/common'
import { parseFeatureBranches } from './board/lines'
import { agyUsageOf, mergeAgyUsage, includesQuota, lowestPrimary, mergeQuota, statusText, normalizeAlertSignature, quotaAlert, QUOTA_ALERT_KEY } from './board/quota'
import type { QuotaMode } from './board/quota'
import { parseScriptOutput, SCRIPT_BUDGET_MS, SCRIPT_CACHE_KEY, reusableScriptOutput, scriptSignature } from './board/script'
import type { Document } from './board/script'
import { parseSessions, scopedSessions, finishedSessions, finishedToastText, SELF_SESSION_TIMEOUT_MS, parseSelfSession, parseSelfSessionId } from './board/sessions'
import type { Session } from './board/sessions'
import { cacheHitPercent, parseSessionUsage, usageSessionArguments } from './board/usage'
import { WAITING_PREFIX, isWaitingExpired, newWaiting, parseWaiting, pickPermissionCall, prunableWaitingKeys, scopedWaiting, waitingKey, waitingKindForTool, waitingSessionPrefix, waitingToastText } from './board/waiting'
import type { WaitingEntry, WaitingKind } from './board/waiting'
import { GIT_TIMEOUT_MS, parseWorktreeList, resolveCurrentRepo, buildWorkRootArgument, buildForceWorkRootArgument, remainingBudgetMs, currentLabel } from './board/workroots'
import type { CurrentRepo, GitProbe } from './board/workroots'
import { runtime, resetQuotaRuntime, resetSessionStart } from './state'
import { renderPane } from './view'
import type { PaneActions } from './view'

const PANE = 'line-status-board'
const snapshot = atom({ plugin: 'line-status-board', key: 'snapshot' } as const, null as Board | null, { shape: 'snapshot-12' })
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

type BoardOptions = { workRoots?: string; scriptPath?: string; notifySessionDone?: boolean }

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
    if (session?.sessionId && runtime.selfId === null) runtime.selfId = session.sessionId
    return session
  } catch { return null }
  finally { try { (timer as { cancel: () => void } | null)?.cancel() } catch { /* 計時器已結束 */ } }
}
async function resolveSelfId($: Engine): Promise<string | null> {
  if (runtime.selfId !== null) return runtime.selfId
  try { runtime.selfId = parseSelfSessionId(await $.mcp.call('ccd_session_mgmt', 'get_session', { session_id: 'self' })) } catch { runtime.selfId = null }
  return runtime.selfId
}
// 等待標示以工具呼叫為單位各自寫入與清除；寫入在背景進行，寫完時該呼叫已結束就立即刪除，避免留下殘留。
async function markWaiting($: Engine, callId: string, kind: WaitingKind, tool: string | null): Promise<void> {
  try {
    const at = Date.now()
    const id = await resolveSelfId($)
    if (id === null || !runtime.pendingCalls.has(callId)) return
    const key = waitingKey(id, callId)
    if (key === null) return
    await $.store.set(key, { kind, tool, at })
    runtime.writtenKeys.add(key)
    if (!runtime.pendingCalls.has(callId)) await clearKeys($, [key])
  } catch { /* 寫入失敗時面板不顯示這筆等待 */ }
}
async function clearKeys($: Engine, keys: string[]): Promise<void> {
  for (const key of keys) {
    try {
      await $.store.delete(key)
      runtime.writtenKeys.delete(key)
    } catch { /* 下次事件再清除 */ }
  }
}
async function clearCall($: Engine, callId: string): Promise<void> {
  const keys = [...runtime.writtenKeys].filter(key => key.endsWith(':' + callId))
  if (keys.length) await clearKeys($, keys)
}
async function clearAllWaiting($: Engine): Promise<void> {
  if (runtime.writtenKeys.size) await clearKeys($, [...runtime.writtenKeys])
}
// 只刪除本次啟動之前留下的鍵；取得 Session id 期間新寫入的有效等待以寫入時間與 writtenKeys 區分，不會被刪除。
async function clearOwnWaiting($: Engine, startedAt: number): Promise<void> {
  try {
    const id = await resolveSelfId($)
    if (id === null) return
    const prefix = waitingSessionPrefix(id)
    const stale: string[] = []
    for (const key of await $.store.keys()) {
      if (!key.startsWith(prefix) || runtime.writtenKeys.has(key)) continue
      const entry = parseWaiting(key, await $.store.get(key))
      if (entry === null || entry.at < startedAt) stale.push(key)
    }
    if (stale.length) await clearKeys($, stale)
  } catch { /* 下次啟動再清除 */ }
}
async function pruneWaiting($: Engine, waiting: WaitingEntry[], sessions: Result<Session[]>): Promise<void> {
  if (!sessions.ok || runtime.selfId === null) return
  const keys = prunableWaitingKeys(waiting, sessions.value, runtime.selfId, Date.now())
  if (keys.length) await clearKeys($, keys)
}
function forgetPendingCalls(): void {
  runtime.pendingCalls.clear()
}
async function startCall($: Engine, callId: string | undefined, tool: string): Promise<void> {
  if (!callId) return
  runtime.pendingCalls.set(callId, { tool, asked: false, marked: false })
  const kind = waitingKindForTool(tool)
  if (kind !== null) {
    runtime.pendingCalls.set(callId, { tool, asked: false, marked: true })
    void markWaiting($, callId, kind, null)
  }
}
async function endCall($: Engine, callId: string | undefined): Promise<void> {
  if (!callId) return
  runtime.pendingCalls.delete(callId)
  await clearCall($, callId)
}
function noteAsk(callId: string | undefined, decision: unknown): void {
  const call = callId ? runtime.pendingCalls.get(callId) : undefined
  if (call && decision === 'ask') call.asked = true
}
function markPermission($: Engine, tool: string): void {
  const callId = pickPermissionCall(runtime.pendingCalls, tool)
  const call = callId ? runtime.pendingCalls.get(callId) : undefined
  if (!callId || !call) return
  call.marked = true
  void markWaiting($, callId, 'permission', tool)
}
async function endSessionWaiting($: Engine): Promise<void> {
  runtime.pendingCalls.clear()
  await clearAllWaiting($)
  runtime.selfId = null
  runtime.lastSelf = null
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
  return siblingScriptPath($, options, 'Invoke-WorkOverviewCleanup.ps1')
}
// 與 Get-LineStatus.ps1 同一個 scripts 目錄下的腳本；解析方式與 Get-LineStatus.ps1 相同。
async function siblingScriptPath($: Engine, options: BoardOptions, filename: string): Promise<string> {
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
  if (runtime.cleanupBusy) return
  runtime.cleanupBusy = true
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
    runtime.cleanupBusy = false
  }
}

async function closeCleanup($: Engine): Promise<void> {
  if (runtime.cleanupBusy) return
  await update($, cleanup, () => initialCleanup)
  await update($, cleanupClosedPending, () => [])
  await update($, cleanupClosedApplied, () => [])
}

async function toggleClosedLineSelection($: Engine, slug: string): Promise<void> {
  if (runtime.cleanupBusy) return
  await update($, cleanupClosedPending, previous => toggleClosedLine(previous, slug))
}

export async function notify($: Engine, options: BoardOptions, script: Result<Document>, sessions: Result<Session[]>, waiting: WaitingEntry[] = [], current: CurrentRepo | null = null, quotaFetched = true): Promise<void> {
  try {
    const listed = scopedSessions(script, sessions, current)
    if (listed !== null && sessions.ok) {
      // 自己就在這個 Session 內，跑完與等你的提醒是雜訊。
      const scoped = listed.filter(session => session.sessionId !== runtime.selfId)
      // 比對基準涵蓋清單內所有 Session，只有提醒限於目前範圍；切換 repo 再切回時，同一筆狀態不會被當成新的。
      const everyone = sessions.value.filter(session => session.isArchived !== true && session.sessionId !== runtime.selfId)
      const now = Date.now()
      const finished = finishedSessions(runtime.lastRunning, scoped).finished
      runtime.lastRunning = finishedSessions(runtime.lastRunning, everyone).next
      if (options.notifySessionDone !== false && finished.length) $.ui.toast(finishedToastText(finished))
      const added = newWaiting(runtime.lastWaiting, scopedWaiting(scoped, waiting, now)).added
      runtime.lastWaiting = newWaiting(runtime.lastWaiting, scopedWaiting(everyone, waiting, now)).next
      if (options.notifySessionDone !== false && added.length) $.ui.toast(waitingToastText(added))
    }
  } catch { /* Session 提醒失敗不影響更新 */ }
  try {
    if (!script.ok || !quotaFetched) return
    if (runtime.quotaSignature === undefined) {
      try { runtime.quotaSignature = normalizeAlertSignature(await $.store.get(QUOTA_ALERT_KEY)) }
      catch { runtime.quotaSignature = null }
    }
    const previous = runtime.quotaSignature
    const result = quotaAlert(script.value.quota, previous)
    runtime.quotaSignature = result.signature
    if (result.signature !== previous) {
      try { await $.store.set(QUOTA_ALERT_KEY, result.signature) } catch { /* 保留記憶體中的簽章 */ }
    }
    if (result.alert && result.text !== null) $.ui.toast(result.text)
  } catch { /* 額度提醒失敗不影響更新 */ }
}

// Session 用量（快取命中率）只供顯示：首次與每 USAGE_EVERY_TICKS 個計時次數查詢一次，transcript 未變更時沿用上次值；任何失敗都回傳 null，不影響其他區塊。
// 查詢不阻擋面板更新，因此同一個 Session 的查詢尚未結束時，後續更新沿用同一個查詢，不重複啟動。
const usageInFlight = new Map<string, Promise<number | null>>()
async function sessionCacheHit($: Engine, options: BoardOptions, sessionId: string | null): Promise<number | null> {
  try {
    const parameters = usageSessionArguments(sessionId)
    if (sessionId === null || parameters === null) return null
    const previous = runtime.usageBySession.get(sessionId)
    if (previous !== undefined && runtime.usageTicks < USAGE_EVERY_TICKS) return previous.percent
    const running = usageInFlight.get(sessionId)
    if (running !== undefined) return await running
    runtime.usageTicks = 0
    const query = queryCacheHit($, options, sessionId, parameters, previous).finally(() => { usageInFlight.delete(sessionId) })
    usageInFlight.set(sessionId, query)
    return await query
  } catch { return null }
}
async function queryCacheHit($: Engine, options: BoardOptions, sessionId: string, parameters: string[], previous: { percent: number | null; lastWriteTimeUtc: string | null } | undefined): Promise<number | null> {
  try {
    const path = await siblingScriptPath($, options, 'Get-ClaudeSessionUsage.ps1')
    const argv = ['pwsh', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', path, ...parameters]
    if (previous?.lastWriteTimeUtc) argv.push('-IfChangedSinceUtc', previous.lastWriteTimeUtc)
    const result = await $.process.run(argv, { timeoutMs: USAGE_TIMEOUT_MS })
    const usage = result.exitCode === 0 ? parseSessionUsage(result.stdout) : null
    if (usage?.unchanged === true && previous !== undefined) return previous.percent
    const percent = cacheHitPercent(usage)
    runtime.usageBySession.set(sessionId, { percent, lastWriteTimeUtc: usage?.lastWriteTimeUtc ?? null })
    return percent
  } catch { return null }
}

async function refresh($: Engine, options: BoardOptions, cwd?: string, isCwdChange = false, useCache = false, quota: QuotaMode = 'auto'): Promise<void> {
  if (runtime.isBusy) {
    if (isCwdChange && cwd) runtime.pendingCwd = cwd
    if (quota === 'force' && !runtime.quotaRunning) {
      runtime.pendingQuota = true
      try { await update($, quotaState, previous => ({ ...previous, isQuerying: true })) } catch { /* 查詢中標示失敗時仍會在補執行時更新 */ }
    }
    return
  }
  runtime.isBusy = true
  const includeQuota = includesQuota(quota, runtime.lastQuota !== null)
  try {
    if (includeQuota) {
      runtime.quotaTicks = 0
      runtime.pendingQuota = false
      runtime.quotaRunning = true
      await update($, quotaState, previous => ({ ...previous, isQuerying: true }))
    }
    const now = new Date()
    await update($, refreshedAt, () => now.toISOString())
    await update($, isRefreshing, () => true)
    const startedAt = Date.now()
    const located: { current: CurrentRepo | null; branches: Set<string> | null; dataAt: number | null } = { current: null, branches: null, dataAt: null }
    const generation = ++runtime.refreshSeq
    const selfAnswer = selfSession($).then(value => { if (value !== null) runtime.lastSelf = value; return value })
    // Session 的識別已知時直接查詢用量；尚未取得時不等 get_session，待 lateSelf 取得識別後補查。
    // 用量查詢不阻擋主資料：主資料先發佈（命中率先用上次的值），查詢完成後再補上。
    const knownSelfId = runtime.selfId ?? runtime.lastSelf?.sessionId ?? null
    const usage: UsageProgress = { settled: knownSelfId === null, percent: knownSelfId !== null ? runtime.usageBySession.get(knownSelfId)?.percent ?? null : null }
    const usageAnswer = knownSelfId !== null ? sessionCacheHit($, options, knownSelfId).then(percent => { usage.settled = true; usage.percent = percent; return percent }) : Promise.resolve(null)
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
    const hitPercent = usage.percent
    // 不等 get_session：已回應就用新的，否則用上一次的；回應較晚時，發佈後再補上。
    const self = runtime.lastSelf
    if (located.dataAt !== null) await update($, refreshedAt, () => new Date(located.dataAt as number).toISOString())
    if (fetched.ok && includeQuota) runtime.lastQuota = { quota: fetched.value.quota, at: located.dataAt ?? Date.now(), agyUsage: agyUsageOf(fetched.value.dispatch ?? null) }
    // 沒有查詢額度的更新沿用最近一次的額度結果（Codex 與 Antigravity）；之後的建置、提醒、狀態列與補上自己都使用替換後的資料。
    const script: Result<Document> = fetched.ok && !includeQuota
      ? { ok: true, value: { ...fetched.value, quota: mergeQuota(runtime.lastQuota?.quota ?? [], fetched.value.dispatch ?? null), dispatch: mergeAgyUsage(runtime.lastQuota?.agyUsage ?? null, fetched.value.dispatch ?? null) } }
      : fetched
    const waiting = await readWaiting($)
    void pruneWaiting($, waiting, sessions)
    let next: Board
    try { next = buildBoard(script, sessions, new Date(), located.current, located.branches, waiting, self, includeQuota || runtime.lastQuota !== null, hitPercent) }
    catch (error) { next = errorBoard(message(error), currentLabel(located.current)) }
    await update($, snapshot, () => next)
    await notify($, options, script, sessions, waiting, located.current, includeQuota && script.ok)
    try {
      const scoped = scopedSessions(script, sessions, located.current, self)
      const running = scoped === null ? null : scoped.filter(session => session.isRunning === true).length
      $.ui.status(statusText(running, script.ok ? lowestPrimary(script.value.quota) : null, next.waitingCount))
    } catch { /* 狀態列失敗不影響面板更新 */ }
    const published: PublishedInput = { script, sessions, waiting, current: located.current, branches: located.branches, quotaKnown: includeQuota || runtime.lastQuota !== null, cacheHitPercent: hitPercent, usageKnown: knownSelfId !== null }
    void selfAnswer.then(late => lateSelf($, options, generation, late, self, published))
    if (!usage.settled || usage.percent !== hitPercent) void usageAnswer.then(percent => lateUsage($, generation, percent, published))
  } finally {
    try {
      if (includeQuota) {
        runtime.quotaRunning = false
        try { await update($, quotaState, () => ({ at: runtime.lastQuota?.at ?? null, isQuerying: runtime.pendingQuota })) } catch { /* 狀態更新失敗時保留原有狀態 */ }
      }
      await update($, isRefreshing, () => false)
    } finally {
      runtime.isBusy = false
      const nextCwd = runtime.pendingCwd
      const nextQuota = runtime.pendingQuota
      runtime.pendingCwd = null
      runtime.pendingQuota = false
      if (nextCwd || nextQuota) void refresh($, options, nextCwd ?? undefined, nextCwd !== null, false, nextQuota ? 'force' : 'auto')
    }
  }
}
type UsageProgress = { settled: boolean; percent: number | null }
type PublishedInput = { script: Result<Document>; sessions: Result<Session[]>; waiting: WaitingEntry[]; current: CurrentRepo | null; branches: Set<string> | null; quotaKnown: boolean; cacheHitPercent: number | null; usageKnown: boolean }
function sameSelf(a: Session | null, b: Session | null): boolean {
  return a === b || (a !== null && b !== null && a.sessionId === b.sessionId && a.isRunning === b.isRunning && a.lastActivityAt === b.lastActivityAt && a.title === b.title && a.name === b.name)
}
// 發佈之後才取得的自己：與發佈時用的不同就用同一批資料重建面板資料，不重跑腳本、不發提醒；期間已有新的更新時不覆寫。發佈時還不知道 Session 識別者，在此補查快取命中率。
async function lateSelf($: Engine, options: BoardOptions, generation: number, late: Session | null, used: Session | null, input: PublishedInput): Promise<void> {
  try {
    if (late === null || generation !== runtime.refreshSeq) return
    const percent = input.usageKnown ? input.cacheHitPercent : await sessionCacheHit($, options, late.sessionId ?? null)
    if (generation !== runtime.refreshSeq || (sameSelf(late, used) && percent === input.cacheHitPercent)) return
    const next = buildBoard(input.script, input.sessions, new Date(), input.current, input.branches, input.waiting, late, input.quotaKnown, percent)
    input.cacheHitPercent = percent
    await update($, snapshot, () => next)
    const scoped = scopedSessions(input.script, input.sessions, input.current, late)
    const running = scoped === null ? null : scoped.filter(session => session.isRunning === true).length
    $.ui.status(statusText(running, input.script.ok ? lowestPrimary(input.script.value.quota) : null, next.waitingCount))
  } catch { /* 補上自己失敗時維持已發佈的快照 */ }
}
// 發佈之後才查完的快取命中率：用同一批資料與目前已知的自己重建面板資料，不重跑腳本、不發提醒；期間已有新的更新時不覆寫。
async function lateUsage($: Engine, generation: number, percent: number | null, input: PublishedInput): Promise<void> {
  try {
    if (generation !== runtime.refreshSeq || percent === input.cacheHitPercent) return
    const self = runtime.lastSelf
    const next = buildBoard(input.script, input.sessions, new Date(), input.current, input.branches, input.waiting, self, input.quotaKnown, percent)
    input.cacheHitPercent = percent
    await update($, snapshot, () => next)
  } catch { /* 補上命中率失敗時維持已發佈的快照 */ }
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
    resetSessionStart(Date.now())
    void clearOwnWaiting($, runtime.sessionStartedAt)
    const opened = await $.ui.open({ id: PANE, title: '工作總覽' })
    resetQuotaRuntime()
    if (opened.isPlaced) void refresh($, options, undefined, false, false, 'force')
    $.clock.every(REFRESH_MS, async () => {
      runtime.quotaTicks += 1
      runtime.usageTicks += 1
      void refreshIfPlaced($, options, undefined, false, true, runtime.quotaTicks >= QUOTA_EVERY_TICKS ? 'force' : 'auto')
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
    const cleanupView = !runtime.cleanupBusy && (storedCleanup.phase === 'listing' || storedCleanup.phase === 'deleting') ? initialCleanup : storedCleanup
    const pendingClosed = normalizeClosedLines(await read($, cleanupClosedPending))
    const appliedClosed = normalizeClosedLines(await read($, cleanupClosedApplied))
    const closedChanged = pendingClosed.join(',') !== appliedClosed.join(',')
    const columns = e.props.bodyColumns
    const canCleanup = board !== null && board.errorMessage === null && board.scannedRoots.length > 0
    const actions: PaneActions = {
      toggle: id => toggle($, id),
      setView: id => setView($, id),
      setDispatchView: patch => setDispatchView($, patch),
      refresh: (cwd, isCwdChange, useCache, quota) => refresh($, options, cwd, isCwdChange, useCache, quota),
      copyLogin: (login, surface) => copyLogin($, login, surface),
      openSession: argv => openSession($, argv),
      copyDispatchDetail: (text, surface, successText) => copyDispatchDetail($, text, surface, successText),
      runCleanup: (confirm, reset) => runCleanup($, options, confirm, reset),
      closeCleanup: () => closeCleanup($),
      toggleClosedLineSelection: slug => toggleClosedLineSelection($, slug)
    }
    return renderPane({ Box, Text, Button, Link, Svg }, { board, updated, busy, sectionState, view, pane, quotaStatus, shownLogins, cleanupView, pendingClosed, appliedClosed, closedChanged, columns, canCleanup }, actions)
  })
}
