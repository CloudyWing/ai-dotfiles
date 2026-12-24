#Requires -Version 7.0

<#
.SYNOPSIS
依執行者登錄表為任務選出派工執行者，唯讀輸出單一 JSON 物件。

.DESCRIPTION
驗證任務標註（類型、旗標、標籤、優先條件、離線清單、未完成次數），讀取
scripts\dispatch\executor-registry.json，依固定演算法選出執行者並產生 [派工] 行。

演算法：受理該類型、硬能力涵蓋有效標籤、onlyForTags 全部出現在有效標籤（原因 tag-required:<標籤>）且條件全部符合的執行者為候選（必要條件）；
候選依優先條件（硬能力標籤）逐項比較，滿足者在前，第一項相同再比下一項，全部相同時排序值小者在前
（排序值為執行者的 order；該執行者的 orderByType 對該類型另有宣告時，在該類型的候選排序以它為準，例如 opus 在 design 排在 sonnet 之前）；
依序略過 -Offline 列出者、帳號健康記錄有效期間內在全部登記帳號上都不可用的 Codex 執行者（reason 為 account-health）、
agy 健康記錄有效期間內被擋下的 antigravity 執行者（reason 為 agy-health）、
未完成次數達該執行者在該類型的有效上限者（登錄表 maxIncomplete，執行者的 maxIncompleteByType 對該類型另有宣告時以它為準），第一位未被略過者為選中者。
類型宣告 skippable，或任務有效標籤與類型的 skippableWhenTags 有交集時，沒有可選候選回傳 omitted。

登錄表的讀取與結構驗證載入同目錄 lib\executor-registry.ps1（產生器、Setup、帳號建立與派工前比對共用同一份）。
帳號健康記錄（usage-limit 與 model-not-supported，到期自動恢復）的唯讀判定載入同目錄 lib\codex-account-health.ps1
（派工入口共用同一份）。健康狀態檔取 machine.json 同目錄的 codex-account-health.json；未指定 -MachineConfigPath 時以純檔案讀取
解出主 checkout 的 machine.json，解不出時視為沒有記錄。
agy 健康記錄（usage-limit 擋下全部 antigravity 執行者，model-not-supported 擋下 model 相同者，到期自動恢復）的唯讀判定載入同目錄
lib\agy-health.ps1，健康狀態檔取 machine.json 同目錄的 agy-health.json，與 Codex 的判定互不載入。
輸出 JSON 的非 ASCII 字元跳脫載入同目錄 lib\ascii-json.ps1（與 Get-LineStatus.ps1 共用）。
腳本與這四個檔都不寫檔、不呼叫網路、不讀取環境變數、不啟動外部行程，輸出由輸入、登錄表、讀到的檔案與現在時間決定。

結束碼：0 為 selected；10 為 needs-user-decision；21 為 omitted（類型宣告 skippable，或任務標籤命中類型的 skippableWhenTags，且沒有可選候選，含候選因未完成次數達上限而用盡）；22 為 stopped；
2 為標註無效；3 為登錄表不存在或無效；
1 為內部錯誤，或 lib\executor-registry.ps1 不存在或無法載入（SelectorRegistryLibraryUnavailable），
或 lib\codex-account-health.ps1 不存在或無法載入（SelectorHealthLibraryUnavailable），
或 lib\agy-health.ps1 不存在或無法載入（SelectorAgyHealthLibraryUnavailable），
或 lib\ascii-json.ps1 不存在或無法載入（SelectorAsciiJsonLibraryUnavailable）。
標註無效與登錄表無效時，stderr 首段格式為「Code：訊息」。-NowUtc 無法解析為 SelectorNowInvalid，結束碼 2。
結束碼 2 的錯誤碼含 SelectorParameterBinding：多值參數以空白分隔時，多餘的值會成為位置參數，
腳本以此錯誤碼回報；-Tags、-Prefer、-Offline 與 -Incomplete 的多個值請以逗號連接且不含空白。

.PARAMETER Type
任務類型，值域由登錄表 types 決定。

.PARAMETER E
旗標 E（範圍已列舉），值為 true 或 false，僅該類型要求時提供。

.PARAMETER T
旗標 T（需要測試循環），值為 true 或 false，僅該類型要求時提供。

.PARAMETER Deep
已移除的旗標。傳入此參數（任何值、任何類型）時以 SelectorFlagRemoved 結束碼 2 拒絕。

.PARAMETER Tags
任務的必要條件：所需的硬能力標籤，可用逗號分隔多個。

.PARAMETER Prefer
任務的優先條件，依重要性由高到低，可用逗號分隔多個。值為硬能力標籤。
接在該類型登錄表 preferred 之後，已出現者不重複。

.PARAMETER ImplementerFamily
已移除的參數。審查改為內部兩層，不再以實作者家族選派。傳入時以 SelectorFlagRemoved 結束碼 2 拒絕。

.PARAMETER Offline
經服務端拒絕且確認不可用的執行者 id，可用逗號分隔多個。帳號健康記錄有效期間內的略過由本腳本自行讀取，不必列入。

