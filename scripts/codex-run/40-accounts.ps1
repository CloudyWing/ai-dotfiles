#Requires -Version 7.0
# 帳號登記、登入檢查、檔位 model、健康狀態與帳號選擇。依賴 run-common\00-common.ps1。
# machine.json、codex-account-health.json、codex-account.lock 位於主 checkout 的 .local。
# 帳號清單、檔位 model、健康狀態讀取與可用性判定在 ..\lib\codex-account-health.ps1（唯讀，與選派入口共用同一份），
# 本檔對它們保留原函式名稱的薄包裝，並負責健康狀態檔的寫入（唯一的寫入點）、鎖與帳號候選排序。

$script:HealthLibraryPath = Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'lib\codex-account-health.ps1'
if (-not [IO.File]::Exists($script:HealthLibraryPath)) { throw ('找不到帳號健康狀態共用函式檔：' + $script:HealthLibraryPath) }
. $script:HealthLibraryPath

function Resolve-RunMachineConfigPath {
    [CmdletBinding()]
    param(
        [string]$StartDirectory = (Split-Path -Parent $PSScriptRoot)
    )

    # 以 git common dir 解出主 checkout，入口位於線工作樹或主 checkout 時得到同一個路徑。
    # 解不出時不回退到入口所在工作樹，也不使用 CODEX_HOME 環境變數或 ~\.codex。
    $commonDirectory = $null
    try {
        $output = @(& git -C $StartDirectory rev-parse --path-format=absolute --git-common-dir 2>$null)
        if ($LASTEXITCODE -eq 0 -and $output.Count -gt 0) { $commonDirectory = ([string]$output[0]).Trim() }
    }
    catch { $commonDirectory = $null }
    if ([string]::IsNullOrWhiteSpace($commonDirectory)) {
        throw (New-RunError -Code 'RunMachineConfigUnresolved' -Message ('無法從 ' + $StartDirectory + ' 解出主 checkout。') -ExitCode 4)
    }
    $commonDirectory = [IO.Path]::GetFullPath($commonDirectory).TrimEnd('\', '/')
    if ([IO.Path]::GetFileName($commonDirectory) -cne '.git') {
        throw (New-RunError -Code 'RunMachineConfigUnresolved' -Message ('git common dir 不是 .git 目錄：' + $commonDirectory) -ExitCode 4)
    }
    $mainRoot = Split-Path -Parent $commonDirectory
    return Join-Path $mainRoot '.local\machine.json'
}

function Read-RunAccount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$MachineConfigPath
    )

    # 驗證本體在 Read-CodexMachineAccount，這裡只把它的例外轉成帶結束碼 4 的 New-RunError。
    try {
        return @(Read-CodexMachineAccount -MachineConfigPath $MachineConfigPath)
    }
    catch {
        if ($_.Exception.Data.Contains('Code')) {
            throw (New-RunError -Code ([string]$_.Exception.Data['Code']) -Message $_.Exception.Message -ExitCode 4)
        }
        throw
    }
}

function Test-RunAccountLoggedIn {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$AccountHome
    )

    # 只看 auth.json 的存在、長度與修改時間，不讀內容。
    $loginFilePath = Join-Path $AccountHome 'auth.json'
    $loginFile = New-Object System.IO.FileInfo -ArgumentList @($loginFilePath)
    $length = $null
    $lastWrite = $null
    $reasonCode = 'LoginFileMissing'
    if ($loginFile.Exists) {
        $length = [int64]$loginFile.Length
        $lastWrite = $loginFile.LastWriteTimeUtc.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        $reasonCode = if ($length -gt 0) { $null } else { 'LoginFileEmpty' }
    }
    return [pscustomobject]@{
        logged_in = ($null -eq $reasonCode)
        reason_code = $reasonCode
        login_file_path = $loginFilePath
        login_file_length = $length
        login_file_last_write_utc = $lastWrite
    }
}

function Get-RunProfileModel {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$CodexHome,

        [Parameter(Mandatory)]
        [string]$Profile
    )

    return Get-CodexProfileTopModel -CodexHome $CodexHome -Profile $Profile
}

