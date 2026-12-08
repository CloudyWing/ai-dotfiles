import type { DetailSegment, DotTone } from '../../types'
import { isAbsoluteWindowsPath, isRecord, leafName, normalizePath, numberTone, optional, toWindowsPath } from './common'

export const GIT_TIMEOUT_MS = 3000
export const MAX_EXTRA_ROOTS = 64
// 圓點色與 rootAnomalies 一致：只有未在分支上、有未提交改動、落後主分支三種狀況為橘；未 push 與領先為灰。
export function rootTone(root: Root): DotTone {
  return root.Error ? 'error' : rootAnomalies(root).length > 0 ? 'warning' : 'inactive'
}
export function rootDetail(root: Root): DetailSegment[] | null {
  const result: DetailSegment[] = []
  const add = (value: number | null | undefined, kind: 'dirty' | 'unpushed' | 'ahead' | 'behind', prefix: string, suffix: string) => {
    if (value == null || !Number.isFinite(value) || value <= 0) return
    if (result.length) result.push({ text: ' · ', tone: 'normal' })
    const tone = numberTone(kind, value)
    // 需要注意的片段以「標籤加數字」整段標色，其餘維持標籤與數字分開的灰字。
    if (tone === 'warning') { result.push({ text: `${prefix}${value}${suffix}`, tone }); return }
    if (prefix) result.push({ text: prefix, tone: 'normal' })
    result.push({ text: String(value), tone })
    if (suffix) result.push({ text: suffix, tone: 'normal' })
  }
  add(root.DirtyCount, 'dirty', '', ' 未 commit')
  add(root.UpstreamAhead, 'unpushed', '', ' 未 push')
  add(root.MainAhead, 'ahead', '領先 ', '')
  add(root.MainBehind, 'behind', '落後 ', '')
  return result.length ? result : null
}
export type Root = { Path: string; IsLinkedWorktree?: boolean | null; Branch?: string | null; DirtyCount?: number | null; MainAhead?: number | null; MainBehind?: number | null; Upstream?: string | null; UpstreamAhead?: number | null; Error?: string | null }
export type WorktreeEntry = { path: string; isBare: boolean }
export type GitProbe = { kind: 'failed' } | { kind: 'notRepo' } | { kind: 'repo'; topLevel: string; worktrees: WorktreeEntry[] | null }
export type CurrentRepo = { name: string; isGit: boolean; roots: string[]; forced: string[] }
export function isRoot(value: unknown): value is Root {
  return isRecord(value) && typeof value.Path === 'string' && optional(value.IsLinkedWorktree, 'boolean')
    && ['Branch', 'Upstream', 'Error'].every(key => optional(value[key], 'string'))
    && ['DirtyCount', 'MainAhead', 'MainBehind', 'UpstreamAhead'].every(key => optional(value[key], 'number'))
}
export function parseWorktreeList(stdout: string): WorktreeEntry[] {
  const entries: WorktreeEntry[] = []
  let current: WorktreeEntry | null = null
  for (const line of stdout.split(/\r?\n/)) {
    if (line.startsWith('worktree ')) {
      const path = toWindowsPath(line.slice(9))
      current = isAbsoluteWindowsPath(path) ? { path, isBare: false } : null
      if (current) entries.push(current)
    } else if (line === 'bare' && current) current.isBare = true
  }
  return entries
}
export function splitRoots(value?: string): string[] {
  return (value || '').split(';').map(item => item.trim()).filter(Boolean)
}
export function coversPath(entry: string, path: string): boolean {
  const e = normalizePath(entry)
  const p = normalizePath(path)
  if (e === p) return true
  if (!e.endsWith('\\*')) return false
  let prefix = e.slice(0, -2)
  if (/[*?\[\]]/.test(prefix)) return false
  if (/^[a-z]:$/.test(prefix)) prefix += '\\'
  let parent = p.slice(0, p.lastIndexOf('\\'))
  if (/^[a-z]:$/.test(parent)) parent += '\\'
  return parent === prefix
}
export type WorkRootArgument = { roots: string | null; includeDefaults: boolean }
// 預設清單由腳本以 git worktree list 動態取得；沒有設定 workRoots 時，這裡只附上目前 repo 的路徑並要求腳本併入預設清單。
export function buildWorkRootArgument(configured: string | undefined, current: CurrentRepo | null): WorkRootArgument {
  const config = splitRoots(configured)
  const original = config.length ? configured!.trim() : null
  if (!current || !current.roots.length) return { roots: original, includeDefaults: false }
  const added: string[] = []
  const seen = new Set<string>()
  for (const path of current.roots) {
    const key = normalizePath(path)
    if (path.includes(';') || seen.has(key) || config.some(entry => coversPath(entry, path))) continue
    seen.add(key)
    added.push(path)
    if (added.length === MAX_EXTRA_ROOTS) break
  }
  if (!added.length) return { roots: original, includeDefaults: false }
  const escaped = added.map(path => path.replace(/[\[\]]/g, match => '`' + match))
  return config.length ? { roots: [...config, ...escaped].join(';'), includeDefaults: false } : { roots: escaped.join(';'), includeDefaults: true }
}
export function buildForceWorkRootArgument(current: CurrentRepo | null): string | null {
  const seen = new Set<string>()
  const paths = (current?.forced || []).filter(path => {
    const key = normalizePath(path)
    if (path.includes(';') || seen.has(key)) return false
    seen.add(key)
    return true
  })
  return paths.length ? paths.join(';') : null
}
export function resolveCurrentRepo(cwd: string | null, probe: GitProbe): CurrentRepo | null {
  if (!cwd || !isAbsoluteWindowsPath(toWindowsPath(cwd)) || probe.kind === 'failed') return null
  const path = toWindowsPath(cwd)
  if (probe.kind === 'notRepo') return { name: leafName(path), isGit: false, roots: [path], forced: [path] }
  const top = toWindowsPath(probe.topLevel)
  if (!isAbsoluteWindowsPath(top)) return null
  const entries = probe.worktrees || []
  const unique = (paths: string[]) => paths.filter((item, index) => paths.findIndex(other => normalizePath(other) === normalizePath(item)) === index)
  const roots = unique([...entries.filter(entry => !entry.isBare).map(entry => toWindowsPath(entry.path)), top])
  const forced = unique([...(entries[0] && !entries[0].isBare ? [toWindowsPath(entries[0].path)] : []), top])
  return { name: leafName(entries[0]?.path || top), isGit: true, roots, forced }
}
export function orderWorkRoots(roots: Root[], current: CurrentRepo | null): Root[] {
  if (!current) return [...roots]
  const rank = (root: Root) => current.roots.findIndex(path => normalizePath(path) === normalizePath(root.Path))
  return [...roots].sort((a, b) => {
    const left = rank(a), right = rank(b)
    return (left < 0 ? Infinity : left) - (right < 0 ? Infinity : right) || 0
  })
}
export function currentLabel(current: CurrentRepo | null): string | null {
  return current ? `目前：${current.name}${current.isGit ? '' : '（非 Git）'}` : null
}
export function remainingBudgetMs(totalMs: number, elapsedMs: number): number {
  return Math.max(1000, totalMs - Math.max(0, elapsedMs))
}
// 腳本對沒有分支的工作目錄寫入的字面值（機器可讀），顯示時轉為 branchText。
export const DETACHED_BRANCH = '(detached)'
export function branchText(root: Root): string {
  return root.Branch === DETACHED_BRANCH ? '未在分支上' : root.Branch || '-'
}
// 靠右的分支文字只有「未在分支上」需要注意，以橘字顯示。
export function branchTone(root: Root): 'warning' | null {
  return root.Branch === DETACHED_BRANCH ? 'warning' : null
}
export type RootAnomaly = { kind: 'detached' | 'dirty' | 'behind'; badge: string; text: string }
// 需要使用者留意的工作目錄狀態，依優先序排列：未在分支上、有未提交的改動、落後主分支。
export function rootAnomalies(root: Root): RootAnomaly[] {
  const result: RootAnomaly[] = []
  if (root.Branch === DETACHED_BRANCH) result.push({ kind: 'detached', badge: '未在分支上', text: '目前未在分支上' })
  if ((root.DirtyCount ?? 0) > 0) result.push({ kind: 'dirty', badge: '未提交改動', text: `${root.DirtyCount} 未 commit` })
  if ((root.MainBehind ?? 0) > 0) result.push({ kind: 'behind', badge: '落後主分支', text: `落後 ${root.MainBehind}` })
  return result
}
