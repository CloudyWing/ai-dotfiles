// 註冊層的測試：事件與 matcher 的接線與回傳形狀。判定邏輯本身由 scripts/tests 的 PowerShell 測試經 tests/run-hook.ts 驗證。
import { expect, mock, test } from 'claude-code/testing'
import type { On } from 'claude-code'
import { writeMcpCallRecord } from '../hooks/core/mcp-call-record'

const DOC = 'C:\\repo\\docs\\a.md'

type World = { files: Map<string, string>; writes: Map<string, string>; logs: string[]; gitCalls: string[][] }

// 以記憶體模擬 $.fs、$.process.run 與 $.ui.log；目錄只認 C:\repo\docs。
function world(on: On, gitExitCode = 1): World {
  const state: World = { files: new Map(), writes: new Map(), logs: [], gitCalls: [] }
  on('fs.write', (_$, e) => { state.writes.set(e.path, e.text); return { value: undefined } })
  on('fs.read', (_$, e) => {
    const text = state.files.get(e.path)
    if (text === undefined) return { deny: 'missing' }
    return { value: e.as === 'bytes' ? { base64: btoa(unescape(encodeURIComponent(text))) } : text }
  })
  on('fs.stat', (_$, e) => e.path === 'C:\\repo\\docs' ? { value: { kind: 'dir', size: 0, mtimeMs: 0, isLink: false } } : { deny: 'missing' })
  on('process.run', (_$, e) => { state.gitCalls.push([...e.argv]); return { value: { exitCode: gitExitCode, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } } })
  on('ui.log', (_$, e) => { state.logs.push(e.text); return { value: undefined } })
  on('tool.call', () => ({ result: {} }))
  // 引擎的 settings hook 不存在，classic 事件由測試回答空結果。
  on('classic.PostToolUse', () => ({}))
  on('classic.PostToolUseFailure', () => ({}))
  return state
}

test('R01 Bash 與 PowerShell 直接呼叫 powershell.exe 時拒絕，pwsh 放行', async ($, on) => {
  mock.env(on, {})
  world(on)
  for (const tool of ['Bash', 'PowerShell'] as const) {
    const denied = await $.tool.call({ tool, command: 'powershell.exe -NoProfile -Command "Write-Output x"' })
    expect(denied.isError).toBe(true)
    expect(denied.text).toContain('禁止直接呼叫 powershell.exe（Windows PowerShell 5.1）。')
    const allowed = await $.tool.call({ tool, command: 'pwsh -NoProfile -Command "Write-Output x"' })
    expect(allowed.isError ?? false).toBe(false)
  }
})

test('R02 AI_AGENTS_ALLOW_POWERSHELL51=1 時放行', async ($, on) => {
  mock.env(on, { AI_AGENTS_ALLOW_POWERSHELL51: '1' })
  world(on)
  const result = await $.tool.call({ tool: 'Bash', command: 'powershell.exe -File a.ps1' })
  expect(result.isError ?? false).toBe(false)
})

test('R03 受控 .md 寫入含本機路徑時以 additionalContext 提醒，並呼叫 git check-ignore', async ($, on) => {
  mock.env(on, {})
  const state = world(on, 1)
  state.files.set(DOC, 'x')
  const result = await $.classic.PostToolUse({ session_id: 's1', tool_name: 'Write', tool_input: { file_path: DOC, content: '第一行\n另見 D:\\Work\\data.csv' }, tool_response: {}, tool_use_id: 't' })
  expect(result.additionalContext?.length).toBe(1)
  expect(result.additionalContext?.[0]).toContain('doc-placement: ' + DOC + ' 本次寫入的內容含本機磁碟機絕對路徑')
  expect(result.additionalContext?.[0]).toContain('line 2: D:\\Work\\data.csv')
  expect(state.gitCalls).toEqual([['git', '-C', 'C:\\repo\\docs', 'check-ignore', '-q', '--', DOC]])
})

test('R04 git check-ignore 不是 1 時不提醒', async ($, on) => {
  mock.env(on, {})
  world(on, 0)
  const result = await $.classic.PostToolUse({ session_id: 's1', tool_name: 'Edit', tool_input: { file_path: DOC, old_string: 'a', new_string: 'E:\\Work\\repo' }, tool_response: {}, tool_use_id: 't' })
  expect(result.additionalContext ?? []).toEqual([])
})

