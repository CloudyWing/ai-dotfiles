// 測試用轉接器：以 node 執行攔截判定，輸入輸出比照命令型 hook。只供 scripts/tests 下的測試使用，不是外掛執行期的一部分。
// stdin 為單一事件 { tool_name, tool_input: { command }, cwd, root } 或這類物件的陣列。
// 單一事件放行時沒有輸出；陣列的輸出是等長的陣列，放行者為 null。用法：node --no-warnings tests/run-hook.ts
import { existsSync, readFileSync } from 'node:fs'
import { dirname } from 'node:path'
import { registerHooks } from 'node:module'
import { fileURLToPath } from 'node:url'
import { spawnSync } from 'node:child_process'
import type { GateIo } from '../hooks/core/io'

// hooks 模組的相對匯入不帶副檔名（引擎的解析方式），node 需要補上 .ts。
registerHooks({
  resolve(specifier, context, nextResolve) {
    if (specifier.startsWith('.') && !/\.[cm]?[jt]sx?$/u.test(specifier)) return nextResolve(specifier + '.ts', context)
    return nextResolve(specifier, context)
  }
})

const { judge, SUSPECT, FAILURE_TEXT } = await import('../hooks/register')

interface HookInput {
  tool_name?: string
  tool_input?: { command?: string }
  cwd?: string
  root?: string
}

function ioOf(input: HookInput): GateIo {
  const cwd = input.cwd ?? process.cwd()
  return {
    run: async (argv, timeoutMs) => {
      const [command, ...rest] = argv
      const result = spawnSync(command ?? '', rest, { cwd: existsSync(cwd) ? cwd : undefined, encoding: 'utf8', timeout: timeoutMs, windowsHide: true })
      if (result.error !== undefined || result.status === null) throw result.error ?? new Error('process failed')
      return { exitCode: result.status, stdout: result.stdout }
    },
    exists: async path => existsSync(path),
    readText: async path => readFileSync(path, 'utf8'),
    cwd: async () => cwd,
    root: async () => input.root ?? cwd,
    home: async () => process.env['USERPROFILE'] ?? process.env['HOME'] ?? '',
    localAppData: async () => process.env['LOCALAPPDATA'],
    temporaryRoots: async () => [process.env['TEMP'], process.env['TMP'], process.env['LOCALAPPDATA'] ? `${process.env['LOCALAPPDATA']}\\Temp` : undefined].flatMap(root => root ? [root] : []),
    pluginRoot: dirname(dirname(fileURLToPath(import.meta.url)))
  }
}

async function run(input: HookInput): Promise<unknown> {
  const command = input.tool_input?.command ?? ''
  let verdict
  try {
    verdict = await judge(ioOf(input), input.tool_name ?? 'Bash', command)
  } catch (error) {
    process.stderr.write(String(error instanceof Error ? error.stack : error) + '\n')
    verdict = SUSPECT.test(command) ? { kind: 'deny' as const, text: FAILURE_TEXT } : { kind: 'pass' as const }
  }
  if (verdict.kind === 'pass') return null
  return { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: verdict.kind, permissionDecisionReason: verdict.text } }
}

// 單一 JSON 文字、純 ASCII、不帶 BOM，非 ASCII 字元以 \uXXXX 跳脫。
function emit(payload: unknown): void {
  const ascii = JSON.stringify(payload).replace(/[^\u0000-\u007F]/gu, text => Array.from({ length: text.length }, (_unused, index) => String.fromCharCode(92) + 'u' + text.charCodeAt(index).toString(16).padStart(4, '0')).join(''))
  process.stdout.write(ascii, 'ascii')
}

const input = JSON.parse(readFileSync(0, 'utf8')) as HookInput | HookInput[]
if (Array.isArray(input)) {
  const results: unknown[] = []
  for (const item of input) results.push(await run(item))
  emit(results)
} else {
  const result = await run(input)
  if (result !== null) emit(result)
}
