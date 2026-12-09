import type { DotTone } from '../../types'
import { STORE_ID, clip, isRecord, isUnder, toEpochMs } from './common'
import type { Result } from './common'

export const SESSION_LIMIT = 15
// 主畫面只列最近這段時間內有活動的閒置 Session。
export const SESSION_RECENT_MS = 24 * 60 * 60 * 1000
export const SESSION_LINK_PATTERN = /^claude:\/\/claude\.ai\/epitaxy\/[A-Za-z0-9_-]+$/
export const SESSION_OPEN_MODE: 'link' | 'process' | 'off' = 'process'
export function sortSessionsByActivity(sessions: Session[]): Session[] {
  return [...sessions].sort((a, b) => (toEpochMs(b.lastActivityAt) ?? -Infinity) - (toEpochMs(a.lastActivityAt) ?? -Infinity))
}
export function sessionTone(isRunning: boolean | undefined): DotTone { return isRunning === true ? 'success' : 'inactive' }
export type Session = { cwd?: unknown; isArchived?: boolean; isRunning?: boolean; name?: string; title?: string; sessionId?: string; lastActivityAt?: unknown; link?: unknown }
export function parseSessions(result: unknown): Result<Session[]> {
  try {
    if (!result || typeof result !== 'object') throw new Error('MCP 回應格式錯誤')
    const response = result as { isError?: boolean; structuredContent?: unknown; content?: { type: string; text?: string }[] }
    if (response.isError) throw new Error(response.content?.find(item => item.type === 'text')?.text || 'MCP 呼叫失敗')
    let body = response.structuredContent
    if (body == null) body = JSON.parse((response.content || []).filter(item => item.type === 'text').map(item => item.text || '').join('\n'))
    if (body && typeof body === 'object' && !Array.isArray(body) && 'sessions' in body) body = body.sessions
    if (!Array.isArray(body)) throw new Error('MCP Session 資料不是陣列')
    return { ok: true, value: body.filter(item => item && typeof item === 'object') }
  } catch (error) {
    return { ok: false, error: String(error instanceof Error ? error.message : error).slice(0, 120) }
  }
}
export function filterSessions(sessions: Session[], roots: string[]): Session[] {
  return sessions.filter(session => typeof session.cwd === 'string' && session.isArchived !== true && roots.some(root => isUnder(session.cwd as string, root)))
}
export function sessionLink(session: Session): string | null {
  return typeof session.link === 'string' && SESSION_LINK_PATTERN.exec(session.link)?.[0] === session.link ? session.link : null
}
export function sessionOpenTarget(mode: 'link' | 'process' | 'off', link: string | null): { kind: 'link'; href: string } | { kind: 'process'; argv: string[] } | null {
  if (mode === 'off' || link === null) return null
  return mode === 'link' ? { kind: 'link', href: link } : { kind: 'process', argv: ['explorer.exe', link] }
}
// Session 區塊只看目前 repo 與它的 worktree；目前 repo 無法判定時退回掃描範圍，避免整區空白。
export function sessionScopeRoots(current: { roots: string[] } | null, scannedRoots: string[]): string[] {
  return current?.roots.length ? current.roots : scannedRoots
}
// list_sessions 不含呼叫端自己，面板所在的 Session 另由 get_session 取得後併入。
export function withSelfSession(sessions: Session[], self: Session | null): Session[] {
  return self === null || (self.sessionId !== undefined && sessions.some(session => session.sessionId === self.sessionId)) ? sessions : [...sessions, self]
}
export function scopedSessions(script: Result<{ scannedRoots: string[] }>, sessions: Result<Session[]>, current: { roots: string[] } | null = null, self: Session | null = null): Session[] | null {
  return script.ok && sessions.ok ? withSelfSession(filterSessions(sessions.value, sessionScopeRoots(current, script.value.scannedRoots)), self) : null
}
// 標示放在列標題開頭：tag 欄在窄面板會整個隱藏，標題開頭則一定看得到。
export const SELF_SESSION_LABEL = '本 Session'
export function sessionDisplayName(title: string, isSelf: boolean): string {
  return isSelf ? `${SELF_SESSION_LABEL} · ${title}` : title
}
// 呼叫 get_session 取得自己的等待上限；逾時視同取不到，其餘區塊照常更新。
export const SELF_SESSION_TIMEOUT_MS = 5000
export function finishedSessions(previous: ReadonlyMap<string, boolean> | null, current: Session[]): { next: Map<string, boolean>; finished: string[] } {
  const next = new Map<string, boolean>()
  const finished: string[] = []
  for (const session of current) {
    const id = session.sessionId
    if (!id) continue
    const running = session.isRunning === true
    next.set(id, running)
    if (previous?.get(id) === true && !running) finished.push(session.title || session.name || id)
  }
  return { next, finished }
}
export function finishedToastText(titles: string[]): string {
  const displayed = titles.slice(0, 3).map(title => clip(title, 30))
  return titles.length === 1 ? `「${displayed[0]}」已跑完` : `${titles.length} 個 Session 已跑完：${displayed.join('、')}${titles.length > 3 ? '…' : ''}`
}
export function parseSelfSession(result: unknown): Session | null {
  try {
    if (!isRecord(result) || result.isError === true) return null
    let body: unknown = result.structuredContent
    if (body == null && Array.isArray(result.content)) body = JSON.parse(result.content.filter(item => isRecord(item) && item.type === 'text').map(item => String((item as { text?: unknown }).text ?? '')).join('\n'))
    if (!isRecord(body) || typeof body.sessionId !== 'string' || !STORE_ID.test(body.sessionId)) return null
    const session: Session = { sessionId: body.sessionId, cwd: body.cwd, lastActivityAt: body.lastActivityAt, link: body.link }
    if (typeof body.title === 'string') session.title = body.title
    if (typeof body.name === 'string') session.name = body.name
    if (typeof body.isRunning === 'boolean') session.isRunning = body.isRunning
    if (typeof body.isArchived === 'boolean') session.isArchived = body.isArchived
    return session
  } catch { return null }
}
export function parseSelfSessionId(result: unknown): string | null {
  return parseSelfSession(result)?.sessionId ?? null
}
