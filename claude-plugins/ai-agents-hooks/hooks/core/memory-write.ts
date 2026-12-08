// Claude Code 自動記憶寫入時的分界提醒。分界條文在 rules/claude/20-coordination.md「規則、本機檔案與自動記憶的分界」。
import { field, isBlank, sameText } from './io'

// <任意>\.claude\projects\<專案>\memory\<檔名>.md，接受 \ 與 /，不分大小寫。
const MEMORY_FILE_PATTERN = /[\\/]\.claude[\\/]+projects[\\/]+[^\\/]+[\\/]+memory[\\/]+([^\\/]+\.md)$/iu

/** 路徑是自動記憶目錄下的條目檔（MEMORY.md 索引除外）時回傳 true。 */
export function isMemoryEntryPath(path: string): boolean {
  const match = MEMORY_FILE_PATTERN.exec(path)
  if (match === null) return false
  return (match[1] ?? '').toLowerCase() !== 'memory.md'
}

/**
 * PostToolUse 提醒：Write 或 Edit 寫入自動記憶條目檔時回傳分界判斷題。只提醒不阻擋，無法判定時回傳 undefined。
 */
export function memoryWriteReminder(input: unknown): string | undefined {
  const tool = field(input, 'tool_name')
  if (!sameText(tool, 'Write') && !sameText(tool, 'Edit')) return undefined
  const filePath = field(field(input, 'tool_input'), 'file_path')
  if (typeof filePath !== 'string' || isBlank(filePath)) return undefined
  if (!isMemoryEntryPath(filePath)) return undefined
  return [
    'memory-boundary: ' + filePath + ' 是 Claude Code 自動記憶。依 rules/claude/20-coordination.md「規則、本機檔案與自動記憶的分界」重新判定這筆內容：',
    '1. 現行規則（instructions.md、rules/claude/、skill、專案 AGENTS.md）已經寫了嗎？',
    '2. 是換一個專案仍適用的做事方式，或是在描述某個腳本、skill、派工或流程怎麼操作嗎？（使用者對做事方式的偏好算；使用者本人的背景不算）',
    '3. Claude 端以外的平台或派出的執行者做事時需要這項事實嗎？',
    '任一題為是時，刪除這筆記憶（並移除 MEMORY.md 的對應行）：第 1 題內容與規則相同時只刪除，不再看第 2、3 題；第 1 題內容與規則不同，或第 2 題為是時，向使用者提議修改規則，使用者說只適用此專案時寫入專案根目錄 AGENTS.local.md；只有第 3 題為是時寫入 AGENTS.local.md「環境前置作業與已知陷阱」節。'
  ].join('\n')
}
