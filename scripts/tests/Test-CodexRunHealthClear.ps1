#Requires -Version 7.0
[CmdletBinding()]
param()

# 手動清除帳號健康記錄（scripts\Clear-CodexAccountHealth.ps1）的測試。
# 所有案例都以 -MachineConfigPath 指向暫存目錄，不讀寫真實 repo 的 .local\codex-account-health.json、machine.json 與帳號目錄。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$clearScript = Join-Path $scriptsRoot 'Clear-CodexAccountHealth.ps1'
$selectorScript = Join-Path $scriptsRoot 'Select-DispatchExecutor.ps1'
$hostPath = [Environment]::ProcessPath
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $scriptsRoot 'run-common\00-common.ps1')
. (Join-Path $scriptsRoot 'codex-run\40-accounts.ps1')

function Invoke-ClearScript {
    # InputText 以標準輸入送給腳本，供 -Confirm 的提示回答使用（Y 或 N）；提示寫到 stderr，stdout 整體必須是單一 JSON。
    # ClosedInput 以空管線送出標準輸入，腳本讀到的是已結束的標準輸入。
    param([string]$Script = $clearScript, [string[]]$Arguments = @(), [string]$InputText, [switch]$ClosedInput)

    $errPath = Join-Path (Get-TestTempRoot) ('clear-err-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
    try {
        $output = if ($ClosedInput) { @() | & $hostPath -NoProfile -File $Script @Arguments 2> $errPath }
        elseif ([string]::IsNullOrEmpty($InputText)) { & $hostPath -NoProfile -File $Script @Arguments 2> $errPath }
        else { $InputText | & $hostPath -NoProfile -File $Script @Arguments 2> $errPath }
        $exitCode = $LASTEXITCODE
        $stdout = (@($output | ForEach-Object { [string]$_ }) -join "`n")
        $document = $null
        if (-not [string]::IsNullOrWhiteSpace($stdout)) { try { $document = ConvertFrom-Json -InputObject $stdout } catch { $document = $null } }
        return [pscustomobject]@{ ExitCode = $exitCode; Stdout = $stdout; Stderr = [IO.File]::ReadAllText($errPath); Document = $document }
    }
    finally { if (Test-Path -LiteralPath $errPath) { Remove-Item -LiteralPath $errPath -Force } }
}

function New-ClearEnvironment {
    param([string]$Name)

    $base = New-TestDirectory -Name $Name
    $homes = Join-Path $base 'homes'
    $homeA = New-TestAccountHome -Root $homes -Name 'acct-a' -Profile 'review' -Model 'gpt-6.2-sol'
    $homeB = New-TestAccountHome -Root $homes -Name 'acct-b' -Profile 'review' -Model 'gpt-6.2-sol'
    $machine = New-TestMachineConfig -Directory (Join-Path $base '.local') -Account @(@{ name = 'acct-a'; codex_home = $homeA }, @{ name = 'acct-b'; codex_home = $homeB })
    return [pscustomobject]@{ Base = $base; Machine = $machine; Health = Join-Path $base '.local\codex-account-health.json'; HomeA = $homeA; HomeB = $homeB }
}

function New-ClearEntry {
    param($Environment, [string]$Account, [string]$Reason, [int]$ExpiresInMinutes = 120, [string]$Model = 'gpt-6.2-sol')

    $now = [DateTimeOffset]::UtcNow
    $accountHome = if ($Account -ceq 'acct-a') { $Environment.HomeA } else { $Environment.HomeB }
    $entry = [ordered]@{
        account_name = $Account; codex_home = $accountHome; profile = 'review'; model = $(if ($Reason -ceq 'usage-limit') { $null } else { $Model }); reason_code = $Reason
        recorded_at_utc = $now.AddMinutes(-10).ToString('o'); expires_at_utc = $now.AddMinutes($ExpiresInMinutes).ToString('o')
    }
    if ($Reason -ceq 'usage-limit') { $entry['expires_basis'] = 'default' }
    $entry['evidence'] = [ordered]@{ fixture = 'clear' }
    return $entry
}

function Write-ClearHealth {
    param($Environment, [object[]]$Entry)

    Write-TestUtf8 -Path $Environment.Health -Text (ConvertTo-Json -InputObject ([ordered]@{ schema = 'ai-agents.codex-account-health.v1'; entries = @($Entry) }) -Depth 6)
}

function Get-HealthFileEntry {
    param($Environment)

    return , @((Get-Content -LiteralPath $Environment.Health -Raw | ConvertFrom-Json).entries)
}

function Get-FileFingerprint {
    param([string]$Path)

    $item = Get-Item -LiteralPath $Path
    return (Get-RunSha256File -Path $Path) + '|' + $item.LastWriteTimeUtc.Ticks
}

try {
    $homesRootProbe = New-TestDirectory -Name 'probe'
    Test-Case 'CLEAR-ALL 不帶 -Account 清除全部帳號的有效記錄（兩種原因），已到期的記錄不保留，結束碼 0' {
        $e = New-ClearEnvironment -Name 'all'
        Write-ClearHealth -Environment $e -Entry @(
            (New-ClearEntry -Environment $e -Account 'acct-a' -Reason 'usage-limit'),
            (New-ClearEntry -Environment $e -Account 'acct-b' -Reason 'model-not-supported'),
            (New-ClearEntry -Environment $e -Account 'acct-b' -Reason 'usage-limit' -ExpiresInMinutes -30))
        $run = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine)
        Assert-Equal 0 $run.ExitCode
        Assert-True ($null -ne $run.Document) ('stdout 不是 JSON：' + $run.Stdout + ' / ' + $run.Stderr)
        Assert-Equal 'ai-agents.codex-account-health-clear.v1' $run.Document.schema
        Assert-Equal 'ok' $run.Document.state
        Assert-Equal $false $run.Document.what_if
        Assert-Equal @('acct-a:usage-limit', 'acct-b:model-not-supported') @($run.Document.removed | ForEach-Object { $_.account_name + ':' + $_.reason_code })
        Assert-Equal 0 @($run.Document.remaining).Count
        Assert-Equal 0 (Get-HealthFileEntry -Environment $e).Count
        Assert-Equal 'ai-agents.codex-account-health.v1' ((Get-Content -LiteralPath $e.Health -Raw | ConvertFrom-Json).schema)
    }
    Test-Case 'CLEAR-ACCOUNT -Account 只清除指定帳號的兩種記錄，其他帳號不變；指定但沒有有效記錄的帳號列在 not_found' {
        $e = New-ClearEnvironment -Name 'account'
        Write-ClearHealth -Environment $e -Entry @(
            (New-ClearEntry -Environment $e -Account 'acct-a' -Reason 'usage-limit'),
            (New-ClearEntry -Environment $e -Account 'acct-a' -Reason 'model-not-supported'),
            (New-ClearEntry -Environment $e -Account 'acct-b' -Reason 'usage-limit'))
        $run = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine, '-Account', 'acct-a,acct-c')
        Assert-Equal 0 $run.ExitCode
        Assert-Equal @('acct-a', 'acct-a') @($run.Document.removed | ForEach-Object { $_.account_name })
        Assert-Equal @('acct-b') @($run.Document.remaining | ForEach-Object { $_.account_name })
        Assert-Equal @('acct-c') @($run.Document.not_found)
        Assert-Equal @('acct-a', 'acct-c') @($run.Document.accounts)
        $left = Get-HealthFileEntry -Environment $e
        Assert-Equal @('acct-b') @($left | ForEach-Object { $_.account_name })
        Assert-Equal 'usage-limit' $left[0].reason_code
        Assert-Equal 'default' $left[0].expires_basis
    }
    Test-Case 'CLEAR-NOT-FOUND 指定的帳號沒有有效記錄時結束碼 0、不寫檔（位元組與寫入時間不變）' {
        $e = New-ClearEnvironment -Name 'notfound'
        Write-ClearHealth -Environment $e -Entry @((New-ClearEntry -Environment $e -Account 'acct-a' -Reason 'usage-limit'))
        $before = Get-FileFingerprint -Path $e.Health
        Start-Sleep -Milliseconds 50
        $run = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine, '-Account', 'acct-b')
        Assert-Equal 0 $run.ExitCode
        Assert-Equal 0 @($run.Document.removed).Count
        Assert-Equal @('acct-b') @($run.Document.not_found)
        Assert-Equal $before (Get-FileFingerprint -Path $e.Health)
    }
    Test-Case 'CLEAR-WHATIF -WhatIf 只列出將清除的記錄，不寫檔，stdout 仍是單一 JSON' {
        $e = New-ClearEnvironment -Name 'whatif'
        Write-ClearHealth -Environment $e -Entry @((New-ClearEntry -Environment $e -Account 'acct-a' -Reason 'usage-limit'), (New-ClearEntry -Environment $e -Account 'acct-b' -Reason 'usage-limit'))
        $before = Get-FileFingerprint -Path $e.Health
        Start-Sleep -Milliseconds 50
        $run = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine, '-WhatIf')
        Assert-Equal 0 $run.ExitCode
        Assert-True ($null -ne $run.Document) ('stdout 不是單一 JSON：' + $run.Stdout)
        Assert-Equal 1 @($run.Stdout -split "`n").Count 'stdout 只應有一行 JSON，不含 What if 訊息'
        Assert-Equal $true $run.Document.what_if
        Assert-Equal @('acct-a', 'acct-b') @($run.Document.removed | ForEach-Object { $_.account_name })
        Assert-Equal 0 @($run.Document.remaining).Count
        Assert-Equal $before (Get-FileFingerprint -Path $e.Health)
        Assert-Equal 2 (Get-HealthFileEntry -Environment $e).Count
    }
    Test-Case 'CLEAR-CONFIRM 顯式 -Confirm 時詢問：回答否視同預演（what_if 為 true、JSON 照常輸出、不寫檔），回答是才寫檔；預設與 -Confirm:$false 不詢問' {
        $e = New-ClearEnvironment -Name 'confirm'
        Write-ClearHealth -Environment $e -Entry @((New-ClearEntry -Environment $e -Account 'acct-a' -Reason 'usage-limit'), (New-ClearEntry -Environment $e -Account 'acct-b' -Reason 'model-not-supported'))
        $before = Get-FileFingerprint -Path $e.Health
        Start-Sleep -Milliseconds 50
        $declined = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine, '-Confirm') -InputText 'N'
        Assert-Equal 0 $declined.ExitCode
        Assert-True ($null -ne $declined.Document) ('stdout 不是單一 JSON：' + $declined.Stdout + ' / ' + $declined.Stderr)
        Assert-Equal 1 @($declined.Stdout -split "`n").Count 'stdout 只應有一行 JSON，不含詢問文字'
        Assert-True ($declined.Stderr.Contains('清除帳號健康記錄')) '詢問文字應寫到 stderr'
        Assert-Equal $true $declined.Document.what_if
        Assert-Equal @('acct-a', 'acct-b') @($declined.Document.removed | ForEach-Object { $_.account_name })
        Assert-Equal $before (Get-FileFingerprint -Path $e.Health) '回答否時不應寫檔'
        $accepted = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine, '-Confirm') -InputText 'Y'
        Assert-Equal 0 $accepted.ExitCode
        Assert-True ($null -ne $accepted.Document) ('stdout 不是單一 JSON：' + $accepted.Stdout + ' / ' + $accepted.Stderr)
        Assert-Equal 1 @($accepted.Stdout -split "`n").Count 'stdout 只應有一行 JSON，不含詢問文字'
        Assert-Equal $false $accepted.Document.what_if
        Assert-Equal 0 (Get-HealthFileEntry -Environment $e).Count '回答是時應清除'
        Write-ClearHealth -Environment $e -Entry @((New-ClearEntry -Environment $e -Account 'acct-a' -Reason 'usage-limit'))
        $otherBefore = Get-FileFingerprint -Path $e.Health
        Start-Sleep -Milliseconds 50
        $other = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine, '-Confirm') -InputText 'yes'
        Assert-Equal 0 $other.ExitCode
        Assert-Equal 1 @($other.Stdout -split "`n").Count 'stdout 只應有一行 JSON，不含詢問文字'
        Assert-Equal $true $other.Document.what_if 'y 或 Y 以外的回答應視同預演'
        Assert-Equal $otherBefore (Get-FileFingerprint -Path $e.Health) 'y 或 Y 以外的回答不應寫檔'
        $closed = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine, '-Confirm') -ClosedInput
        Assert-Equal 0 $closed.ExitCode
        Assert-Equal 1 @($closed.Stdout -split "`n").Count 'stdout 只應有一行 JSON，不含詢問文字'
        Assert-Equal $true $closed.Document.what_if '標準輸入已結束時應視同預演'
        Assert-Equal $otherBefore (Get-FileFingerprint -Path $e.Health) '標準輸入已結束時不應寫檔'
        Write-ClearHealth -Environment $e -Entry @((New-ClearEntry -Environment $e -Account 'acct-a' -Reason 'usage-limit'))
        $noPrompt = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine, '-Confirm:$false')
        Assert-Equal 0 $noPrompt.ExitCode
        Assert-Equal $false $noPrompt.Document.what_if
        Assert-Equal 0 (Get-HealthFileEntry -Environment $e).Count '-Confirm:$false 應直接清除'
    }
    Test-Case 'CLEAR-THEN-SELECT 清除前選派入口略過 Codex 審查執行者（外部審查沒有其他可用者而為 omitted），清除後恢復選到它；腳本沒有改動 machine.json 與帳號目錄' {
        $e = New-ClearEnvironment -Name 'select'
        Write-ClearHealth -Environment $e -Entry @((New-ClearEntry -Environment $e -Account 'acct-a' -Reason 'usage-limit'), (New-ClearEntry -Environment $e -Account 'acct-b' -Reason 'usage-limit'))
        # agy 執行者排在 Codex 之前，本案例只驗證 Codex 帳號健康的清除，選派入口改讀不含 antigravity 節點的登錄表。
        $codexOnlyRegistry = New-CodexOnlyRegistry -Name 'clear-registry'
        $select = {
            $output = & $hostPath -NoProfile -File $selectorScript -Type review -Tags external-review -RegistryPath $codexOnlyRegistry -MachineConfigPath $e.Machine 2>$null
            return (@($output | ForEach-Object { [string]$_ }) -join "`n") | ConvertFrom-Json
        }
        $before = & $select
        Assert-Equal 'omitted' $before.status '清除前外部審查應略過（omitted）'
        Assert-True ($null -eq $before.executor) '清除前不應改由 Claude 執行者補審'
        Assert-Equal 'account-health' @($before.skipped)[0].reason
        # 派工入口端：清除前兩個帳號都被略過（沒有候選），清除後兩個帳號都選回。
        $dispatchBefore = Get-RunAccountCandidate -Profile 'review' -MachineConfigPath $e.Machine
        Assert-Equal 0 @($dispatchBefore.candidates).Count '清除前派工入口應沒有候選帳號'
        Assert-Equal @('acct-a', 'acct-b') @($dispatchBefore.skipped | ForEach-Object { $_.name })
        # machine.json 與帳號目錄（含 machine.json 同層其餘檔案）逐檔內容 SHA-256，不含健康狀態檔與鎖檔。
        $hashListing = {
            (Get-ChildItem -LiteralPath $e.Base -Recurse -File -Force | Where-Object { $_.FullName -ne $e.Health -and $_.Extension -ne '.lock' } | Sort-Object FullName |
                ForEach-Object { $_.FullName + '|' + (Get-RunSha256File -Path $_.FullName) }) -join "`n"
        }
        $machineBefore = Get-RunSha256File -Path $e.Machine
        $homeListingBefore = & $hashListing
        Assert-True ($homeListingBefore.Contains($e.HomeA)) '雜湊清單應含帳號目錄內的檔案'
        $run = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine)
        Assert-Equal 0 $run.ExitCode
        $after = & $select
        Assert-Equal 'codex' $after.executor.platform
        Assert-Equal 0 @($after.skipped).Count
        $dispatchAfter = Get-RunAccountCandidate -Profile 'review' -MachineConfigPath $e.Machine
        Assert-Equal @('acct-a', 'acct-b') @($dispatchAfter.candidates | ForEach-Object { $_.name }) '清除後派工入口應選回兩個帳號'
        Assert-Equal 0 @($dispatchAfter.skipped).Count
        Assert-Equal $machineBefore (Get-RunSha256File -Path $e.Machine) 'machine.json 不應被改動'
        Assert-Equal $homeListingBefore (& $hashListing) '帳號目錄與其他檔案的內容不應被改動'
        $leftover = @((Get-HealthFileEntry -Environment $e) | Where-Object { $_.reason_code -in @('usage-limit', 'model-not-supported') })
        Assert-Equal 0 $leftover.Count
    }
    Test-Case 'CLEAR-ABSENT-INVALID 狀態檔不存在時 state 為 absent 且不建立檔案；內容無效時 state 為 invalid 且原檔位元組不變；兩者結束碼皆為 0' {
        $e = New-ClearEnvironment -Name 'absent'
        $absent = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine)
        Assert-Equal 0 $absent.ExitCode
        Assert-Equal 'absent' $absent.Document.state
        Assert-True (-not (Test-Path -LiteralPath $e.Health)) '不應建立狀態檔'
        Write-TestUtf8 -Path $e.Health -Text '{ broken json'
        $before = Get-FileFingerprint -Path $e.Health
        Start-Sleep -Milliseconds 50
        $invalid = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine)
        Assert-Equal 0 $invalid.ExitCode
        Assert-Equal 'invalid' $invalid.Document.state
        Assert-Equal 0 @($invalid.Document.removed).Count
        Assert-Equal $before (Get-FileFingerprint -Path $e.Health)
    }
    Test-Case 'CLEAR-EXIT-CODES 帳號名稱無效或有空白項目為 2；鎖被持有逾時為 4；解不出主 checkout 為 4 且不碰任何真實狀態檔' {
        $e = New-ClearEnvironment -Name 'codes'
        Write-ClearHealth -Environment $e -Entry @((New-ClearEntry -Environment $e -Account 'acct-a' -Reason 'usage-limit'))
        foreach ($bad in @('ACCT_A', 'acct-a,', 'acct a', ',')) {
            $run = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine, '-Account', $bad)
            Assert-Equal 2 $run.ExitCode ('-Account ' + $bad)
            Assert-True ([string]::IsNullOrWhiteSpace($run.Stdout)) 'stdout 應為空'
            Assert-True ($run.Stderr.Contains('ClearAccountInvalid')) $run.Stderr
        }
        Assert-Equal 1 (Get-HealthFileEntry -Environment $e).Count '參數無效時不應改動狀態檔'
        # 鎖被持有：腳本等待約 1 秒後以 CodexAccountLockTimeout 結束。
        $held = Open-RunAccountLock -LockPath (Join-Path (Split-Path -Parent $e.Health) 'codex-account.lock')
        try { $locked = Invoke-ClearScript -Arguments @('-MachineConfigPath', $e.Machine) }
        finally { $held.Stream.Dispose() }
        Assert-Equal 4 $locked.ExitCode
        Assert-True ($locked.Stderr.Contains('CodexAccountLockTimeout')) $locked.Stderr
        Assert-Equal 1 (Get-HealthFileEntry -Environment $e).Count '鎖逾時時不應改動狀態檔'
        # 隔離複本（沒有 .git，並以 GIT_CEILING_DIRECTORIES 擋住往上層尋找），未指定 -MachineConfigPath 時解不出主 checkout。
        $iso = New-TestDirectory -Name 'iso'
        $isoScripts = Join-Path $iso 'scripts'
        $null = New-Item -ItemType Directory -Path $isoScripts -Force
        Copy-Item -LiteralPath $clearScript -Destination $isoScripts
        Copy-Item -LiteralPath (Join-Path $scriptsRoot 'codex-run') -Destination $isoScripts -Recurse
        Copy-Item -LiteralPath (Join-Path $scriptsRoot 'run-common') -Destination $isoScripts -Recurse
        Copy-Item -LiteralPath (Join-Path $scriptsRoot 'lib') -Destination $isoScripts -Recurse
        $savedCeiling = [Environment]::GetEnvironmentVariable('GIT_CEILING_DIRECTORIES')
        [Environment]::SetEnvironmentVariable('GIT_CEILING_DIRECTORIES', (Split-Path -Parent $iso))
        try { $unresolved = Invoke-ClearScript -Script (Join-Path $isoScripts 'Clear-CodexAccountHealth.ps1') }
        finally { [Environment]::SetEnvironmentVariable('GIT_CEILING_DIRECTORIES', $savedCeiling) }
        Assert-Equal 4 $unresolved.ExitCode
        Assert-True ($unresolved.Stderr.Contains('RunMachineConfigUnresolved')) $unresolved.Stderr
        Assert-True ([string]::IsNullOrWhiteSpace($unresolved.Stdout)) 'stdout 應為空'
    }
    Test-Case 'CLEAR-STATIC 腳本不自行寫檔：不含 WriteAllText，只載入 00-common 與 40-accounts，寫入全經 Clear-RunAccountHealthEntries' {
        $text = [IO.File]::ReadAllText($clearScript)
        Assert-True (-not $text.Contains('WriteAllText')) '不應含 WriteAllText'
        $ast = [Management.Automation.Language.Parser]::ParseFile($clearScript, [ref]$null, [ref]$null)
        $dotSources = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.InvocationOperator -eq [Management.Automation.Language.TokenKind]::Dot }, $true))
        Assert-Equal 2 $dotSources.Count
        Assert-True ($text.Contains('Clear-RunAccountHealthEntries')) '應呼叫 Clear-RunAccountHealthEntries'
        $bytes = [IO.File]::ReadAllBytes($clearScript)
        Assert-True ($bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) '應為 UTF-8 with BOM'
    }
}
finally {
    $exitCode = Complete-TestRun
}
exit $exitCode
