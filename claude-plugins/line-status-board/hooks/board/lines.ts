import type { DotTone } from '../../types'
import { isRecord, isUnder, normalizePath, optional, toEpochMs } from './common'
import type { Dispatch } from './dispatch'
import type { Session } from './sessions'
import { DETACHED_BRANCH } from './workroots'
import type { Root } from './workroots'

export function lineTone(state: { hasError: boolean; isRunning: boolean }): DotTone {
  return state.hasError ? 'error' : state.isRunning ? 'success' : 'inactive'
}
export type Line = { LineSlug: string; WorkRoot: string; Kind?: string | null; SemanticLabel?: string | null; CheckpointType?: string | null; CheckpointUpdatedUtc?: string | null; NextStepSummary?: string | null; CreatedUtc?: string | null; HasRequirementSummary?: boolean | null; HasDesign?: boolean | null; ReportUpdatedUtc?: string | null; HasClosureReport?: boolean | null; Error?: string | null; dispatchTokens?: Record<string, unknown> | null }
export function isLine(value: unknown): value is Line {
  return isRecord(value) && typeof value.LineSlug === 'string' && typeof value.WorkRoot === 'string'
    && (value.dispatchTokens === undefined || value.dispatchTokens === null || isRecord(value.dispatchTokens))
    && ['Kind', 'SemanticLabel', 'CheckpointType', 'CheckpointUpdatedUtc', 'NextStepSummary', 'CreatedUtc', 'ReportUpdatedUtc', 'Error'].every(key => optional(value[key], 'string'))
    && ['HasRequirementSummary', 'HasDesign', 'HasClosureReport'].every(key => optional(value[key], 'boolean'))
}
export const COORDINATION_LINE_SLUG = 'coordination'
// 保留 slug 的全貌文件線不列入任何工作線清單。
export function isListedLine(line: Line): boolean {
  return line.LineSlug !== COORDINATION_LINE_SLUG
}
export function mapSessionToLine(session: Session, document: { lines: Line[]; scannedRoots: string[]; workRoots: Root[] }): string | null {
  const named = document.lines.find(line => session.name && line.LineSlug === session.name)
  if (named) return named.LineSlug
  if (typeof session.cwd !== 'string') return null
  const cwd = session.cwd
  const root = document.scannedRoots.filter(item => isUnder(cwd, item)).sort((a, b) => normalizePath(b).length - normalizePath(a).length)[0]
  if (!root || !document.workRoots.some(item => normalizePath(item.Path) === normalizePath(root) && item.IsLinkedWorktree === true)) return null
  const lines = document.lines.filter(line => normalizePath(line.WorkRoot) === normalizePath(root))
  return lines.length === 1 ? lines[0].LineSlug : null
}
export type LandedContext = { rawLines: Line[]; workRoots: Root[]; currentRoots: string[]; branches: ReadonlySet<string> | null }
export function parseFeatureBranches(stdout: string): Set<string> {
  return new Set(stdout.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, '').split(/\r?\n/).map(line => line.replace(/^\s*[*+]?\s*/, '').trim()).filter(line => line.startsWith('feature/')))
}
// 持有這條線紀錄的連結工作樹（只看目前 repo 的工作目錄）。線的分支以工作樹判定，不以分支名稱判定：
// 工作樹持有該線的紀錄時，它目前的分支就是該線的線分支，分支名稱不一定是 feature/<slug>。
export function lineOwnerRoots(slug: string, context: Pick<LandedContext, 'rawLines' | 'workRoots' | 'currentRoots'>): Root[] {
  const current = new Set(context.currentRoots.map(normalizePath))
  const holders = new Set(context.rawLines.filter(item => item.LineSlug === slug).map(item => normalizePath(item.WorkRoot)))
  return context.workRoots.filter(root => root.IsLinkedWorktree === true && holders.has(normalizePath(root.Path)) && current.has(normalizePath(root.Path)))
}
export function isLanded(line: Line, context: LandedContext): boolean {
  if (line.Error || context.branches === null || checkpointKind(line.CheckpointType) !== 'developer-collected') return false
  const roots = new Set(context.currentRoots.map(normalizePath))
  if (!roots.has(normalizePath(line.WorkRoot))) return false
  const matches = new Set(context.rawLines.filter(item => item.LineSlug === line.LineSlug && roots.has(normalizePath(item.WorkRoot))).map(item => normalizePath(item.WorkRoot)))
  if (matches.size < 2 || !context.workRoots.some(root => root.IsLinkedWorktree === false && matches.has(normalizePath(root.Path)))) return false
  // 持有該線的連結工作樹所在的分支即線分支；分支未合入主分支（MainAhead 不是 0，含未知與未在分支上）或工作樹查詢失敗（Error）時不算已落地。
  const ownerBranches = new Set<string>()
  for (const owner of lineOwnerRoots(line.LineSlug, context)) {
    if (owner.Error) return false
    if (!owner.Branch) continue
    if (owner.Branch === DETACHED_BRANCH || owner.MainAhead !== 0) return false
    ownerBranches.add(owner.Branch)
  }
  // feature/<slug> 分支仍在時視為尚未落地，除非它就是持有該線的工作樹所在的分支（改以上列 MainAhead 判定）。
  const featureBranch = 'feature/' + line.LineSlug
  return !context.branches.has(featureBranch) || ownerBranches.has(featureBranch)
}
export type LineRun = { TaskType?: string | null; StartedUtc?: string | null; EndedUtc?: string | null; LastEventUtc?: string | null; RecordUpdatedUtc?: string | null }
function runsOf(slug: string, dispatch: Dispatch | null): LineRun[] {
  if (dispatch === null) return []
  const runs = dispatch.runs.filter(run => run.LineSlug === slug)
  const keys = new Set(runs.map(run => run.RunKey))
  return [...runs, ...(dispatch.history ?? []).filter(item => item.LineSlug === slug && !keys.has(item.RunKey))]
}
function hasOpenRun(slug: string, dispatch: Dispatch | null): boolean {
  return (dispatch?.runs ?? []).some(run => run.LineSlug === slug && (run.State === 'running' || run.State === 'overdue' || run.State === 'pending'))
}
export type CheckpointKind = 'design-accepted' | 'developer-collected' | 'other' | null
// 檢查點類型可能帶括號說明（如「developer-collected（階段）」），去除後以前綴比對；空值回傳 null。
export function checkpointKind(raw: string | null | undefined): CheckpointKind {
  let value = raw || ''
  let previous: string
  do { previous = value; value = value.replace(/（[^（）]*）|\([^()]*\)/g, '') } while (value !== previous)
  value = value.replace(/[（(].*$/, '').trim().toLowerCase()
  if (!value) return null
  return value.startsWith('design-accepted') ? 'design-accepted' : value.startsWith('developer-collected') ? 'developer-collected' : 'other'
}
export type LineStage = 'clarify' | 'design' | 'implement' | 'collected' | 'review' | 'adhoc' | 'closed' | 'unknown'
export const STAGE_LABELS: Record<LineStage, string> = { clarify: '釐清中', design: '設計中', implement: '開發中', collected: '開發完成', review: '審查中', adhoc: '單次任務', closed: '已結案', unknown: '進行中' }
// 超過這段時間沒有活動的線不列出。
export const STALE_CUTOFF_MS = 30 * 24 * 60 * 60 * 1000
export type MergedLine = { slug: string; semanticLabel: string | null; kind: 'workflow' | 'adhoc'; checkpoint: CheckpointKind; checkpointMs: number | null; hasSummary: boolean; hasDesign: boolean; hasClosure: boolean; lastActivityMs: number | null; error: string | null; record: Line }
// 同一 LineSlug 跨 root 合併為一筆；代表紀錄取檢查點時間最新者，時間相同時優先取沒有 Error 者。
export function mergeLines(lines: Line[], dispatch: Dispatch | null): MergedLine[] {
  const groups = new Map<string, Line[]>()
  for (const line of lines) groups.set(line.LineSlug, [...(groups.get(line.LineSlug) ?? []), line])
  const timestamp = (value?: string | null) => toEpochMs(value) ?? -Infinity
  const merged: MergedLine[] = []
  for (const [slug, items] of groups) {
    let selected = items[0]
    for (const line of items.slice(1)) {
      const nextTime = timestamp(line.CheckpointUpdatedUtc)
      const previousTime = timestamp(selected.CheckpointUpdatedUtc)
      if (nextTime > previousTime || (nextTime === previousTime && !!selected.Error && !line.Error)) selected = line
    }
    const times = items.flatMap(line => [line.CheckpointUpdatedUtc, line.ReportUpdatedUtc, line.CreatedUtc]).map(toEpochMs)
    for (const run of runsOf(slug, dispatch)) times.push(...[run.StartedUtc, run.EndedUtc, run.LastEventUtc, run.RecordUpdatedUtc].map(toEpochMs))
    const known = times.filter((value): value is number => value !== null)
    merged.push({
      slug,
      semanticLabel: items.map(line => line.SemanticLabel?.trim() ?? '').find(Boolean) ?? null,
      kind: items.some(line => line.Kind === 'adhoc') ? 'adhoc' : 'workflow',
      checkpoint: checkpointKind(selected.CheckpointType),
      checkpointMs: toEpochMs(selected.CheckpointUpdatedUtc),
      hasSummary: items.some(line => line.HasRequirementSummary === true),
      hasDesign: items.some(line => line.HasDesign === true),
      hasClosure: items.some(line => line.HasClosureReport === true),
      lastActivityMs: known.length ? Math.max(...known) : null,
      error: selected.Error || null,
      record: selected
    })
  }
  return merged
}
// ownerRoots 為持有該線紀錄的連結工作樹（lineOwnerRoots），其分支領先主分支時推定開發中；沒有傳入時只依 feature/<slug> 分支判定。
export type StageContext = { branches: ReadonlySet<string> | null; latestRun: LineRun | null; hasOpenReview: boolean; landed: boolean; ownerRoots?: Root[] }
// 階段規則依序判定，命中即停。已落地或報告目錄有驗收報告、結案報告的線為「已結案」。
export function lineStage(line: MergedLine, context: StageContext): LineStage {
  if (context.landed || line.hasClosure) return 'closed'
  if (line.kind === 'adhoc') return 'adhoc'
  if (line.checkpoint === 'developer-collected') {
    const run = context.latestRun
    const runMs = run === null ? null : [run.StartedUtc, run.EndedUtc, run.LastEventUtc, run.RecordUpdatedUtc].map(toEpochMs).filter((value): value is number => value !== null).reduce<number | null>((max, value) => max === null || value > max ? value : max, null)
    const reviewedAfter = run !== null && run.TaskType === 'review' && runMs !== null && line.checkpointMs !== null && runMs >= line.checkpointMs
    return context.hasOpenReview || reviewedAfter ? 'review' : 'collected'
  }
  const ownerAhead = (context.ownerRoots ?? []).some(root => !!root.Branch && root.Branch !== DETACHED_BRANCH && (root.MainAhead ?? 0) > 0)
  if (line.checkpoint === 'design-accepted' || (line.checkpoint === null && (context.branches?.has('feature/' + line.slug) === true || ownerAhead))) return 'implement'
  if (line.checkpoint === 'other') return 'unknown'
  return line.hasSummary ? 'design' : 'clarify'
}
// 沒有 Session 與開啟中派工的線，最後活動超過這段時間即不再視為進行中。
export const INACTIVE_AFTER_MS = 24 * 60 * 60 * 1000
export type ClassifyContext = { nowMs: number; running: ReadonlySet<string>; dispatch: Dispatch | null; landed: ReadonlySet<string> }
// 進行中、停擺與已結束的分類：有 Session 執行中、開啟中派工或帶 Error 的線留在進行中；其餘超過 STALE_CUTOFF_MS 沒有活動的線不列出。
// 已落地或有結案報告的線歸入已結束；沒有活動時間或超過 INACTIVE_AFTER_MS 沒有活動、且未落地也沒有結案報告的線歸入停擺。三者都依最後活動時間降冪，缺值排最後。
export function classifyLines(merged: MergedLine[], context: ClassifyContext): { active: MergedLine[]; stalled: MergedLine[]; closed: MergedLine[] } {
  const active: MergedLine[] = []
  const stalled: MergedLine[] = []
  const closed: MergedLine[] = []
  for (const line of merged) {
    if (context.running.has(line.slug) || hasOpenRun(line.slug, context.dispatch) || line.error) { active.push(line); continue }
    if (line.lastActivityMs !== null && context.nowMs - line.lastActivityMs > STALE_CUTOFF_MS) continue
    if (context.landed.has(line.slug) || line.hasClosure) closed.push(line)
    else if (line.lastActivityMs === null || context.nowMs - line.lastActivityMs > INACTIVE_AFTER_MS) stalled.push(line)
    else active.push(line)
  }
  const order = (a: MergedLine, b: MergedLine) => (b.lastActivityMs ?? -Infinity) - (a.lastActivityMs ?? -Infinity) || a.slug.localeCompare(b.slug)
  return { active: active.sort(order), stalled: stalled.sort(order), closed: closed.sort(order) }
}