function Open-RunAccountLock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$LockPath,

        [ValidateRange(1, 100)]
        [int]$MaxAttempts = 10,

        [ValidateRange(1, 5000)]
        [int]$DelayMilliseconds = 100
    )

    # 以獨佔開啟鎖檔取得鎖，取不到時重試，逾時丟 CodexAccountLockTimeout。呼叫端以 Stream.Dispose() 釋放。
    $directory = Split-Path -Parent $LockPath
    if (-not [IO.Directory]::Exists($directory)) { $null = [IO.Directory]::CreateDirectory($directory) }
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            $stream = New-Object System.IO.FileStream -ArgumentList @($LockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            return [pscustomobject]@{ Stream = $stream; LockPath = $LockPath }
        }
        catch [System.IO.IOException] {
            if ($attempt -lt $MaxAttempts) { Start-Sleep -Milliseconds $DelayMilliseconds }
        }
    }
    throw (New-RunError -Code 'CodexAccountLockTimeout' -Message ('等待帳號鎖逾時：' + $LockPath) -ExitCode 4)
}

function Get-RunAccountHealthPath {
    param([Parameter(Mandatory)][string]$MachineConfigPath)

    return Get-CodexHealthFilePath -MachineConfigPath $MachineConfigPath
}

function ConvertTo-RunHealthTime {
    param([AllowNull()][object]$Value)

    return ConvertTo-CodexHealthTime -Value $Value
}

function Test-RunHealthKeyMatch {
    param(
        [Parameter(Mandatory)][object]$Entry,
        [AllowNull()][AllowEmptyString()][string]$AccountName,
        [AllowNull()][AllowEmptyString()][string]$CodexHome,
        [AllowNull()][AllowEmptyString()][string]$Profile,
        [AllowNull()][AllowEmptyString()][string]$Model,
        # 查詢占用的鍵種類。usage-limit 為帳號層級的鍵，其餘為「帳號、codex_home、檔位、model」。
        [string]$ReasonCode = 'model-not-supported'
    )

    return Test-CodexHealthKeyMatch -Entry $Entry -ReasonCode $ReasonCode -AccountName $AccountName -CodexHome $CodexHome -Profile $Profile -Model $Model
}

function Read-RunAccountHealth {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$MachineConfigPath,

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    # 回傳未過期的項目。檔案不存在時為空集合；無法解析、schema 不符或任一項目缺必要欄位時整份視為空集合並標示 state_file_invalid。
    return Read-CodexHealthState -MachineConfigPath $MachineConfigPath -NowUtc $NowUtc
}

function Get-RunUsageLimitExpiry {
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$LimitResetLocal,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    # usage-limit 記錄的到期時間。拒絕訊息解析出的重設時間大於記錄當下時間時採用（basis 為 server-reset）；
    # 沒有可解析的重設時間，或解析結果小於等於記錄當下時間時為記錄時間加 1 小時（basis 為 default）。不設上限。
    $reset = ConvertTo-RunHealthTime -Value $LimitResetLocal
    if ($null -ne $reset -and $reset -gt $NowUtc) {
        return [pscustomobject]@{ expires_at_utc = $reset.ToUniversalTime(); basis = 'server-reset' }
    }
    return [pscustomobject]@{ expires_at_utc = $NowUtc.ToUniversalTime().AddHours(1); basis = 'default' }
}

