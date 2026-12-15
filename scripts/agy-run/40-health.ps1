#Requires -Version 7.0
# agy 健康記錄的寫入與清除，是 agy-health.json 唯一的寫入點。依賴 run-common\00-common.ps1（Enter-RunFileLock、Write-RunJsonAtomic）
# 與 lib\agy-health.ps1（讀取與判定，由入口一併載入）。檔案位於 machine.json 同目錄，鎖檔為同目錄的 agy-health.lock。

function Register-AgyHealth {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$HealthDirectory,

        [Parameter(Mandatory)]
        [string]$ExecutorId,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$Model,

        [Parameter(Mandatory)]
        [ValidateSet('usage-limit', 'model-not-supported')]
        [string]$ReasonCode,

        [AllowNull()]
        [object]$Evidence = $null,

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,

        # 到期時間。未提供時 usage-limit 為記錄時間加 1 小時，model-not-supported 為記錄時間加 24 小時。
        [DateTimeOffset]$ExpiresAtUtc,

        # usage-limit 的到期依據：reset-time（取自拒絕訊息的重設時間）或 default。model-not-supported 固定為 default。
        [ValidateSet('reset-time', 'default')]
        [string]$ExpiresBasis = 'default'
    )

    # 鎖內讀寫。無法解析的既有檔先改名為 agy-health.invalid-<yyyyMMddHHmmss>.json 保留再寫新檔。
    # 同鍵項目取代：usage-limit 取代既有的 usage-limit（單一鍵），model-not-supported 取代 model 相同的 model-not-supported。原子寫入。
    $path = Get-AgyHealthFilePath -HealthDirectory $HealthDirectory
    $lock = Enter-RunFileLock -Path (Join-Path (Split-Path -Parent $path) 'agy-health.lock')
    try {
        $kept = New-Object 'System.Collections.Generic.List[object]'
        if ([IO.File]::Exists($path)) {
            $current = Read-AgyHealthState -HealthDirectory $HealthDirectory -NowUtc $NowUtc
            if ([bool]$current.state_file_invalid) {
                $invalidPath = Join-Path (Split-Path -Parent $path) ('agy-health.invalid-' + $NowUtc.UtcDateTime.ToString('yyyyMMddHHmmss', [Globalization.CultureInfo]::InvariantCulture) + '.json')
                [IO.File]::Move($path, $invalidPath, $true)
            }
            else {
                foreach ($existing in @($current.entries)) {
                    $sameKey = if ($ReasonCode -ceq 'usage-limit') { [string]$existing.reason_code -ceq 'usage-limit' }
                    else { [string]$existing.reason_code -ceq 'model-not-supported' -and [string]::Equals([string]$existing.model, [string]$Model, [StringComparison]::OrdinalIgnoreCase) }
                    if (-not $sameKey) { $kept.Add($existing) }
                }
            }
        }
        $recorded = $NowUtc.ToUniversalTime()
        $expires = if ($PSBoundParameters.ContainsKey('ExpiresAtUtc')) { $ExpiresAtUtc.ToUniversalTime() } elseif ($ReasonCode -ceq 'usage-limit') { $recorded.AddHours(1) } else { $recorded.AddHours(24) }
        $entry = [ordered]@{
            reason_code = $ReasonCode
            executor_id = $ExecutorId
            model = $(if ([string]::IsNullOrWhiteSpace($Model)) { $null } else { $Model })
            recorded_at_utc = $recorded.UtcDateTime.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
            expires_at_utc = $expires.UtcDateTime.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
            expires_basis = $(if ($ReasonCode -ceq 'usage-limit') { $ExpiresBasis } else { 'default' })
            evidence = $Evidence
        }
        $kept.Add([pscustomobject]$entry)
        Write-RunJsonAtomic -Path $path -InputObject ([ordered]@{ schema = 'ai-agents.agy-health.v1'; entries = @($kept.ToArray()) }) -Depth 8
        return [pscustomobject]$entry
    }
    finally {
        $lock.Dispose()
    }
}

