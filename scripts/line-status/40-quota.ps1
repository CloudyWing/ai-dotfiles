#Requires -Version 7.0
# 線狀態彙整的Codex 額度彙整與欄位文字函式。只定義函式，不單獨執行；由 Get-LineStatus.ps1 依檔名排序 dot-source，
# 使用同一次載入的其他 line-status 函式，以及 Get-LineStatus.ps1 設定的 $script: 狀態。

function Get-QuotaFailureInfo {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$StdErr,

        [Nullable[int]]$ExitCode,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$Message
    )

    $kind = 'other'
    $reason = $null
    if ($StdErr -match 'HttpFailure; status=401(?!\d)') {
        $kind = 'auth-expired'
        $reason = '登入失效'
    }
    elseif ($StdErr -match 'QuotaApiServiceRejected') {
        $kind = 'limit-reached'
        $reason = '已達上限'
    }
    elseif ($StdErr -match 'category=DnsFailure') {
        $reason = '無法解析 chatgpt.com'
    }
    elseif ($StdErr -match 'category=Timeout') {
        $reason = '查詢逾時'
    }
    elseif ($StdErr -match 'category=ConnectionFailure') {
        $reason = '無法連線 chatgpt.com'
    }
    elseif ($StdErr -match 'HttpFailure; status=(\d+)') {
        $reason = '服務回應 HTTP {0}' -f $Matches[1]
    }
    elseif ($StdErr -match 'AuthenticationDataUnavailable') {
        $reason = '找不到登入資料'
    }
    elseif ($Message -match '逾時（') {
        $reason = '查詢逾時（10 秒）'
    }
    else {
        $detail = if ([string]::IsNullOrWhiteSpace($StdErr)) { $Message } else { $StdErr }
        if (-not [string]::IsNullOrWhiteSpace($detail)) {
            $reason = ($detail -split "`r?`n", 2)[0].Trim()
            $reason = $reason -replace '^exit \d+[：:]\s*', ''
            $reason = $reason -replace '^Get-CodexQuota\.ps1 \S+[：:]\s*', ''
            $reason = $reason.Trim()
            if ($reason.Length -gt 80) { $reason = $reason.Substring(0, 80) }
        }
        if ([string]::IsNullOrWhiteSpace($reason)) {
            $reason = '未取得錯誤訊息（exit {0}）' -f $ExitCode
        }
    }

    return [pscustomobject]@{ Kind = $kind; Reason = $reason }
}

function Get-QuotaSummary {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string]$CodexHome,

        [Parameter(Mandatory)]
        [string]$QuotaScriptPath
    )

    $summary = [ordered]@{
        Name                   = $Name
        CodexHome              = $CodexHome
        State                  = 'unknown'
        PrimaryRemaining       = $null
        PrimaryResetsAtLocal   = $null
        PrimaryWindowMinutes   = $null
        SecondaryRemaining     = $null
        SecondaryResetsAtLocal = $null
        Error                  = $null
        ErrorKind              = $null
        ErrorReason            = $null
    }

    try {
        $hostPath = (Get-Process -Id $PID).Path
        $quotedScriptPath = $QuotaScriptPath.Replace("'", "''")
        $quotedCodexHome = $CodexHome.Replace("'", "''")
        $command = '[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); $LASTEXITCODE = $null; & ''{0}'' -CodexHome ''{1}''; if ($null -eq $LASTEXITCODE) {{ exit 1 }}; exit $LASTEXITCODE' -f $quotedScriptPath, $quotedCodexHome
        $encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $result = Invoke-ExternalCommand -FilePath $hostPath -ArgumentList @(
            '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
            '-EncodedCommand', $encodedCommand
        ) -TimeoutSeconds 10
        if ($result.ExitCode -ne 0) {
            $failure = Get-QuotaFailureInfo -StdErr $result.StdErr -ExitCode $result.ExitCode
            $summary.Error = 'exit {0}：{1}' -f $result.ExitCode, $result.StdErr.Trim()
            $summary.ErrorKind = $failure.Kind
            $summary.ErrorReason = $failure.Reason
            return [pscustomobject]$summary
        }

        $values = @{}
        foreach ($line in ($result.StdOut -split "`r?`n")) {
            if ($line -match '^([a-z_]+)=(.*)$') {
                $values[$Matches[1]] = $Matches[2]
            }
        }
        if (-not $values.ContainsKey('primary_remaining_percent')) {
            throw '輸出缺少 primary_remaining_percent'
        }

        $summary.State = 'ok'
        $summary.PrimaryRemaining = [double]::Parse($values['primary_remaining_percent'], [System.Globalization.CultureInfo]::InvariantCulture)
        $summary.PrimaryResetsAtLocal = $values['primary_resets_at_local']
        if ($values.ContainsKey('primary_window_minutes')) {
            $windowMinutes = 0L
            if ([int64]::TryParse($values['primary_window_minutes'], [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$windowMinutes)) {
                $summary.PrimaryWindowMinutes = $windowMinutes
            }
        }
        if ($values.ContainsKey('secondary_remaining_percent')) {
            $summary.SecondaryRemaining = [double]::Parse($values['secondary_remaining_percent'], [System.Globalization.CultureInfo]::InvariantCulture)
            $summary.SecondaryResetsAtLocal = $values['secondary_resets_at_local']
        }
    }
    catch {
        $failure = Get-QuotaFailureInfo -Message $_.Exception.Message
        $summary.State = 'unknown'
        $summary.Error = $_.Exception.Message
        $summary.ErrorKind = $failure.Kind
        $summary.ErrorReason = $failure.Reason
    }

    return [pscustomobject]$summary
}

function Get-CodexAccountList {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        $message = '找不到 machine.json：{0}' -f $Path
        if ($AsJson) { $script:Warnings.Add($message) } else { Write-Warning $message }
        return , @()
    }

    $machine = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    $accountsProperty = $machine.PSObject.Properties['codex_accounts']
    if ($null -eq $accountsProperty -or $null -eq $accountsProperty.Value) {
        return , @()
    }

    return , @($accountsProperty.Value)
}

function Format-QuotaWindowText {
    param(
        [AllowNull()]
        [object]$State,

        [AllowNull()]
        [object]$Remaining,

        [AllowNull()]
        [object]$ResetsAtLocal,

        [Parameter(Mandatory)]
        [string]$WindowName
    )

    if ($null -ne $Remaining) {
        return ('{0}% (reset {1})' -f $Remaining, $ResetsAtLocal)
    }
    if ([string]$State -eq 'ok' -and $WindowName -eq 'secondary') {
        return '無週視窗'
    }

    return '-'
}

function Format-Cell {
    param(
        [AllowNull()]
        [object]$Value,

        [int]$MaxLength = 0
    )

    if ($null -eq $Value) {
        return '-'
    }
    $text = ([string]$Value) -replace '\s+', ' '
    if ($MaxLength -gt 0 -and $text.Length -gt $MaxLength) {
        return $text.Substring(0, $MaxLength - 1) + '…'
    }

    return $text
}
