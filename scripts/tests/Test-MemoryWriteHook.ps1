#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')

$repositoryRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
# 判定邏輯在 hooks\core\memory-write.ts，由 tests\run-hook.ts 以命令型 hook 的 stdin 與 stdout 形式執行。
# 註冊層（事件與 matcher 的接線）由 claude-plugins\ai-agents-hooks\tests\register.test.ts 驗證。
$runHookPath = Join-Path $repositoryRoot 'claude-plugins\ai-agents-hooks\tests\run-hook.ts'
$corePath = Join-Path $repositoryRoot 'claude-plugins\ai-agents-hooks\hooks\core\memory-write.ts'
$registerPath = Join-Path $repositoryRoot 'claude-plugins\ai-agents-hooks\hooks\register.ts'

function Invoke-MemoryHook {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Tool, [Parameter(Mandatory)][string]$FilePath)

    $inputText = [ordered]@{ hook_event_name = 'PostToolUse'; tool_name = $Tool; tool_input = [ordered]@{ file_path = $FilePath; content = 'x' } } | ConvertTo-Json -Compress -Depth 4
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = 'node'
    foreach ($item in @('--no-warnings', $runHookPath, 'memory-write')) { $info.ArgumentList.Add($item) }
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::Start($info)
    try {
        $errorTask = $process.StandardError.ReadToEndAsync()
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        $bytes = (New-Object System.Text.UTF8Encoding -ArgumentList @($false)).GetBytes($inputText)
        $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(60000)) { $process.Kill(); throw 'hook process timeout' }
        $stdout = $outputTask.Result
        $json = if ([string]::IsNullOrWhiteSpace($stdout)) { $null } else { ConvertFrom-Json -InputObject $stdout }
        return [pscustomobject]@{ Code = $process.ExitCode; Json = $json; Stdout = $stdout; Stderr = $errorTask.Result }
    }
    finally { $process.Dispose() }
}

try {
    Test-Case 'M01 memory-write.ts 為 UTF-8 無 BOM、CRLF，且 register.ts 匯入它' {
        $bytes = [IO.File]::ReadAllBytes($corePath)
        Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) '含 UTF-8 BOM'
        Assert-True (-not [regex]::IsMatch([Text.Encoding]::UTF8.GetString($bytes), '(?<!\r)\n')) '含單獨 LF 行尾'
        Assert-True ((Get-Content -LiteralPath $registerPath -Raw -Encoding UTF8).Contains("import { memoryWriteReminder } from './core/memory-write'")) 'register.ts 未匯入 memoryWriteReminder'
    }

    $hits = @(
        @('Write', 'C:\Users\someone\.claude\projects\C--Work-Repo\memory\customer-env.md'),
        @('Edit', 'C:/Users/someone/.claude/projects/c--work-repo/memory/Feedback_X.MD'),
        @('Write', '/home/someone/.claude/projects/-home-repo/memory/note.md')
    )
    foreach ($case in $hits) {
        $captured = $case
        Test-Case ('M02 提醒：' + $captured[0] + ' ' + $captured[1]) {
            $result = Invoke-MemoryHook -Tool $captured[0] -FilePath $captured[1]
            Assert-Equal 0 $result.Code $result.Stderr
            $text = [string]$result.Json.hookSpecificOutput.additionalContext
            Assert-True ($text.Contains('memory-boundary: ' + $captured[1])) $result.Stdout
            Assert-True ($text.Contains('規則、本機檔案與自動記憶的分界') -and $text.Contains('AGENTS.local.md')) $text
        }
    }

    $misses = @(
        @('Write', 'C:\Users\someone\.claude\projects\C--Work-Repo\memory\MEMORY.md'),
        @('Write', 'C:\Users\someone\.claude\projects\C--Work-Repo\memory\notes.txt'),
        @('Write', 'C:\Users\someone\.claude\projects\C--Work-Repo\memory\sub\a.md'),
        @('Write', 'C:\repo\docs\memory\a.md'),
        @('Read', 'C:\Users\someone\.claude\projects\C--Work-Repo\memory\customer-env.md')
    )
    foreach ($case in $misses) {
        $captured = $case
        Test-Case ('M03 不提醒：' + $captured[0] + ' ' + $captured[1]) {
            $result = Invoke-MemoryHook -Tool $captured[0] -FilePath $captured[1]
            Assert-Equal 0 $result.Code $result.Stderr
            Assert-True ([string]::IsNullOrWhiteSpace($result.Stdout)) $result.Stdout
        }
    }
}
finally {
    $exitCode = Complete-TestRun
}
exit $exitCode
