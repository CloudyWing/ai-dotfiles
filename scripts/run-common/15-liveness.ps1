#Requires -Version 7.0
# 派工執行紀錄的存活判定與狀態推導。只含唯讀函式，不依賴其他模組，不寫檔、不呼叫網路。
# Invoke-CodexRun.ps1 與 Invoke-AgyRun.ps1 依檔名排序載入 run-common；Write-ClaudeRunRecord.ps1 與 Get-LineStatus.ps1 明列載入，不單獨執行。

function Get-RunProcessProperty {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Object,

        [Parameter(Mandatory)]
        [string]$Name
    )

    # 同時支援 IDictionary（ConvertFrom-Json -AsHashtable）與 pscustomobject（ConvertFrom-Json 預設），讓兩種讀法共用同一份判定。
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $null
    }
    if ($Object -is [pscustomobject]) {
        $property = $Object.PSObject.Properties[$Name]
        if ($null -eq $property) { return $null }
        return $property.Value
    }
    return $null
}

function ConvertTo-RunLivenessUtc {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Value
    )

    # 紀錄內的 ISO 時間在 ConvertFrom-Json 後可能是 DateTime、DateTimeOffset 或字串，三種都轉成 UTC DateTime；無法解析時為 $null。
    if ($null -eq $Value) { return $null }
    if ($Value -is [DateTime]) {
        if ($Value.Kind -eq [DateTimeKind]::Unspecified) { return [DateTime]::SpecifyKind($Value, [DateTimeKind]::Utc) }
        return $Value.ToUniversalTime()
    }
    if ($Value -is [DateTimeOffset]) { return $Value.UtcDateTime }
    if ($Value -isnot [string] -or [string]::IsNullOrWhiteSpace($Value)) { return $null }
    $parsed = [DateTimeOffset]::MinValue
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal
    if ([DateTimeOffset]::TryParse($Value, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) { return $parsed.UtcDateTime }
    return $null
}

function Get-RunProcessSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [int]$ProcessId
    )

    # 唯一直接呼叫 Process API 的函式。Status：found（行程存在且未結束）、missing（不存在或已結束）、denied（存在但無法讀取啟動時間）。
    $process = $null
    try {
        $process = [Diagnostics.Process]::GetProcessById($ProcessId)
    }
    catch [System.ArgumentException] {
        return [pscustomobject]@{ Status = 'missing'; StartUtc = $null }
    }
    catch {
        return [pscustomobject]@{ Status = 'denied'; StartUtc = $null }
    }
    try {
        try {
            if ($process.HasExited) { return [pscustomobject]@{ Status = 'missing'; StartUtc = $null } }
        }
        catch [System.InvalidOperationException] {
            return [pscustomobject]@{ Status = 'missing'; StartUtc = $null }
        }
        catch {
            return [pscustomobject]@{ Status = 'denied'; StartUtc = $null }
        }
        try {
            $startUtc = $process.StartTime.ToUniversalTime()
        }
        catch [System.InvalidOperationException] {
            # 讀取啟動時間的當下行程恰好結束。
            return [pscustomobject]@{ Status = 'missing'; StartUtc = $null }
        }
        catch {
            return [pscustomobject]@{ Status = 'denied'; StartUtc = $null }
        }
        return [pscustomobject]@{ Status = 'found'; StartUtc = $startUtc }
    }
    finally {
        $process.Dispose()
    }
}

function Get-RunProcessIdentity {
    [CmdletBinding(DefaultParameterSetName = 'ById')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'ById')]
        [int]$ProcessId,

        [Parameter(Mandatory, ParameterSetName = 'ByProcess')]
        [System.Diagnostics.Process]$Process
    )

    # 行程識別為 PID 加啟動時間（Process.StartTime，UTC、往返格式）。寫入與讀取都用同一個 .NET API，不混用 CIM 的建立時間。
    # 無法讀取（行程已結束、權限不足）時為 $null。
    $target = $null
    $owned = $false
    try {
        if ($PSCmdlet.ParameterSetName -ceq 'ById') {
            $target = [Diagnostics.Process]::GetProcessById($ProcessId)
            $owned = $true
        }
        else {
            $target = $Process
        }
        $startUtc = $target.StartTime.ToUniversalTime()
        return [ordered]@{
            pid = [int]$target.Id
            name = [string]$target.ProcessName
            start_utc = $startUtc.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        }
    }
    catch {
        return $null
    }
    finally {
        if ($owned -and $null -ne $target) { $target.Dispose() }
    }
}

