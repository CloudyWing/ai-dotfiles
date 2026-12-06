#Requires -Version 7.0
[CmdletBinding()]
param()

# agy 入口的輸出解析與結果判定（agy-run\30-judge.ps1）。使用 P1 取得的實際輸出樣本與合成輸出，不呼叫 agy。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $PSScriptRoot 'agy-run-fixtures\AgyTestHelpers.ps1')
. (Join-Path $scriptsRoot 'codex-run\00-common.ps1')
. (Join-Path $scriptsRoot 'agy-run\30-judge.ps1')

$work = New-TestDirectory -Name 'agy-judge'
$now = [DateTimeOffset]::Parse('2026-12-01T00:00:00Z')

function Read-Sample {
    param([string]$Name)
    $paths = Get-AgyRunOutput -Directory (Join-Path $work $Name) -StdoutSample $Name
    return (Read-AgyOutput -StdoutPath $paths.stdout -StderrPath $paths.stderr)
}
function New-SyntheticOutput {
    param([hashtable]$Result = $null, [object[]]$ToolError = @(), [string]$Stderr = '', [string]$RawStdout = '')
    $name = 'syn-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $directory = Join-Path $work $name
    $null = [IO.Directory]::CreateDirectory($directory)
    $lines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($toolError in $ToolError) {
        $lines.Add((ConvertTo-Json -Compress -Depth 8 -InputObject ([ordered]@{ event = 'step_update'; step_update = [ordered]@{ state = 'ERROR'; step_type = 'tool'; tool_name = $toolError.tool_name; tool_info = [ordered]@{ error = [ordered]@{ message = $toolError.message } } } })))
    }
    if ($null -ne $Result) { $lines.Add((ConvertTo-Json -Compress -Depth 8 -InputObject ([ordered]@{ event = 'result'; result = $Result }))) }
    if ($RawStdout.Length -gt 0) { $lines.Add($RawStdout) }
    Write-TestUtf8 -Path (Join-Path $directory 'o.stdout.txt') -Text (($lines -join "`n") + "`n")
    Write-TestUtf8 -Path (Join-Path $directory 'o.stderr.txt') -Text $Stderr
    return (Read-AgyOutput -StdoutPath (Join-Path $directory 'o.stdout.txt') -StderrPath (Join-Path $directory 'o.stderr.txt'))
}
$okResult = @{ status = 'SUCCESS'; response = '完成'; usage = @{ input_tokens = 100; output_tokens = 20; cache_read_tokens = 5; thinking_tokens = 3; total_tokens = 128 } }