.PARAMETER Incomplete
同一任務內各執行者已累計的未完成次數，格式為 id:次數，可用逗號分隔多個，同一 id 只能出現一次。
次數為 0 至 999 的整數（與登錄表 maxIncomplete 的上限相同），達該執行者在該類型的有效上限（登錄表 maxIncomplete，或執行者的 maxIncompleteByType）者不再被選中。

.PARAMETER EscalateFrom
已移除的參數。傳入時以 SelectorFlagRemoved 結束碼 2 拒絕，改用 -Incomplete。

.PARAMETER Label
附在 dispatchLine 的任務說明。

.PARAMETER RegistryPath
登錄表路徑，預設為 scripts\dispatch\executor-registry.json。

.PARAMETER MachineConfigPath
machine.json 的路徑，帳號健康狀態檔取同目錄的 codex-account-health.json。預設為主 checkout 的 .local\machine.json
（以純檔案讀取解析，從線工作樹執行時也指向主 checkout）；解析不到時視為沒有記錄。測試與診斷時指定。

.PARAMETER NowUtc
判定健康記錄是否有效的現在時間（ISO 8601 字串），預設為系統時鐘。測試與診斷用，無法解析時以 SelectorNowInvalid 結束碼 2 拒絕。

.PARAMETER Describe
輸出登錄表的標籤詞彙、類型、旗標需求與執行者摘要，不做選擇。
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$Type,
    [string]$E,
    [string]$T,
    [string]$Deep,
    [string[]]$Tags,
    [string[]]$Prefer,
    [string]$ImplementerFamily,
    [string[]]$Offline,
    [string[]]$Incomplete,
    [string]$EscalateFrom,
    [string]$Label,
    [string]$RegistryPath,
    [string]$MachineConfigPath,
    [string]$NowUtc,
    [switch]$Describe,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$RemainingArgument
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:SelectionSchema = 'ai-agents.executor-selection.v1'
$script:DescribeSchema = 'ai-agents.executor-describe.v1'
$script:DeepFlagProvided = $PSBoundParameters.ContainsKey('Deep')
$script:ImplementerFamilyProvided = $PSBoundParameters.ContainsKey('ImplementerFamily')
$script:EscalateFromProvided = $PSBoundParameters.ContainsKey('EscalateFrom')
$script:NowUtcProvided = $PSBoundParameters.ContainsKey('NowUtc')
$script:MachineConfigPathProvided = $PSBoundParameters.ContainsKey('MachineConfigPath')
# 判定行的白話對照（與 executor-selection skill「判定行的白話對照」一致）。登錄表未列的類型與旗標以原名顯示。
$script:TypeVerbs = @{ edit = '改檔'; survey = '盤點取證'; design = '設計起草'; test = '測試取證'; generate = '產生影像'; factcheck = '事實查核'; review = '審查' }
$script:FlagPhrases = @{ 'E=True' = '範圍已列明'; 'E=False' = '範圍需自行探索'; 'T=True' = '需要建置測試'; 'T=False' = '不需建置測試' }
$script:SkipReasonPhrases = @{ offline = '離線'; 'incomplete-limit' = '未完成次數已達上限' }
$script:HealthReasonCode = 'account-health'
# 帳號健康記錄的略過原因（判定行附註）。kinds 含 usage-limit 時為額度用完，只有 model-not-supported 時為不支援檔位 model。
$script:HealthKindPhrases = @{ 'usage-limit' = '帳號額度用完'; 'model-not-supported' = '帳號不支援檔位 model'; both = '帳號額度用完或不支援檔位 model' }
# agy 健康記錄的略過原因（判定行附註）。
$script:AgyHealthReasonCode = 'agy-health'
$script:AgyHealthKindPhrases = @{ 'usage-limit' = 'Antigravity 額度用完'; 'model-not-supported' = 'Antigravity 不支援該 model'; both = 'Antigravity 額度用完或不支援該 model' }

