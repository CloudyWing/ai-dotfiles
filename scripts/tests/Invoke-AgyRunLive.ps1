#Requires -Version 7.0
<#
.SYNOPSIS
以單一命令重跑一筆真實的 agy 派遣（呼叫 Antigravity 服務端，會消耗額度）。

.DESCRIPTION
review 場景審查本倉庫內一個小檔，factcheck 場景請 agy 查核一句技術事實，advise 場景以一份內嵌的 evidence 請 agy 回答兩個題號。
三個場景都以 scripts\Invoke-AgyRun.ps1 發動，固定 plan 模式並注入 deny 設定檔，不修改任何來源檔。
-DryRun 只列出將產生的派遣檔與將執行的命令，不寫任何檔案、不呼叫服務端。
非 -DryRun 執行前請確認額度並取得使用者同意；會建立 report\live-verify-agy 目錄與 handoff\live-verify-agy\line.json。

.PARAMETER Scenario
review、factcheck 或 advise。

.PARAMETER Profile
antigravity 執行者 id。預設依場景為 agy-review、agy-factcheck、agy-advisor。

.PARAMETER RegistryPath
執行者登錄表路徑，預設為 repo 內的登錄表。

.PARAMETER DryRun
只列出內容與命令。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('review', 'factcheck', 'advise')]
    [string]$Scenario,

    [string]$Profile,

    [string]$RegistryPath,

    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent $scriptsRoot
$entryPath = Join-Path $scriptsRoot 'Invoke-AgyRun.ps1'
$utf8NoBom = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$fence = '```'

$lineSlug = 'live-verify-agy'
$dispatchSlug = 'live-' + $Scenario
$orderPath = Join-Path $repoRoot ('.local\ai-sessions\handoff\' + $lineSlug + '\' + $dispatchSlug + '-order.md')
$reportLineRoot = Join-Path $repoRoot ('.local\ai-sessions\report\' + $lineSlug)
$lineJsonPath = Join-Path $repoRoot ('.local\ai-sessions\handoff\' + $lineSlug + '\line.json')
$evidencePath = Join-Path $repoRoot ('.local\ai-sessions\handoff\' + $lineSlug + '\live-evidence.md')
$targetFile = Join-Path $scriptsRoot 'Select-DispatchExecutor.ps1'
if ([string]::IsNullOrWhiteSpace($Profile)) { $Profile = switch ($Scenario) { 'review' { 'agy-review' } 'factcheck' { 'agy-factcheck' } default { 'agy-advisor' } } }

$setting = [ordered]@{
    schema = 'ai-agents.codex-run-order.v1'
    line_slug = $lineSlug
    dispatch_slug = $dispatchSlug
    task_type = $Scenario
    profile = $Profile
    role_file = (Join-Path $repoRoot 'agents\codex\reviewer.toml')
    execution_root = $repoRoot
    report_line_root = $reportLineRoot
    report_name = ($Scenario + '-report.md')
    targets = @($targetFile)
    required_reads = @()
}
if ($Scenario -ceq 'advise') {
    $setting['advisor_request_source'] = 'user-explicit'
    $setting['evidence_file'] = $evidencePath
    $setting['question_ids'] = @('Q1', 'Q2')
    $setting['targets'] = @($evidencePath)
}
$evidenceText = "# 評估用 evidence`n`nQ1：PowerShell 7 的 ConvertFrom-Json 預設深度為多少？`nQ2：JSON 的 BOM 應如何處理？`n`n請各用一段話回答，並以題號為標題。`n"
$taskText = switch ($Scenario) {
    'review' { "審查 Select-DispatchExecutor.ps1 的結構，指出至多兩個可讀性問題，報告依 Finding manifest 格式輸出。`n" }
    'factcheck' { "查核：PowerShell 7 的 ConvertFrom-Json 預設 Depth 為 1024。請輸出一句結論與依據。`n" }
    default { "依 evidence 回答。`n" }
}
$orderText = "# 派遣檔`n`n## 派遣設定`n`n${fence}json`n" + (ConvertTo-Json -InputObject $setting -Depth 6) + "`n${fence}`n`n## 任務`n`n" + $taskText
$arguments = @('-NoProfile', '-File', $entryPath, '-DispatchFile', $orderPath)
if (-not [string]::IsNullOrWhiteSpace($RegistryPath)) { $arguments += @('-RegistryPath', $RegistryPath) }

if ($DryRun) {
    Write-Output ('派遣檔：' + $orderPath)
    Write-Output $orderText
    if ($Scenario -ceq 'advise') { Write-Output ('evidence：' + $evidencePath); Write-Output $evidenceText }
    Write-Output ('命令：pwsh ' + ($arguments -join ' '))
    exit 0
}

foreach ($directory in @((Split-Path -Parent $orderPath), $reportLineRoot)) { $null = [IO.Directory]::CreateDirectory($directory) }
if (-not [IO.File]::Exists($lineJsonPath)) {
    [IO.File]::WriteAllText($lineJsonPath, (ConvertTo-Json -InputObject ([ordered]@{ schema = 'ai-sessions.line.v1'; 'line-slug' = $lineSlug; 'semantic-label' = 'agy live verify'; kind = 'adhoc'; 'created-at-utc' = [DateTime]::UtcNow.ToString('o') }) -Depth 3), $utf8NoBom)
}
[IO.File]::WriteAllText($orderPath, $orderText, $utf8NoBom)
if ($Scenario -ceq 'advise') { [IO.File]::WriteAllText($evidencePath, $evidenceText, $utf8NoBom) }
$output = & ([Environment]::ProcessPath) @arguments
$exitCode = $LASTEXITCODE
Write-Output $output
exit $exitCode
