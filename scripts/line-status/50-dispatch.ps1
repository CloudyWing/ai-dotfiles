#Requires -Version 7.0
# 線狀態彙整的派工執行紀錄、帳號健康記錄與派工摘要函式。只定義函式，不單獨執行；由 Get-LineStatus.ps1 依檔名排序 dot-source，
# 使用同一次載入的其他 line-status 函式，以及 Get-LineStatus.ps1 設定的 $script: 狀態。

function Get-DispatchLimit {
    param(
        [Parameter(Mandatory)]
        [string]$RunScriptPath
    )

    # 逾時與回合結束寬限取自新入口 Invoke-CodexRunMain 的參數預設值，讀不到時為 $null。
    $limit = [ordered]@{
        TimeoutSeconds      = $null
        TurnEndGraceSeconds = $null
    }
    try {
        if (Test-Path -LiteralPath $RunScriptPath -PathType Leaf) {
            $tokens = $null
            $parseErrors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($RunScriptPath, [ref]$tokens, [ref]$parseErrors)
            $function = $ast.Find({
                    param($node)
                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-CodexRunMain'
                }, $true)
            if ($null -ne $function -and $null -ne $function.Body.ParamBlock) {
                foreach ($parameter in $function.Body.ParamBlock.Parameters) {
                    $name = $parameter.Name.VariablePath.UserPath
                    $default = $parameter.DefaultValue
                    if ($limit.Contains($name) -and $default -is [System.Management.Automation.Language.ConstantExpressionAst] -and $default.Value -is [int] -and $default.Value -gt 0) {
                        $limit[$name] = [int]$default.Value
                    }
                }
            }
        }
    }
    catch {
        $limit.TimeoutSeconds = $null
        $limit.TurnEndGraceSeconds = $null
    }

    return [pscustomobject]$limit
}

