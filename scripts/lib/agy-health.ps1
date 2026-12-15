#Requires -Version 7.0
# agy 健康記錄的唯讀判定。讀取 machine.json 同目錄的 agy-health.json，判定「某 antigravity 執行者目前是否被擋」。
# 選派入口（Select-DispatchExecutor.ps1）與派工入口（agy-run\40-health.ps1）共用本檔，兩者不各自實作到期比較與鍵比對。
# 本檔只定義函式，載入時不設定任何變數，函式不依賴呼叫端的變數，不載入其他檔案（與 codex-account-health.ps1 互不載入），也不依賴 run-common 或 codex-run 的任何函式。
# 與選派入口相同，只讀檔，不寫檔、不呼叫網路、不讀取環境變數、不啟動外部行程（Test-SelectDispatchExecutor.ps1 的 S03、S06 同時檢查本檔）。
# 健康記錄的寫入只在 agy-run\40-health.ps1。
# 記錄規則：usage-limit 有效時擋下全部 antigravity 執行者（單一登入，沒有帳號概念）；model-not-supported 有效時擋下 model 相同的執行者。

function Get-AgyHealthFilePath {
    [CmdletBinding()]
    param(
        # machine.json 所在目錄。
        [Parameter(Mandatory)]
        [string]$HealthDirectory
    )

    # 先解析成完整路徑，路徑含不合法字元而無法解析時丟例外，由 Get-AgyHealthContext 降級處理。
    return Join-Path ([IO.Path]::GetFullPath($HealthDirectory)) 'agy-health.json'
}

function ConvertTo-AgyHealthTime {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value) { return $null }
    if ($Value -is [DateTimeOffset]) { return [DateTimeOffset]$Value }
    if ($Value -is [DateTime]) { return [DateTimeOffset]::new(([DateTime]$Value).ToUniversalTime()) }
    $parsed = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) { return $parsed }
    return $null
}

function Read-AgyHealthState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$HealthDirectory,

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    # 回傳 { path; entries; state_file_invalid; file_exists }。entries 只含 expires_at_utc 嚴格大於 NowUtc 的項目，到期時間剛好等於 NowUtc 視為已過期。
    # 檔案不存在時為空集合；無法解析、schema 不符、reason_code 不是 usage-limit 或 model-not-supported，或任一項目缺必要欄位時整份視為空集合並標示 state_file_invalid。
    $path = Get-AgyHealthFilePath -HealthDirectory $HealthDirectory
    $active = New-Object 'System.Collections.Generic.List[object]'
    $invalid = $false
    $exists = [IO.File]::Exists($path)
    if ($exists) {
        try {
            $document = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path, (New-Object System.Text.UTF8Encoding -ArgumentList @($false))))
            $entriesProperty = if ($document -is [pscustomobject]) { $document.PSObject.Properties['entries'] } else { $null }
            $schemaProperty = if ($document -is [pscustomobject]) { $document.PSObject.Properties['schema'] } else { $null }
            if ($null -eq $entriesProperty -or $null -eq $schemaProperty -or [string]$schemaProperty.Value -cne 'ai-agents.agy-health.v1') {
                throw 'schema 不符。'
            }
            foreach ($entry in @($entriesProperty.Value)) {
                $complete = $null -ne $entry -and $entry -is [pscustomobject]
                if ($complete) {
                    foreach ($name in @('reason_code', 'executor_id', 'recorded_at_utc', 'expires_at_utc')) {
                        $field = $entry.PSObject.Properties[$name]
                        if ($null -eq $field -or [string]::IsNullOrWhiteSpace([string]$field.Value)) { $complete = $false }
                    }
                    if ($complete -and @('usage-limit', 'model-not-supported') -cnotcontains [string]$entry.reason_code) { $complete = $false }
                }
                if (-not $complete) { throw '項目缺必要欄位或不是物件。' }
                $expires = ConvertTo-AgyHealthTime -Value $entry.expires_at_utc
                if ($null -ne $expires -and $expires -gt $NowUtc) { $active.Add($entry) }
            }
        }
        catch {
            $invalid = $true
            $active.Clear()
        }
    }
    return [pscustomobject]@{ path = $path; entries = @($active.ToArray()); state_file_invalid = $invalid; file_exists = $exists }
}

function Get-AgyHealthContext {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$HealthDirectory,

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    # 回傳 { state; path; entries }。state 為 ok（健康記錄檔有效）、absent（檔案不存在）、invalid（無法解析或缺欄位）、
    # unresolved（目錄無法解析）。unresolved 與 invalid 時 entries 為空集合。從不丟例外。
    try { $path = Get-AgyHealthFilePath -HealthDirectory $HealthDirectory }
    catch { return [pscustomobject]@{ state = 'unresolved'; path = $null; entries = @() } }
    $health = Read-AgyHealthState -HealthDirectory $HealthDirectory -NowUtc $NowUtc
    $state = if ([bool]$health.state_file_invalid) { 'invalid' } elseif (-not [bool]$health.file_exists) { 'absent' } else { 'ok' }
    return [pscustomobject]@{ state = $state; path = $path; entries = @($health.entries) }
}

function Get-AgyExecutorHealthBlock {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$Entry,

        # 被判定的執行者 model（登錄表的基底名稱）。
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Model
    )

    # 回傳 { blocked; kinds; until_utc }。usage-limit 項目一律擋下；model-not-supported 項目在項目的 model 與 Model 相同（不分大小寫），
    # 或任一邊沒有記錄 model 時擋下。kinds 為造成阻擋的 reason_code 聯集（已排序），until_utc 為所有造成阻擋的項目到期時間中最晚者（全部到期才恢復）。
    $kinds = New-Object 'System.Collections.Generic.SortedSet[string]' -ArgumentList @([StringComparer]::Ordinal)
    $until = $null
    foreach ($item in @($Entry | Where-Object { $null -ne $_ })) {
        $reason = [string]$item.reason_code
        $applies = ($reason -ceq 'usage-limit')
        if (-not $applies -and $reason -ceq 'model-not-supported') {
            $modelProperty = $item.PSObject.Properties['model']
            $entryModel = if ($null -eq $modelProperty) { '' } else { [string]$modelProperty.Value }
            $applies = [string]::IsNullOrWhiteSpace($entryModel) -or [string]::IsNullOrWhiteSpace($Model) -or [string]::Equals($entryModel, $Model, [StringComparison]::OrdinalIgnoreCase)
        }
        if (-not $applies) { continue }
        $null = $kinds.Add($reason)
        $expires = ConvertTo-AgyHealthTime -Value $item.expires_at_utc
        if ($null -ne $expires -and ($null -eq $until -or $expires -gt $until)) { $until = $expires }
    }
    return [pscustomobject]@{ blocked = ($kinds.Count -gt 0); kinds = [string[]]@($kinds); until_utc = $until }
}
