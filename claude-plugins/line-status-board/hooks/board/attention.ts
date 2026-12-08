import type { BoardAttentionItem } from '../../types'
import { leafName, normalizePath, relativeTime, toEpochMs } from './common'
import { dispatchTaskLabel, overdueDetailText, pendingDetailText } from './dispatch'
import type { Dispatch } from './dispatch'
import { loginCommand } from './quota'
import type { Quota } from './quota'
import type { WaitingItem } from './waiting'
import { waitingText } from './waiting'
import { rootAnomalies } from './workroots'
import type { Root } from './workroots'

export type AttentionWaiting = { item: WaitingItem; title: string; link: string | null; lineSlug: string | null }
export type AttentionInput = { waiting: AttentionWaiting[]; dispatch: Dispatch | null; quota: Quota[]; roots: Root[]; now: Date }
const WAITING_KIND_TEXT = { permission: '需要你同意工具使用', question: '需要你回答問題', plan: '需要你核准計畫' } as const
function waitingItems(input: AttentionInput): BoardAttentionItem[] {
  return [...input.waiting].sort((a, b) => a.item.entry.at - b.item.entry.at).map(({ item, title, link, lineSlug }) => ({
    id: `session:${item.entry.sessionId}`,
    category: 'Session' as const,
    tone: 'warning' as const,
    title,
    badge: waitingText(item.entry),
    when: relativeTime(item.entry.at, input.now),
    detail: `${lineSlug ? `工作線 ${lineSlug} · ` : ''}${WAITING_KIND_TEXT[item.entry.kind]}`,
    link,
    login: null
  }))
}
function dispatchItems(input: AttentionInput): BoardAttentionItem[] {
  const runs = (input.dispatch?.runs ?? []).filter(run => run.State === 'pending' || run.State === 'overdue')
    .sort((a, b) => (toEpochMs(b.StartedUtc) ?? -Infinity) - (toEpochMs(a.StartedUtc) ?? -Infinity))
  return runs.map(run => {
    const started = relativeTime(run.StartedUtc, input.now)
    const overdue = run.State === 'overdue'
    return {
      id: `dispatch:${run.RunKey}`,
      category: '派工' as const,
      tone: overdue ? 'error' as const : 'warning' as const,
      title: `${run.LineSlug} · ${dispatchTaskLabel(run)}`,
      badge: overdue ? '逾時' : '待判定',
      when: started ? `${started}開始` : '',
      detail: overdue ? overdueDetailText(run, input.now) : pendingDetailText(run),
      link: null,
      login: null
    }
  })
}
function accountItems(input: AttentionInput): BoardAttentionItem[] {
  return input.quota.filter(account => account.ErrorKind === 'auth-expired').map(account => ({
    id: `account:${account.Name}`,
    category: '帳號' as const,
    tone: 'error' as const,
    title: `${account.Name} · 登入失效`,
    badge: '需登入',
    when: '',
    detail: '登入憑證已失效，需重新登入才可派工',
    link: null,
    login: { account: account.Name, command: loginCommand(account.CodexHome) }
  }))
}
function permissionItems(input: AttentionInput): BoardAttentionItem[] {
  const mismatch = (input.dispatch?.accounts ?? []).some(account => account.Platform === 'antigravity' && account.PermissionStatus === 'mismatch')
  return mismatch ? [{ id: 'permission:antigravity', category: '權限', tone: 'error', title: 'Antigravity · 權限設定不符', badge: '派工會被拒', when: '', detail: '全域允許規則不符規定，請移除不符規則後重新整理', link: null, login: null }] : []
}
// 只列主 checkout：線工作樹有未提交改動、落後主分支或不在分支上屬常態，狀態只在「工作目錄」區顯示。
function directoryItems(input: AttentionInput): BoardAttentionItem[] {
  return input.roots.filter(root => !root.Error && root.IsLinkedWorktree !== true).flatMap(root => {
    const anomalies = rootAnomalies(root)
    if (!anomalies.length) return []
    return [{ id: `directory:${normalizePath(root.Path)}`, category: '目錄' as const, tone: 'warning' as const, title: leafName(root.Path), badge: anomalies[0].badge, when: '', detail: anomalies.map(item => item.text).join(' · '), link: null, login: null }]
  })
}
// 項目依類別固定順序輸出：Session、派工、帳號、權限、目錄。沒有任何項目時回傳空陣列，面板整區不渲染。
// Codex 全部因額度上限不可用時使用者只能等待，不列入此處，由摘要條的執行者格呈現；登入失效仍列在帳號類。
export function buildAttention(input: AttentionInput): BoardAttentionItem[] {
  return [...waitingItems(input), ...dispatchItems(input), ...accountItems(input), ...permissionItems(input), ...directoryItems(input)]
}
