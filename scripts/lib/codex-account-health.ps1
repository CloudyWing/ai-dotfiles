#Requires -Version 7.0
# Codex 帳號健康狀態的唯讀判定。解析主 checkout 的 machine.json 路徑、讀取登記帳號、讀取健康狀態檔與檔位設定檔的主要 model，
# 並判定「某檔位在某帳號上是否可用」。選派入口（Select-DispatchExecutor.ps1）與派工入口（codex-run\40-accounts.ps1）共用本檔，
# 兩者不各自實作到期比較與鍵比對。
# 本檔只定義函式，載入時不設定任何變數，函式不依賴呼叫端的變數，也不載入其他檔案，也不依賴 run-common 或 codex-run 的任何函式。
# 與選派入口相同，只讀檔，不寫檔、不呼叫網路、不讀取環境變數、不啟動外部行程
# （Test-SelectDispatchExecutor.ps1 的 S03、S06 與 Test-CodexRunHealth.ps1 同時檢查本檔）。健康狀態檔的寫入只在 codex-run\40-accounts.ps1。

function Get-CodexHealthFilePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$MachineConfigPath
    )

    # 先把相對路徑（含裸檔名）解析成完整路徑再取同目錄，裸檔名的 Split-Path -Parent 為空字串會使 Join-Path 失敗。
    # 路徑含不合法字元而無法解析時丟例外，由 Get-CodexHealthContext 降級處理。
    $fullPath = [IO.Path]::GetFullPath($MachineConfigPath)
    return Join-Path ([IO.Path]::GetDirectoryName($fullPath)) 'codex-account-health.json'
}

