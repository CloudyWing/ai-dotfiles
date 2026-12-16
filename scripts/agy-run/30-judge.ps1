#Requires -Version 7.0
# agy 入口的輸出解析與結果判定。只讀輸出檔與傳入的文字，不寫檔。依賴 run-common\00-common.ps1（Get-RunJsonProperty）。

# 服務端拒絕與登入失效的樣式。P1 取得的實際樣本只有 model 不支援（g2-model-bogus）；額度用完與登入失效取不到實際輸出，
# 樣式暫定，取自官方文件的 authentication required 與 agy.exe 的靜態字串（UNAUTHENTICATED、QUOTA_EXHAUSTED、RESOURCE_EXHAUSTED、
# You are not logged into Antigravity、User is not logged in），見 design 7 B2。未命中者一律為 agent-error 且不寫健康記錄。
# 取得真實樣本後只需更新本常數。
$script:AgyRejectionPattern = [ordered]@{
    'usage-limit' = '(?i)QUOTA_EXHAUSTED|RESOURCE_EXHAUSTED|quota[^\r\n]{0,40}(?:exhaust|exceed|reached|used up)|usage limit|out of (?:credits|quota)|credits? (?:exhausted|depleted)'
    'model-not-supported' = '(?i)is not recognized as a known model|invalid model selection|model [^\r\n]{0,80}not supported|unsupported model'
    'unauthorized' = '(?i)UNAUTHENTICATED|You are not logged into Antigravity|User is not logged in|authentication required|not logged in'
}

function Get-AgyRejectionKind {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Text
    )

    # 回傳 usage-limit、model-not-supported、unauthorized 或 $null。同時命中多種時依 usage-limit、model-not-supported、unauthorized 的順序。
    if ([string]::IsNullOrEmpty($Text)) { return $null }
    foreach ($kind in $script:AgyRejectionPattern.Keys) {
        if ($Text -match $script:AgyRejectionPattern[$kind]) { return [string]$kind }
    }
    return $null
}

function Get-AgyLimitResetTime {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Text
    )

    # 額度用完訊息中的重設時間。只辨識 reset 字樣之後的 ISO 8601 時間（含時區），其餘回傳 $null，呼叫端改用預設 1 小時。
    if ([string]::IsNullOrEmpty($Text)) { return $null }
    $match = [regex]::Match($Text, '(?i)reset[^\r\n]{0,30}?(?<time>\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2}))')
    if (-not $match.Success) { return $null }
    $parsed = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse($match.Groups['time'].Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) { return $parsed }
    return $null
}

function Read-AgyOutput {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$StdoutPath,

        [AllowNull()]
        [string]$StderrPath
    )

    # 解析 stdout。回傳 { result; tool_errors; event_count; parse_errors; stdout_text; stderr_text }。
    # stream-json：每行一個事件，event 為 result 的那一行取其 result 物件；step_type 為 tool 且 state 為 ERROR 的步驟收進 tool_errors（tool_name、message）。
    # json：整份 stdout 是單一物件且含 status 時視為 result。解析不出 result 時 result 為 $null。無法解析的行計入 parse_errors，不中斷。
    $utf8 = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
    $stdoutText = if ([IO.File]::Exists($StdoutPath)) { $utf8.GetString([IO.File]::ReadAllBytes($StdoutPath)) } else { '' }
    $stderrText = if (-not [string]::IsNullOrEmpty($StderrPath) -and [IO.File]::Exists($StderrPath)) { $utf8.GetString([IO.File]::ReadAllBytes($StderrPath)) } else { '' }
    if ($stdoutText.Length -gt 0 -and $stdoutText[0] -eq [char]0xFEFF) { $stdoutText = $stdoutText.Substring(1) }
    $result = $null
    $toolErrors = New-Object 'System.Collections.Generic.List[object]'
    $eventCount = 0
    $parseErrors = 0
    foreach ($line in ($stdoutText -split '\r?\n')) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $parsed = ConvertFrom-Json -InputObject $line -Depth 50 }
        catch { $parseErrors++; continue }
        if ($parsed -isnot [pscustomobject]) { $parseErrors++; continue }
        $eventName = [string](Get-RunJsonProperty -Object $parsed -Name 'event')
        if ([string]::IsNullOrEmpty($eventName)) {
            # 非事件物件：json 輸出的單一結果物件。
            if ($null -ne $parsed.PSObject.Properties['status']) { $result = $parsed; $eventCount++ }
            else { $parseErrors++ }
            continue
        }
        $eventCount++
        if ($eventName -ceq 'result') {
            $candidate = Get-RunJsonProperty -Object $parsed -Name 'result'
            if ($candidate -is [pscustomobject]) { $result = $candidate }
        }
        elseif ($eventName -ceq 'step_update') {
            $step = Get-RunJsonProperty -Object $parsed -Name 'step_update'
            if ($step -is [pscustomobject] -and [string](Get-RunJsonProperty -Object $step -Name 'step_type') -ceq 'tool' -and [string](Get-RunJsonProperty -Object $step -Name 'state') -ceq 'ERROR') {
                $toolInfo = Get-RunJsonProperty -Object $step -Name 'tool_info'
                $errorObject = Get-RunJsonProperty -Object $toolInfo -Name 'error'
                $toolErrors.Add([pscustomobject]@{ tool_name = [string](Get-RunJsonProperty -Object $step -Name 'tool_name'); message = [string](Get-RunJsonProperty -Object $errorObject -Name 'message') })
            }
        }
    }
    return [pscustomobject]@{ result = $result; tool_errors = @($toolErrors.ToArray()); event_count = $eventCount; parse_errors = $parseErrors; stdout_text = $stdoutText; stderr_text = $stderrText }
}

