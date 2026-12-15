// Write 或 Edit 之後的 Markdown 排版與 BOM 檢查。所有診斷行都經由 io.log 寫入 debug log；
// 其中確定違規的行（全形破折號與 BOM 的警告及其逐行清單）另回傳給呼叫端，由呼叫端以 additionalContext 送給模型。
// 泛用提示與散文冒號的 REVIEW 候選（多為合法標籤句，誤報多）只留在 debug log，沒有確定違規時回傳空陣列。
// 破折號與冒號只掃描本次寫入的文字，不掃描檔案中其他作者原文。Edit 的片段在寫入後的檔案中恰好出現一處時，
// 圍欄程式碼區塊的起始狀態取自該處之前的檔案內容；找不到或出現多處時，片段單獨掃描。
import type { HookIo } from './io'
import { WHITE_SPACE_CLASS, extensionOf, field, sameText, splitLines, trimText } from './io'

const DASH_PATTERN = '——'
const FULL_WIDTH_COLON = '：'
const CJK_COLON_CJK = /(?<=[一-鿿])：(?=[一-鿿])/gu
const COLON_LEAD_WHITELIST = ['如下', '例', '例如', '注意', '說明', '步驟', '格式', '適用情境', '限制', '用途', '條件', '定義', '原則']
const ALWAYS_BOM = ['.ps1', '.psm1', '.csv']
const NEVER_BOM = ['.md', '.json', '.xml', '.yaml', '.yml', '.sh', '.txt', '.ts', '.tsx', '.js', '.vue', '.toml', '.csx']
const PREFIX = '[post-edit-write hook]'
const FENCE = new RegExp(`^[${WHITE_SPACE_CLASS}]*\`\`\``, 'u')
const SENTENCE_END = new RegExp(`[。」][${WHITE_SPACE_CLASS}]*$`, 'u')

function hasBom(bytes: Uint8Array): boolean {
  return bytes.length >= 3 && bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF
}

/** 回傳 text 開頭到 index 所在行之前的圍欄狀態：位於圍欄程式碼區塊內為 true。 */
function fenceStateBefore(text: string, index: number): boolean {
  const lineStart = index <= 0 ? 0 : text.lastIndexOf('\n', index - 1) + 1
  let isInFence = false
  for (const line of splitLines(text.slice(0, lineStart))) {
    if (FENCE.test(line)) isInFence = !isInFence
  }
  return isInFence
}

/** needle 在 text 中恰好出現一次時回傳其位置，否則回傳 undefined。也比對 CRLF 版本的 needle。 */
function uniqueIndexOf(text: string, needle: string): number | undefined {
  const candidates = needle.includes('\n') && text.includes('\r\n') ? [needle, needle.replace(/\r?\n/gu, '\r\n')] : [needle]
  for (const candidate of candidates) {
    const first = text.indexOf(candidate)
    if (first >= 0 && text.indexOf(candidate, first + 1) < 0) return first
  }
  return undefined
}