function Resolve-CodexMainMachineConfigPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$StartDirectory
    )

    # 以純檔案讀取解出主 checkout 的 .local\machine.json，不啟動 git。自 StartDirectory 往上（最多 8 層）找最近含 .git 的目錄：
    # .git 為目錄時它就是共同目錄；為檔案時讀首行 gitdir: <路徑>，再讀該 gitdir 內 commondir 檔得到共同目錄。
    # 共同目錄名稱須為 .git，其父目錄為主 checkout。任何讀取失敗、缺 commondir 或名稱不符一律回傳 $null，從不丟例外。
    try {
        $directory = [IO.Path]::GetFullPath($StartDirectory).TrimEnd('\', '/')
        $marker = $null
        for ($depth = 0; $depth -lt 8 -and -not [string]::IsNullOrEmpty($directory); $depth++) {
            $candidate = Join-Path $directory '.git'
            if ([IO.Directory]::Exists($candidate) -or [IO.File]::Exists($candidate)) { $marker = $candidate; break }
            $parent = [IO.Path]::GetDirectoryName($directory)
            if ([string]::IsNullOrEmpty($parent)) { break }
            $directory = $parent.TrimEnd('\', '/')
        }
        if ($null -eq $marker) { return $null }
        if ([IO.Directory]::Exists($marker)) {
            $common = $marker
        }
        else {
            $firstLine = ([regex]::Split([IO.File]::ReadAllText($marker), '\r?\n'))[0]
            $pointer = [regex]::Match($firstLine, '^\s*gitdir:\s*(?<path>.+?)\s*$')
            if (-not $pointer.Success) { return $null }
            $gitDirectory = $pointer.Groups['path'].Value
            if (-not [IO.Path]::IsPathRooted($gitDirectory)) { $gitDirectory = Join-Path (Split-Path -Parent $marker) $gitDirectory }
            $gitDirectory = [IO.Path]::GetFullPath($gitDirectory).TrimEnd('\', '/')
            $commonFile = Join-Path $gitDirectory 'commondir'
            if (-not [IO.File]::Exists($commonFile)) { return $null }
            $common = ([IO.File]::ReadAllText($commonFile)).Trim()
            if ([string]::IsNullOrWhiteSpace($common)) { return $null }
            if (-not [IO.Path]::IsPathRooted($common)) { $common = Join-Path $gitDirectory $common }
        }
        $common = [IO.Path]::GetFullPath($common).TrimEnd('\', '/')
        if ([IO.Path]::GetFileName($common) -cne '.git') { return $null }
        return Join-Path (Split-Path -Parent $common) '.local\machine.json'
    }
    catch { return $null }
}

function ConvertTo-CodexHealthTime {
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

function Read-CodexMachineAccount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$MachineConfigPath
    )

    # 回傳 machine.json 登記帳號的 { name; codex_home } 陣列。失敗時丟 System.Exception，Data['Code'] 為
    # CodexAccountsNotRegistered（檔案不存在或沒有任何帳號）或 CodexAccountConfigurationInvalid，訊息不含錯誤碼前綴。
    $fail = {
        param([string]$Code, [string]$Message)
        $exception = New-Object System.Exception -ArgumentList @($Message)
        $exception.Data['Code'] = $Code
        return $exception
    }
    if (-not [IO.File]::Exists($MachineConfigPath)) {
        throw (& $fail 'CodexAccountsNotRegistered' ('找不到帳號登記檔：' + $MachineConfigPath))
    }
    $accounts = New-Object 'System.Collections.Generic.List[object]'
    try {
        $machine = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($MachineConfigPath, (New-Object System.Text.UTF8Encoding -ArgumentList @($false))))
        $accountsProperty = if ($machine -is [pscustomobject]) { $machine.PSObject.Properties['codex_accounts'] } else { $null }
        if ($null -ne $accountsProperty) {
            if ([string]$machine.schema -cne 'ai-agents.machine.v1' -or $accountsProperty.Value -isnot [array]) {
                throw 'codex_accounts 必須是 ai-agents.machine.v1 的陣列。'
            }
            $names = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
            $homes = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
            foreach ($entry in $accountsProperty.Value) {
                if ($null -eq $entry -or $entry -isnot [pscustomobject] -or @($entry.PSObject.Properties).Count -ne 2 -or
                    $null -eq $entry.PSObject.Properties['name'] -or $null -eq $entry.PSObject.Properties['codex_home'] -or
                    $entry.name -isnot [string] -or $entry.name -cnotmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$' -or
                    $entry.codex_home -isnot [string] -or -not [IO.Path]::IsPathFullyQualified($entry.codex_home)) {
                    throw '帳號項目須只有合法名稱與絕對 codex_home。'
                }
                $homePath = [IO.Path]::GetFullPath($entry.codex_home).TrimEnd('\', '/')
                if (-not [IO.Directory]::Exists($homePath)) { throw ('帳號目錄不存在：' + $entry.name + '；' + $homePath) }
                if (-not $names.Add($entry.name) -or -not $homes.Add($homePath)) { throw ('帳號名稱或目錄重複：' + $entry.name + '；' + $homePath) }
                $accounts.Add([pscustomobject]@{ name = [string]$entry.name; codex_home = $homePath })
            }
        }
    }
    catch {
        throw (& $fail 'CodexAccountConfigurationInvalid' $_.Exception.Message)
    }
    if ($accounts.Count -eq 0) {
        throw (& $fail 'CodexAccountsNotRegistered' ($MachineConfigPath + ' 沒有登記任何 codex_accounts。'))
    }
    return @($accounts.ToArray())
}

function Get-CodexProfileTopModel {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$CodexHome,

        [Parameter(Mandatory)]
        [string]$Profile
    )

    # 取 <檔位>.config.toml 頂層（第一個 [ 之前）的 model 字串。找不到、無法解析、值衝突時回傳 $null。
    $configPath = Join-Path $CodexHome ($Profile + '.config.toml')
    if (-not [IO.File]::Exists($configPath)) { return $null }
    try {
        $content = (New-Object System.Text.UTF8Encoding -ArgumentList @($false, $true)).GetString([IO.File]::ReadAllBytes($configPath))
    }
    catch { return $null }
    $values = New-Object 'System.Collections.Generic.List[string]'
    $lineIndex = 0
    foreach ($line in ([regex]::Split($content, '\r?\n'))) {
        $current = $line
        if ($lineIndex -eq 0 -and $current.Length -gt 0 -and $current[0] -eq [char]0xFEFF) { $current = $current.Substring(1) }
        $lineIndex++
        if ($current -match '^\s*\[') { break }
        $match = [regex]::Match($current, '^\s*model\s*=\s*(?<value>.*?)(?:\s+#.*)?$')
        if (-not $match.Success) { continue }
        $raw = $match.Groups['value'].Value.Trim()
        if ($raw -match '^"(?<q>(?:[^"\\]|\\.)*)"$') { $values.Add($Matches['q'].Replace('\"', '"').Replace('\\', '\')) }
        elseif ($raw -match "^'(?<q>[^']*)'$") { $values.Add($Matches['q']) }
        else { return $null }
    }
    if ($values.Count -eq 0 -or [string]::IsNullOrWhiteSpace($values[0])) { return $null }
    foreach ($value in $values) { if ($value -cne $values[0]) { return $null } }
    return $values[0]
}

function Get-CodexModelChain {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$PrimaryModel,

        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]]$FallbackModel = @()
    )

    # 依序為「主要 model（可為 $null）、備援 model」，已出現的備援 model 與空白項不重複加入。以 , 回傳，單一元素的清單不會被展開。
    $chain = New-Object 'System.Collections.Generic.List[object]'
    $chain.Add($(if ([string]::IsNullOrWhiteSpace($PrimaryModel)) { $null } else { $PrimaryModel }))
    foreach ($fallback in @($FallbackModel)) {
        if (-not [string]::IsNullOrWhiteSpace($fallback) -and $chain -cnotcontains $fallback) { $chain.Add($fallback) }
    }
    return , $chain.ToArray()
}

function Read-CodexHealthState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$MachineConfigPath,

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    # 回傳 { path; entries; state_file_invalid; file_exists }。entries 只含 expires_at_utc 嚴格大於 NowUtc 的項目，
    # 到期時間剛好等於 NowUtc 視為已過期。檔案不存在時為空集合；無法解析、schema 不符或任一項目缺必要欄位時整份視為空集合並標示 state_file_invalid。
    $path = Get-CodexHealthFilePath -MachineConfigPath $MachineConfigPath
    $active = New-Object 'System.Collections.Generic.List[object]'
    $invalid = $false
    $exists = [IO.File]::Exists($path)
    if ($exists) {
        try {
            $document = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path, (New-Object System.Text.UTF8Encoding -ArgumentList @($false))))
            $entriesProperty = if ($document -is [pscustomobject]) { $document.PSObject.Properties['entries'] } else { $null }
            $schemaProperty = if ($document -is [pscustomobject]) { $document.PSObject.Properties['schema'] } else { $null }
            if ($null -eq $entriesProperty -or $null -eq $schemaProperty -or [string]$schemaProperty.Value -cne 'ai-agents.codex-account-health.v1') {
                throw 'schema 不符。'
            }
            foreach ($entry in @($entriesProperty.Value)) {
                $complete = $null -ne $entry -and $entry -is [pscustomobject]
                if ($complete) {
                    foreach ($name in @('account_name', 'codex_home', 'profile', 'reason_code', 'recorded_at_utc', 'expires_at_utc')) {
                        $field = $entry.PSObject.Properties[$name]
                        if ($null -eq $field -or [string]::IsNullOrWhiteSpace([string]$field.Value)) { $complete = $false }
                    }
                }
                if (-not $complete) { throw '項目缺必要欄位或不是物件。' }
                $expires = ConvertTo-CodexHealthTime -Value $entry.expires_at_utc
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

function Get-CodexHealthDisplayEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    # 面板顯示用，缺欄位的項目只略過該筆；派工判定一律用 Read-CodexHealthState，該函式遇到缺欄位的項目時整份視為無效。
    # 兩者的嚴格度刻意不同，不要合併成同一種。本函式不檢查 account_name、codex_home、profile、reason_code 與 recorded_at_utc，account_name 的空值過濾由呼叫端套用。
    # 回傳 { entry = 原始項目物件; expires_at = DateTimeOffset } 的陣列，只含 expires_at_utc 能解析且嚴格大於 NowUtc 的項目（剛好等於 NowUtc 視為已過期）。
    # 檔案不存在、或沒有 entries 屬性時為空陣列；檔案無法解析或 schema 不符時擲出例外，由呼叫端轉成警告。
    $Path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if (-not [IO.File]::Exists($Path)) { return @() }
    $document = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path, (New-Object System.Text.UTF8Encoding -ArgumentList @($false))))
    $schemaProperty = if ($document -is [pscustomobject]) { $document.PSObject.Properties['schema'] } else { $null }
    if ($null -eq $schemaProperty -or [string]$schemaProperty.Value -cne 'ai-agents.codex-account-health.v1') { throw 'schema 不符' }
    $entriesProperty = $document.PSObject.Properties['entries']
    $result = New-Object 'System.Collections.Generic.List[object]'
    if ($null -eq $entriesProperty) { return $result.ToArray() }
    foreach ($entry in @($entriesProperty.Value)) {
        if ($entry -isnot [pscustomobject]) { continue }
        $expiresProperty = $entry.PSObject.Properties['expires_at_utc']
        $expires = if ($null -eq $expiresProperty) { $null } else { ConvertTo-CodexHealthTime -Value $expiresProperty.Value }
        if ($null -eq $expires -or $expires -le $NowUtc) { continue }
        $result.Add([pscustomobject]@{ entry = $entry; expires_at = $expires })
    }
    return $result.ToArray()
}