test('R05 post-edit-write 有確定違規時（破折號與 BOM）以 additionalContext 送給模型，不含泛用提示；所有行仍寫入 debug log', async ($, on) => {
  mock.env(on, {})
  const state = world(on)
  state.files.set('C:\\repo\\docs\\b.md', '\uFEFF這裡——轉折\n')
  const result = await $.classic.PostToolUse({ session_id: 's1', tool_name: 'Write', tool_input: { file_path: 'C:\\repo\\docs\\b.md', content: '這裡——轉折\n' }, tool_response: {}, tool_use_id: 't' })
  const contexts = (result.additionalContext ?? []).filter(text => text.startsWith('[post-edit-write hook]'))
  expect(contexts.length).toBe(1)
  expect(contexts[0]).toContain('WARNING: C:\\repo\\docs\\b.md contains forbidden full-width dash')
  expect(contexts[0]).toContain('  written line 1: 這裡——轉折')
  expect(contexts[0]).toContain('line numbers are relative to the written text')
  expect(contexts[0]).toContain('has unexpected UTF-8 BOM')
  expect(contexts[0]).not.toContain('was written. Please run check-markdown skill')
  expect(state.logs[0]).toBe('[post-edit-write hook] C:\\repo\\docs\\b.md was written. Please run check-markdown skill to verify Markdown formatting.')
  expect(state.logs.some(line => line.includes('forbidden full-width dash'))).toBe(true)
  expect(state.logs.some(line => line.includes('has unexpected UTF-8 BOM'))).toBe(true)
})

test('R05b 乾淨的 .md 不回傳 post-edit-write 的 additionalContext，泛用提示只在 debug log', async ($, on) => {
  mock.env(on, {})
  const state = world(on)
  state.files.set('C:\\repo\\docs\\c.md', '# 標題\n\n一般段落。\n')
  const result = await $.classic.PostToolUse({ session_id: 's1', tool_name: 'Write', tool_input: { file_path: 'C:\\repo\\docs\\c.md', content: '# 標題\n\n一般段落。\n' }, tool_response: {}, tool_use_id: 't' })
  expect(result.additionalContext ?? []).toEqual([])
  expect(state.logs).toEqual(['[post-edit-write hook] C:\\repo\\docs\\c.md was written. Please run check-markdown skill to verify Markdown formatting.'])
})

test('R05e 散文冒號的 REVIEW 候選只寫入 debug log，不送給模型', async ($, on) => {
  mock.env(on, {})
  const state = world(on)
  state.files.set('C:\\repo\\docs\\d.md', '這是重點：所有請求都會驗證。\n')
  const result = await $.classic.PostToolUse({ session_id: 's1', tool_name: 'Write', tool_input: { file_path: 'C:\\repo\\docs\\d.md', content: '這是重點：所有請求都會驗證。\n' }, tool_response: {}, tool_use_id: 't' })
  expect((result.additionalContext ?? []).some(text => text.includes('[post-edit-write hook]'))).toBe(false)
  expect(state.logs.some(line => line.includes('REVIEW: C:\\repo\\docs\\d.md has candidate prose-colon lines'))).toBe(true)
  expect(state.logs.some(line => line === '  written line 1: 這是重點：所有請求都會驗證。')).toBe(true)
})

test('R05f Edit 既有含破折號的檔案：new_string 乾淨時不回傳，new_string 含破折號時只回傳本次寫入的行', async ($, on) => {
  mock.env(on, {})
  const state = world(on)
  state.files.set('C:\\repo\\docs\\e.md', '作者原文——保留\n要改的一行\n')
  const clean = await $.classic.PostToolUse({ session_id: 's1', tool_name: 'Edit', tool_input: { file_path: 'C:\\repo\\docs\\e.md', old_string: '要改的一行', new_string: '改好的一行' }, tool_response: {}, tool_use_id: 't' })
  expect(clean.additionalContext ?? []).toEqual([])
  expect(state.logs.some(line => line.includes('forbidden full-width dash'))).toBe(false)
  const dirty = await $.classic.PostToolUse({ session_id: 's1', tool_name: 'Edit', tool_input: { file_path: 'C:\\repo\\docs\\e.md', old_string: '要改的一行', new_string: '新的——一行' }, tool_response: {}, tool_use_id: 't' })
  const contexts = dirty.additionalContext ?? []
  expect(contexts.length).toBe(1)
  expect(contexts[0]).toContain('  written line 1: 新的——一行')
  expect(contexts[0]).not.toContain('作者原文')
})