function markdownMessages(path: string, lines: readonly string[], startsInFence: boolean): { dash: string[]; colon: string[] } {
  const dashHits: string[] = []
  const colonHits: string[] = []
  let isInFence = startsInFence
  lines.forEach((line, index) => {
    // 圍欄程式碼區塊內整段跳過。
    if (FENCE.test(line)) { isInFence = !isInFence; return }
    if (isInFence) return
    // 移除行內 code span，避免程式碼內符號誤判。
    const scan = line.replace(/`[^`]*`/gu, '')
    if (scan.includes(DASH_PATTERN)) dashHits.push(`  written line ${index + 1}: ${trimText(line)}`)
    // 散文式冒號候選：同一行每個前後都是 CJK 的冒號逐一檢查，任一位置的冒號後為完整句（以。」結尾）且引言非標籤白名單時，該行列為一筆候選。
    // 引言取自該冒號與前一個全形冒號之間的文字，行首標籤冒號不會遮蔽同行後段的散文冒號。
    let isColonCandidate = false
    for (const match of scan.matchAll(CJK_COLON_CJK)) {
      const colonIndex = match.index ?? 0
      const previousColon = scan.lastIndexOf(FULL_WIDTH_COLON, colonIndex - 1)
      const lead = trimText(scan.slice(previousColon + 1, colonIndex))
      const tail = trimText(scan.slice(colonIndex + 1))
      const isLabel = COLON_LEAD_WHITELIST.some(word => lead.endsWith(word))
      if (!isLabel && tail !== '' && SENTENCE_END.test(tail)) { isColonCandidate = true; break }
    }
    if (isColonCandidate) colonHits.push(`  written line ${index + 1}: ${trimText(line)}`)
  })
  const dash: string[] = []
  const colon: string[] = []
  if (dashHits.length > 0) {
    dash.push(`${PREFIX} WARNING: ${path} contains forbidden full-width dash (two consecutive U+2014) in the text written by this operation. Replace with comma/semicolon or split into separate sentences, changing only these written lines (line numbers are relative to the written text):`, ...dashHits)
  }
  if (colonHits.length > 0) {
    colon.push(`${PREFIX} REVIEW: ${path} has candidate prose-colon lines in the text written by this operation (mid-sentence CJK colon with a full-sentence tail). Confirm each is not a narrative 'X:Y' continuation; legit lead-ins (e.g. '...如下:') and label fields are acceptable:`, ...colonHits)
  }
  return { dash, colon }
}

/**
 * 回傳本次寫入應送給模型的診斷行（確定違規的部分），所有診斷行逐行交給 io.log。無法判定時回傳空陣列。
 * 破折號與冒號只掃描本次寫入的文字（Write 的 content、Edit 的 new_string），取不到時不掃描；BOM 檢查讀整個檔案位元組。
 */
export async function postEditWriteFindings(io: HookIo, input: unknown): Promise<string[]> {
  const findings: string[] = []
  const emit = (lines: readonly string[], isFinding: boolean): void => {
    for (const line of lines) {
      if (isFinding) findings.push(line)
      io.log(line)
    }
  }
  try {
    const tool = field(input, 'tool_name')
    const isWrite = sameText(tool, 'Write')
    if (!isWrite && !sameText(tool, 'Edit')) return findings
    const toolInput = field(input, 'tool_input')
    const path = field(toolInput, 'file_path')
    if (typeof path !== 'string' || path === '') return findings
    const extension = extensionOf(path).toLowerCase()

    let bytes: Uint8Array | undefined
    try { bytes = await io.readBytes(path) } catch { bytes = undefined }

    if (extension === '.md') {
      emit([`${PREFIX} ${path} was written. Please run check-markdown skill to verify Markdown formatting.`], false)
      const written = field(toolInput, isWrite ? 'content' : 'new_string')
      if (typeof written === 'string' && written.length > 0) {
        // Edit 時以寫入後的檔案文字定位片段，取得片段起點的圍欄狀態；Write 的內容即整份檔案，從頭起算。
        let startsInFence = false
        if (!isWrite && bytes !== undefined) {
          const fileText = new TextDecoder('utf-8').decode(bytes)
          const position = uniqueIndexOf(fileText, written)
          if (position !== undefined) startsInFence = fenceStateBefore(fileText, position)
        }
        const { dash, colon } = markdownMessages(path, splitLines(written), startsInFence)
        emit(dash, true)
        emit(colon, false)
      }
    }
    if (bytes === undefined) return findings

    if (ALWAYS_BOM.includes(extension)) {
      if (!hasBom(bytes)) emit([`${PREFIX} WARNING: ${path} is missing UTF-8 BOM. '${extension}' files require BOM. Please rewrite the file as UTF-8 with BOM.`], true)
    } else if (NEVER_BOM.includes(extension)) {
      if (hasBom(bytes)) emit([`${PREFIX} WARNING: ${path} has unexpected UTF-8 BOM. '${extension}' files should not have BOM. Please rewrite the file as UTF-8 without BOM.`], true)
    }
  } catch {
    // 檢查失敗不影響工具結果。
  }
  return findings
}