function Register-RunAccountHealth {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$AccountName,
        [Parameter(Mandatory)][string]$CodexHome,
        [Parameter(Mandatory)][string]$Profile,
        [AllowNull()][AllowEmptyString()][string]$Model,
        [Parameter(Mandatory)][string]$ReasonCode,
        [AllowNull()][object]$Evidence = $null,
        [Parameter(Mandatory)][string]$MachineConfigPath,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        # 到期時間。未提供時 usage-limit 為記錄時間加 1 小時，其餘為記錄時間加 24 小時。
        [DateTimeOffset]$ExpiresAtUtc,
        # 只有 usage-limit 項目寫入：server-reset（取自拒絕訊息的重設時間）或 default（預設 1 小時）。
        [ValidateSet('server-reset', 'default')][string]$ExpiresBasis = 'default'
    )

    # 鎖內讀寫。損毀檔先備份為 <檔名>.invalid-<時間戳>；同鍵項目取代（usage-limit 取代同帳號的 usage-limit，
    # 其餘取代同帳號、檔位、model 的非 usage-limit 項目，兩類互不影響）；原子寫入。
    $path = Get-RunAccountHealthPath -MachineConfigPath $MachineConfigPath
    $isUsageLimit = ($ReasonCode -ceq 'usage-limit')
    $keyReason = if ($isUsageLimit) { 'usage-limit' } else { 'model-not-supported' }
    $lock = Open-RunAccountLock -LockPath (Join-Path (Split-Path -Parent $path) 'codex-account.lock')
    try {
        $kept = New-Object 'System.Collections.Generic.List[object]'
        if ([IO.File]::Exists($path)) {
            $current = Read-RunAccountHealth -MachineConfigPath $MachineConfigPath -NowUtc $NowUtc
            if ([bool]$current.state_file_invalid) {
                $backupPath = $path + '.invalid-' + $NowUtc.UtcDateTime.ToString('yyyyMMddHHmmssfff', [Globalization.CultureInfo]::InvariantCulture)
                [IO.File]::Copy($path, $backupPath, $true)
            }
            else {
                foreach ($existing in @($current.entries)) {
                    if (-not (Test-RunHealthKeyMatch -Entry $existing -ReasonCode $keyReason -AccountName $AccountName -CodexHome $CodexHome -Profile $Profile -Model $Model)) { $kept.Add($existing) }
                }
            }
        }
        $recorded = $NowUtc.ToUniversalTime()
        $expires = if ($PSBoundParameters.ContainsKey('ExpiresAtUtc')) { $ExpiresAtUtc.ToUniversalTime() } elseif ($isUsageLimit) { $recorded.AddHours(1) } else { $recorded.AddHours(24) }
        $entry = [ordered]@{
            account_name = $AccountName
            codex_home = $CodexHome
            profile = $Profile
            model = if ([string]::IsNullOrWhiteSpace($Model)) { $null } else { $Model }
            reason_code = $ReasonCode
            recorded_at_utc = $recorded.UtcDateTime.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
            expires_at_utc = $expires.UtcDateTime.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        }
        if ($isUsageLimit) { $entry['expires_basis'] = $ExpiresBasis }
        $entry['evidence'] = $Evidence
        $kept.Add([pscustomobject]$entry)
        Write-RunJsonAtomic -Path $path -InputObject ([ordered]@{ schema = 'ai-agents.codex-account-health.v1'; entries = @($kept.ToArray()) }) -Depth 8
        return [pscustomobject]$entry
    }
    finally {
        $lock.Stream.Dispose()
    }
}

function Clear-RunAccountHealth {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$AccountName,
        [Parameter(Mandatory)][string]$CodexHome,
        [Parameter(Mandatory)][string]$Profile,
        [AllowNull()][AllowEmptyString()][string]$Model,
        [Parameter(Mandatory)][string]$MachineConfigPath,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    # 派遣成功時移除符合 model-not-supported 鍵（帳號、codex_home、檔位、model）的項目與同帳號的 usage-limit 項目。
    # 狀態檔不存在或不含這些項目時不寫檔，回傳 $false。
    $path = Get-RunAccountHealthPath -MachineConfigPath $MachineConfigPath
    if (-not [IO.File]::Exists($path)) { return $false }
    $isTarget = {
        param($Item)
        (Test-RunHealthKeyMatch -Entry $Item -ReasonCode 'model-not-supported' -AccountName $AccountName -CodexHome $CodexHome -Profile $Profile -Model $Model) -or
        (Test-RunHealthKeyMatch -Entry $Item -ReasonCode 'usage-limit' -AccountName $AccountName -CodexHome $CodexHome -Profile $Profile -Model $Model)
    }
    $peek = Read-RunAccountHealth -MachineConfigPath $MachineConfigPath -NowUtc $NowUtc
    if ([bool]$peek.state_file_invalid -or @($peek.entries | Where-Object { & $isTarget $_ }).Count -eq 0) { return $false }
    $lock = Open-RunAccountLock -LockPath (Join-Path (Split-Path -Parent $path) 'codex-account.lock')
    try {
        $current = Read-RunAccountHealth -MachineConfigPath $MachineConfigPath -NowUtc $NowUtc
        if ([bool]$current.state_file_invalid) { return $false }
        $remaining = @($current.entries | Where-Object { -not (& $isTarget $_) })
        Write-RunJsonAtomic -Path $path -InputObject ([ordered]@{ schema = 'ai-agents.codex-account-health.v1'; entries = @($remaining) }) -Depth 8
        return $true
    }
    finally {
        $lock.Stream.Dispose()
    }
}