function Test-RunProcessAlive {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Identity
    )

    # 回傳 alive、gone 或 unknown。
    # alive：PID 的行程存在、未結束，且啟動時間與記錄相差不超過 1 秒。
    # gone：行程不存在或已結束，或 PID 已被其他行程重用（啟動時間相差超過 1 秒）。
    # unknown：沒有識別、欄位型別或格式錯誤、行程存在但啟動時間無法讀取。unknown 不判為已消失。
    if ($null -eq $Identity) { return 'unknown' }
    $rawPid = Get-RunProcessProperty -Object $Identity -Name 'pid'
    $isNumber = $rawPid -is [int] -or $rawPid -is [long] -or $rawPid -is [double] -or $rawPid -is [decimal] -or $rawPid -is [single]
    if (-not $isNumber) { return 'unknown' }
    $number = [double]$rawPid
    if ([double]::IsNaN($number) -or [double]::IsInfinity($number) -or $number -lt 1 -or $number -gt [int]::MaxValue -or [Math]::Floor($number) -ne $number) { return 'unknown' }
    $recordedStart = ConvertTo-RunLivenessUtc -Value (Get-RunProcessProperty -Object $Identity -Name 'start_utc')
    if ($null -eq $recordedStart) { return 'unknown' }

    $snapshot = Get-RunProcessSnapshot -ProcessId ([int]$number)
    switch ([string]$snapshot.Status) {
        'missing' { return 'gone' }
        'found' {
            $difference = [Math]::Abs(($snapshot.StartUtc - $recordedStart).TotalSeconds)
            if ($difference -le 1) { return 'alive' }
            return 'gone'
        }
        default { return 'unknown' }
    }
}

function Get-RunProcessTable {
    [CmdletBinding()]
    param()

    # 以 CIM 取得行程表，只用於走查祖先行程。非 Windows 或 CIM 失敗時拋出例外。
    $rows = Get-CimInstance -ClassName Win32_Process -Property ProcessId, ParentProcessId, Name, CreationDate -ErrorAction Stop
    foreach ($row in $rows) {
        [pscustomobject]@{
            Pid = [int]$row.ProcessId
            ParentPid = [int]$row.ParentProcessId
            Name = [string]$row.Name
            CreatedUtc = if ($null -eq $row.CreationDate) { $null } else { ([DateTime]$row.CreationDate).ToUniversalTime() }
        }
    }
}

function Get-RunAncestorWalk {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [int]$StartProcessId,

        [ValidateRange(1, 256)]
        [int]$MaxDepth = 32
    )

    # 自起點的父行程起由近到遠走查。Chain 為祖先陣列；StopReason 在走到行程樹頂端時為 $null，
    # 其餘為停止原因（父行程建立時間晚於子行程、超過深度上限、找不到起點）。
    $index = @{}
    foreach ($row in @(Get-RunProcessTable)) { $index[[int]$row.Pid] = $row }
    $chain = New-Object 'System.Collections.Generic.List[object]'
    $stopReason = $null
    if (-not $index.ContainsKey($StartProcessId)) {
        return [pscustomobject]@{ Chain = @(); StopReason = ('行程表沒有起點行程 ' + $StartProcessId) }
    }
    $current = $index[$StartProcessId]
    $visited = New-Object 'System.Collections.Generic.HashSet[int]'
    $null = $visited.Add($StartProcessId)
    while ($true) {
        $parentPid = [int]$current.ParentPid
        if ($parentPid -le 0 -or -not $index.ContainsKey($parentPid) -or $visited.Contains($parentPid)) { break }
        if ($chain.Count -ge $MaxDepth) {
            $stopReason = ('祖先行程超過 ' + $MaxDepth + ' 層，停止走查')
            break
        }
        $parent = $index[$parentPid]
        if ($null -ne $parent.CreatedUtc -and $null -ne $current.CreatedUtc -and $parent.CreatedUtc -gt $current.CreatedUtc) {
            $stopReason = ('父行程 ' + $parentPid + ' 的建立時間晚於子行程 ' + $current.Pid + '，PID 可能已被重用，停止走查')
            break
        }
        $null = $visited.Add($parentPid)
        $chain.Add($parent)
        $current = $parent
    }
    return [pscustomobject]@{ Chain = @($chain.ToArray()); StopReason = $stopReason }
}