# 本腳本只載入四個共用函式檔，皆以本腳本所在位置為基準，不受呼叫端工作目錄影響：
# 登錄表的讀取與結構驗證在 lib\executor-registry.ps1，檔案不存在或無法解析時以 SelectorRegistryLibraryUnavailable 結束碼 1 結束；
# 帳號健康記錄的唯讀判定在 lib\codex-account-health.ps1，檔案不存在或無法載入時以 SelectorHealthLibraryUnavailable 結束碼 1 結束；
# agy 健康記錄的唯讀判定在 lib\agy-health.ps1，檔案不存在或無法載入時以 SelectorAgyHealthLibraryUnavailable 結束碼 1 結束；
# JSON 非 ASCII 字元的跳脫在 lib\ascii-json.ps1（與 Get-LineStatus.ps1 共用），檔案不存在或無法載入時以 SelectorAsciiJsonLibraryUnavailable 結束碼 1 結束。
$script:RegistryLibraryPath = Join-Path -Path $PSScriptRoot -ChildPath 'lib\executor-registry.ps1'
try {
    if (-not (Test-Path -LiteralPath $script:RegistryLibraryPath -PathType Leaf)) { throw ('檔案不存在：{0}' -f $script:RegistryLibraryPath) }
    . $script:RegistryLibraryPath
}
catch {
    $loadMessage = 'SelectorRegistryLibraryUnavailable：無法載入登錄表共用函式檔 {0}：{1}' -f $script:RegistryLibraryPath, $_.Exception.Message
    if ($MyInvocation.InvocationName -eq '.') { throw $loadMessage }
    [Console]::Error.WriteLine($loadMessage)
    exit 1
}
$script:HealthLibraryPath = Join-Path -Path $PSScriptRoot -ChildPath 'lib\codex-account-health.ps1'
try {
    if (-not (Test-Path -LiteralPath $script:HealthLibraryPath -PathType Leaf)) { throw ('檔案不存在：{0}' -f $script:HealthLibraryPath) }
    . $script:HealthLibraryPath
}
catch {
    $loadMessage = 'SelectorHealthLibraryUnavailable：無法載入帳號健康記錄共用函式檔 {0}：{1}' -f $script:HealthLibraryPath, $_.Exception.Message
    if ($MyInvocation.InvocationName -eq '.') { throw $loadMessage }
    [Console]::Error.WriteLine($loadMessage)
    exit 1
}
$script:AgyHealthLibraryPath = Join-Path -Path $PSScriptRoot -ChildPath 'lib\agy-health.ps1'
try {
    if (-not (Test-Path -LiteralPath $script:AgyHealthLibraryPath -PathType Leaf)) { throw ('檔案不存在：{0}' -f $script:AgyHealthLibraryPath) }
    . $script:AgyHealthLibraryPath
}
catch {
    $loadMessage = 'SelectorAgyHealthLibraryUnavailable：無法載入 agy 健康記錄共用函式檔 {0}：{1}' -f $script:AgyHealthLibraryPath, $_.Exception.Message
    if ($MyInvocation.InvocationName -eq '.') { throw $loadMessage }
    [Console]::Error.WriteLine($loadMessage)
    exit 1
}
$script:AsciiJsonLibraryPath = Join-Path -Path $PSScriptRoot -ChildPath 'lib\ascii-json.ps1'
try {
    if (-not (Test-Path -LiteralPath $script:AsciiJsonLibraryPath -PathType Leaf)) { throw ('檔案不存在：{0}' -f $script:AsciiJsonLibraryPath) }
    . $script:AsciiJsonLibraryPath
}
catch {
    $loadMessage = 'SelectorAsciiJsonLibraryUnavailable：無法載入 JSON 跳脫共用函式檔 {0}：{1}' -f $script:AsciiJsonLibraryPath, $_.Exception.Message
    if ($MyInvocation.InvocationName -eq '.') { throw $loadMessage }
    [Console]::Error.WriteLine($loadMessage)
    exit 1
}

function New-SelectorError {
    param(
        [Parameter(Mandatory)]
        [string]$Code,

        [Parameter(Mandatory)]
        [string]$Message,

        [Parameter(Mandatory)]
        [int]$ExitCode
    )

    $exception = New-Object -TypeName System.Exception -ArgumentList ('{0}：{1}' -f $Code, $Message)
    $exception.Data['Code'] = $Code
    $exception.Data['ExitCode'] = $ExitCode
    return $exception
}

function Split-ListArgument {
    param([string[]]$Value)

    $result = New-Object 'System.Collections.Generic.List[string]'
    foreach ($item in @($Value)) {
        if ($null -eq $item) { continue }
        foreach ($part in ($item -split '[,;\s]+')) {
            if (-not [string]::IsNullOrWhiteSpace($part) -and -not $result.Contains($part)) { $result.Add($part) }
        }
    }
    return , $result.ToArray()
}

function ConvertTo-FlagValue {
    param([string]$Name, [string]$Value)

    if ($Value -ieq 'true') { return $true }
    if ($Value -ieq 'false') { return $false }
    throw (New-SelectorError -Code 'SelectorFlagMissing' -Message ('旗標 {0} 的值必須為 true 或 false：{1}' -f $Name, $Value) -ExitCode 2)
}

function Get-ExclusionReason {
    param($Executor, [string]$TypeName, $Flags, [string[]]$EffectiveTags)

    # 必要條件：受理類型、onlyForTags 全部出現在有效標籤、硬能力涵蓋有效標籤、when 全部符合。回傳 $null 表示是候選。
    if ($Executor.Accepts -notcontains $TypeName) { return 'type-not-accepted' }
    # onlyForTags：只在任務明確要求該標籤時才是候選（硬能力標籤的專用執行者，例如畫面設計的 antigravity）。
    $notRequested = @(@($Executor.OnlyForTags) | Where-Object { $EffectiveTags -notcontains $_ })
    if ($notRequested.Count -gt 0) { return ('tag-required:{0}' -f ($notRequested -join ',')) }
    $missing = @($EffectiveTags | Where-Object { $Executor.Tags -notcontains $_ })
    if ($missing.Count -gt 0) { return ('tag-missing:{0}' -f ($missing -join ',')) }
    foreach ($key in $Executor.When.Keys) {
        if (-not $Flags.ContainsKey($key) -or $Flags[$key] -ne $Executor.When[$key]) { return ('when-mismatch:{0}' -f $key) }
    }
    return $null
}

