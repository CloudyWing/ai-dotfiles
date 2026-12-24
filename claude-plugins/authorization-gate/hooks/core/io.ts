// 判定邏輯對外的 I/O 介面與三類判定共用的型別。register.ts 以引擎的 $ 實作，tests/run-hook.ts 以 node 實作。
import type { Segment } from './shell-segments'

export interface GateIo {
  /** 執行外部命令。無法啟動或逾時時 reject。 */
  run(argv: readonly string[], timeoutMs: number): Promise<{ exitCode: number; stdout: string; isTruncated?: boolean }>
  /** 查詢失敗時 reject，不以 false 代替。 */
  exists(path: string): Promise<boolean>
  /** 讀取文字檔。檔案不存在或無法讀取時 reject。 */
  readText(path: string): Promise<string>
  cwd(): Promise<string>
  root(): Promise<string>
  /** 使用者目錄。 */
  home(): Promise<string>
  localAppData(): Promise<string | undefined>
  /** 系統暫存目錄。 */
  temporaryRoots(): Promise<string[]>
  readonly pluginRoot: string
}

export type Verdict =
  | { kind: 'pass' }
  | { kind: 'ask'; text: string }
  | { kind: 'deny'; text: string }

export interface GateInput {
  tool: string
  command: string
  segments: Segment[]
  isComplete: boolean
  /** 使用者目錄，用來展開 ~。 */
  home: string
}

export const PASS: Verdict = { kind: 'pass' }

/** 拒絕優先於跳框，跳框優先於放行；同一層的多個原因逐行合併。 */
export function mergeVerdicts(verdicts: readonly Verdict[]): Verdict {
  for (const kind of ['deny', 'ask'] as const) {
    const texts = verdicts.flatMap(verdict => verdict.kind === kind ? [verdict.text] : [])
    if (texts.length > 0) return { kind, text: [...new Set(texts)].join('\n\n') }
  }
  return PASS
}