function Get-DispatchRunRecord {
    param(
        [Parameter(Mandatory)]
        [System.IO.FileInfo]$RecordFile,

        [Parameter(Mandatory)]
        [string]$Root,

        [Parameter(Mandatory)]
        [DateTime]$NowUtc,

        [Parameter(Mandatory)]
        [object]$Limit,

        [Nullable[DateTime]]$LastEventUtc
    )

    # 位置一律取自紀錄檔所在目錄；紀錄內的路徑欄位在檔案搬移後會失效，不使用。
    $suffix = '.record.json'
    $baseName = $RecordFile.Name.Substring(0, $RecordFile.Name.Length - $suffix.Length)
    $run = [ordered]@{
        RunKey            = $baseName
        LineSlug          = $RecordFile.Directory.Parent.Name
        DispatchSlug      = $null
        TaskType          = $null
        ExecutorPlatform  = $null
        Profile           = $null
        Account           = $null
        Model             = $null
        WorkRoot          = $Root
        State             = 'invalid'
        LimitSource       = $null
        StartedUtc        = $null
        EndedUtc          = $null
        DurationSeconds   = $null
        LastEventUtc      = ConvertTo-IsoUtcText -Value $LastEventUtc
        RecordUpdatedUtc  = ConvertTo-IsoUtcText -Value $RecordFile.LastWriteTimeUtc
        Result            = $null
        FailureReason     = $null
        RejectionKind     = $null
        LimitResetLocal   = $null
        TerminatedByEntry = $null
        ItemEventCount    = $null
        ReportExists      = $null
        ReviewReportValid = $null
        OwnerRole         = $null
        OwnerPid          = $null
        OwnerLiveness     = $null
        ChildPid          = $null
        ChildLiveness     = $null
        Error             = $null
    }

    try {
        $record = Get-Content -LiteralPath $RecordFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($record -isnot [pscustomobject]) { throw '內容不是物件' }

        $runKey = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $record -Name 'run_key')
        if ($null -ne $runKey) { $run.RunKey = $runKey }
        $lineSlug = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $record -Name 'line_slug')
        if ($null -ne $lineSlug) { $run.LineSlug = $lineSlug }
        $run.DispatchSlug = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $record -Name 'dispatch_slug')
        $run.TaskType = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $record -Name 'task_type')
        # 缺少 executor_platform 的舊紀錄一律視為 codex。
        $executorPlatform = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $record -Name 'executor_platform')
        $run.ExecutorPlatform = if ($null -eq $executorPlatform) { 'codex' } else { $executorPlatform }
        $run.Profile = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $record -Name 'profile')
        $run.Account = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object (Get-ObjectValue -Object $record -Name 'account') -Name 'name')
        $run.Model = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $record -Name 'model')
        $run.Result = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $record -Name 'result')
        $run.FailureReason = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $record -Name 'failure_reason')
        $run.RejectionKind = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $record -Name 'rejection_kind')
        # ConvertFrom-Json 會把 ISO 8601 字串轉成 DateTime，輸出前還原成帶時區位移的 ISO 文字。
        $limitReset = Get-ObjectValue -Object $record -Name 'limit_reset_local'
        if ($limitReset -is [datetime]) { if ($limitReset.Kind -eq [DateTimeKind]::Utc) { $limitReset = $limitReset.ToLocalTime() }; $run.LimitResetLocal = $limitReset.ToString('yyyy-MM-ddTHH:mm:sszzz', [System.Globalization.CultureInfo]::InvariantCulture) }
        elseif ($limitReset -is [string] -and -not [string]::IsNullOrWhiteSpace($limitReset)) { $run.LimitResetLocal = $limitReset }
        $run.TerminatedByEntry = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $record -Name 'terminated_by_entry')

        # 單一欄位型別或數值不符時只略過該欄位，不讓整筆紀錄作廢。
        $run.ItemEventCount = ConvertTo-CountOrNull -Value (Get-ObjectValue -Object $record -Name 'item_event_count')
        $duration = ConvertTo-NumberOrNull -Value (Get-ObjectValue -Object $record -Name 'duration_seconds')
        if ($null -ne $duration -and $duration -ge 0) { $run.DurationSeconds = [math]::Round($duration, 1) }
        $reportExists = Get-ObjectValue -Object (Get-ObjectValue -Object $record -Name 'report') -Name 'exists'
        if ($reportExists -is [bool]) { $run.ReportExists = $reportExists }
        $reviewValid = Get-ObjectValue -Object (Get-ObjectValue -Object $record -Name 'review_report_check') -Name 'valid'
        if ($reviewValid -is [bool]) { $run.ReviewReportValid = $reviewValid }

        $started = ConvertTo-UtcDateTime -Value (Get-ObjectValue -Object $record -Name 'started_utc')
        if ($null -eq $started) { throw '缺少 started_utc' }
        $run.StartedUtc = ConvertTo-IsoUtcText -Value $started
        $run.EndedUtc = ConvertTo-IsoUtcText -Value (ConvertTo-UtcDateTime -Value (Get-ObjectValue -Object $record -Name 'ended_utc'))

        $processes = Get-ObjectValue -Object $record -Name 'processes'

        if ($null -ne $run.Result) {
            $run.State = (Get-RunRecordState -Result $run.Result -Processes $null).State
        }
        else {
            # 行程識別只對尚無結果的紀錄輸出；已結束的紀錄這幾欄維持 null。
            $ownerNode = Get-ObjectValue -Object $processes -Name 'owner'
            $childNode = Get-ObjectValue -Object $processes -Name 'child'
            $run.OwnerRole = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $ownerNode -Name 'role')
            $run.OwnerPid = ConvertTo-CountOrNull -Value (Get-ObjectValue -Object $ownerNode -Name 'pid') -Minimum 1
            $run.ChildPid = ConvertTo-CountOrNull -Value (Get-ObjectValue -Object $childNode -Name 'pid') -Minimum 1

            # 紀錄帶有該次實際套用的時限時優先採用，只帶其中一欄時另一欄取入口預設值；兩者都沒有時以入口預設值為輔，並以距最後事件的時間為主。
            $recordTimeout = ConvertTo-CountOrNull -Value (Get-ObjectValue -Object $record -Name 'timeout_seconds') -Minimum 1
            $recordGrace = ConvertTo-CountOrNull -Value (Get-ObjectValue -Object $record -Name 'turn_end_grace_seconds') -Minimum 0
            $limitSeconds = $null
            $silenceSeconds = $null
            if ($null -ne $recordTimeout -or $null -ne $recordGrace) {
                $timeout = if ($null -ne $recordTimeout) { $recordTimeout } else { $Limit.TimeoutSeconds }
                $grace = if ($null -ne $recordGrace) { $recordGrace } elseif ($null -ne $Limit.TurnEndGraceSeconds) { $Limit.TurnEndGraceSeconds } else { 0 }
                if ($null -ne $timeout) {
                    $run.LimitSource = 'record'
                    $limitSeconds = $timeout + $grace
                    # 入口在總時限後還要終止行程並寫入結果，近期事件的門檻不低於入口預設的回合結束寬限。
                    $silenceSeconds = [math]::Max($grace, $script:MinSilenceSeconds)
                }
            }
            if ($null -eq $limitSeconds -and $null -ne $Limit.TimeoutSeconds -and $null -ne $Limit.TurnEndGraceSeconds) {
                $run.LimitSource = 'default'
                $limitSeconds = $Limit.TimeoutSeconds + $Limit.TurnEndGraceSeconds
                $silenceSeconds = $limitSeconds
            }

            $lastActivity = if ($null -ne $LastEventUtc -and $LastEventUtc -gt $started) { [DateTime]$LastEventUtc } else { $started }
            # running、overdue、abandoned 與 pending 由共用模組依存活判定與時限推導，本檔不另做第二套。
            $verdict = Get-RunRecordState -Result $run.Result -Processes $processes -StartedUtc $started -NowUtc $NowUtc -LastActivityUtc $lastActivity -LimitSeconds $limitSeconds -SilenceSeconds $silenceSeconds -AbandonAfterSeconds $script:AbandonAfterSeconds
            $run.State = $verdict.State
            $run.OwnerLiveness = $verdict.OwnerLiveness
            $run.ChildLiveness = $verdict.ChildLiveness
            if ($run.State -ceq 'pending') {
                # 判定待判定之前再讀一次紀錄；入口在這段期間寫入結果時，改以最新內容重新判定。
                $latestResult = $null
                try {
                    $latest = Get-Content -LiteralPath $RecordFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                    $latestResult = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $latest -Name 'result')
                }
                catch {
                    $latestResult = $null
                }
                if ($null -ne $latestResult) { return (Get-DispatchRunRecord @PSBoundParameters) }
            }
        }
    }
    catch {
        $run.State = 'invalid'
        $run.Error = ('執行紀錄無法讀取：{0}' -f (($_.Exception.Message -split "`r?`n", 2)[0]))
    }

    return [pscustomobject]$run
}

