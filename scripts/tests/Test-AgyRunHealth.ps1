#Requires -Version 7.0
[CmdletBinding()]
param()

# agy 健康記錄：lib\agy-health.ps1（讀取與判定）、agy-run\40-health.ps1（寫入與清除）與 scripts\Clear-AgyHealth.ps1。
# 所有案例都以暫存目錄作為 machine.json 所在目錄，不讀寫真實 repo 的 .local\agy-health.json。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$clearScript = Join-Path $scriptsRoot 'Clear-AgyHealth.ps1'
$hostPath = [Environment]::ProcessPath
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $scriptsRoot 'run-common\00-common.ps1')
. (Join-Path $scriptsRoot 'lib\agy-health.ps1')
. (Join-Path $scriptsRoot 'agy-run\40-health.ps1')

$now = [DateTimeOffset]::Parse('2026-12-01T00:00:00Z')
function New-HealthDirectory { param([string]$Name) return (New-TestDirectory -Name $Name) }
function Read-HealthFile { param([string]$Directory) return (Get-Content -LiteralPath (Join-Path $Directory 'agy-health.json') -Raw | ConvertFrom-Json) }
function Invoke-Clear {
    param([string[]]$Arguments = @(), [string]$InputText, [switch]$ClosedInput)
    $errPath = Join-Path (Get-TestTempRoot) ('clear-err-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
    try {
        $output = if ($ClosedInput) { @() | & $hostPath -NoProfile -File $clearScript @Arguments 2> $errPath }
        elseif ([string]::IsNullOrEmpty($InputText)) { & $hostPath -NoProfile -File $clearScript @Arguments 2> $errPath }
        else { $InputText | & $hostPath -NoProfile -File $clearScript @Arguments 2> $errPath }
        $exitCode = $LASTEXITCODE
        $stdout = (@($output | ForEach-Object { [string]$_ }) -join "`n")
        $document = $null
        if (-not [string]::IsNullOrWhiteSpace($stdout)) { try { $document = ConvertFrom-Json -InputObject $stdout } catch { $document = $null } }
        return [pscustomobject]@{ ExitCode = $exitCode; Stdout = $stdout; Stderr = [IO.File]::ReadAllText($errPath); Document = $document }
    }
    finally { if (Test-Path -LiteralPath $errPath) { Remove-Item -LiteralPath $errPath -Force } }
}
function Get-Fingerprint { param([string]$Path) return (Get-RunSha256File -Path $Path) + '|' + (Get-Item -LiteralPath $Path).LastWriteTimeUtc.Ticks }

# ---------- 寫入 ----------
Test-Case 'AH01 額度用完：寫入單一項目，預設到期為記錄時間加 1 小時，檔案與 machine.json 同目錄' {
    $directory = New-HealthDirectory -Name 'h01'
    $entry = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-m' -ReasonCode 'usage-limit' -NowUtc $now -Evidence ([ordered]@{ error_excerpt = 'quota' })
    $file = Read-HealthFile -Directory $directory
    Assert-Equal 'ai-agents.agy-health.v1' $file.schema
    Assert-Equal 1 @($file.entries).Count
    Assert-Equal 'usage-limit' $file.entries[0].reason_code
    Assert-Equal 'agy-review' $file.entries[0].executor_id
    Assert-Equal 'default' $file.entries[0].expires_basis
    Assert-True ([DateTimeOffset]$file.entries[0].expires_at_utc -eq $now.AddHours(1)) '到期應為 +1 小時'
    Assert-Equal 'quota' $file.entries[0].evidence.error_excerpt
    Assert-Equal (Join-Path $directory 'agy-health.json') (Get-AgyHealthFilePath -HealthDirectory $directory)
}
Test-Case 'AH02 額度用完帶服務端重設時間：到期取重設時間，expires_basis 為 reset-time' {
    $directory = New-HealthDirectory -Name 'h02'
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-m' -ReasonCode 'usage-limit' -NowUtc $now -ExpiresAtUtc $now.AddHours(5) -ExpiresBasis 'reset-time'
    $entry = (Read-HealthFile -Directory $directory).entries[0]
    Assert-Equal 'reset-time' $entry.expires_basis
    Assert-True ([DateTimeOffset]$entry.expires_at_utc -eq $now.AddHours(5)) '到期應取重設時間'
}
Test-Case 'AH03 model 不支援：到期為記錄時間加 24 小時，expires_basis 固定為 default' {
    $directory = New-HealthDirectory -Name 'h03'
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-m' -ReasonCode 'model-not-supported' -NowUtc $now -ExpiresBasis 'reset-time'
    $entry = (Read-HealthFile -Directory $directory).entries[0]
    Assert-Equal 'default' $entry.expires_basis
    Assert-True ([DateTimeOffset]$entry.expires_at_utc -eq $now.AddHours(24)) '到期應為 +24 小時'
    Assert-Equal 'gemini-m' $entry.model
}
Test-Case 'AH04 同鍵覆蓋：額度用完只保留一筆；model 不支援依 model 各一筆（不分大小寫）' {
    $directory = New-HealthDirectory -Name 'h04'
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-a' -ReasonCode 'usage-limit' -NowUtc $now
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-factcheck' -Model 'gemini-b' -ReasonCode 'usage-limit' -NowUtc $now.AddMinutes(5)
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-a' -ReasonCode 'model-not-supported' -NowUtc $now
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'GEMINI-A' -ReasonCode 'model-not-supported' -NowUtc $now.AddMinutes(6)
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-factcheck' -Model 'gemini-b' -ReasonCode 'model-not-supported' -NowUtc $now
    $entries = @((Read-HealthFile -Directory $directory).entries)
    Assert-Equal 3 $entries.Count
    Assert-Equal 1 @($entries | Where-Object { $_.reason_code -ceq 'usage-limit' }).Count
    Assert-Equal 'agy-factcheck' @($entries | Where-Object { $_.reason_code -ceq 'usage-limit' })[0].executor_id
    Assert-Equal 2 @($entries | Where-Object { $_.reason_code -ceq 'model-not-supported' }).Count
}
Test-Case 'AH05 已到期的舊項目在重寫後不再保留' {
    $directory = New-HealthDirectory -Name 'h05'
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-a' -ReasonCode 'model-not-supported' -NowUtc $now
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-factcheck' -Model 'gemini-b' -ReasonCode 'model-not-supported' -NowUtc $now.AddHours(30)
    Assert-Equal @('gemini-b') @((Read-HealthFile -Directory $directory).entries | ForEach-Object { $_.model })
}

# ---------- 成功清除 ----------
Test-Case 'AH06 成功時清除同鍵項目：額度用完與同 model 的 model 不支援，其他 model 的項目保留' {
    $directory = New-HealthDirectory -Name 'h06'
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-a' -ReasonCode 'usage-limit' -NowUtc $now
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-a' -ReasonCode 'model-not-supported' -NowUtc $now
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-factcheck' -Model 'gemini-b' -ReasonCode 'model-not-supported' -NowUtc $now
    Assert-True (Clear-AgyHealthEntry -HealthDirectory $directory -Model 'gemini-a' -NowUtc $now.AddMinutes(1)) '有符合項目時回傳 true'
    Assert-Equal @('gemini-b') @((Read-HealthFile -Directory $directory).entries | ForEach-Object { $_.model })
}
Test-Case 'AH07 沒有符合項目、檔案不存在、檔案無效時成功清除不寫檔' {
    $directory = New-HealthDirectory -Name 'h07'
    Assert-Equal $false (Clear-AgyHealthEntry -HealthDirectory $directory -Model 'gemini-a' -NowUtc $now)
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $directory 'agy-health.json'))) '不應建立檔案'
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-factcheck' -Model 'gemini-b' -ReasonCode 'model-not-supported' -NowUtc $now
    $before = Get-Fingerprint -Path (Join-Path $directory 'agy-health.json')
    Assert-Equal $false (Clear-AgyHealthEntry -HealthDirectory $directory -Model 'gemini-a' -NowUtc $now)
    Assert-Equal $before (Get-Fingerprint -Path (Join-Path $directory 'agy-health.json'))
}

