#Requires -Version 7.0
<#
.SYNOPSIS
    Claude 取證者使用的登入狀態檔入口：檢查（Status）、暫存到 Playwright MCP 輸出目錄（Stage）與清除暫存（Clear）。

.DESCRIPTION
    狀態檔是 wing-ai login-state 產生的 <狀態根目錄>\login-state\<key>\auth-state.json（預設狀態根目錄為 ~\.wing-ai，位置與 key 見 scripts\lib\login-state.ps1），內容等同登入憑證。
    本腳本只讀寫這個新位置。舊位置（<work-root>\.local\ai-sessions\test-context 目錄下的 auth-state.json）不作為狀態檔，也不搬移、不輸出內容；
    只要舊位置有檔，Status 不論新位置狀態為何都輸出 legacy_state=present 與 remedy=wing-ai login-state（提示重新執行該命令或手動刪除舊檔）；
    Stage 只在新位置為 missing 時帶這兩行，仍以 status=missing 回報。
    本腳本以 key=value 逐行輸出結果，不輸出狀態檔的內容。~\.claude.json 只讀。
    結束碼：0 成功（Status 為 valid、Stage 為 staged、Clear 為 cleared 或 absent）、1 狀態不可用、2 參數錯誤。

.PARAMETER Action
    Status、Stage 或 Clear。

.PARAMETER WorkRoot
    受測專案的 work-root。

.PARAMETER RunKey
    Stage 與 Clear 必填，只接受英數、句點、底線與連字號。暫存檔為 <輸出目錄>\login-state\<RunKey>.json。

.PARAMETER ClaudeConfigPath
    測試接縫：Claude Code 使用者層登記檔，預設為 ~\.claude.json。

.PARAMETER NowUtc
    測試接縫：目前時間（ISO 8601），預設為系統時間。
#>
[CmdletBinding()]
param(
    [string]$Action,
    [string]$WorkRoot,
    [string]$RunKey,
    [string]$ClaudeConfigPath,
    [string]$NowUtc
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib\login-state.ps1')

function Stop-LoginStateParameterError {
    param([Parameter(Mandatory)][string]$Message)

    Write-Output ('status=error')
    Write-Output ('reason=' + $Message)
    exit 2
}

function Format-LoginStateTime {
    param($Value)

    if ($null -eq $Value) { return 'none' }
    return ([datetime]$Value).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
}

if ($Action -cnotin @('Status', 'Stage', 'Clear')) { Stop-LoginStateParameterError -Message 'invalid-action' }
if ([string]::IsNullOrWhiteSpace($WorkRoot)) { Stop-LoginStateParameterError -Message 'work-root-required' }
if ($Action -cne 'Status') {
    if ([string]::IsNullOrWhiteSpace($RunKey) -or $RunKey -notmatch '^[A-Za-z0-9._-]+$') { Stop-LoginStateParameterError -Message 'invalid-run-key' }
}
$now = [datetime]::UtcNow
if (-not [string]::IsNullOrWhiteSpace($NowUtc)) {
    $parsed = [datetime]::MinValue
    if (-not [datetime]::TryParse($NowUtc, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) {
        Stop-LoginStateParameterError -Message 'invalid-now-utc'
    }
    $now = $parsed
}
if ([string]::IsNullOrWhiteSpace($ClaudeConfigPath)) { $ClaudeConfigPath = Join-Path $env:USERPROFILE '.claude.json' }

$statePath = Get-LoginStatePath -WorkRoot ([System.IO.Path]::GetFullPath($WorkRoot))
$legacyPath = Get-LoginStateLegacyPath -WorkRoot ([System.IO.Path]::GetFullPath($WorkRoot))
$state = Get-LoginStateStatus -Path $statePath -NowUtc $now

function Write-LoginStateStatusLine {
    param([Parameter(Mandatory)]$StateInfo, [switch]$AlwaysReportLegacy)

    Write-Output ('status=' + $StateInfo.Status)
    Write-Output ('path=' + $StateInfo.Path)
    Write-Output ('cookie_count=' + $StateInfo.CookieCount)
    Write-Output ('origin_count=' + $StateInfo.OriginCount)
    Write-Output ('earliest_expiry_utc=' + (Format-LoginStateTime -Value $StateInfo.EarliestExpiryUtc))
    Write-Output ('last_write_time_utc=' + (Format-LoginStateTime -Value $StateInfo.LastWriteTimeUtc))
    if (($AlwaysReportLegacy -or $StateInfo.Status -ceq 'missing') -and (Test-Path -LiteralPath $legacyPath -PathType Leaf)) {
        Write-Output 'legacy_state=present'
        Write-Output 'remedy=wing-ai login-state'
    }
}

switch ($Action) {
    'Status' {
        Write-LoginStateStatusLine -StateInfo $state -AlwaysReportLegacy
        if ($state.Status -ceq 'valid') { exit 0 }
        exit 1
    }
    'Stage' {
        if ($state.Status -cne 'valid') {
            Write-LoginStateStatusLine -StateInfo $state
            exit 1
        }
        $outputDir = Get-PlaywrightMcpOutputDir -ClaudeConfigPath $ClaudeConfigPath
        if ($null -eq $outputDir) {
            Write-Output 'status=unavailable'
            Write-Output 'reason=playwright-output-dir-missing'
            Write-Output 'remedy=Register-McpServer.ps1 -Playwright -Replace'
            exit 1
        }
        $stageDir = Join-Path $outputDir 'login-state'
        $null = New-Item -ItemType Directory -Path $stageDir -Force
        $stagedPath = Join-Path $stageDir ($RunKey + '.json')
        Copy-Item -LiteralPath $statePath -Destination $stagedPath -Force
        (Get-Item -LiteralPath $stagedPath).LastWriteTimeUtc = $now
        $limit = $now.AddHours(-24)
        foreach ($stale in @(Get-ChildItem -LiteralPath $stageDir -File -Filter '*.json' | Where-Object { $_.Name -cne ($RunKey + '.json') -and $_.LastWriteTimeUtc -lt $limit })) {
            Remove-Item -LiteralPath $stale.FullName -Force
        }
        Write-Output 'status=staged'
        Write-Output ('staged_path=' + $stagedPath)
        exit 0
    }
    'Clear' {
        $outputDir = Get-PlaywrightMcpOutputDir -ClaudeConfigPath $ClaudeConfigPath
        if ($null -eq $outputDir) {
            Write-Output 'status=absent'
            exit 0
        }
        $stagedPath = Join-Path (Join-Path $outputDir 'login-state') ($RunKey + '.json')
        if (Test-Path -LiteralPath $stagedPath -PathType Leaf) {
            Remove-Item -LiteralPath $stagedPath -Force
            Write-Output 'status=cleared'
        }
        else { Write-Output 'status=absent' }
        exit 0
    }
}
