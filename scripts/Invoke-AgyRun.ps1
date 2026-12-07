#Requires -Version 7.0
<#
.SYNOPSIS
對一份派遣檔執行一次一次性的 agy（Antigravity CLI）呼叫（task_type 為 review、factcheck、advise、design、generate 或 test），固定使用 plan 模式與每次注入的 deny 設定檔。

.DESCRIPTION
stdout 輸出單一 ASCII 跳脫的 JSON 結果文件（schema ai-agents.agy-run-result.v1），stderr 輸出診斷行。入口只啟動一次 agy，不自動重試。
結束碼：0 成功；1 執行完成但結果為失敗（含逾時、permission-skipped、輸出空白、來源被改、題號缺漏、design 的 demo-empty、demo-path-invalid、demo-locked，generate 的 image-missing、image-copy-failed）；2 派遣檔無效或啟動前檢查不合格；
3 找不到 agy，agy 全域設定含寫入類 allow 規則（AgyPermissionRulesUnsafe），或 test 的全域 MCP 設定已有同名的 aia- 伺服器（AgyMcpNameConflict）；4 被服務端拒絕（額度用完或 model 不支援），結果文件的 fallback.selection 附選派入口的輸出。
流程與契約見 skills\agy-dispatch\references\run.md。

.PARAMETER DispatchFile
派遣檔的絕對路徑（範本為 templates\dispatch\run-order.md）。

.PARAMETER AgyPath
agy 執行檔的絕對路徑，測試與診斷用。預設為 PATH 上的 agy。

.PARAMETER MachineConfigPath
machine.json 的絕對路徑，健康記錄檔放在它的同一個目錄。測試與診斷用，預設為主 checkout 的 .local\machine.json。

.PARAMETER RegistryPath
執行者登錄表的路徑，測試與診斷用。預設為 scripts\dispatch\executor-registry.json。

.PARAMETER SettingsPath
agy 的 settings.json 路徑（config.json 由它推得），測試與診斷用。預設為 ~\.gemini\antigravity-cli\settings.json。

.PARAMETER TimeoutSeconds
單次 agy 執行的總時限（秒），預設 1800。逾時時終止整棵行程樹，結果為 failed、failure_reason 為 timeout。

.PARAMETER NowUtc
判定健康記錄是否有效、計算 usage-limit 到期時間時使用的現在時間（ISO 8601），測試與診斷用。預設為系統時鐘；無法解析時以 RunNowUtcInvalid 結束碼 2 拒絕。

.PARAMETER AiAgentsRoot
~\.ai-agents 的位置，測試與診斷用。

.PARAMETER PromptArgumentLimit
prompt 超過此字元數時改走標準輸入，測試與診斷用。

.PARAMETER ExtraEnvironment
設給 agy 行程的額外環境變數，測試的假 agy 以此選擇情境。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$DispatchFile,

    [string]$AgyPath,

    [string]$MachineConfigPath,

    [string]$RegistryPath,

    [string]$SettingsPath,

    [ValidateRange(1, 86400)]
    [int]$TimeoutSeconds = 1800,

    [string]$NowUtc,

    [string]$AiAgentsRoot,

    [int]$PromptArgumentLimit,

    [hashtable]$ExtraEnvironment = @{}
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

# 共用 codex-run 的通用函式、行程啟動、審查報告檢查、來源狀態與成本列，不載入 codex-run 的帳號、沙盒與 Codex 派遣檔解析。
$codexModuleRoot = Join-Path $PSScriptRoot 'codex-run'
foreach ($name in @('00-common.ps1', '15-liveness.ps1', '20-process.ps1', '35-review-check.ps1', '50-source-state.ps1', '55-mcp-evidence.ps1', '60-ledger.ps1')) {
    . (Join-Path $codexModuleRoot $name)
}
. (Join-Path $PSScriptRoot 'lib\executor-registry.ps1')
. (Join-Path $PSScriptRoot 'lib\codex-account-health.ps1')
. (Join-Path $PSScriptRoot 'lib\agy-health.ps1')
. (Join-Path $PSScriptRoot 'lib\agy-settings.ps1')
$agyModuleRoot = Join-Path $PSScriptRoot 'agy-run'
foreach ($module in (Get-ChildItem -LiteralPath $agyModuleRoot -Filter '*.ps1' | Sort-Object -Property Name)) {
    . $module.FullName
}

try {
    # 只轉傳呼叫端提供的參數，使 Invoke-AgyRunMain 能分辨「省略」與「顯式提供空白或無法解析的值」。
    $mainArguments = @{ DispatchFile = $DispatchFile; TimeoutSeconds = $TimeoutSeconds; ExtraEnvironment = $ExtraEnvironment }
    foreach ($name in @('AgyPath', 'MachineConfigPath', 'RegistryPath', 'SettingsPath', 'NowUtc', 'AiAgentsRoot', 'PromptArgumentLimit')) {
        if ($PSBoundParameters.ContainsKey($name)) { $mainArguments[$name] = $PSBoundParameters[$name] }
    }
    $outcome = Invoke-AgyRunMain @mainArguments
    [Console]::Out.WriteLine((ConvertTo-AsciiJson -InputObject $outcome.Document -Depth 10 -Compress))
    exit $outcome.ExitCode
}
catch {
    [Console]::Error.WriteLine('[agy-run] 未預期的錯誤：' + $_.Exception.Message)
    exit 1
}