function Test-PreferenceMet {
    param($Executor, [string]$Preference)

    return ($Executor.Tags -contains $Preference)
}

function ConvertTo-HealthUntilText {
    param($Value)

    if ($null -eq $Value) { return $null }
    return ([DateTimeOffset]$Value).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-ExecutorSelection {
    param($Registry, [string]$TypeName, $Flags, [string[]]$EffectiveTags, [string[]]$Preferences, [string[]]$OfflineIds, $IncompleteCounts, $HealthContext, $AgyHealthContext = $null)

    $typeDef = $Registry.Types[$TypeName]
    # 可略過：類型宣告 skippable，或任務有效標籤與類型的 skippableWhenTags 有交集（例如外部審查）。
    $isSkippable = ($typeDef.Skippable -or @($EffectiveTags | Where-Object { @($typeDef.SkippableWhenTags) -ccontains $_ }).Count -gt 0)
    $reasons = @{}
    $ranked = New-Object 'System.Collections.Generic.List[object]'
    foreach ($executor in @($Registry.Executors)) {
        $excluded = Get-ExclusionReason -Executor $executor -TypeName $TypeName -Flags $Flags -EffectiveTags $EffectiveTags
        if ($null -ne $excluded) { $reasons[$executor.Id] = $excluded; continue }
        # 排序鍵：每個優先條件一位，滿足為 0、未滿足為 1，依重要性由高到低；字串比較即逐項比較。
        $unmet = @($Preferences | Where-Object { -not (Test-PreferenceMet -Executor $executor -Preference $_) })
        $key = (@($Preferences | ForEach-Object { if ($unmet -ccontains $_) { '1' } else { '0' } }) -join '')
        # 有效排序值：執行者對該類型另有 orderByType 時以它為準，否則為 order。
        $effectiveOrder = $executor.Order
        if ($executor.OrderByType.Contains($TypeName)) { $effectiveOrder = $executor.OrderByType[$TypeName] }
        $ranked.Add([pscustomobject]@{ Executor = $executor; Unmet = $unmet; Key = $key; EffectiveOrder = $effectiveOrder })
    }
    # 先依優先條件的鍵，再依有效排序值；Sort-Object -Stable 保留完全相同者的原順序。
    $candidates = @($ranked.ToArray() | Sort-Object -Property Key, EffectiveOrder -Stable)

    $chosen = $null
    $skipped = @()
    $hitIncompleteLimit = $false
    $hitHealth = $false
    $hitAgyHealth = $false
    foreach ($candidate in $candidates) {
        $id = $candidate.Executor.Id
        if ($null -ne $chosen) { $reasons[$id] = 'eligible-lower-priority'; continue }
        if ($OfflineIds -contains $id) {
            $reasons[$id] = 'offline'
            $skipped += , ([ordered]@{ id = $id; reason = 'offline' })
            continue
        }
        # 帳號健康記錄：Codex 執行者的檔位在全部登記帳號上都不可用時視同離線略過，Claude 執行者不受影響。
        if ($candidate.Executor.Platform -eq 'codex' -and $null -ne $HealthContext) {
            $fallbackModels = @()
            if ($null -ne $candidate.Executor.ProfileSettings -and $candidate.Executor.ProfileSettings.Contains('fallbackModels')) { $fallbackModels = @($candidate.Executor.ProfileSettings['fallbackModels']) }
            $block = Get-CodexExecutorHealthBlock -Account @($HealthContext.accounts) -Entry @($HealthContext.entries) -Profile $candidate.Executor.Profile -FallbackModel $fallbackModels
            if ([bool]$block.blocked) {
                $reasons[$id] = $script:HealthReasonCode
                $skipped += , ([ordered]@{ id = $id; reason = $script:HealthReasonCode; kinds = @($block.kinds); until_utc = (ConvertTo-HealthUntilText -Value $block.until_utc) })
                $hitHealth = $true
                continue
            }
        }
        # agy 健康記錄：額度用完擋下全部 antigravity 執行者，model 不支援只擋 model 相同者。其他平台的執行者不受影響。
        if ($candidate.Executor.Platform -eq 'antigravity' -and $null -ne $AgyHealthContext) {
            $agyBlock = Get-AgyExecutorHealthBlock -Entry @($AgyHealthContext.entries) -Model $candidate.Executor.Model
            if ([bool]$agyBlock.blocked) {
                $reasons[$id] = $script:AgyHealthReasonCode
                $skipped += , ([ordered]@{ id = $id; reason = $script:AgyHealthReasonCode; kinds = @($agyBlock.kinds); until_utc = (ConvertTo-HealthUntilText -Value $agyBlock.until_utc) })
                $hitAgyHealth = $true
                continue
            }
        }
        # 有效上限：執行者對該類型另有 maxIncompleteByType 時以它為準，否則為登錄表 maxIncomplete。
        $effectiveLimit = $Registry.MaxIncomplete
        if ($candidate.Executor.MaxIncompleteByType.Contains($TypeName)) { $effectiveLimit = $candidate.Executor.MaxIncompleteByType[$TypeName] }
        if ($IncompleteCounts.ContainsKey($id) -and $IncompleteCounts[$id] -ge $effectiveLimit) {
            $reasons[$id] = 'incomplete-limit'
            $skipped += , ([ordered]@{ id = $id; reason = 'incomplete-limit' })
            $hitIncompleteLimit = $true
            continue
        }
        $chosen = $candidate
        $reasons[$id] = 'selected'
    }

    if ($null -ne $chosen) { $status = 'selected'; $reason = 'best-match' }
    elseif ($candidates.Count -eq 0) { $status = $(if ($isSkippable) { 'omitted' } else { 'stopped' }); $reason = 'no-eligible-executor' }
    elseif ($hitIncompleteLimit) { $status = $(if ($isSkippable) { 'omitted' } else { 'needs-user-decision' }); $reason = 'all-candidates-exhausted' }
    else { $status = $(if ($isSkippable) { 'omitted' } else { 'stopped' }); $reason = $(if ($hitHealth) { $script:HealthReasonCode } elseif ($hitAgyHealth) { $script:AgyHealthReasonCode } else { 'offline' }) }

    $considered = @()
    foreach ($executor in @($Registry.Executors)) {
        $considered += , ([ordered]@{ id = $executor.Id; reason = $reasons[$executor.Id] })
    }
    return [pscustomobject]@{
        Status           = $status
        Executor         = $(if ($null -ne $chosen) { $chosen.Executor } else { $null })
        UnmetPreferences = $(if ($null -ne $chosen) { @($chosen.Unmet) } else { @() })
        Candidates       = @($candidates | ForEach-Object { $_.Executor.Id })
        Skipped          = $skipped
        Reason           = $reason
        Considered       = $considered
    }
}

function Format-YesNo {
    param([bool]$Value)

    if ($Value) { return '是' }
    return '否'
}

function Get-DispatchLine {
    param($Selection, [string]$TypeName, $TypeDef, $Flags, [string]$LabelText)

    $verb = $TypeName
    if ($script:TypeVerbs.ContainsKey($TypeName)) { $verb = $script:TypeVerbs[$TypeName] }
    $detail = New-Object 'System.Collections.Generic.List[string]'
    if (-not [string]::IsNullOrWhiteSpace($LabelText)) { $detail.Add($LabelText.Trim()) }
    $detail.Add($verb)
    $phrases = New-Object 'System.Collections.Generic.List[string]'
    foreach ($flag in @($TypeDef.RequiredFlags)) {
        $key = '{0}={1}' -f $flag, $Flags[$flag]
        if ($script:FlagPhrases.ContainsKey($key)) { $phrases.Add($script:FlagPhrases[$key]) }
        else { $phrases.Add(('{0}={1}' -f $flag, (Format-YesNo $Flags[$flag]))) }
    }
    if ($phrases.Count -gt 0) { $detail.Add($phrases -join '、') }
    $text = $detail -join '，'

    $name = '無'
    if ($null -ne $Selection.Executor) { $name = $Selection.Executor.Display }
    $head = switch ($Selection.Status) {
        'selected' { '交給 {0}' -f $name }
        'needs-user-decision' { '需你決定，目前沒有可交付的執行者' }
        'stopped' { '停止，沒有可用的執行者' }
        'omitted' { '不執行，沒有可用的執行者，這項工作可以不做' }
    }
    $line = '[派工] {0}：{1}' -f $head, $text
    if (@($Selection.UnmetPreferences).Count -gt 0) {
        $names = @($Selection.UnmetPreferences | ForEach-Object { '未滿足優先條件 {0}' -f $_ })
        $line += '；' + ($names -join '、')
    }
    if (@($Selection.Skipped).Count -gt 0) {
        $items = @($Selection.Skipped | ForEach-Object {
                $reason = $_.reason
                if ($reason -eq $script:HealthReasonCode) {
                    $phraseKey = if (@($_.kinds) -contains 'usage-limit' -and @($_.kinds) -contains 'model-not-supported') { 'both' } elseif (@($_.kinds) -contains 'usage-limit') { 'usage-limit' } else { 'model-not-supported' }
                    $reason = $script:HealthKindPhrases[$phraseKey]
                    if (-not [string]::IsNullOrWhiteSpace([string]$_.until_utc)) {
                        $until = [DateTimeOffset]::Parse([string]$_.until_utc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal)
                        $reason += '，記錄至 ' + $until.ToLocalTime().ToString('MM/dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) + ' 到期'
                    }
                }
                elseif ($reason -eq $script:AgyHealthReasonCode) {
                    $phraseKey = if (@($_.kinds) -contains 'usage-limit' -and @($_.kinds) -contains 'model-not-supported') { 'both' } elseif (@($_.kinds) -contains 'usage-limit') { 'usage-limit' } else { 'model-not-supported' }
                    $reason = $script:AgyHealthKindPhrases[$phraseKey]
                    if (-not [string]::IsNullOrWhiteSpace([string]$_.until_utc)) {
                        $until = [DateTimeOffset]::Parse([string]$_.until_utc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal)
                        $reason += '，記錄至 ' + $until.ToLocalTime().ToString('MM/dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) + ' 到期'
                    }
                }
                elseif ($script:SkipReasonPhrases.ContainsKey($reason)) { $reason = $script:SkipReasonPhrases[$reason] }
                '{0}（{1}）' -f $_.id, $reason
            })
        $line += '；已略過 ' + ($items -join '、')
    }
    return $line
}

function Get-StatusExitCode {
    param([string]$Status)

    switch ($Status) {
        'selected' { return 0 }
        'needs-user-decision' { return 10 }
        'omitted' { return 21 }
        'stopped' { return 22 }
    }
    return 1
}

function Get-DescribeDocument {
    param($Registry)

    $typeRows = @()
    foreach ($type in $Registry.Types.Values) {
        $typeRows += , ([ordered]@{
                name              = $type.Name
                requiredFlags     = @($type.RequiredFlags)
                impliedTags       = @($type.ImpliedTags)
                forbiddenTags     = @($type.ForbiddenTags)
                preferred         = @($type.Preferred)
                skippable         = [bool]$type.Skippable
                skippableWhenTags = @($type.SkippableWhenTags)
            })
    }
    $executorRows = @()
    foreach ($executor in $Registry.Executors) {
        $row = [ordered]@{
            id       = $executor.Id
            display  = $executor.Display
            platform = $executor.Platform
            family   = $executor.Family
            accepts  = @($executor.Accepts)
            tags     = @($executor.Tags)
            when     = $executor.When
            order    = $executor.Order
        }
        switch ($executor.Platform) {
            'claude' { $row['model'] = $executor.Model; $row['selfRepair'] = $executor.SelfRepair }
            'antigravity' { $row['model'] = $executor.Model; $row['effort'] = $executor.Effort; $row['entry'] = $executor.Entry }
            default { $row['profile'] = $executor.Profile; $row['entry'] = $executor.Entry; $row['profileSettings'] = $executor.ProfileSettings }
        }
        if (@($executor.OnlyForTags).Count -gt 0) { $row['onlyForTags'] = @($executor.OnlyForTags) }
        if ($executor.MaxIncompleteByType.Count -gt 0) { $row['maxIncompleteByType'] = $executor.MaxIncompleteByType }
        if ($executor.OrderByType.Count -gt 0) { $row['orderByType'] = $executor.OrderByType }
        $executorRows += , $row
    }
    $document = [ordered]@{
        schema        = $script:DescribeSchema
        tags          = [ordered]@{ hard = @($Registry.HardTags) }
        flags         = @($Registry.Flags)
        maxIncomplete = $Registry.MaxIncomplete
        types         = $typeRows
        executors     = $executorRows
    }
    if (@($Registry.AgyEfforts).Count -gt 0) { $document['agyEfforts'] = @($Registry.AgyEfforts) }
    return $document
}

function Invoke-Selector {
    if ($script:DeepFlagProvided) {
        throw (New-SelectorError -Code 'SelectorFlagRemoved' -Message '旗標 Deep 已移除，type=review 不再依旗標選擇檔位，請移除 -Deep。' -ExitCode 2)
    }
    if ($script:ImplementerFamilyProvided) {
        throw (New-SelectorError -Code 'SelectorFlagRemoved' -Message '參數 ImplementerFamily 已移除，審查改為內部兩層，不再以實作者家族選派，請移除 -ImplementerFamily；外部審查請改用 -Tags external-review。' -ExitCode 2)
    }
    if ($script:EscalateFromProvided) {
        throw (New-SelectorError -Code 'SelectorFlagRemoved' -Message '參數 EscalateFrom 已移除，請改以 -Incomplete <執行者 id>:<未完成次數> 傳入，由候選排序決定下一位。' -ExitCode 2)
    }
    if ($null -ne $RemainingArgument -and @($RemainingArgument).Count -gt 0) {
        throw (New-SelectorError -Code 'SelectorParameterBinding' -Message ('偵測到多餘的位置參數：{0}。-Tags、-Prefer、-Offline 與 -Incomplete 的多個值請以逗號連接且不含空白，例如 -Offline codex-test,codex-review' -f (@($RemainingArgument) -join ' ')) -ExitCode 2)
    }
    $path = $RegistryPath
    if ([string]::IsNullOrWhiteSpace($path)) { $path = Join-Path -Path $PSScriptRoot -ChildPath 'dispatch\executor-registry.json' }
    $registry = Read-ExecutorRegistry -Path $path

    if ($Describe) {
        return [pscustomobject]@{ Json = (ConvertTo-AsciiJson -Json ((Get-DescribeDocument -Registry $registry) | ConvertTo-Json -Depth 6)); ExitCode = 0 }
    }

    # 帳號健康記錄判定用的現在時間：未提供時為系統時鐘，提供時須為可解析的 ISO 8601 時間。
    $now = [DateTimeOffset]::UtcNow
    if ($script:NowUtcProvided) {
        $parsedNow = [DateTimeOffset]::MinValue
        if ([string]::IsNullOrWhiteSpace($NowUtc) -or -not [DateTimeOffset]::TryParse($NowUtc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsedNow)) {
            throw (New-SelectorError -Code 'SelectorNowInvalid' -Message ('-NowUtc 必須是可解析的 ISO 8601 時間：{0}' -f $NowUtc) -ExitCode 2)
        }
        $now = $parsedNow
    }

    if ([string]::IsNullOrWhiteSpace($Type) -or -not $registry.Types.Contains($Type)) {
        throw (New-SelectorError -Code 'SelectorTypeInvalid' -Message ('未知的任務類型：{0}。可用類型：{1}' -f $Type, (@($registry.Types.Keys) -join ', ')) -ExitCode 2)
    }
    $typeDef = $registry.Types[$Type]

    $provided = [ordered]@{ E = $E; T = $T }
    $flags = @{}
    foreach ($flag in @($registry.Flags)) {
        $value = $null
        if ($provided.Contains($flag)) { $value = $provided[$flag] }
        $isRequired = ($typeDef.RequiredFlags -contains $flag)
        $isProvided = -not [string]::IsNullOrWhiteSpace($value)
        if ($isRequired -and -not $isProvided) {
            throw (New-SelectorError -Code 'SelectorFlagMissing' -Message ('類型 {0} 必須提供旗標 {1}' -f $Type, $flag) -ExitCode 2)
        }
        if (-not $isRequired -and $isProvided) {
            throw (New-SelectorError -Code 'SelectorFlagNotAllowed' -Message ('類型 {0} 不接受旗標 {1}' -f $Type, $flag) -ExitCode 2)
        }
        if ($isProvided) { $flags[$flag] = ConvertTo-FlagValue -Name $flag -Value $value }
    }

    $requestedTags = Split-ListArgument -Value $Tags
    foreach ($tag in $requestedTags) {
        if (@($registry.HardTags) -cnotcontains $tag) {
            throw (New-SelectorError -Code 'SelectorTagInvalid' -Message ('未知的硬能力標籤：{0}。可用標籤：{1}' -f $tag, (@($registry.HardTags) -join ', ')) -ExitCode 2)
        }
        if ($typeDef.ForbiddenTags -contains $tag) {
            throw (New-SelectorError -Code 'SelectorTagNotAllowed' -Message ('類型 {0} 不得使用標籤 {1}' -f $Type, $tag) -ExitCode 2)
        }
    }
    $effectiveTags = @($registry.HardTags | Where-Object { $requestedTags -contains $_ -or $typeDef.ImpliedTags -contains $_ })

    # 有效優先條件：類型的 preferred 在前，任務以 -Prefer 追加者在後。
    $preferences = New-Object 'System.Collections.Generic.List[string]'
    foreach ($item in @($typeDef.Preferred)) { $preferences.Add($item) }
    foreach ($item in (Split-ListArgument -Value $Prefer)) {
        if (@($registry.HardTags) -cnotcontains $item) {
            throw (New-SelectorError -Code 'SelectorPreferInvalid' -Message ('未知的優先條件：{0}。可用值：{1}' -f $item, (@($registry.HardTags) -join ', ')) -ExitCode 2)
        }
        if (-not $preferences.Contains($item)) { $preferences.Add($item) }
    }

    $offlineIds = Split-ListArgument -Value $Offline
    foreach ($id in $offlineIds) {
        if (-not $registry.ById.ContainsKey($id)) {
            throw (New-SelectorError -Code 'SelectorExecutorUnknown' -Message ('-Offline 含未知的執行者 id：{0}' -f $id) -ExitCode 2)
        }
    }

    # 不經 Split-ListArgument：它會先去掉完全相同的項目，同一 id 重複時就看不出來。
    $incompleteEntries = @(@($Incomplete) | Where-Object { $null -ne $_ } | ForEach-Object { $_ -split '[,;\s]+' } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $incompleteCounts = [ordered]@{}
    foreach ($entry in $incompleteEntries) {
        $match = [regex]::Match($entry, '^(?<id>[^:]+):(?<count>[0-9]+)$')
        # 次數上限與登錄表 maxIncomplete 的上限相同；位數先擋下，避免超大數字轉型失敗。
        if (-not $match.Success -or $match.Groups['count'].Value.Length -gt 9 -or [long]$match.Groups['count'].Value -gt $registry.IncompleteLimit) {
            throw (New-SelectorError -Code 'SelectorIncompleteInvalid' -Message ('-Incomplete 的格式必須為 <執行者 id>:<0 至 {0} 的整數>：{1}' -f $registry.IncompleteLimit, $entry) -ExitCode 2)
        }
        $id = $match.Groups['id'].Value
        if (-not $registry.ById.ContainsKey($id)) {
            throw (New-SelectorError -Code 'SelectorExecutorUnknown' -Message ('-Incomplete 含未知的執行者 id：{0}' -f $id) -ExitCode 2)
        }
        if ($incompleteCounts.Contains($id)) {
            throw (New-SelectorError -Code 'SelectorIncompleteInvalid' -Message ('-Incomplete 的執行者 id 重複：{0}' -f $id) -ExitCode 2)
        }
        $incompleteCounts[$id] = [int]$match.Groups['count'].Value
    }
    $incompleteLookup = @{}
    foreach ($id in $incompleteCounts.Keys) { $incompleteLookup[$id] = $incompleteCounts[$id] }

    # 健康狀態檔取 machine.json 同目錄的 codex-account-health.json。路徑解不出、machine.json 不可讀、狀態檔不存在或內容無效時視為沒有記錄。
    $healthSource = 'none'
    $healthPath = $null
    if ($script:MachineConfigPathProvided -and -not [string]::IsNullOrWhiteSpace($MachineConfigPath)) {
        $healthSource = 'param'
        $healthPath = $MachineConfigPath
    }
    else {
        $resolvedPath = Resolve-CodexMainMachineConfigPath -StartDirectory $PSScriptRoot
        if (-not [string]::IsNullOrWhiteSpace($resolvedPath)) { $healthSource = 'resolved'; $healthPath = $resolvedPath }
    }
    $healthContext = $null
    if ($null -ne $healthPath) { $healthContext = Get-CodexHealthContext -MachineConfigPath $healthPath -NowUtc $now }
    # agy 健康狀態檔與 machine.json 同目錄。目錄解不出時視為沒有記錄。
    $agyHealthContext = $null
    if ($null -ne $healthPath) {
        $agyHealthDirectory = $null
        try { $agyHealthDirectory = Split-Path -Parent ([IO.Path]::GetFullPath($healthPath)) } catch { $agyHealthDirectory = $null }
        if (-not [string]::IsNullOrWhiteSpace($agyHealthDirectory)) { $agyHealthContext = Get-AgyHealthContext -HealthDirectory $agyHealthDirectory -NowUtc $now }
    }

    $selection = Get-ExecutorSelection -Registry $registry -TypeName $Type -Flags $flags -EffectiveTags $effectiveTags -Preferences $preferences.ToArray() -OfflineIds $offlineIds -IncompleteCounts $incompleteLookup -HealthContext $healthContext -AgyHealthContext $agyHealthContext

    $labels = [ordered]@{}
    foreach ($flag in @($registry.Flags)) { if ($flags.ContainsKey($flag)) { $labels[$flag] = $flags[$flag] } }
    $labels['tags'] = @($effectiveTags)
    $labels['prefer'] = @($preferences.ToArray())
    $labels['offline'] = @($offlineIds)
    $labels['incomplete'] = $incompleteCounts
    $labels['health'] = [ordered]@{
        source = $healthSource
        state = $(if ($null -ne $healthContext) { [string]$healthContext.state } else { 'unresolved' })
        path = $(if ($null -ne $healthContext -and -not [string]::IsNullOrEmpty([string]$healthContext.path)) { [string]$healthContext.path } else { $null })
        nowUtc = $now.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
    }

    $labels['agyHealth'] = [ordered]@{
        state = $(if ($null -ne $agyHealthContext) { [string]$agyHealthContext.state } else { 'unresolved' })
        path = $(if ($null -ne $agyHealthContext -and -not [string]::IsNullOrEmpty([string]$agyHealthContext.path)) { [string]$agyHealthContext.path } else { $null })
    }

    $executorNode = $null
    if ($null -ne $selection.Executor) {
        $executorNode = [ordered]@{ id = $selection.Executor.Id; display = $selection.Executor.Display; platform = $selection.Executor.Platform }
        switch ($selection.Executor.Platform) {
            'claude' { $executorNode['model'] = $selection.Executor.Model; $executorNode['selfRepair'] = $selection.Executor.SelfRepair }
            'antigravity' { $executorNode['model'] = $selection.Executor.Model; $executorNode['effort'] = $selection.Executor.Effort; $executorNode['entry'] = $selection.Executor.Entry }
            default { $executorNode['profile'] = $selection.Executor.Profile; $executorNode['entry'] = $selection.Executor.Entry }
        }
        $executorNode['order'] = $selection.Executor.Order
    }
    $document = [ordered]@{
        schema               = $script:SelectionSchema
        status               = $selection.Status
        type                 = $Type
        labels               = $labels
        executor             = $executorNode
        unmetPreferences     = @($selection.UnmetPreferences)
        candidates           = @($selection.Candidates)
        skipped              = @($selection.Skipped)
        requiresUserDecision = ($selection.Status -eq 'needs-user-decision')
        reason               = $selection.Reason
        considered           = @($selection.Considered)
        dispatchLine         = (Get-DispatchLine -Selection $selection -TypeName $Type -TypeDef $typeDef -Flags $flags -LabelText $Label)
        # 派工未完成、被拒絕或離線時的處置規則，位置相對於 repo 根目錄。
        handlingReference    = 'skills/executor-selection/references/dispatch-outcomes.md'
    }
    return [pscustomobject]@{ Json = (ConvertTo-AsciiJson -Json ($document | ConvertTo-Json -Depth 6)); ExitCode = (Get-StatusExitCode -Status $selection.Status) }
}

if ($MyInvocation.InvocationName -ne '.') {
    try {
        $result = Invoke-Selector
        Write-Output $result.Json
        exit $result.ExitCode
    }
    catch {
        if (-not $_.Exception.Data.Contains('Code')) {
            [Console]::Error.WriteLine(('SelectorInternalError：{0}' -f $_.Exception.Message))
            exit 1
        }
        [Console]::Error.WriteLine($_.Exception.Message)
        exit $_.Exception.Data['ExitCode']
    }
}