function Get-AgyUsageSummary {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Result
    )

    # 成本列與紀錄用的用量。result.usage 的欄位原樣保存於 raw；cached_input_tokens 取 cache_read_tokens，thinking_tokens 只留在紀錄。
    $usage = Get-RunJsonProperty -Object $Result -Name 'usage'
    if ($usage -isnot [pscustomobject]) { return [pscustomobject]@{ status = 'unavailable'; input_tokens = $null; cached_input_tokens = $null; output_tokens = $null; thinking_tokens = $null; total_tokens = $null; raw = $null } }
    $number = {
        param($Name)
        $value = Get-RunJsonProperty -Object $usage -Name $Name
        if ($value -is [int] -or $value -is [long]) { return [long]$value }
        return $null
    }
    return [pscustomobject]@{
        status = 'recorded'
        input_tokens = (& $number 'input_tokens')
        cached_input_tokens = (& $number 'cache_read_tokens')
        output_tokens = (& $number 'output_tokens')
        thinking_tokens = (& $number 'thinking_tokens')
        total_tokens = (& $number 'total_tokens')
        raw = $usage
    }
}

function Test-AgyPermissionSkipped {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Result,

        [AllowEmptyCollection()]
        [object[]]$ToolError = @(),

        [AllowNull()]
        [AllowEmptyString()]
        [string]$StderrText
    )

    # 權限被拒的四種訊號（design 2.3 結果判定表順序 4）。回傳 { skipped; signals; denied_targets }，signals 為命中的訊號代碼，denied_targets 為被拒的目標：
    # denied_actions（result.denied_actions 非空）、tool-step-error（工具步驟 ERROR 且訊息含 permission check failed 或 Permission denied）、
    # jetski-no-output（stderr 含 jetski: no output produced）、deny-rule-in-response（response 含 Matches user-configured deny rule）。
    $signals = New-Object 'System.Collections.Generic.List[string]'
    $targets = New-Object 'System.Collections.Generic.List[string]'
    $denied = Get-RunJsonProperty -Object $Result -Name 'denied_actions'
    if ($null -ne $denied -and @($denied).Count -gt 0) { $signals.Add('denied_actions') }
    $permissionErrors = @($ToolError | Where-Object { [string]$_.message -match 'permission check failed|Permission denied' })
    if ($permissionErrors.Count -gt 0) {
        $signals.Add('tool-step-error')
        # 目標格式為 <tool>(<target>)。agy 的訊息第一行為 permission check failed for <tool> "<跳脫後的目標>": user denied permission for <tool>(<目標>)，
        # 引號內是 Go %q 跳脫的字串（反斜線加倍），後段的目標沒有跳脫，優先取後段（取到該行最後一個右括號，路徑可含括號與空白）；
        # 另一版本為 Permission denied for <tool>(<目標>)。兩者都取不到時退回引號內的字串，仍取不到時以訊息第一行代替。
        foreach ($permissionError in $permissionErrors) {
            $message = [string]$permissionError.message
            $firstLine = (($message -split '\r?\n')[0]).Trim()
            $match = [regex]::Match($firstLine, '(?i)(?:denied permission|permission denied) for (?<tool>[^\s(]+)\((?<target>.+)\)[^)]*$')
            if (-not $match.Success) { $match = [regex]::Match($firstLine, 'permission check failed for (?<tool>\S+) "(?<target>.*?)": ') }
            $entry = if ($match.Success) { $match.Groups['tool'].Value + '(' + $match.Groups['target'].Value + ')' } else { $firstLine }
            if (-not [string]::IsNullOrEmpty($entry) -and -not $targets.Contains($entry)) { $targets.Add($entry) }
        }
    }
    if (-not [string]::IsNullOrEmpty($StderrText) -and $StderrText.Contains('jetski: no output produced')) { $signals.Add('jetski-no-output') }
    $response = [string](Get-RunJsonProperty -Object $Result -Name 'response')
    if ($response.Contains('Matches user-configured deny rule')) { $signals.Add('deny-rule-in-response') }
    return [pscustomobject]@{ skipped = ($signals.Count -gt 0); signals = [string[]]@($signals.ToArray()); denied_targets = [string[]]@($targets.ToArray()) }
}