function Clear-RunAccountHealthEntries {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$MachineConfigPath,
        # 只清除這些帳號的有效項目；省略時清除全部帳號。
        [AllowNull()][AllowEmptyCollection()][string[]]$AccountName,
        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,
        # 只計算將移除的項目，不寫檔。
        [switch]$DryRun
    )

    # 手動清除（兩種原因都清除）。回傳 { path; state; removed; remaining; not_found }：state 為 ok、absent 或 invalid；
    # removed 與 remaining 的項目為 { account_name; profile; model; reason_code; expires_at_utc }；not_found 為指定但沒有有效項目的帳號。
    # 狀態檔不存在、內容無效或沒有符合的有效項目時不寫檔。有符合時在鎖內讀後以原子寫入重寫，寫入內容只含剩餘的有效項目。
    $path = Get-RunAccountHealthPath -MachineConfigPath $MachineConfigPath
    $names = @($AccountName | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $summarize = {
        param($Item)
        $expires = ConvertTo-RunHealthTime -Value $Item.expires_at_utc
        [ordered]@{
            account_name = [string]$Item.account_name
            profile = [string]$Item.profile
            model = $(if ($null -ne $Item.PSObject.Properties['model'] -and -not [string]::IsNullOrWhiteSpace([string]$Item.model)) { [string]$Item.model } else { $null })
            reason_code = [string]$Item.reason_code
            expires_at_utc = $(if ($null -ne $expires) { $expires.UtcDateTime.ToString('o', [Globalization.CultureInfo]::InvariantCulture) } else { $null })
        }
    }
    $isTarget = {
        param($Item)
        if ($names.Count -eq 0) { return $true }
        foreach ($name in $names) { if ([string]::Equals([string]$Item.account_name, $name, [StringComparison]::OrdinalIgnoreCase)) { return $true } }
        return $false
    }
    $compute = {
        param($Entries)
        $removed = New-Object 'System.Collections.Generic.List[object]'
        $remaining = New-Object 'System.Collections.Generic.List[object]'
        foreach ($item in @($Entries)) {
            if (& $isTarget $item) { $removed.Add($item) } else { $remaining.Add($item) }
        }
        $notFound = New-Object 'System.Collections.Generic.List[string]'
        foreach ($name in $names) {
            $hit = @($Entries | Where-Object { [string]::Equals([string]$_.account_name, $name, [StringComparison]::OrdinalIgnoreCase) })
            if ($hit.Count -eq 0 -and -not $notFound.Contains($name)) { $notFound.Add($name) }
        }
        [pscustomobject]@{ removed = $removed; remaining = $remaining; not_found = $notFound }
    }
    $build = {
        param([string]$State, $Plan)
        [pscustomobject]@{
            path = $path
            state = $State
            removed = @($Plan.removed | ForEach-Object { & $summarize $_ })
            remaining = @($Plan.remaining | ForEach-Object { & $summarize $_ })
            not_found = [string[]]@($Plan.not_found.ToArray())
        }
    }
    $empty = [pscustomobject]@{ removed = @(); remaining = @(); not_found = (New-Object 'System.Collections.Generic.List[string]') }
    if (-not [IO.File]::Exists($path)) {
        $absentPlan = [pscustomobject]@{ removed = @(); remaining = @(); not_found = (New-Object 'System.Collections.Generic.List[string]') }
        foreach ($name in $names) { if (-not $absentPlan.not_found.Contains($name)) { $absentPlan.not_found.Add($name) } }
        return & $build 'absent' $absentPlan
    }
    $peek = Read-RunAccountHealth -MachineConfigPath $MachineConfigPath -NowUtc $NowUtc
    if ([bool]$peek.state_file_invalid) { return & $build 'invalid' $empty }
    $plan = & $compute @($peek.entries)
    if ($plan.removed.Count -eq 0 -or $DryRun) { return & $build 'ok' $plan }
    $lock = Open-RunAccountLock -LockPath (Join-Path (Split-Path -Parent $path) 'codex-account.lock')
    try {
        $current = Read-RunAccountHealth -MachineConfigPath $MachineConfigPath -NowUtc $NowUtc
        if ([bool]$current.state_file_invalid) { return & $build 'invalid' $empty }
        $plan = & $compute @($current.entries)
        if ($plan.removed.Count -gt 0) {
            Write-RunJsonAtomic -Path $path -InputObject ([ordered]@{ schema = 'ai-agents.codex-account-health.v1'; entries = @($plan.remaining.ToArray()) }) -Depth 8
        }
        return & $build 'ok' $plan
    }
    finally {
        $lock.Stream.Dispose()
    }
}