function Get-AccountHealthEntryList {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [DateTime]$NowUtc
    )

    # 只回傳未過期且欄位齊全的項目；檔案不存在時為空集合，無法解析時擲出例外由呼叫端轉成警告。
    # 檔案的讀取、schema 檢查與到期判定在 lib\codex-account-health.ps1 的 Get-CodexHealthDisplayEntry，本函式只套用 account_name 的空值過濾並轉成面板欄位。
    $entries = New-Object -TypeName System.Collections.Generic.List[object]
    $nowOffset = [DateTimeOffset]::new([DateTime]::SpecifyKind($NowUtc, [DateTimeKind]::Utc))
    foreach ($item in @(Get-CodexHealthDisplayEntry -Path $Path -NowUtc $nowOffset)) {
        $entry = $item.entry
        $accountName = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $entry -Name 'account_name')
        if ($null -eq $accountName) { continue }
        $entries.Add([pscustomobject]@{
                Account      = $accountName
                Profile      = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $entry -Name 'profile')
                Model        = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $entry -Name 'model')
                ReasonCode   = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $entry -Name 'reason_code')
                ExpiresBasis = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $entry -Name 'expires_basis')
                ExpiresAtUtc = ConvertTo-IsoUtcText -Value $item.expires_at.UtcDateTime
            })
    }

    return $entries.ToArray()
}

function Get-DispatchRunRank {
    param(
        [Parameter(Mandatory)]
        [object]$Run
    )

    # 同名紀錄出現在多個 root 時的取捨：已結束優先，其次執行中、超過時限與待判定，再其次停留過久，最後無法讀取。
    switch ([string]$Run.State) {
        'ended' { return 4 }
        'running' { return 3 }
        'overdue' { return 3 }
        'pending' { return 3 }
        'abandoned' { return 2 }
        default { return 1 }
    }
}