function Test-CodexHealthKeyMatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Entry,

        [Parameter(Mandatory)]
        [string]$ReasonCode,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$AccountName,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$CodexHome,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$Profile,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$Model
    )

    # 判斷 Entry 是否與查詢占用同一個鍵。ReasonCode 為 usage-limit 時 Entry 的 reason_code 也須為 usage-limit，只比對帳號與 codex_home（帳號層級）。
    # 其餘 ReasonCode 時 Entry 的 reason_code 須不是 usage-limit，比對帳號、codex_home、檔位與 model，任一邊沒有記錄 model 時視為相符。
    $read = {
        param($Object, [string]$Name)
        $property = $Object.PSObject.Properties[$Name]
        if ($null -eq $property) { return '' }
        return [string]$property.Value
    }
    $entryUsage = ((& $read $Entry 'reason_code') -ceq 'usage-limit')
    if (($ReasonCode -ceq 'usage-limit') -ne $entryUsage) { return $false }
    $homeText = if ([string]::IsNullOrWhiteSpace($CodexHome)) { '' } else { $CodexHome.TrimEnd('\', '/') }
    $entryHome = (& $read $Entry 'codex_home').TrimEnd('\', '/')
    if (-not [string]::Equals((& $read $Entry 'account_name'), [string]$AccountName, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    if (-not [string]::Equals($entryHome, $homeText, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    if ($entryUsage) { return $true }
    if (-not [string]::Equals((& $read $Entry 'profile'), [string]$Profile, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    $entryModel = & $read $Entry 'model'
    if ([string]::IsNullOrWhiteSpace($entryModel) -or [string]::IsNullOrWhiteSpace($Model)) { return $true }
    return [string]::Equals($entryModel, $Model, [StringComparison]::OrdinalIgnoreCase)
}

function Get-CodexHealthVerdict {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$Entry,

        [Parameter(Mandatory)]
        [string]$AccountName,

        [Parameter(Mandatory)]
        [string]$CodexHome,

        [Parameter(Mandatory)]
        [string]$Profile,

        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$ModelChain
    )

    # 回傳 { blocked; kind; usable_models; until_utc; recorded_at_utc; entries }，Entry 為 Read-CodexHealthState 回傳的有效項目。
    # 1. 有符合 usage-limit 鍵的項目時整個帳號被擋（不論檔位與 model），usable_models 為空集合。
    # 2. 否則逐一檢查 ModelChain 的每個 model，符合 model-not-supported 鍵者被擋；usable_models 為未被擋者並保持順序，空集合時整個帳號被擋。
    # 3. 兩種記錄同時存在時 kind 為 usage-limit。reason_code 不是 usage-limit 的項目一律視為 model-not-supported。
    # until_utc 為帳號重新成為候選的最早時間：只有 usage-limit 時為該項目的到期時間；只有 model-not-supported 時為各被擋 model 恢復時間中最早者；
    # 兩者都全擋時為兩個時間中較晚者。recorded_at_utc 為造成阻擋的項目中最早的記錄時間。blocked 為 $false 時兩者皆為 $null。
    # entries 為造成阻擋的項目（usage-limit 項目在前，其後為各被擋 model 的第一個符合項目，同一項目不重複）。
    $read = {
        param($Object, [string]$Name)
        $property = $Object.PSObject.Properties[$Name]
        if ($null -eq $property) { return $null }
        return $property.Value
    }
    $chain = @($ModelChain)
    if ($chain.Count -eq 0) { $chain = @($null) }
    $items = @($Entry | Where-Object { $null -ne $_ })

    $usageMatches = @($items | Where-Object { Test-CodexHealthKeyMatch -Entry $_ -ReasonCode 'usage-limit' -AccountName $AccountName -CodexHome $CodexHome -Profile $Profile -Model $null })
    $usableModels = New-Object 'System.Collections.Generic.List[object]'
    $blockedEntries = New-Object 'System.Collections.Generic.List[object]'
    $modelUntil = New-Object 'System.Collections.Generic.List[DateTimeOffset]'
    foreach ($chainModel in $chain) {
        $modelMatches = @($items | Where-Object { Test-CodexHealthKeyMatch -Entry $_ -ReasonCode 'model-not-supported' -AccountName $AccountName -CodexHome $CodexHome -Profile $Profile -Model $chainModel })
        if ($modelMatches.Count -eq 0) { $usableModels.Add($chainModel); continue }
        if (-not $blockedEntries.Contains($modelMatches[0])) { $blockedEntries.Add($modelMatches[0]) }
        # 同一個 model 有多筆符合項目時，要全部到期才恢復。
        $latest = $null
        foreach ($match in $modelMatches) {
            $expires = ConvertTo-CodexHealthTime -Value (& $read $match 'expires_at_utc')
            if ($null -ne $expires -and ($null -eq $latest -or $expires -gt $latest)) { $latest = $expires }
        }
        if ($null -ne $latest) { $modelUntil.Add($latest) }
    }
    $modelBlocked = ($usableModels.Count -eq 0)
    $usageBlocked = ($usageMatches.Count -gt 0)
    if (-not $usageBlocked -and -not $modelBlocked) {
        return [pscustomobject]@{ blocked = $false; kind = $null; usable_models = @($usableModels.ToArray()); until_utc = $null; recorded_at_utc = $null; entries = @() }
    }

    $untilCandidates = New-Object 'System.Collections.Generic.List[DateTimeOffset]'
    $recorded = New-Object 'System.Collections.Generic.List[DateTimeOffset]'
    $causes = New-Object 'System.Collections.Generic.List[object]'
    $usageUntil = $null
    foreach ($match in $usageMatches) {
        $causes.Add($match)
        $expires = ConvertTo-CodexHealthTime -Value (& $read $match 'expires_at_utc')
        if ($null -ne $expires -and ($null -eq $usageUntil -or $expires -gt $usageUntil)) { $usageUntil = $expires }
        $recordedAt = ConvertTo-CodexHealthTime -Value (& $read $match 'recorded_at_utc')
        if ($null -ne $recordedAt) { $recorded.Add($recordedAt) }
    }
    $modelUntilMin = $null
    if ($modelBlocked) {
        foreach ($match in $blockedEntries) {
            if (-not $causes.Contains($match)) { $causes.Add($match) }
            $recordedAt = ConvertTo-CodexHealthTime -Value (& $read $match 'recorded_at_utc')
            if ($null -ne $recordedAt) { $recorded.Add($recordedAt) }
        }
        foreach ($time in $modelUntil) { if ($null -eq $modelUntilMin -or $time -lt $modelUntilMin) { $modelUntilMin = $time } }
    }
    if ($null -ne $usageUntil) { $untilCandidates.Add($usageUntil) }
    if ($null -ne $modelUntilMin) { $untilCandidates.Add($modelUntilMin) }
    $until = $null
    if ($usageBlocked -and $modelBlocked) {
        foreach ($time in $untilCandidates) { if ($null -eq $until -or $time -gt $until) { $until = $time } }
    }
    else {
        foreach ($time in $untilCandidates) { if ($null -eq $until -or $time -lt $until) { $until = $time } }
    }
    $earliestRecorded = $null
    foreach ($time in $recorded) { if ($null -eq $earliestRecorded -or $time -lt $earliestRecorded) { $earliestRecorded = $time } }
    return [pscustomobject]@{
        blocked = $true
        kind = $(if ($usageBlocked) { 'usage-limit' } else { 'model-not-supported' })
        usable_models = @()
        until_utc = $until
        recorded_at_utc = $earliestRecorded
        entries = @($causes.ToArray())
    }
}

function Get-CodexExecutorHealthBlock {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$Account,

        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$Entry,

        [Parameter(Mandatory)]
        [string]$Profile,

        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]]$FallbackModel = @()
    )

    # 選派入口使用。逐登記帳號取檔位設定檔的主要 model、組成 model 清單並判定，登記帳號全部被擋才回傳 blocked 為 $true。
    # kinds 為被擋帳號的 kind 聯集（已排序），until_utc 為各被擋帳號 until_utc 的最小值。Account 為空集合時 blocked 為 $false。
    $accounts = @($Account | Where-Object { $null -ne $_ })
    $none = [pscustomobject]@{ blocked = $false; kinds = @(); until_utc = $null }
    if ($accounts.Count -eq 0) { return $none }
    $kinds = New-Object 'System.Collections.Generic.SortedSet[string]' -ArgumentList @([StringComparer]::Ordinal)
    $until = $null
    foreach ($item in $accounts) {
        $primary = Get-CodexProfileTopModel -CodexHome ([string]$item.codex_home) -Profile $Profile
        $chain = Get-CodexModelChain -PrimaryModel $primary -FallbackModel $FallbackModel
        $verdict = Get-CodexHealthVerdict -Entry $Entry -AccountName ([string]$item.name) -CodexHome ([string]$item.codex_home) -Profile $Profile -ModelChain $chain
        if (-not [bool]$verdict.blocked) { return $none }
        $null = $kinds.Add([string]$verdict.kind)
        if ($null -ne $verdict.until_utc -and ($null -eq $until -or $verdict.until_utc -lt $until)) { $until = $verdict.until_utc }
    }
    return [pscustomobject]@{ blocked = $true; kinds = [string[]]@($kinds); until_utc = $until }
}

function Get-CodexHealthContext {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$MachineConfigPath,

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    # 回傳 { state; path; accounts; entries }。state 為 ok（健康狀態檔有效）、absent（檔案不存在）、invalid（無法解析或缺欄位）、
    # machine-unreadable（machine.json 不存在、無法解析或沒有帳號）。machine-unreadable 與 invalid 時 entries 為空集合。從不丟例外。
    # 路徑無法解析（如含不合法字元，或指向檔案系統根目錄）時同樣降級為 machine-unreadable，path 為 $null。
    try { $path = Get-CodexHealthFilePath -MachineConfigPath $MachineConfigPath }
    catch { return [pscustomobject]@{ state = 'machine-unreadable'; path = $null; accounts = @(); entries = @() } }
    try { $accounts = @(Read-CodexMachineAccount -MachineConfigPath $MachineConfigPath) }
    catch { return [pscustomobject]@{ state = 'machine-unreadable'; path = $path; accounts = @(); entries = @() } }
    $health = Read-CodexHealthState -MachineConfigPath $MachineConfigPath -NowUtc $NowUtc
    $state = if ([bool]$health.state_file_invalid) { 'invalid' } elseif (-not [bool]$health.file_exists) { 'absent' } else { 'ok' }
    return [pscustomobject]@{ state = $state; path = $path; accounts = $accounts; entries = @($health.entries) }
}