function Get-RunAccountCandidate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Profile,

        [Parameter(Mandatory)]
        [string]$MachineConfigPath,

        # 檔位的備援 model（依序），取自登錄表 profileSettings.fallbackModels。
        [AllowEmptyCollection()]
        [string[]]$FallbackModel = @(),

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    # 依登記順序逐帳號檢查登入檔、檔位設定檔與健康狀態。帳號的可用 model 為「檔位設定檔的主要 model、備援 model」依序扣掉
    # 被記為不支援者，候選的 models 為這份清單，model 為其第一項；清單為空才略過該帳號（ModelNotSupportedRecorded）。
    # 帳號有未過期的 usage-limit 記錄時不論檔位與 model 都略過（UsageLimitRecorded），也不進入下列覆寫。
    # 所有可用帳號都被記為不支援（ModelNotSupportedRecorded）時，取記錄時間最早者以主要 model 實際嘗試一次。
    $candidates = New-Object 'System.Collections.Generic.List[object]'
    $skipped = New-Object 'System.Collections.Generic.List[object]'
    $recordedHealth = New-Object 'System.Collections.Generic.List[object]'
    $timeText = {
        param($Value)
        $time = ConvertTo-RunHealthTime -Value $Value
        if ($null -eq $time) { return [string]$Value }
        return $time.UtcDateTime.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    }
    $healthEntries = @((Read-RunAccountHealth -MachineConfigPath $MachineConfigPath -NowUtc $NowUtc).entries)
    foreach ($account in @(Read-RunAccount -MachineConfigPath $MachineConfigPath)) {
        $login = Test-RunAccountLoggedIn -AccountHome $account.codex_home
        $skipReason = $null
        $skipDetail = $null
        $recordedAt = $null
        $model = $null
        $usableModels = @()
        if (-not [bool]$login.logged_in) {
            $skipReason = [string]$login.reason_code
        }
        elseif (-not [IO.File]::Exists((Join-Path $account.codex_home ($Profile + '.config.toml')))) {
            $skipReason = 'ProfileConfigMissing'
        }
        else {
            $model = Get-RunProfileModel -CodexHome $account.codex_home -Profile $Profile
            $modelChain = Get-CodexModelChain -PrimaryModel $model -FallbackModel $FallbackModel
            $verdict = Get-CodexHealthVerdict -Entry $healthEntries -AccountName $account.name -CodexHome $account.codex_home -Profile $Profile -ModelChain $modelChain
            if ([bool]$verdict.blocked) {
                $recordedAt = $verdict.recorded_at_utc
                $details = New-Object 'System.Collections.Generic.List[string]'
                if ($verdict.kind -ceq 'usage-limit') {
                    $skipReason = 'UsageLimitRecorded'
                    $usageEntry = @($verdict.entries | Where-Object { [string]$_.reason_code -ceq 'usage-limit' })[0]
                    $details.Add('額度用完，' + (& $timeText $usageEntry.recorded_at_utc) + ' 記錄，' + (& $timeText $usageEntry.expires_at_utc) + ' 前略過')
                }
                else {
                    $skipReason = 'ModelNotSupportedRecorded'
                    foreach ($blocking in @($verdict.entries)) {
                        $recordedModel = if ($null -ne $blocking.PSObject.Properties['model']) { [string]$blocking.model } else { '' }
                        if ([string]::IsNullOrWhiteSpace($recordedModel)) { $recordedModel = '(未記錄)' }
                        $details.Add('model ' + $recordedModel + ' 於 ' + (& $timeText $blocking.recorded_at_utc) + ' 被服務端拒絕，' + (& $timeText $blocking.expires_at_utc) + ' 前略過')
                    }
                }
                $skipDetail = $details -join '；'
            }
            else {
                $usableModels = @($verdict.usable_models)
            }
        }
        if ($null -eq $skipReason) {
            $candidates.Add([pscustomobject]@{ name = $account.name; codex_home = $account.codex_home; model = $usableModels[0]; models = @($usableModels); primary_model = $model; health_override = $false })
            continue
        }
        $item = [pscustomobject]@{
            name = $account.name
            codex_home = $account.codex_home
            reason_code = $skipReason
            login_file_path = $login.login_file_path
            login_file_length = $login.login_file_length
            detail = $skipDetail
        }
        $skipped.Add($item)
        if ($skipReason -ceq 'ModelNotSupportedRecorded') {
            $recordedHealth.Add([pscustomobject]@{ item = $item; recorded_at = $recordedAt; order = $recordedHealth.Count; model = $model })
        }
    }
    if ($candidates.Count -eq 0 -and $recordedHealth.Count -gt 0) {
        $oldest = @($recordedHealth.ToArray() | Sort-Object -Property @{ Expression = { if ($null -eq $_.recorded_at) { [DateTimeOffset]::MinValue } else { $_.recorded_at } } }, @{ Expression = { $_.order } })[0]
        $null = $skipped.Remove($oldest.item)
        $candidates.Add([pscustomobject]@{ name = $oldest.item.name; codex_home = $oldest.item.codex_home; model = $oldest.model; models = @($oldest.model); primary_model = $oldest.model; health_override = $true })
    }
    return [pscustomobject]@{ candidates = @($candidates.ToArray()); skipped = @($skipped.ToArray()) }
}

function Get-RunReloginCommand {
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$CodexHome
    )

    # PowerShell 版重新登入命令。路徑含單引號時以兩個單引號跳脫；非絕對路徑不輸出命令。
    if ([string]::IsNullOrWhiteSpace($CodexHome) -or -not [IO.Path]::IsPathFullyQualified($CodexHome)) { return $null }
    return ('$env:CODEX_HOME=''' + $CodexHome.Replace("'", "''") + '''; codex login')
}

function Format-RunAccountSkippedSummary {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Skipped = @()
    )

    # 各帳號略過原因與需要重新登入者的命令，供 CodexAccountsAllUnavailable 的訊息使用。
    if (@($Skipped).Count -eq 0) { return '無已登記帳號' }
    $parts = foreach ($item in $Skipped) {
        $text = [string]$item.name + ':' + [string]$item.reason_code
        if (-not [string]::IsNullOrWhiteSpace([string]$item.detail)) { $text += ':' + [string]$item.detail }
        if ($item.reason_code -ceq 'LoginFileMissing' -or $item.reason_code -ceq 'LoginFileEmpty') {
            $text += '；重新登入：' + (Get-RunReloginCommand -CodexHome ([string]$item.codex_home))
        }
        $text
    }
    return ($parts -join '; ')
}