test('R05g Edit 片段位於既有圍欄區塊內時不回傳，位於區塊外時回傳；片段內有圍欄標記時以檔案前綴為起始狀態', async ($, on) => {
  mock.env(on, {})
  const state = world(on)
  const edit = (newString: string) => $.classic.PostToolUse({ session_id: 's1', tool_name: 'Edit', tool_input: { file_path: 'C:\\repo\\docs\\f.md', old_string: 'x', new_string: newString }, tool_response: {}, tool_use_id: 't' })
  state.files.set('C:\\repo\\docs\\f.md', '# 標題\n\n```text\n前\n新的——一行\n後\n```\n')
  expect((await edit('新的——一行')).additionalContext ?? []).toEqual([])
  state.files.set('C:\\repo\\docs\\f.md', '# 標題\n\n```text\n前\n```\n\n新的——一行\n')
  const outside = (await edit('新的——一行')).additionalContext ?? []
  expect(outside.length).toBe(1)
  expect(outside[0]).toContain('  written line 1: 新的——一行')
  state.files.set('C:\\repo\\docs\\f.md', '# 標題\n\n```text\n前\n結束\n```\n正文——破折號\n```\n')
  const mixed = (await edit('結束\n```\n正文——破折號')).additionalContext ?? []
  expect(mixed.length).toBe(1)
  expect(mixed[0]).toContain('  written line 3: 正文——破折號')
  expect(mixed[0]).not.toContain('written line 1: 結束')
})

test('R05c .ps1 缺 BOM 時以 additionalContext 回傳 WARNING', async ($, on) => {
  mock.env(on, {})
  const state = world(on)
  state.files.set('C:\\repo\\scripts\\a.ps1', 'Write-Output x\n')
  const result = await $.classic.PostToolUse({ session_id: 's1', tool_name: 'Edit', tool_input: { file_path: 'C:\\repo\\scripts\\a.ps1', old_string: 'a', new_string: 'b' }, tool_response: {}, tool_use_id: 't' })
  expect(result.additionalContext).toEqual(["[post-edit-write hook] WARNING: C:\\repo\\scripts\\a.ps1 is missing UTF-8 BOM. '.ps1' files require BOM. Please rewrite the file as UTF-8 with BOM."])
  expect(state.logs).toEqual(result.additionalContext)
})

test('R05d post-edit-write 與 doc-path 的 additionalContext 在同一事件共存', async ($, on) => {
  mock.env(on, {})
  const state = world(on, 1)
  const content = '這裡——轉折\n另見 D:\\Work\\data.csv'
  state.files.set(DOC, content)
  const result = await $.classic.PostToolUse({ session_id: 's1', tool_name: 'Write', tool_input: { file_path: DOC, content }, tool_response: {}, tool_use_id: 't' })
  const contexts = result.additionalContext ?? []
  expect(contexts.length).toBe(2)
  expect(contexts.some(text => text.startsWith('[post-edit-write hook] WARNING: ' + DOC + ' contains forbidden full-width dash'))).toBe(true)
  expect(contexts.some(text => text.startsWith('doc-placement: ' + DOC))).toBe(true)
})
const LOCAL = 'C:\\Local'
const CALL_ROOT = LOCAL + '\\ai-agents\\mcp-calls'

test('R06 受控 MCP 工具成功時寫一個呼叫紀錄：路徑為 <LOCALAPPDATA>\\ai-agents\\mcp-calls\\<agent_id>\\<tool_use_id>.json，內容含伺服器、狀態與歸屬', async ($, on) => {
  mock.env(on, { LOCALAPPDATA: LOCAL })
  const state = world(on)
  const result = await $.classic.PostToolUse({ session_id: 's1', agent_id: 'agent-1', agent_type: 'general-purpose', tool_name: 'mcp__playwright__browser_click', tool_input: { ref: 'e1', text: 'password-secret' }, tool_response: { content: 'password-secret' }, tool_use_id: 'tu_1', duration_ms: 12, mcp_server: { name: 'playwright', source: 'user' } })
  expect(result.additionalContext ?? []).toEqual([])
  expect([...state.writes.keys()]).toEqual([CALL_ROOT + '\\agent-1\\tu_1.json'])
  const record = JSON.parse(state.writes.get(CALL_ROOT + '\\agent-1\\tu_1.json') ?? '{}')
  expect(record.schema).toBe('ai-agents.mcp-call.v1')
  expect(record.server).toBe('playwright')
  expect(record.status).toBe('completed')
  expect(record.agent_id).toBe('agent-1')
  expect(record.tool_name).toBe('mcp__playwright__browser_click')
  expect(state.writes.get(CALL_ROOT + '\\agent-1\\tu_1.json')).not.toContain('password')
})

