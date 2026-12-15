#Requires -Version 7.0
<#
.SYNOPSIS
手動清除 Codex 帳號健康狀態檔中仍在有效期間內的記錄（usage-limit 與 model-not-supported 兩種都清除）。

.DESCRIPTION
健康狀態檔為主 checkout 的 .local\codex-account-health.json，記錄會在到期時間自動失效；
本腳本用於不想等到期時提前恢復（例如已確認帳號額度重置、或已更換訂閱）。
未提供 -Account 時清除全部帳號的有效記錄，提供時只清除指定帳號。已到期的記錄不算有效，也不會被保留在檔內。
沒有符合的有效記錄、狀態檔不存在或內容無效時不寫檔，結束碼為 0；內容無效時不改動原檔，輸出的 state 為 invalid。
有符合時在 codex-account.lock 鎖內讀後以原子寫入重寫，寫入內容只含剩餘的有效記錄。
腳本不修改 machine.json 與任何帳號目錄。

stdout 輸出 ASCII 跳脫的 JSON（schema 為 ai-agents.codex-account-health-clear.v1）：
state：ok（狀態檔有效）、absent（檔案不存在）、invalid（無法解析）。
removed：被清除的記錄，欄位為 account_name、profile、model、reason_code、expires_at_utc。
remaining：清除後仍有效的記錄。
not_found：指定了 -Account 但該帳號沒有有效記錄者。
what_if：為 true 時只列出將清除的記錄，不寫檔。

結束碼：0 成功（含沒有可清除的記錄、狀態檔不存在或無效）；2 參數無效；4 解不出主 checkout 的 machine.json（RunMachineConfigUnresolved）或鎖逾時（CodexAccountLockTimeout）；1 其他錯誤。

.PARAMETER Account
只清除這些帳號的記錄，多個以逗號連接。名稱須符合 machine.json 的帳號名稱格式（小寫英數與連字號）。省略時清除全部帳號。

.PARAMETER MachineConfigPath
machine.json 的絕對路徑，測試與診斷用。健康狀態檔取同目錄的 codex-account-health.json。預設為主 checkout 的 .local\machine.json。

.PARAMETER WhatIf
只列出將清除的記錄，不寫檔。

.PARAMETER Confirm
清除前詢問。提示寫到 stderr，回答從標準輸入讀一行；回答 y 或 Y 才清除，其他回答與標準輸入已結束都視同 -WhatIf，輸出 JSON（what_if 為 true）且不寫檔。stdout 只有一行 JSON。預設與 -Confirm:$false 不詢問。
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Account,

    [string]$MachineConfigPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

. (Join-Path $PSScriptRoot 'run-common\00-common.ps1')
. (Join-Path $PSScriptRoot 'codex-run\40-accounts.ps1')

$namePattern = '^[a-z0-9]+(?:-[a-z0-9]+)*$'
$schema = 'ai-agents.codex-account-health-clear.v1'

try {
    $names = New-Object 'System.Collections.Generic.List[string]'
    if ($PSBoundParameters.ContainsKey('Account')) {
        foreach ($part in @($Account -split ',')) {
            $name = $part.Trim()
            if ([string]::IsNullOrEmpty($name)) { throw (New-RunError -Code 'ClearAccountInvalid' -Message ('-Account 含空白項目：' + $Account) -ExitCode 2) }
            if ($name -cnotmatch $namePattern) { throw (New-RunError -Code 'ClearAccountInvalid' -Message ('帳號名稱格式無效（須為小寫英數與連字號）：' + $name) -ExitCode 2) }
            if (-not $names.Contains($name)) { $names.Add($name) }
        }
    }
    $machinePath = $MachineConfigPath
    if ([string]::IsNullOrWhiteSpace($machinePath)) { $machinePath = Resolve-RunMachineConfigPath }
    # 不使用內建的 ShouldProcess：pwsh -File 下它的提示與 "What if:" 訊息都寫到 stdout，會與 JSON 混在同一個串流。
    # -WhatIf 直接走預演；顯式 -Confirm 時由本腳本把提示寫到 stderr、從標準輸入讀回答（y 或 Y 才實際寫入，其餘與標準輸入結束都視同預演）；
    # 預設與 -Confirm:$false 不詢問直接執行。stdout 只輸出一行 JSON。
    $whatIf = [bool]$WhatIfPreference
    if (-not $whatIf -and $PSBoundParameters.ContainsKey('Confirm') -and [bool]$PSBoundParameters['Confirm']) {
        [Console]::Error.Write('清除帳號健康記錄（' + $machinePath + '）？[y/N] ')
        $answer = [Console]::In.ReadLine()
        if ($null -eq $answer -or $answer.Trim() -cnotmatch '^[yY]$') { $whatIf = $true }
    }
    $result = Clear-RunAccountHealthEntries -MachineConfigPath $machinePath -AccountName ([string[]]$names.ToArray()) -DryRun:$whatIf
    $document = [ordered]@{
        schema = $schema
        what_if = $whatIf
        path = $result.path
        state = $result.state
        accounts = $(if ($names.Count -gt 0) { [string[]]$names.ToArray() } else { $null })
        removed = @($result.removed)
        remaining = @($result.remaining)
        not_found = [string[]]@($result.not_found)
    }
    [Console]::Out.WriteLine((ConvertTo-AsciiJson -InputObject $document -Depth 6 -Compress))
    exit 0
}
catch {
    $exception = $_.Exception
    if ($exception.Data.Contains('Code')) {
        [Console]::Error.WriteLine('[clear-account-health] ' + [string]$exception.Data['Code'] + '：' + $exception.Message)
        exit ([int]$exception.Data['ExitCode'])
    }
    [Console]::Error.WriteLine('[clear-account-health] 未預期的錯誤：' + $exception.Message)
    exit 1
}