function Get-RunAncestorChain {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [int]$StartProcessId
    )

    # 自父行程起由近到遠的祖先行程（Pid、ParentPid、Name、CreatedUtc）。父行程建立時間晚於子行程時在該處停止，最多 32 層。
    return @((Get-RunAncestorWalk -StartProcessId $StartProcessId).Chain)
}

function Find-RunHostProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [int]$StartProcessId
    )

    # 取最近的同名祖先（名稱去除 .exe、不分大小寫）。找不到、走查被截斷或行程表取不到時 Identity 為 $null，Error 為原因。
    try {
        $walk = Get-RunAncestorWalk -StartProcessId $StartProcessId
    }
    catch {
        return [pscustomobject]@{ Identity = $null; Error = ('無法取得行程表：' + $_.Exception.Message) }
    }
    $wanted = $Name -replace '(?i)\.exe$', ''
    foreach ($ancestor in @($walk.Chain)) {
        $candidate = ([string]$ancestor.Name) -replace '(?i)\.exe$', ''
        if (-not [string]::Equals($candidate, $wanted, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $identity = Get-RunProcessIdentity -ProcessId ([int]$ancestor.Pid)
        if ($null -eq $identity) { return [pscustomobject]@{ Identity = $null; Error = ('無法讀取祖先行程 ' + $ancestor.Pid + '（' + $ancestor.Name + '）的啟動時間') } }
        return [pscustomobject]@{ Identity = $identity; Error = $null }
    }
    $reason = if ($null -ne $walk.StopReason) { [string]$walk.StopReason } else { '祖先行程中沒有名為 ' + $wanted + ' 的行程' }
    return [pscustomobject]@{ Identity = $null; Error = $reason }
}

function New-RunProcessesRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$OwnerRole,

        [AllowNull()]
        [object]$Owner,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$CaptureError
    )

    # 紀錄頂層的 processes 欄位初稿。owner 為其存活代表這次執行仍有人負責的行程；child 由入口在子行程啟動後補寫。
    $ownerRecord = $null
    $captureText = $null
    if ($null -ne $Owner) {
        $ownerRecord = [ordered]@{
            role = $OwnerRole
            pid = (Get-RunProcessProperty -Object $Owner -Name 'pid')
            name = (Get-RunProcessProperty -Object $Owner -Name 'name')
            start_utc = (Get-RunProcessProperty -Object $Owner -Name 'start_utc')
        }
    }
    elseif (-not [string]::IsNullOrWhiteSpace($CaptureError)) {
        $captureText = $CaptureError
    }
    else {
        $captureText = '無法取得行程識別'
    }
    return [ordered]@{
        machine = [Environment]::MachineName
        owner = $ownerRecord
        child = $null
        capture_error = $captureText
    }
}