# ---------- 無法解析的檔案 ----------
Test-Case 'AH08 既有檔無法解析：先改名為 agy-health.invalid-<時間>.json 保留，再寫新檔' {
    $directory = New-HealthDirectory -Name 'h08'
    Write-TestUtf8 -Path (Join-Path $directory 'agy-health.json') -Text '{ broken'
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-a' -ReasonCode 'usage-limit' -NowUtc $now
    $kept = @(Get-ChildItem -LiteralPath $directory -Filter 'agy-health.invalid-*.json')
    Assert-Equal 1 $kept.Count
    Assert-Equal 'agy-health.invalid-20261201000000.json' $kept[0].Name
    Assert-Equal '{ broken' ([IO.File]::ReadAllText($kept[0].FullName))
    Assert-Equal 1 @((Read-HealthFile -Directory $directory).entries).Count
}
Test-Case 'AH09 schema 不符與項目缺欄位都視為無效：讀取回空集合並標示 state_file_invalid' {
    foreach ($text in @('{"schema":"other","entries":[]}', '{"schema":"ai-agents.agy-health.v1","entries":[{"reason_code":"usage-limit","executor_id":"agy-review"}]}', '{"schema":"ai-agents.agy-health.v1","entries":[{"reason_code":"weird","executor_id":"x","recorded_at_utc":"2026-12-01T00:00:00Z","expires_at_utc":"2026-12-02T00:00:00Z"}]}')) {
        $directory = New-HealthDirectory -Name 'h09'
        Write-TestUtf8 -Path (Join-Path $directory 'agy-health.json') -Text $text
        $state = Read-AgyHealthState -HealthDirectory $directory -NowUtc $now
        Assert-True ([bool]$state.state_file_invalid) ('應為無效：' + $text)
        Assert-Equal 0 @($state.entries).Count
        Assert-Equal 'invalid' (Get-AgyHealthContext -HealthDirectory $directory -NowUtc $now).state
    }
}