function Get-AgyRunResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Output,

        [Parameter(Mandatory)]
        [int]$ExitCode,

        [switch]$TimedOut,

        # 來源狀態前後不同。
        [switch]$SourceChanged,

        # design 的結構化輸出 files 筆數；不適用時為 $null。
        [Nullable[int]]$StructuredFileCount = $null,

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    # 結果判定表（design 2.3），依序命中即停止。回傳 { result; failure_reason; rejection_kind; permission_skip_signal; permission_denied_targets; usage; response; limit_reset_utc; error_text }。
    $result = $Output.result
    $usage = Get-AgyUsageSummary -Result $result
    $response = [string](Get-RunJsonProperty -Object $result -Name 'response')
    $finish = {
        param([string]$Verdict, [string]$Reason, [string]$Kind, [string]$Signal, [string]$ErrorText, $Reset, [string[]]$DeniedTarget = @())
        return [pscustomobject]@{
            result = $Verdict
            failure_reason = $(if ([string]::IsNullOrEmpty($Reason)) { $null } else { $Reason })
            rejection_kind = $(if ([string]::IsNullOrEmpty($Kind)) { $null } else { $Kind })
            permission_skip_signal = $(if ([string]::IsNullOrEmpty($Signal)) { $null } else { $Signal })
            permission_denied_targets = [string[]]@($DeniedTarget)
            usage = $usage
            response = $response
            limit_reset_utc = $Reset
            error_text = $ErrorText
        }
    }
    # 1. 入口因總時限終止子行程。
    if ($TimedOut) { return (& $finish 'failed' 'timeout' $null $null $null $null) }
    $status = [string](Get-RunJsonProperty -Object $result -Name 'status')
    # 2. 沒有 result 事件，或 result 缺 status。stdout 與 stderr 的文字仍可能是服務端拒絕（例如參數階段的 model 不支援），先辨識。
    if ($null -eq $result -or [string]::IsNullOrEmpty($status)) {
        $rawText = [string]$Output.stderr_text + "`n" + [string]$Output.stdout_text
        $rawKind = Get-AgyRejectionKind -Text $rawText
        if ($rawKind -ceq 'usage-limit' -or $rawKind -ceq 'model-not-supported') {
            return (& $finish 'rejected' $null $rawKind $null $rawText $(if ($rawKind -ceq 'usage-limit') { Get-AgyLimitResetTime -Text $rawText } else { $null }))
        }
        if ($rawKind -ceq 'unauthorized') { return (& $finish 'failed' 'unauthorized' $rawKind $null $rawText $null) }
        return (& $finish 'failed' $(if ($ExitCode -ne 0) { 'nonzero-exit' } else { 'output-invalid' }) $null $null $null $null)
    }
    # 3. result.status 不是 SUCCESS。
    if ($status -cne 'SUCCESS') {
        if ([string](Get-RunJsonProperty -Object $result -Name 'finished_reason') -ceq 'print_timeout') { return (& $finish 'failed' 'timeout' $null $null $null $null) }
        $errorText = [string](Get-RunJsonProperty -Object $result -Name 'error') + "`n" + [string]$Output.stderr_text
        $kind = Get-AgyRejectionKind -Text $errorText
        if ($kind -ceq 'usage-limit' -or $kind -ceq 'model-not-supported') {
            return (& $finish 'rejected' $null $kind $null $errorText $(if ($kind -ceq 'usage-limit') { Get-AgyLimitResetTime -Text $errorText } else { $null }))
        }
        if ($kind -ceq 'unauthorized') { return (& $finish 'failed' 'unauthorized' $kind $null $errorText $null) }
        return (& $finish 'failed' 'agent-error' $null $null $errorText $null)
    }
    # 4. 權限被拒的任一訊號。
    $permission = Test-AgyPermissionSkipped -Result $result -ToolError @($Output.tool_errors) -StderrText ([string]$Output.stderr_text)
    if ($permission.skipped) { return (& $finish 'failed' 'permission-skipped' $null ($permission.signals -join ';') $null $null @($permission.denied_targets)) }
    # 5. 結束碼非零。
    if ($ExitCode -ne 0) { return (& $finish 'failed' 'nonzero-exit' $null $null $null $null) }
    # 6. response 空白，或 design 的 files 為空。
    if ($null -ne $StructuredFileCount -and [int]$StructuredFileCount -eq 0) { return (& $finish 'failed' 'demo-empty' $null $null $null $null) }
    if ([string]::IsNullOrWhiteSpace($response)) { return (& $finish 'failed' 'response-empty' $null $null $null $null) }
    # 7. 來源狀態改變。
    if ($SourceChanged) { return (& $finish 'failed' 'source-changed' $null $null $null $null) }
    # 8. 其餘。
    return (& $finish 'success' $null $null $null $null $null)
}
