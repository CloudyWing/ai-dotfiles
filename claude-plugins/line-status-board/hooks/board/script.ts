import { isRecord } from './common'
import type { Result } from './common'
import { parseDispatch } from './dispatch'
import type { Dispatch } from './dispatch'
import { isLine, isListedLine } from './lines'
import type { Line } from './lines'
import { isQuota } from './quota'
import type { Quota } from './quota'
import { isRoot } from './workroots'
import type { Root } from './workroots'

export const SCRIPT_BUDGET_MS = 40000
export type Document = { scannedRoots: string[]; lines: Line[]; workRoots: Root[]; quota: Quota[]; warnings: string[]; dispatch?: Dispatch | null }
export function parseScriptOutput(stdout: string): Result<Document> {
  try {
    const start = stdout.indexOf('{')
    const end = stdout.lastIndexOf('}')
    if (start < 0 || end < start) throw new Error('找不到 JSON')
    const value: unknown = JSON.parse(stdout.slice(start, end + 1))
    if (!isRecord(value) || !Array.isArray(value.scannedRoots)) throw new Error('缺少 scannedRoots')
    if (!value.scannedRoots.every(item => typeof item === 'string') || !Array.isArray(value.lines) || !Array.isArray(value.workRoots) || !Array.isArray(value.quota)) throw new Error('腳本資料格式錯誤')
    return { ok: true, value: { scannedRoots: value.scannedRoots, lines: value.lines.filter(isLine).filter(isListedLine), workRoots: value.workRoots.filter(isRoot), quota: value.quota.filter(isQuota), warnings: Array.isArray(value.warnings) ? value.warnings.filter((item): item is string => typeof item === 'string') : [], dispatch: parseDispatch(value.dispatch) } }
  } catch (error) {
    return { ok: false, error: String(error instanceof Error ? error.message : error).slice(0, 120) }
  }
}
export const SCRIPT_CACHE_KEY = 'script-cache'
export type ScriptCache = { signature: string; owner: string; at: number; stdout: string }
export function scriptSignature(argv: string[]): string {
  const start = argv.indexOf('-File')
  return (start < 0 ? argv : argv.slice(start + 1)).join('\u0001')
}
export function reusableScriptOutput(value: unknown, signature: string, owner: string, nowMs: number, maxAgeMs: number): { stdout: string; at: number } | null {
  if (!isRecord(value) || value.signature !== signature || typeof value.owner !== 'string' || value.owner === owner) return null
  if (typeof value.stdout !== 'string' || typeof value.at !== 'number' || !Number.isFinite(value.at)) return null
  const age = nowMs - value.at
  return age >= 0 && age < maxAgeMs ? { stdout: value.stdout, at: value.at } : null
}