# ---------- 讀取與判定 ----------
Test-Case 'AH10 到期判定：嚴格大於現在才有效，剛好等於視為已過期' {
    $directory = New-HealthDirectory -Name 'h10'
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-a' -ReasonCode 'usage-limit' -NowUtc $now
    Assert-Equal 1 @((Read-AgyHealthState -HealthDirectory $directory -NowUtc $now.AddMinutes(59)).entries).Count
    Assert-Equal 0 @((Read-AgyHealthState -HealthDirectory $directory -NowUtc $now.AddHours(1)).entries).Count
    Assert-Equal 0 @((Read-AgyHealthState -HealthDirectory $directory -NowUtc $now.AddHours(2)).entries).Count
}
Test-Case 'AH11 Get-AgyHealthContext 的 state：absent、ok、invalid、unresolved' {
    $directory = New-HealthDirectory -Name 'h11'
    Assert-Equal 'absent' (Get-AgyHealthContext -HealthDirectory $directory -NowUtc $now).state
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-a' -ReasonCode 'usage-limit' -NowUtc $now
    Assert-Equal 'ok' (Get-AgyHealthContext -HealthDirectory $directory -NowUtc $now).state
    Assert-Equal 'unresolved' (Get-AgyHealthContext -HealthDirectory ('C:\bad|path' + [char]0 + 'x') -NowUtc $now).state
}
Test-Case 'AH12 阻擋規則：額度用完擋全部 agy 執行者，model 不支援只擋 model 相同者，不分大小寫' {
    $usage = [pscustomobject]@{ reason_code = 'usage-limit'; executor_id = 'agy-review'; model = 'gemini-a'; expires_at_utc = '2026-12-01T01:00:00Z' }
    $model = [pscustomobject]@{ reason_code = 'model-not-supported'; executor_id = 'agy-review'; model = 'gemini-a'; expires_at_utc = '2026-12-02T00:00:00Z' }
    $blockedAny = Get-AgyExecutorHealthBlock -Entry @($usage) -Model 'gemini-z'
    Assert-True $blockedAny.blocked '額度用完擋全部'
    Assert-Equal @('usage-limit') @($blockedAny.kinds)
    Assert-True (Get-AgyExecutorHealthBlock -Entry @($model) -Model 'GEMINI-A').blocked 'model 相同（不分大小寫）擋下'
    Assert-True (-not (Get-AgyExecutorHealthBlock -Entry @($model) -Model 'gemini-z').blocked) 'model 不同不擋'
    $both = Get-AgyExecutorHealthBlock -Entry @($usage, $model) -Model 'gemini-a'
    Assert-Equal @('model-not-supported', 'usage-limit') @($both.kinds)
    Assert-True ($both.until_utc -eq [DateTimeOffset]::Parse('2026-12-02T00:00:00Z')) 'until_utc 取最晚者'
    Assert-True (-not (Get-AgyExecutorHealthBlock -Entry @() -Model 'gemini-a').blocked) '沒有項目不擋'
}