function Clear-AgyHealthEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$HealthDirectory,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$Model,

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    # 派遣成功時移除同鍵項目：usage-limit 項目與 model 相同的 model-not-supported 項目。檔案不存在、內容無效或沒有符合項目時不寫檔，回傳 $false。
    $path = Get-AgyHealthFilePath -HealthDirectory $HealthDirectory
    if (-not [IO.File]::Exists($path)) { return $false }
    $isTarget = {
        param($Item)
        [string]$Item.reason_code -ceq 'usage-limit' -or
        ([string]$Item.reason_code -ceq 'model-not-supported' -and ([string]::IsNullOrWhiteSpace([string]$Item.model) -or [string]::IsNullOrWhiteSpace($Model) -or [string]::Equals([string]$Item.model, $Model, [StringComparison]::OrdinalIgnoreCase)))
    }
    $peek = Read-AgyHealthState -HealthDirectory $HealthDirectory -NowUtc $NowUtc
    if ([bool]$peek.state_file_invalid -or @($peek.entries | Where-Object { & $isTarget $_ }).Count -eq 0) { return $false }
    $lock = Enter-RunFileLock -Path (Join-Path (Split-Path -Parent $path) 'agy-health.lock')
    try {
        $current = Read-AgyHealthState -HealthDirectory $HealthDirectory -NowUtc $NowUtc
        if ([bool]$current.state_file_invalid) { return $false }
        $remaining = @($current.entries | Where-Object { -not (& $isTarget $_) })
        Write-RunJsonAtomic -Path $path -InputObject ([ordered]@{ schema = 'ai-agents.agy-health.v1'; entries = @($remaining) }) -Depth 8
        return $true
    }
    finally {
        $lock.Dispose()
    }
}

function Clear-AgyHealthEntries {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$HealthDirectory,

        # 只清除這些執行者 id 記錄的有效項目；省略時清除全部。
        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]]$ExecutorId,

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,

        # 只計算將移除的項目，不寫檔。
        [switch]$DryRun
    )

    # 手動清除（Clear-AgyHealth.ps1 使用）。回傳 { path; state; removed; remaining }：state 為 ok、absent 或 invalid；
    # removed 與 remaining 的項目為 { executor_id; model; reason_code; expires_at_utc }。狀態檔不存在、內容無效或沒有符合的有效項目時不寫檔。
    # 有符合時在鎖內讀後以原子寫入重寫，寫入內容只含剩餘的有效項目。
    $path = Get-AgyHealthFilePath -HealthDirectory $HealthDirectory
    $ids = @($ExecutorId | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $summarize = {
        param($Item)
        $expires = ConvertTo-AgyHealthTime -Value $Item.expires_at_utc
        [ordered]@{
            executor_id = [string]$Item.executor_id
            model = $(if ($null -ne $Item.PSObject.Properties['model'] -and -not [string]::IsNullOrWhiteSpace([string]$Item.model)) { [string]$Item.model } else { $null })
            reason_code = [string]$Item.reason_code
            expires_at_utc = $(if ($null -ne $expires) { $expires.UtcDateTime.ToString('o', [Globalization.CultureInfo]::InvariantCulture) } else { $null })
        }
    }
    $isTarget = {
        param($Item)
        $ids.Count -eq 0 -or $ids -ccontains [string]$Item.executor_id
    }
    $read = Read-AgyHealthState -HealthDirectory $HealthDirectory -NowUtc $NowUtc
    if (-not [bool]$read.file_exists) { return [ordered]@{ path = $path; state = 'absent'; removed = @(); remaining = @() } }
    if ([bool]$read.state_file_invalid) { return [ordered]@{ path = $path; state = 'invalid'; removed = @(); remaining = @() } }
    $targets = @($read.entries | Where-Object { & $isTarget $_ })
    if ($targets.Count -eq 0 -or $DryRun) {
        return [ordered]@{ path = $path; state = 'ok'; removed = @($targets | ForEach-Object { & $summarize $_ }); remaining = @($read.entries | Where-Object { -not (& $isTarget $_) } | ForEach-Object { & $summarize $_ }) }
    }
    $lock = Enter-RunFileLock -Path (Join-Path (Split-Path -Parent $path) 'agy-health.lock')
    try {
        $current = Read-AgyHealthState -HealthDirectory $HealthDirectory -NowUtc $NowUtc
        if ([bool]$current.state_file_invalid) { return [ordered]@{ path = $path; state = 'invalid'; removed = @(); remaining = @() } }
        $removed = @($current.entries | Where-Object { & $isTarget $_ })
        $remaining = @($current.entries | Where-Object { -not (& $isTarget $_) })
        Write-RunJsonAtomic -Path $path -InputObject ([ordered]@{ schema = 'ai-agents.agy-health.v1'; entries = @($remaining) }) -Depth 8
        return [ordered]@{ path = $path; state = 'ok'; removed = @($removed | ForEach-Object { & $summarize $_ }); remaining = @($remaining | ForEach-Object { & $summarize $_ }) }
    }
    finally {
        $lock.Dispose()
    }
}