function Get-RunProcessesLiveness {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Processes
    )

    # 回傳 Owner 與 Child 的存活判定值。Child 只在 Owner 為 gone 且紀錄有 child 時評估，其餘為 $null。
    # 紀錄沒有 processes、機器名稱不符或缺少，一律 unknown，由呼叫端沿用時限判定。
    $unknown = [pscustomobject]@{ Owner = 'unknown'; Child = $null }
    if ($null -eq $Processes) { return $unknown }
    if ($Processes -isnot [System.Collections.IDictionary] -and $Processes -isnot [pscustomobject]) { return $unknown }
    $machine = Get-RunProcessProperty -Object $Processes -Name 'machine'
    if ($machine -isnot [string] -or [string]::IsNullOrWhiteSpace($machine)) { return $unknown }
    if (-not [string]::Equals($machine, [Environment]::MachineName, [StringComparison]::OrdinalIgnoreCase)) { return $unknown }

    $ownerLiveness = Test-RunProcessAlive -Identity (Get-RunProcessProperty -Object $Processes -Name 'owner')
    $childLiveness = $null
    if ($ownerLiveness -ceq 'gone') {
        $child = Get-RunProcessProperty -Object $Processes -Name 'child'
        if ($null -ne $child) { $childLiveness = Test-RunProcessAlive -Identity $child }
    }
    return [pscustomobject]@{ Owner = $ownerLiveness; Child = $childLiveness }
}

function Get-RunRecordState {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Result,

        [AllowNull()]
        [object]$Processes,

        [Nullable[DateTime]]$StartedUtc = $null,

        [DateTime]$NowUtc = [DateTime]::UtcNow,

        [Nullable[DateTime]]$LastActivityUtc = $null,

        [Nullable[double]]$LimitSeconds = $null,

        [Nullable[double]]$SilenceSeconds = $null,

        [Nullable[double]]$AbandonAfterSeconds = $null
    )

    # 狀態由讀取端推導，不寫回紀錄；result 非 null 是紀錄中唯一持久化的完成標記。判定順序，命中即停止：
    #   ended     result 非 null。
    #   pending   result 為 null、owner 已消失，且子行程仍存活（不會因超過 24 小時而變成 abandoned）。
    #   abandoned 距最後活動超過 AbandonAfterSeconds（僅在提供 LastActivityUtc 與 AbandonAfterSeconds 時判定）。
    #   pending   result 為 null、owner 已消失。
    #   overdue   owner 存活或 unknown，自 StartedUtc 超過 LimitSeconds 且距最後活動超過 SilenceSeconds（僅在提供時限時判定）。
    #   running   其餘。
    # invalid 由讀取端的解析失敗產生，這個函式不產生。
    if (-not [string]::IsNullOrEmpty($Result)) {
        return [pscustomobject]@{ State = 'ended'; OwnerLiveness = $null; ChildLiveness = $null }
    }
    $liveness = Get-RunProcessesLiveness -Processes $Processes
    $ownerLiveness = [string]$liveness.Owner
    $childLiveness = $liveness.Child
    $make = {
        param([string]$State)
        [pscustomobject]@{ State = $State; OwnerLiveness = $ownerLiveness; ChildLiveness = $childLiveness }
    }
    if ($ownerLiveness -ceq 'gone' -and $childLiveness -ceq 'alive') { return (& $make 'pending') }

    $sinceActivity = $null
    if ($null -ne $LastActivityUtc) { $sinceActivity = ($NowUtc - ([DateTime]$LastActivityUtc)).TotalSeconds }
    elseif ($null -ne $StartedUtc) { $sinceActivity = ($NowUtc - ([DateTime]$StartedUtc)).TotalSeconds }
    if ($null -ne $LastActivityUtc -and $null -ne $AbandonAfterSeconds -and $sinceActivity -gt $AbandonAfterSeconds) { return (& $make 'abandoned') }
    if ($ownerLiveness -ceq 'gone') { return (& $make 'pending') }
    if ($null -ne $LimitSeconds -and $null -ne $SilenceSeconds -and $null -ne $StartedUtc -and $null -ne $sinceActivity) {
        if (($NowUtc - ([DateTime]$StartedUtc)).TotalSeconds -gt $LimitSeconds -and $sinceActivity -gt $SilenceSeconds) { return (& $make 'overdue') }
    }
    return (& $make 'running')
}