test('R07 受控 MCP 工具失敗時（PostToolUseFailure）寫 failed 紀錄並帶 is_interrupt；flaui-mcp 同樣受控', async ($, on) => {
  mock.env(on, { LOCALAPPDATA: LOCAL })
  const state = world(on)
  await $.classic.PostToolUseFailure({ session_id: 's1', agent_id: 'agent-2', tool_name: 'mcp__flaui-mcp__windows_click', tool_input: { ref: 'x' }, error: 'boom', tool_use_id: 'tu_2', is_interrupt: false })
  const record = JSON.parse(state.writes.get(CALL_ROOT + '\\agent-2\\tu_2.json') ?? '{}')
  expect(record.status).toBe('failed')
  expect(record.is_interrupt).toBe(false)
  expect(record.agent_id).toBe('agent-2')
  expect(record.server).toBe('flaui-mcp')
})

test('R08 非受控伺服器與工具、agent_id 或 tool_use_id 含路徑字元時不寫入', async ($, on) => {
  mock.env(on, { LOCALAPPDATA: LOCAL })
  const state = world(on)
  await $.classic.PostToolUse({ session_id: 's1', agent_id: 'agent-1', tool_name: 'mcp__other__tool', tool_input: {}, tool_response: {}, tool_use_id: 'tu_3' })
  await $.classic.PostToolUse({ session_id: 's1', tool_name: 'Bash', tool_input: {}, tool_response: {}, tool_use_id: 'tu_4' })
  await $.classic.PostToolUse({ session_id: 's1', agent_id: '..\\evil', tool_name: 'mcp__playwright__browser_click', tool_input: {}, tool_response: {}, tool_use_id: 'tu_5' })
  await $.classic.PostToolUse({ session_id: 's1', agent_id: 'agent-1', tool_name: 'mcp__playwright__browser_click', tool_input: {}, tool_response: {}, tool_use_id: '../tu_6' })
  expect(state.writes.size).toBe(0)
})

test('R09 沒有 LOCALAPPDATA 時不寫入，hook 不改變工具結果', async ($, on) => {
  mock.env(on, {})
  const state = world(on)
  const result = await $.classic.PostToolUse({ session_id: 's1', agent_id: 'agent-1', tool_name: 'mcp__playwright__browser_type', tool_input: { text: 'password-secret' }, tool_response: {}, tool_use_id: 'tu_7' })
  expect(result.additionalContext ?? []).toEqual([])
  expect(state.writes.size).toBe(0)
})

test('R10 主執行緒的呼叫（agent_id 缺少或為 null）不寫入：PostToolUse 與 PostToolUseFailure、playwright 與 flaui-mcp 都不產生檔案', async ($, on) => {
  mock.env(on, { LOCALAPPDATA: LOCAL })
  const state = world(on)
  const mainCalls: Array<{ tool: string; id: string; agent?: null }> = [
    { tool: 'mcp__playwright__browser_click', id: 'tu_8' },
    { tool: 'mcp__playwright__browser_click', id: 'tu_9', agent: null },
    { tool: 'mcp__flaui-mcp__windows_click', id: 'tu_10' },
    { tool: 'mcp__flaui-mcp__windows_click', id: 'tu_11', agent: null }
  ]
  for (const call of mainCalls) {
    const extra = call.agent === null ? { agent_id: null } : {}
    await $.classic.PostToolUse({ session_id: 's1', ...extra, tool_name: call.tool, tool_input: {}, tool_response: {}, tool_use_id: call.id })
    await $.classic.PostToolUseFailure({ session_id: 's1', ...extra, tool_name: call.tool, tool_input: {}, error: 'boom', tool_use_id: call.id + '_f', is_interrupt: false })
  }
  expect(state.writes.size).toBe(0)
})