function Test-RunRecordOpen {
    param(
        [Parameter(Mandatory)]
        [object[]]$Items,

        # 另要求紀錄已記下子行程；子行程可能仍在執行，這類紀錄不受 24 小時的讀取門檻排除。
        [switch]$RequireChild
    )

    # 不解析 JSON，只以文字判斷紀錄是否尚無結果，供筆數上限之外的紀錄決定是否仍要讀取。
    foreach ($item in $Items) {
        try {
            $text = [System.IO.File]::ReadAllText($item.File.FullName)
            if (-not [regex]::IsMatch($text, '"result"\s*:\s*null')) { continue }
            if (-not $RequireChild -or [regex]::IsMatch($text, '"child"\s*:\s*\{')) { return $true }
        }
        catch {
            continue
        }
    }

    return $false
}

function Get-DispatchSummary {
    param(
        [AllowEmptyCollection()]
        [string[]]$Roots,

        [AllowEmptyCollection()]
        [string[]]$AccountNames,

        [Parameter(Mandatory)]
        [string]$HealthPath,

        # machine.json 所在目錄；agy-health.json 位於同一目錄。未提供時不讀取 Antigravity 的健康記錄。
        [string]$AgyHealthDirectory,

        # 本機已安裝 agy 時為真。Antigravity 項目只在已安裝時輸出，預設為未安裝。
        [bool]$AgyInstalled = $false,

        # agy 的 settings.json 路徑（測試用）。空白時由 $env:USERPROFILE 推導。
        [string]$AgySettingsPath,

        # Get-AgyUsage 的 Buckets，原樣放入 Antigravity 項目的 Usage。未查詢或查詢失敗時為 $null。
        [AllowNull()]
        [object[]]$AgyUsage = $null,

        # Get-AgyUsage 的 Error（失敗分類文字），原樣放入 Antigravity 項目的 UsageError。未查詢或查詢成功時為 $null。
        [AllowNull()]
        [string]$AgyUsageError = $null,

        [Parameter(Mandatory)]
        [string]$RunScriptPath,

        [DateTime]$NowUtc = [DateTime]::UtcNow,

        [int]$ReadLimit = 300,

        [int]$EndedLimit = 10,

        # 精簡的已結束紀錄（history）保留的筆數上限。面板用它合併、分頁與推算線的最後活動時間。
        [int]$HistoryLimit = 300
    )

    $warnings = New-Object -TypeName System.Collections.Generic.List[string]
    $limit = Get-DispatchLimit -RunScriptPath $RunScriptPath
    if ($null -eq $limit.TimeoutSeconds -or $null -eq $limit.TurnEndGraceSeconds) {
        $warnings.Add('讀不到派工的逾時設定，無法判斷派工是否已超過時限')
    }

    $suffix = '.record.json'
    $groups = New-Object -TypeName 'System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[object]]' -ArgumentList ([StringComparer]::OrdinalIgnoreCase)
    foreach ($root in $Roots) {
        $reportRoot = Join-Path -Path $root -ChildPath '.local\ai-sessions\report'
        if (-not (Test-Path -LiteralPath $reportRoot -PathType Container)) { continue }
        foreach ($lineDirectory in @(Get-ChildItem -LiteralPath $reportRoot -Directory -ErrorAction SilentlyContinue)) {
            $runsDirectory = Join-Path -Path $lineDirectory.FullName -ChildPath 'runs'
            if (-not (Test-Path -LiteralPath $runsDirectory -PathType Container)) { continue }
            foreach ($file in @(Get-ChildItem -LiteralPath $runsDirectory -File -Filter ('*' + $suffix) -ErrorAction SilentlyContinue)) {
                if (-not $file.Name.EndsWith($suffix, [StringComparison]::OrdinalIgnoreCase)) { continue }
                $eventsPath = Join-Path -Path $file.DirectoryName -ChildPath ($file.Name.Substring(0, $file.Name.Length - $suffix.Length) + '.events.jsonl')
                $eventsUtc = $null
                if (Test-Path -LiteralPath $eventsPath -PathType Leaf) { $eventsUtc = [System.IO.File]::GetLastWriteTimeUtc($eventsPath) }
                $activity = $file.LastWriteTimeUtc
                if ($null -ne $eventsUtc -and $eventsUtc -gt $activity) { $activity = $eventsUtc }
                if (-not $groups.ContainsKey($file.Name)) { $groups[$file.Name] = New-Object -TypeName System.Collections.Generic.List[object] }
                $groups[$file.Name].Add([pscustomobject]@{ File = $file; Root = $root; EventsUtc = $eventsUtc; Activity = $activity })
            }
        }
    }

    # 讀取順序以紀錄或事件檔的最後寫入時間為準。最近一個總時限內有活動的紀錄、24 小時內尚無結果的紀錄，以及尚無結果且記下子行程的紀錄一律讀取，不受筆數上限排擠；最後一種由狀態推導判定子行程是否仍在執行。
    $recentSeconds = if ($null -ne $limit.TimeoutSeconds -and $null -ne $limit.TurnEndGraceSeconds) { $limit.TimeoutSeconds + $limit.TurnEndGraceSeconds } else { 0 }
    $orderedGroups = @($groups.Values | ForEach-Object {
            $items = $_
            [pscustomobject]@{ Items = $items; Activity = (@($items | ForEach-Object { $_.Activity }) | Sort-Object -Descending | Select-Object -First 1) }
        } | Sort-Object -Property Activity -Descending)
    $selected = @(for ($index = 0; $index -lt $orderedGroups.Count; $index++) {
            $group = $orderedGroups[$index]
            $age = ($NowUtc - $group.Activity).TotalSeconds
            if ($index -lt $ReadLimit -or $age -le $recentSeconds) { $group }
            elseif ($age -le $script:AbandonAfterSeconds) { if (Test-RunRecordOpen -Items $group.Items.ToArray()) { $group } }
            elseif (Test-RunRecordOpen -Items $group.Items.ToArray() -RequireChild) { $group }
        })

    # 紀錄狀態（含存活判定）的推導只在共用模組，與派工入口共用，本檔不另做第二套；有紀錄要判定時才載入。
    if ($selected.Count -gt 0 -and $null -eq (Get-Command -Name 'Get-RunRecordState' -CommandType Function -ErrorAction SilentlyContinue)) { . (Join-Path -Path $script:LineStatusScriptRoot -ChildPath 'run-common\15-liveness.ps1') }
    $runs = @(foreach ($group in $selected) {
            $parsed = @($group.Items | ForEach-Object {
                    $run = Get-DispatchRunRecord -RecordFile $_.File -Root $_.Root -NowUtc $NowUtc -Limit $limit -LastEventUtc $_.EventsUtc
                    [pscustomobject]@{ Run = $run; Rank = (Get-DispatchRunRank -Run $run); Activity = $_.Activity }
                })
            (@($parsed | Sort-Object -Property @{ Expression = { $_.Rank }; Descending = $true }, @{ Expression = { $_.Activity }; Descending = $true }) | Select-Object -First 1).Run
        })
    $open = @($runs | Where-Object { $_.State -eq 'running' -or $_.State -eq 'overdue' -or $_.State -eq 'pending' } | Sort-Object -Property StartedUtc -Descending)
    # 已結束段的排序鍵與面板顯示的時間同欄位：EndedUtc 缺值（invalid 紀錄）時回退 RecordUpdatedUtc。
    $closedAll = @($runs | Where-Object { $_.State -eq 'ended' -or $_.State -eq 'invalid' } | Sort-Object -Property @{ Expression = { if ($null -eq $_.EndedUtc) { $_.RecordUpdatedUtc } else { $_.EndedUtc } }; Descending = $true })
    $closed = @($closedAll | Select-Object -First $EndedLimit)
    $history = @($closedAll | Select-Object -First $HistoryLimit | ForEach-Object {
            [pscustomobject][ordered]@{
                RunKey           = $_.RunKey
                LineSlug         = $_.LineSlug
                TaskType         = $_.TaskType
                ExecutorPlatform = $_.ExecutorPlatform
                Account          = $_.Account
                State            = $_.State
                Result           = $_.Result
                FailureReason    = $_.FailureReason
                RejectionKind    = $_.RejectionKind
                EndedUtc         = $_.EndedUtc
                RecordUpdatedUtc = $_.RecordUpdatedUtc
                DurationSeconds  = $_.DurationSeconds
            }
        })

    $health = @()
    try {
        $health = @(Get-AccountHealthEntryList -Path $HealthPath -NowUtc $NowUtc)
    }
    catch {
        $warnings.Add('帳號狀態檔無法讀取，未顯示不支援的 model，也未顯示額度用完的資訊')
    }

    # Antigravity 沒有帳號概念，執行紀錄的帳號名固定為 agy。健康記錄的讀取與到期判定共用 lib\agy-health.ps1，本檔不另做第二套。
    # 健康記錄只在已安裝 agy 時讀取，未安裝的電腦不會因 agy-health.json 產生警告。
    $agyAccountName = 'agy'
    $agyEntries = @()
    if ($AgyInstalled -and -not [string]::IsNullOrWhiteSpace($AgyHealthDirectory)) {
        $agyHealthFileExists = Test-Path -LiteralPath (Join-Path -Path $AgyHealthDirectory -ChildPath 'agy-health.json') -PathType Leaf
        if ($agyHealthFileExists) {
            try {
                . (Join-Path -Path $script:LineStatusScriptRoot -ChildPath 'lib\agy-health.ps1')
                $agyState = Read-AgyHealthState -HealthDirectory $AgyHealthDirectory -NowUtc ([DateTimeOffset]::new([DateTime]::SpecifyKind($NowUtc, [DateTimeKind]::Utc)))
                if ([bool]$agyState.state_file_invalid) {
                    $warnings.Add('Antigravity 狀態檔無法讀取，未顯示額度用完與不支援的 model')
                }
                else {
                    $agyEntries = @($agyState.entries)
                }
            }
            catch {
                $warnings.Add('Antigravity 狀態檔無法讀取，未顯示額度用完與不支援的 model')
            }
        }
    }

    $accounts = @(foreach ($accountName in $AccountNames) {
            if ([string]::IsNullOrWhiteSpace($accountName)) { continue }
            $last = @($runs | Where-Object { $_.State -eq 'ended' -and $_.ExecutorPlatform -cne 'antigravity' -and [string]::Equals([string]$_.Account, $accountName, [StringComparison]::OrdinalIgnoreCase) } |
                    Sort-Object -Property @{ Expression = { if ($null -eq $_.EndedUtc) { $_.RecordUpdatedUtc } else { $_.EndedUtc } }; Descending = $true } |
                    Select-Object -First 1)
            $lastRun = if ($last.Count -gt 0) { $last[0] } else { $null }
            $accountHealth = @($health | Where-Object { [string]::Equals([string]$_.Account, $accountName, [StringComparison]::OrdinalIgnoreCase) })
            $usageLimit = @($accountHealth | Where-Object { [string]$_.ReasonCode -ceq 'usage-limit' } | Sort-Object -Property ExpiresAtUtc -Descending | Select-Object -First 1)
            [pscustomobject][ordered]@{
                Name              = $accountName
                Platform          = 'codex'
                LastResult        = if ($null -ne $lastRun) { $lastRun.Result } else { $null }
                LastFailureReason = if ($null -ne $lastRun) { $lastRun.FailureReason } else { $null }
                LastRejectionKind = if ($null -ne $lastRun) { $lastRun.RejectionKind } else { $null }
                LastLimitResetLocal = if ($null -ne $lastRun) { $lastRun.LimitResetLocal } else { $null }
                LastEndedUtc      = if ($null -ne $lastRun) { if ($null -eq $lastRun.EndedUtc) { $lastRun.RecordUpdatedUtc } else { $lastRun.EndedUtc } } else { $null }
                Unsupported       = @($accountHealth | Where-Object { [string]$_.ReasonCode -cne 'usage-limit' } |
                        ForEach-Object { [pscustomobject][ordered]@{ Profile = $_.Profile; Model = $_.Model; ExpiresAtUtc = $_.ExpiresAtUtc } })
                UsageLimitUntilUtc = if ($usageLimit.Count -gt 0) { $usageLimit[0].ExpiresAtUtc } else { $null }
                UsageLimitBasis   = if ($usageLimit.Count -gt 0) { $usageLimit[0].ExpiresBasis } else { $null }
            }
        })

    # 本機已安裝 agy 時固定輸出 Antigravity 項目，未安裝的電腦不出現這一項。
    $agyRuns = @($runs | Where-Object { $_.ExecutorPlatform -ceq 'antigravity' -and [string]::Equals([string]$_.Account, $agyAccountName, [StringComparison]::OrdinalIgnoreCase) })
    if ($AgyInstalled) {
        $agyLast = @($agyRuns | Where-Object { $_.State -eq 'ended' } |
                Sort-Object -Property @{ Expression = { if ($null -eq $_.EndedUtc) { $_.RecordUpdatedUtc } else { $_.EndedUtc } }; Descending = $true } |
                Select-Object -First 1)
        $agyLastRun = if ($agyLast.Count -gt 0) { $agyLast[0] } else { $null }
        $agyItems = @(foreach ($entry in $agyEntries) {
                [pscustomobject]@{
                    ReasonCode   = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $entry -Name 'reason_code')
                    ExecutorId   = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $entry -Name 'executor_id')
                    Model        = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $entry -Name 'model')
                    ExpiresBasis = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $entry -Name 'expires_basis')
                    ExpiresAt    = ConvertTo-UtcDateTime -Value (Get-ObjectValue -Object $entry -Name 'expires_at_utc')
                }
            })
        $agyUsageLimit = @($agyItems | Where-Object { $_.ReasonCode -ceq 'usage-limit' -and $null -ne $_.ExpiresAt } | Sort-Object -Property ExpiresAt -Descending | Select-Object -First 1)
        $accounts = @($accounts) + [pscustomobject][ordered]@{
            Name              = $agyAccountName
            Platform          = 'antigravity'
            LastResult        = if ($null -ne $agyLastRun) { $agyLastRun.Result } else { $null }
            LastFailureReason = if ($null -ne $agyLastRun) { $agyLastRun.FailureReason } else { $null }
            LastRejectionKind = if ($null -ne $agyLastRun) { $agyLastRun.RejectionKind } else { $null }
            LastLimitResetLocal = if ($null -ne $agyLastRun) { $agyLastRun.LimitResetLocal } else { $null }
            LastEndedUtc      = if ($null -ne $agyLastRun) { if ($null -eq $agyLastRun.EndedUtc) { $agyLastRun.RecordUpdatedUtc } else { $agyLastRun.EndedUtc } } else { $null }
            Unsupported       = @($agyItems | Where-Object { $_.ReasonCode -ceq 'model-not-supported' -and $null -ne $_.ExpiresAt } |
                    ForEach-Object { [pscustomobject][ordered]@{ Profile = $_.ExecutorId; Model = $_.Model; ExpiresAtUtc = (ConvertTo-IsoUtcText -Value $_.ExpiresAt) } })
            UsageLimitUntilUtc = if ($agyUsageLimit.Count -gt 0) { ConvertTo-IsoUtcText -Value $agyUsageLimit[0].ExpiresAt } else { $null }
            # agy-health.json 的 reset-time 對應面板的 server-reset，其餘（default）視為預估。
            UsageLimitBasis   = if ($agyUsageLimit.Count -gt 0) { if ($agyUsageLimit[0].ExpiresBasis -ceq 'reset-time') { 'server-reset' } else { 'default' } } else { $null }
            PermissionStatus  = Get-AgyPermissionStatus -SettingsPath $AgySettingsPath -Warnings $warnings
            Usage             = if ($null -ne $AgyUsage) { @($AgyUsage) } else { $null }
            UsageError        = if ([string]::IsNullOrWhiteSpace($AgyUsageError)) { $null } else { $AgyUsageError }
        }
    }

    return [pscustomobject][ordered]@{
        timeoutSeconds      = $limit.TimeoutSeconds
        turnEndGraceSeconds = $limit.TurnEndGraceSeconds
        # abandoned 紀錄不輸出，總數同樣不計入，避免面板以為還有未列出的紀錄。
        totalCount          = $groups.Count - @($runs | Where-Object { $_.State -eq 'abandoned' }).Count
        runs                = @($open) + @($closed)
        history             = @($history)
        accounts            = $accounts
        warnings            = @($warnings.ToArray())
        error               = $null
        errorDetail         = $null
    }
}