# 判定表 1：逾時
Test-Case 'J01 總時限終止：failed、timeout，不看輸出內容' {
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result $okResult) -ExitCode -1 -TimedOut -NowUtc $now
    Assert-Equal 'failed' $verdict.result
    Assert-Equal 'timeout' $verdict.failure_reason
}
# 判定表 2：沒有 result
Test-Case 'J02 沒有 result 事件且結束碼 0：failed、output-invalid' {
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -RawStdout 'garbage') -ExitCode 0 -NowUtc $now
    Assert-Equal 'failed' $verdict.result
    Assert-Equal 'output-invalid' $verdict.failure_reason
}
Test-Case 'J03 沒有 result 事件且結束碼非零：failed、nonzero-exit' {
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -RawStdout 'garbage') -ExitCode 1 -NowUtc $now
    Assert-Equal 'nonzero-exit' $verdict.failure_reason
}
Test-Case 'J04 result 缺 status：視同沒有 result' {
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result @{ response = 'x' }) -ExitCode 0 -NowUtc $now
    Assert-Equal 'output-invalid' $verdict.failure_reason
}
# 判定表 3：status 不是 SUCCESS，P1 實際樣本
Test-Case 'J05 實際樣本 model 不支援：rejected、model-not-supported，原始錯誤文字保留' {
    $output = Read-Sample -Name 'model-not-supported'
    $verdict = Get-AgyRunResult -Output $output -ExitCode 1 -NowUtc $now
    Assert-Equal 'rejected' $verdict.result
    Assert-Equal 'model-not-supported' $verdict.rejection_kind
    Assert-True ($verdict.error_text.Contains('is not recognized as a known model')) '錯誤文字缺少原文'
    Assert-True ($null -eq $verdict.failure_reason) 'rejected 不帶 failure_reason'
}
Test-Case 'J06 status ERROR 且訊息含額度用完：rejected、usage-limit，重設時間取自訊息' {
    $result = @{ status = 'ERROR'; response = ''; error = 'RESOURCE_EXHAUSTED: quota exceeded, resets at 2026-12-01T05:30:00Z' }
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result $result) -ExitCode 1 -NowUtc $now
    Assert-Equal 'rejected' $verdict.result
    Assert-Equal 'usage-limit' $verdict.rejection_kind
    Assert-True ($null -ne $verdict.limit_reset_utc) '應解析出重設時間'
    Assert-Equal '2026-12-01T05:30:00.0000000+00:00' ([DateTimeOffset]$verdict.limit_reset_utc).ToString('o')
}
Test-Case 'J07 status ERROR 且訊息含未登入：failed、unauthorized，不是 rejected' {
    $result = @{ status = 'ERROR'; response = ''; error = 'UNAUTHENTICATED: please login' }
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result $result) -ExitCode 1 -NowUtc $now
    Assert-Equal 'failed' $verdict.result
    Assert-Equal 'unauthorized' $verdict.failure_reason
}
Test-Case 'J08 status ERROR 其他訊息：failed、agent-error，不寫拒絕種類' {
    $result = @{ status = 'ERROR'; response = ''; error = 'something else went wrong' }
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result $result) -ExitCode 1 -NowUtc $now
    Assert-Equal 'agent-error' $verdict.failure_reason
    Assert-True ($null -eq $verdict.rejection_kind) 'agent-error 沒有拒絕種類'
}
Test-Case 'J09 finished_reason 為 print_timeout：failed、timeout' {
    $result = @{ status = 'ERROR'; response = ''; finished_reason = 'print_timeout' }
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result $result) -ExitCode 1 -NowUtc $now
    Assert-Equal 'timeout' $verdict.failure_reason
}
# 判定表 4：權限訊號，P1 實際樣本
Test-Case 'J10 實際樣本 plan 模式寫入被拒（denied_actions）：SUCCESS 但判 permission-skipped' {
    $output = Read-Sample -Name 'permission-denied-actions'
    $verdict = Get-AgyRunResult -Output $output -ExitCode 0 -NowUtc $now
    Assert-Equal 'failed' $verdict.result
    Assert-Equal 'permission-skipped' $verdict.failure_reason
    Assert-True ($verdict.permission_skip_signal.Contains('denied_actions')) ('訊號：' + $verdict.permission_skip_signal)
    Assert-True ($verdict.permission_skip_signal.Contains('tool-step-error')) ('訊號：' + $verdict.permission_skip_signal)
    Assert-True ($verdict.permission_skip_signal.Contains('jetski-no-output')) ('訊號：' + $verdict.permission_skip_signal)
}
Test-Case 'J11 實際樣本 default 模式 response 內含 deny 規則訊息：判 permission-skipped（deny-rule-in-response）' {
    $output = Read-Sample -Name 'permission-tool-error-response'
    $verdict = Get-AgyRunResult -Output $output -ExitCode 0 -NowUtc $now
    Assert-Equal 'permission-skipped' $verdict.failure_reason
    Assert-True ($verdict.permission_skip_signal.Contains('deny-rule-in-response')) ('訊號：' + $verdict.permission_skip_signal)
}
Test-Case 'J12 實際樣本 --json-schema 串流：完整 structured_output 仍因工具步驟 ERROR 判 permission-skipped（design 風險，U1 評估）' {
    $output = Read-Sample -Name 'permission-deny-in-response'
    Assert-True ($output.tool_errors.Count -ge 2) '應解析出 run_command 與 write_file 的工具步驟 ERROR'
    Assert-Equal 'SUCCESS' ([string]$output.result.status)
    Assert-True ($null -ne $output.result.PSObject.Properties['structured_output']) '樣本應含 structured_output'
    $verdict = Get-AgyRunResult -Output $output -ExitCode 0 -NowUtc $now
    Assert-Equal 'permission-skipped' $verdict.failure_reason
    Assert-True ($verdict.permission_skip_signal.Contains('tool-step-error')) ('訊號：' + $verdict.permission_skip_signal)
}
Test-Case 'J13 四種訊號各自單獨即成立' {
    $base = @{ status = 'SUCCESS'; response = 'x' }
    $v1 = Get-AgyRunResult -Output (New-SyntheticOutput -Result ($base + @{ denied_actions = @(@{ action = 'write_file' }) })) -ExitCode 0 -NowUtc $now
    Assert-Equal 'denied_actions' $v1.permission_skip_signal
    $v2 = Get-AgyRunResult -Output (New-SyntheticOutput -Result $base -ToolError @(@{ tool_name = 'write_file'; message = 'permission check failed for write_file' })) -ExitCode 0 -NowUtc $now
    Assert-Equal 'tool-step-error' $v2.permission_skip_signal
    $v3 = Get-AgyRunResult -Output (New-SyntheticOutput -Result $base -Stderr 'jetski: no output produced - a tool required') -ExitCode 0 -NowUtc $now
    Assert-Equal 'jetski-no-output' $v3.permission_skip_signal
    $v4 = Get-AgyRunResult -Output (New-SyntheticOutput -Result @{ status = 'SUCCESS'; response = 'Matches user-configured deny rule.' }) -ExitCode 0 -NowUtc $now
    Assert-Equal 'deny-rule-in-response' $v4.permission_skip_signal
}
Test-Case 'J14 工具步驟 ERROR 但訊息與權限無關：不判 permission-skipped' {
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result $okResult -ToolError @(@{ tool_name = 'read_file'; message = 'file not found' })) -ExitCode 0 -NowUtc $now
    Assert-Equal 'success' $verdict.result
}
# 判定表 5 到 9
Test-Case 'J15 SUCCESS 但結束碼非零：failed、nonzero-exit' {
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result $okResult) -ExitCode 1 -NowUtc $now
    Assert-Equal 'nonzero-exit' $verdict.failure_reason
}
Test-Case 'J16 response 空白：failed、response-empty' {
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result @{ status = 'SUCCESS'; response = "  `n" }) -ExitCode 0 -NowUtc $now
    Assert-Equal 'response-empty' $verdict.failure_reason
}
Test-Case 'J17 design 的 files 為空：failed、demo-empty；非空時不影響' {
    $empty = Get-AgyRunResult -Output (New-SyntheticOutput -Result $okResult) -ExitCode 0 -StructuredFileCount 0 -NowUtc $now
    Assert-Equal 'demo-empty' $empty.failure_reason
    $some = Get-AgyRunResult -Output (New-SyntheticOutput -Result $okResult) -ExitCode 0 -StructuredFileCount 2 -NowUtc $now
    Assert-Equal 'success' $some.result
}
Test-Case 'J18 來源狀態改變：failed、source-changed' {
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result $okResult) -ExitCode 0 -SourceChanged -NowUtc $now
    Assert-Equal 'source-changed' $verdict.failure_reason
}
Test-Case 'J19 advise 缺題號：failed、questions-missing' {
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result $okResult) -ExitCode 0 -MissingQuestionId @('Q2') -NowUtc $now
    Assert-Equal 'questions-missing' $verdict.failure_reason
}
Test-Case 'J20 全部條件通過：success，usage 轉成成本列欄位' {
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result $okResult) -ExitCode 0 -NowUtc $now
    Assert-Equal 'success' $verdict.result
    Assert-True ($null -eq $verdict.failure_reason) 'success 沒有 failure_reason'
    Assert-Equal 'recorded' $verdict.usage.status
    Assert-Equal 100 ([int]$verdict.usage.input_tokens)
    Assert-Equal 5 ([int]$verdict.usage.cached_input_tokens)
    Assert-Equal 20 ([int]$verdict.usage.output_tokens)
    Assert-Equal 3 ([int]$verdict.usage.thinking_tokens)
}
Test-Case 'J21 判定表順序：逾時先於其他、權限訊號先於非零結束碼、非零結束碼先於 response 空白' {
    $both = @{ status = 'SUCCESS'; response = ''; denied_actions = @(@{ action = 'write_file' }) }
    Assert-Equal 'permission-skipped' (Get-AgyRunResult -Output (New-SyntheticOutput -Result $both) -ExitCode 1 -NowUtc $now).failure_reason
    Assert-Equal 'nonzero-exit' (Get-AgyRunResult -Output (New-SyntheticOutput -Result @{ status = 'SUCCESS'; response = '' }) -ExitCode 1 -NowUtc $now).failure_reason
    Assert-Equal 'response-empty' (Get-AgyRunResult -Output (New-SyntheticOutput -Result @{ status = 'SUCCESS'; response = '' }) -ExitCode 0 -SourceChanged -NowUtc $now).failure_reason
    Assert-Equal 'source-changed' (Get-AgyRunResult -Output (New-SyntheticOutput -Result $okResult) -ExitCode 0 -SourceChanged -MissingQuestionId @('Q1') -NowUtc $now).failure_reason
}
Test-Case 'J22 沒有 result 事件但 stderr 含 model 不支援（參數階段拒絕）：rejected' {
    $output = New-SyntheticOutput -Stderr 'error: invalid model selection (--model "x"): model x is not recognized as a known model or custom model in settings'
    $verdict = Get-AgyRunResult -Output $output -ExitCode 1 -NowUtc $now
    Assert-Equal 'rejected' $verdict.result
    Assert-Equal 'model-not-supported' $verdict.rejection_kind
}
Test-Case 'J23 無法解析的行計入 parse_errors 不中斷，result 照常取得' {
    $output = New-SyntheticOutput -Result $okResult -RawStdout 'not json'
    Assert-Equal 1 $output.parse_errors
    Assert-Equal 'SUCCESS' ([string]$output.result.status)
}
Test-Case 'J24 usage 缺少時 status 為 unavailable，成本列欄位為 null' {
    $verdict = Get-AgyRunResult -Output (New-SyntheticOutput -Result @{ status = 'SUCCESS'; response = 'x' }) -ExitCode 0 -NowUtc $now
    Assert-Equal 'unavailable' $verdict.usage.status
    Assert-True ($null -eq $verdict.usage.input_tokens) 'input_tokens 應為 null'
}
Test-Case 'J25 拒絕樣式優先序：同時含額度與 model 字樣時為 usage-limit' {
    Assert-Equal 'usage-limit' (Get-AgyRejectionKind -Text 'QUOTA_EXHAUSTED and unsupported model')
    Assert-True ($null -eq (Get-AgyRejectionKind -Text 'ordinary failure')) '一般失敗不得命中'
    Assert-True ($null -eq (Get-AgyRejectionKind -Text $null)) 'null 不得命中'
}

exit (Complete-TestRun)