# ---------- 手動清除 ----------
function New-ClearFixture {
    param([string]$Name)
    $directory = New-HealthDirectory -Name $Name
    $machine = New-TestMachineConfig -Directory $directory
    $future = [DateTimeOffset]::UtcNow
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-a' -ReasonCode 'usage-limit' -NowUtc $future
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-factcheck' -Model 'gemini-b' -ReasonCode 'model-not-supported' -NowUtc $future
    return [pscustomobject]@{ Directory = $directory; Machine = $machine; Health = (Join-Path $directory 'agy-health.json') }
}
Test-Case 'AH13 Clear-AgyHealth -All：清除全部有效記錄，輸出 JSON 含 removed 與 remaining' {
    $fixture = New-ClearFixture -Name 'h13'
    $run = Invoke-Clear -Arguments @('-All', '-MachineConfigPath', $fixture.Machine)
    Assert-Equal 0 $run.ExitCode
    Assert-Equal 'ai-agents.agy-health-clear.v1' $run.Document.schema
    Assert-Equal 2 @($run.Document.removed).Count
    Assert-Equal 0 @($run.Document.remaining).Count
    Assert-Equal $false $run.Document.what_if
    Assert-Equal 0 @((Read-HealthFile -Directory $fixture.Directory).entries).Count
}
Test-Case 'AH14 Clear-AgyHealth -ExecutorId：只清除指定執行者記錄的項目' {
    $fixture = New-ClearFixture -Name 'h14'
    $run = Invoke-Clear -Arguments @('-ExecutorId', 'agy-review', '-MachineConfigPath', $fixture.Machine)
    Assert-Equal 0 $run.ExitCode
    Assert-Equal @('agy-review') @($run.Document.removed | ForEach-Object { $_.executor_id })
    Assert-Equal @('agy-factcheck') @((Read-HealthFile -Directory $fixture.Directory).entries | ForEach-Object { $_.executor_id })
}
Test-Case 'AH15 Clear-AgyHealth -WhatIf：列出將清除的項目但不改檔（雜湊與修改時間不變）' {
    $fixture = New-ClearFixture -Name 'h15'
    $before = Get-Fingerprint -Path $fixture.Health
    $run = Invoke-Clear -Arguments @('-All', '-WhatIf', '-MachineConfigPath', $fixture.Machine)
    Assert-Equal 0 $run.ExitCode
    Assert-Equal $true $run.Document.what_if
    Assert-Equal 2 @($run.Document.removed).Count
    Assert-Equal $before (Get-Fingerprint -Path $fixture.Health)
}
Test-Case 'AH16 Clear-AgyHealth -Confirm：回答 y 才清除，其他回答與標準輸入結束都視同預演；stdout 只有單一 JSON' {
    $fixture = New-ClearFixture -Name 'h16'
    $no = Invoke-Clear -Arguments @('-All', '-Confirm', '-MachineConfigPath', $fixture.Machine) -InputText 'n'
    Assert-Equal $true $no.Document.what_if
    Assert-Equal 2 @((Read-HealthFile -Directory $fixture.Directory).entries).Count
    $closed = Invoke-Clear -Arguments @('-All', '-Confirm', '-MachineConfigPath', $fixture.Machine) -ClosedInput
    Assert-Equal $true $closed.Document.what_if
    $yes = Invoke-Clear -Arguments @('-All', '-Confirm', '-MachineConfigPath', $fixture.Machine) -InputText 'y'
    Assert-Equal $false $yes.Document.what_if
    Assert-Equal 1 @($yes.Stdout -split "`n" | Where-Object { $_.Length -gt 0 }).Count
    Assert-Equal 0 @((Read-HealthFile -Directory $fixture.Directory).entries).Count
}
Test-Case 'AH17 Clear-AgyHealth 引數無效：未指定對象、兩者併用、格式錯誤，結束碼 2 且不改檔' {
    $fixture = New-ClearFixture -Name 'h17'
    $before = Get-Fingerprint -Path $fixture.Health
    foreach ($arguments in @(@('-MachineConfigPath', $fixture.Machine), @('-All', '-ExecutorId', 'agy-review', '-MachineConfigPath', $fixture.Machine), @('-ExecutorId', 'Agy_Review', '-MachineConfigPath', $fixture.Machine), @('-ExecutorId', 'a,,b', '-MachineConfigPath', $fixture.Machine))) {
        $run = Invoke-Clear -Arguments $arguments
        Assert-Equal 2 $run.ExitCode ($arguments -join ' ')
    }
    Assert-Equal $before (Get-Fingerprint -Path $fixture.Health)
}
Test-Case 'AH18 Clear-AgyHealth：狀態檔不存在為 absent、內容無效為 invalid，兩者都結束碼 0 且不改檔' {
    $directory = New-HealthDirectory -Name 'h18'
    $machine = New-TestMachineConfig -Directory $directory
    $absent = Invoke-Clear -Arguments @('-All', '-MachineConfigPath', $machine)
    Assert-Equal 0 $absent.ExitCode
    Assert-Equal 'absent' $absent.Document.state
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $directory 'agy-health.json'))) '不得建立檔案'
    Write-TestUtf8 -Path (Join-Path $directory 'agy-health.json') -Text '{ broken'
    $invalid = Invoke-Clear -Arguments @('-All', '-MachineConfigPath', $machine)
    Assert-Equal 0 $invalid.ExitCode
    Assert-Equal 'invalid' $invalid.Document.state
    Assert-Equal '{ broken' ([IO.File]::ReadAllText((Join-Path $directory 'agy-health.json')))
}
Test-Case 'AH19 Clear-AgyHealth 已到期的項目不算有效：沒有可清除時不寫檔' {
    $directory = New-HealthDirectory -Name 'h19'
    $machine = New-TestMachineConfig -Directory $directory
    $null = Register-AgyHealth -HealthDirectory $directory -ExecutorId 'agy-review' -Model 'gemini-a' -ReasonCode 'usage-limit' -NowUtc ([DateTimeOffset]::UtcNow.AddDays(-2))
    $before = Get-Fingerprint -Path (Join-Path $directory 'agy-health.json')
    $run = Invoke-Clear -Arguments @('-All', '-MachineConfigPath', $machine)
    Assert-Equal 0 $run.ExitCode
    Assert-Equal 0 @($run.Document.removed).Count
    Assert-Equal $before (Get-Fingerprint -Path (Join-Path $directory 'agy-health.json'))
}

exit (Complete-TestRun)