test('R11 紀錄檔寫入失敗時重試一次：第一次失敗、第二次成功時紀錄被寫入且回傳路徑；兩次都失敗時回傳 undefined，不擲出例外', async () => {
  const event = { session_id: 's1', agent_id: 'agent-1', tool_name: 'mcp__playwright__browser_click', tool_use_id: 'tu_12' }
  const expectedPath = CALL_ROOT + '\\agent-1\\tu_12.json'

  const writes = new Map<string, string>()
  let attempts = 0
  const retrying = { writeText: async (path: string, text: string) => { attempts++; if (attempts === 1) throw new Error('directory removed'); writes.set(path, text) } } as unknown as Parameters<typeof writeMcpCallRecord>[0]
  const written = await writeMcpCallRecord(retrying, LOCAL, event, 'completed', '2026-01-01T00:00:00.000Z')
  expect(written).toBe(expectedPath)
  expect(attempts).toBe(2)
  expect([...writes.keys()]).toEqual([expectedPath])
  expect(JSON.parse(writes.get(expectedPath) ?? '{}').tool_use_id).toBe('tu_12')

  let failedAttempts = 0
  const failing = { writeText: async () => { failedAttempts++; throw new Error('denied') } } as unknown as Parameters<typeof writeMcpCallRecord>[0]
  const abandoned = await writeMcpCallRecord(failing, LOCAL, event, 'completed', '2026-01-01T00:00:00.000Z')
  expect(abandoned).toBeUndefined()
  expect(failedAttempts).toBe(2)
})

test('R12 寫入自動記憶條目時以 additionalContext 提醒分界，MEMORY.md 不提醒', async ($, on) => {
  mock.env(on, {})
  world(on)
  const entry = 'C:\\Users\\u\\.claude\\projects\\C--repo\\memory\\fact.md'
  const hit = await $.classic.PostToolUse({ session_id: 's1', tool_name: 'Write', tool_input: { file_path: entry, content: 'x' }, tool_response: {}, tool_use_id: 't' })
  expect(hit.additionalContext?.some(text => text.startsWith('memory-boundary: ' + entry))).toBe(true)
  const index = await $.classic.PostToolUse({ session_id: 's1', tool_name: 'Write', tool_input: { file_path: 'C:\\Users\\u\\.claude\\projects\\C--repo\\memory\\MEMORY.md', content: 'x' }, tool_response: {}, tool_use_id: 't' })
  expect((index.additionalContext ?? []).some(text => text.startsWith('memory-boundary:'))).toBe(false)
})

const WT = 'C:\\main\\.claude\\worktrees\\wt'

// 以記憶體模擬工作樹的 .git 檔案與 session 的 cwd；tool.call 在 hooks 模組之下以空結果回答，命令不會真的執行。
function worktreeWorld(on: On, cwd: string | Error = WT) {
  on('fs.read', (_$, e) => {
    if (e.path === WT + '\\.git') return { value: e.as === 'bytes' ? { base64: btoa('gitdir: C:/main/.git/worktrees/wt\n') } : 'gitdir: C:/main/.git/worktrees/wt\n' }
    return { deny: 'missing' }
  })
  on('fs.stat', () => ({ deny: 'missing' }))
  on('tool.call', () => ({ result: {} }))
  on('session.cwd', () => cwd instanceof Error ? { deny: cwd.message } : { value: cwd })
}

test('R13 連結工作樹內的 subagent 的 Bash 或 PowerShell 命令含主 checkout 內的路徑時拒絕；主迴圈與只含工作樹內路徑的命令放行', async ($, on) => {
  mock.env(on, {})
  worktreeWorld(on)
  for (const tool of ['Bash', 'PowerShell'] as const) {
    const denied = await $.tool.call({ tool, command: 'echo x > C:\\main\\a.txt', agentId: 'agent-1' })
    expect((denied as { deny?: string }).deny).toContain('禁止存取主 checkout')
    const read = await $.tool.call({ tool, command: 'cat C:/main/a.txt', agentId: 'agent-1' })
    expect((read as { deny?: string }).deny).toContain('C:/main/a.txt')
    const main = await $.tool.call({ tool, command: 'echo x > C:\\main\\a.txt' })
    expect((main as { deny?: string }).deny).toBeUndefined()
    const inside = await $.tool.call({ tool, command: 'echo x > C:\\main\\.claude\\worktrees\\wt\\a.txt', agentId: 'agent-1' })
    expect((inside as { deny?: string }).deny).toBeUndefined()
    const adjacent = await $.tool.call({ tool, command: 'cat C:\\main2\\a.txt', agentId: 'agent-1' })
    expect((adjacent as { deny?: string }).deny).toBeUndefined()
  }
})

test('R14 取不到 session 的 cwd 時放行', async ($, on) => {
  mock.env(on, {})
  worktreeWorld(on, new Error('no cwd'))
  const result = await $.tool.call({ tool: 'Bash', command: 'echo x > C:\\main\\a.txt', agentId: 'agent-1' })
  expect((result as { deny?: string }).deny).toBeUndefined()
})
