#Requires -Version 7.0
# 執行者登錄表（scripts\dispatch\executor-registry.json）的讀取與結構驗證。登錄表的結構與值驗證規則只存在本檔。
# 由 Select-DispatchExecutor.ps1 與 codex-run\45-profile-sync.ps1 以 dot-source 載入，兩者取得同一份已驗證的物件。
# 本檔只定義函式，載入時不設定任何變數，函式不依賴呼叫端的變數，也不 dot-source 其他檔案。
# 與選派入口相同，只讀登錄表，不寫檔、不呼叫網路、不讀取環境變數（Test-SelectDispatchExecutor.ps1 的 S03 同時掃描本檔）。

function New-ExecutorRegistryError {
    param(
        [Parameter(Mandatory)]
        [string]$Code,

        [Parameter(Mandatory)]
        [string]$Message,

        [int]$ExitCode = 3
    )

    # Data 的 Code 與 ExitCode 是選派入口 stderr 首段與結束碼的來源。
    $exception = New-Object -TypeName System.Exception -ArgumentList ('{0}：{1}' -f $Code, $Message)
    $exception.Data['Code'] = $Code
    $exception.Data['ExitCode'] = $ExitCode
    return $exception
}

function Get-ExecutorRegistryProperty {
    param($Object, [string]$Name)

    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-ExecutorRegistryList {
    param($Object, [string]$Name)

    $value = Get-ExecutorRegistryProperty -Object $Object -Name $Name
    if ($null -eq $value) { return , @() }
    return , @($value)
}

function Test-ExecutorRegistryStringArray {
    param($Value)

    foreach ($item in @($Value)) {
        if ($item -isnot [string] -or [string]::IsNullOrWhiteSpace($item)) { return $false }
    }
    return $true
}

function Test-ExecutorRegistryArrayProperty {
    param($Object, [string]$Name)

    # 欄位不存在，或原始 JSON 值為陣列時回傳 $true。單一字串等純量回傳 $false。
    # 須在 Get-ExecutorRegistryList 之前檢查，後者會把純量包成單元素陣列。
    if ($null -eq $Object) { return $true }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $true }
    return ($property.Value -is [array])
}

function Get-ExecutorRegistryIncompleteLimit {
    # 未完成次數的可表示上限。登錄表 maxIncomplete 與選派入口 -Incomplete 的次數共用這個上限，兩者都以 Int32 保存。
    return 999
}

function Read-ExecutorRegistry {
    param([Parameter(Mandatory)][string]$Path)

    # 讀取並驗證登錄表，回傳已驗證的物件（見 ConvertTo-ExecutorRegistry）。
    # 檔案不存在以 SelectorRegistryNotFound、內容為空或不是 JSON 或結構不合法以 SelectorRegistryInvalid 失敗，兩者 ExitCode 皆為 3。
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw (New-ExecutorRegistryError -Code 'SelectorRegistryNotFound' -Message ('登錄表不存在：{0}' -f $Path))
    }
    $text = [System.IO.File]::ReadAllText($Path, (New-Object System.Text.UTF8Encoding($false)))
    if ([string]::IsNullOrWhiteSpace($text)) {
        throw (New-ExecutorRegistryError -Code 'SelectorRegistryInvalid' -Message ('登錄表為空：{0}' -f $Path))
    }
    try {
        $raw = $text | ConvertFrom-Json
    }
    catch {
        throw (New-ExecutorRegistryError -Code 'SelectorRegistryInvalid' -Message ('登錄表不是有效的 JSON：{0}' -f $_.Exception.Message))
    }
    return (ConvertTo-ExecutorRegistry -Raw $raw)
}

function ConvertTo-ExecutorRegistryMcpServer {
    param(
        [Parameter(Mandatory)][string]$ExecutorId,

        # 登錄表中的 mcpServers 原始節點（$null 表示沒有宣告）。
        $Node,

        # 錯誤訊息中最外層欄位的路徑。Codex 執行者為 profileSettings.mcpServers，antigravity 執行者為 mcpServers。
        [Parameter(Mandatory)][string]$FieldLabel
    )

    # 驗證並整理 mcpServers：只在該執行者掛上的 MCP 伺服器。鍵為伺服器名稱，值含 enabledTools（必填、非空）與選填的 command、args、envVars。
    # 省略 command 表示指令路徑因機器而異，由執行端依機器取得（Codex 為帳號目錄的 config.toml，antigravity 為入口讀取使用者的 Claude 設定）。
    # Codex 產生檔固定把核准模式設為 approve（codex exec 的核准政策為 never，未設定時 MCP 工具被拒），不提供其他值。
    # 回傳 ordered 字典，值為 { Name; Command; Args; EnvVars; EnabledTools }。無效時以 SelectorRegistryInvalid 失敗。
    $fail = {
        param([string]$Message)
        throw (New-ExecutorRegistryError -Code 'SelectorRegistryInvalid' -Message $Message)
    }
    $id = $ExecutorId
    $mcpServers = [ordered]@{}
    if ($null -eq $Node) { return $mcpServers }
    if ($Node -isnot [pscustomobject]) { & $fail ('執行者 {0} 的 {1} 必須為物件' -f $id, $FieldLabel) }
    # 字元集以 \z 結尾（$ 會放行結尾的換行）；另拒絕磁碟機路徑（含正斜線寫法）、絕對路徑與 .. 路徑節，機器相依的路徑不進登錄表。
    $mcpTokenPattern = '^(?![A-Za-z]:)(?!/)(?!.*(?:^|/)\.\.(?:/|\z))[A-Za-z0-9@._:/=+-]+\z'
    foreach ($serverProperty in $Node.PSObject.Properties) {
        $serverName = $serverProperty.Name
        $serverNode = $serverProperty.Value
        if ($serverName -cnotmatch '^[a-z0-9][a-z0-9_-]*$') { & $fail ('執行者 {0} 的 mcpServers 名稱 {1} 必須符合 ^[a-z0-9][a-z0-9_-]*$' -f $id, $serverName) }
        if ($serverNode -isnot [pscustomobject]) { & $fail ('執行者 {0} 的 mcpServers.{1} 必須為物件' -f $id, $serverName) }
        foreach ($serverKey in $serverNode.PSObject.Properties) {
            if (@('command', 'args', 'envVars', 'enabledTools') -cnotcontains $serverKey.Name) { & $fail ('執行者 {0} 的 mcpServers.{1} 含未知欄位 {2}' -f $id, $serverName, $serverKey.Name) }
        }
        $serverCommand = Get-ExecutorRegistryProperty $serverNode 'command'
        if ($null -ne $serverCommand -and ($serverCommand -isnot [string] -or $serverCommand -cnotmatch $mcpTokenPattern)) { & $fail ('執行者 {0} 的 mcpServers.{1}.command 必須為符合 {2} 的字串（機器相依的路徑不寫入登錄表，省略此欄位）' -f $id, $serverName, $mcpTokenPattern) }
        $serverLists = [ordered]@{}
        foreach ($listName in @('args', 'envVars', 'enabledTools')) {
            if (-not (Test-ExecutorRegistryArrayProperty $serverNode $listName)) { & $fail ('執行者 {0} 的 mcpServers.{1}.{2} 必須為陣列' -f $id, $serverName, $listName) }
            $listValue = Get-ExecutorRegistryList $serverNode $listName
            foreach ($listItem in $listValue) {
                if ($listItem -isnot [string] -or $listItem -cnotmatch $mcpTokenPattern) { & $fail ('執行者 {0} 的 mcpServers.{1}.{2} 必須為符合 {3} 的字串陣列' -f $id, $serverName, $listName, $mcpTokenPattern) }
            }
            if (@($listValue | Select-Object -Unique).Count -ne $listValue.Count) { & $fail ('執行者 {0} 的 mcpServers.{1}.{2} 有重複' -f $id, $serverName, $listName) }
            $serverLists[$listName] = [string[]]@($listValue)
        }
        if ($serverLists['enabledTools'].Count -eq 0) { & $fail ('執行者 {0} 的 mcpServers.{1}.enabledTools 不可為空（只開放需要的工具）' -f $id, $serverName) }
        if ($null -eq $serverCommand -and $serverLists['args'].Count -gt 0) { & $fail ('執行者 {0} 的 mcpServers.{1} 省略 command 時不得有 args' -f $id, $serverName) }
        $mcpServers[$serverName] = [pscustomobject]@{ Name = $serverName; Command = $serverCommand; Args = $serverLists['args']; EnvVars = $serverLists['envVars']; EnabledTools = $serverLists['enabledTools'] }
    }
    return $mcpServers
}

function ConvertTo-ExecutorRegistry {
    param($Raw)

    # 回傳物件：HardTags、Flags、CodexEfforts、AgyEfforts、RetiredProfiles、MaxIncomplete、IncompleteLimit、Types（依登錄表順序的 ordered 字典）、
    # Executors（依 order 排序，各節點的 OrderByType 為 ordered 字典，沒有宣告時為空）、ById。Codex 執行者的 ProfileSettings 是含 model、effort、subagentModel、subagentEffort（字串）
    # 與 fallbackModels（字串陣列，可為空）的 ordered 字典。Claude 執行者的 SelfRepair 是布林（驗證失敗時可否自行修正重跑），Codex 執行者為 $null。antigravity 執行者另有 McpServers（ordered 字典，同 Codex 的 mcpServers 結構，沒有宣告時為空），Claude 與 Codex 執行者的 McpServers 為空。
    $registrySchema = 'ai-agents.executor-registry.v1'
    $profileSettingKeys = @('model', 'effort', 'subagentModel', 'subagentEffort')
    $profileSettingOptionalKeys = @('fallbackModels', 'mcpServers')
    $modelPattern = '^[A-Za-z0-9][A-Za-z0-9._-]*$'
    # 已移除的欄位。出現時登錄表無效，避免舊設定被靜默忽略。
    $removedTypeKeys = @('crossFamily', 'degradable')
    $removedExecutorKeys = [ordered]@{
        escalationOnly = '下一位執行者由候選排序決定'
        escalatesTo    = '下一位執行者由候選排序決定'
        onOffline      = '下一位執行者由候選排序決定'
        gated          = '執行者不再有授權門檻'
    }
    $maxTagVocabulary = 9

    $fail = {
        param([string]$Message)
        throw (New-ExecutorRegistryError -Code 'SelectorRegistryInvalid' -Message $Message)
    }

    if ((Get-ExecutorRegistryProperty $Raw 'schema') -ne $registrySchema) { & $fail ('schema 必須為 {0}' -f $registrySchema) }

    $tagsNode = Get-ExecutorRegistryProperty $Raw 'tags'
    $hard = Get-ExecutorRegistryList $tagsNode 'hard'
    # tags.constraint（family 約束）已移除：審查預設由內部兩層承接，不再比較執行者與實作者的家族。出現時登錄表無效，避免舊設定被靜默忽略。
    if ($null -ne $tagsNode -and $null -ne $tagsNode.PSObject.Properties['constraint']) { & $fail 'tags.constraint 已移除（審查改為內部兩層，不再以家族約束選派），請刪除該欄位' }
    if ($hard.Count -eq 0 -or -not (Test-ExecutorRegistryStringArray $hard)) { & $fail 'tags.hard 必須為非空字串陣列' }
    if ($hard.Count -gt $maxTagVocabulary) { & $fail ('標籤詞彙合計 {0} 個，超過上限 {1}' -f $hard.Count, $maxTagVocabulary) }
    if (@($hard | Select-Object -Unique).Count -ne $hard.Count) { & $fail '標籤詞彙有重複' }

    # codexEfforts 是 Codex 檔位 effort 的允許清單（含 max，需 Codex 0.147 以上），retiredProfiles 是已退役的檔位名稱。兩者只放在登錄表。
    $codexEfforts = Get-ExecutorRegistryList $Raw 'codexEfforts'
    if (-not (Test-ExecutorRegistryStringArray $codexEfforts) -or @($codexEfforts | Where-Object { $_ -cnotmatch '^[a-z]+$' }).Count -gt 0) { & $fail 'codexEfforts 必須為小寫英文字串陣列' }
    $retiredProfiles = Get-ExecutorRegistryList $Raw 'retiredProfiles'
    if (-not (Test-ExecutorRegistryStringArray $retiredProfiles) -or @($retiredProfiles | Where-Object { $_ -cnotmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$' }).Count -gt 0) { & $fail 'retiredProfiles 必須為檔位名稱字串陣列' }

    # agyEfforts：antigravity 執行者 effort 的允許清單。有 antigravity 執行者時必須存在。
    $agyEfforts = Get-ExecutorRegistryList $Raw 'agyEfforts'
    if (-not (Test-ExecutorRegistryStringArray $agyEfforts) -or @($agyEfforts | Where-Object { $_ -cnotmatch '^[a-z]+$' }).Count -gt 0 -or @($agyEfforts | Select-Object -Unique).Count -ne $agyEfforts.Count) { & $fail 'agyEfforts 必須為不重複的小寫英文字串陣列' }
    $agyModelPattern = '^gemini-[A-Za-z0-9._-]*$'
    $agyModelSuffixPattern = '-(?:low|medium|high|xhigh|max)$'

    # maxIncomplete：同一任務內某執行者的未完成次數達到此值即不再選派給它。
    $maxIncomplete = Get-ExecutorRegistryProperty $Raw 'maxIncomplete'
    $incompleteLimit = Get-ExecutorRegistryIncompleteLimit
    if (($maxIncomplete -isnot [int] -and $maxIncomplete -isnot [long]) -or [long]$maxIncomplete -lt 1 -or [long]$maxIncomplete -gt $incompleteLimit) { & $fail ('maxIncomplete 必須為 1 至 {0} 的整數' -f $incompleteLimit) }

    $flags = Get-ExecutorRegistryList $Raw 'flags'
    if ($flags.Count -eq 0 -or -not (Test-ExecutorRegistryStringArray $flags) -or @($flags | Select-Object -Unique).Count -ne $flags.Count) { & $fail 'flags 必須為非空且不重複的字串陣列' }

    $typesNode = Get-ExecutorRegistryProperty $Raw 'types'
    if ($null -eq $typesNode -or @($typesNode.PSObject.Properties).Count -eq 0) { & $fail 'types 不得為空' }
    $types = [ordered]@{}
    foreach ($property in $typesNode.PSObject.Properties) {
        $name = $property.Name
        $node = $property.Value
        $required = Get-ExecutorRegistryList $node 'requiredFlags'
        $implied = Get-ExecutorRegistryList $node 'impliedTags'
        $forbidden = Get-ExecutorRegistryList $node 'forbiddenTags'
        if (-not (Test-ExecutorRegistryArrayProperty $node 'preferred')) { & $fail ('types.{0}.preferred 必須為陣列' -f $name) }
        $preferred = Get-ExecutorRegistryList $node 'preferred'
        # skippableWhenTags：選填，硬能力標籤陣列。任務有效標籤與之有交集時，視同類型 skippable（選派入口判定）。
        if (-not (Test-ExecutorRegistryArrayProperty $node 'skippableWhenTags')) { & $fail ('types.{0}.skippableWhenTags 必須為陣列' -f $name) }
        $skippableWhenTags = Get-ExecutorRegistryList $node 'skippableWhenTags'
        if (-not (Test-ExecutorRegistryStringArray $skippableWhenTags)) { & $fail ('types.{0}.skippableWhenTags 必須為字串陣列' -f $name) }
        foreach ($tag in $skippableWhenTags) { if ($hard -cnotcontains $tag) { & $fail ('types.{0}.skippableWhenTags 含未知硬能力 {1}' -f $name, $tag) } }
        if (@($skippableWhenTags | Select-Object -Unique).Count -ne $skippableWhenTags.Count) { & $fail ('types.{0}.skippableWhenTags 有重複' -f $name) }
        # skippable：選填布林，預設為否。為真時，沒有可選候選的這類工作可以不做。
        $skippable = $false
        if ($null -ne $node.PSObject.Properties['skippable']) {
            if ($node.skippable -isnot [bool]) { & $fail ('types.{0}.skippable 必須為布林' -f $name) }
            $skippable = [bool]$node.skippable
        }
        foreach ($removedKey in $removedTypeKeys) { if ($null -ne $node.PSObject.Properties[$removedKey]) { & $fail ('types.{0}.{1} 已移除，優先條件請改用 preferred' -f $name, $removedKey) } }
        foreach ($flag in $required) { if ($flags -notcontains $flag) { & $fail ('types.{0}.requiredFlags 含未知旗標 {1}' -f $name, $flag) } }
        foreach ($tag in $implied) { if ($hard -notcontains $tag) { & $fail ('types.{0}.impliedTags 含未知硬能力 {1}' -f $name, $tag) } }
        foreach ($tag in $forbidden) { if ($hard -notcontains $tag) { & $fail ('types.{0}.forbiddenTags 含未知硬能力 {1}' -f $name, $tag) } }
        if (-not (Test-ExecutorRegistryStringArray $preferred)) { & $fail ('types.{0}.preferred 必須為字串陣列' -f $name) }
        foreach ($tag in $preferred) {
            if ($hard -cnotcontains $tag) { & $fail ('types.{0}.preferred 含未知的優先條件 {1}' -f $name, $tag) }
        }
        if (@($preferred | Select-Object -Unique).Count -ne $preferred.Count) { & $fail ('types.{0}.preferred 有重複' -f $name) }
        $types[$name] = [pscustomobject]@{
            Name              = $name
            RequiredFlags     = $required
            ImpliedTags       = $implied
            ForbiddenTags     = $forbidden
            Preferred         = $preferred
            Skippable         = $skippable
            SkippableWhenTags = $skippableWhenTags
        }
    }

    $executorNodes = Get-ExecutorRegistryList $Raw 'executors'
    if ($executorNodes.Count -eq 0) { & $fail 'executors 不得為空' }
    $executors = New-Object 'System.Collections.Generic.List[object]'
    $ids = @{}
    $orders = @{}
    $profiles = @{}
    foreach ($node in $executorNodes) {
        $id = Get-ExecutorRegistryProperty $node 'id'
        if ($id -isnot [string] -or $id -cnotmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$') { & $fail 'executors[].id 必須為符合 ^[a-z0-9]+(?:-[a-z0-9]+)*$ 的字串' }
        if ($ids.ContainsKey($id)) { & $fail ('執行者 id 重複：{0}' -f $id) }
        foreach ($removedKey in $removedExecutorKeys.Keys) { if ($null -ne $node.PSObject.Properties[$removedKey]) { & $fail ('執行者 {0} 的 {1} 已移除；{2}' -f $id, $removedKey, $removedExecutorKeys[$removedKey]) } }
        $ids[$id] = $true
        $order = Get-ExecutorRegistryProperty $node 'order'
        if ($order -isnot [int] -and $order -isnot [long]) { & $fail ('執行者 {0} 的 order 必須為整數' -f $id) }
        if ($orders.ContainsKey([long]$order)) { & $fail ('排序值重複：{0}' -f $order) }
        $orders[[long]$order] = $true
        $platform = Get-ExecutorRegistryProperty $node 'platform'
        if (@('claude', 'codex', 'antigravity') -cnotcontains $platform) { & $fail ('執行者 {0} 的 platform 必須為 claude、codex 或 antigravity' -f $id) }
        $model = Get-ExecutorRegistryProperty $node 'model'
        $profile = Get-ExecutorRegistryProperty $node 'profile'
        $entry = Get-ExecutorRegistryProperty $node 'entry'
        $profileSettings = $null
        if (($platform -ceq 'claude' -or $platform -ceq 'antigravity') -and ($model -isnot [string] -or [string]::IsNullOrWhiteSpace($model))) { & $fail ('執行者 {0} 缺少 model' -f $id) }
        $effort = $null
        $agyMcpServers = [ordered]@{}
        $selfRepair = Get-ExecutorRegistryProperty $node 'selfRepair'
        if ($platform -ceq 'claude' -and $selfRepair -isnot [bool]) { & $fail ('執行者 {0} 缺少 selfRepair，或 selfRepair 不是布林' -f $id) }
        if ($platform -ceq 'codex' -and $null -ne $node.PSObject.Properties['selfRepair']) { & $fail ('Codex 執行者 {0} 不得有 selfRepair 欄位' -f $id) }
        if ($platform -ceq 'antigravity') {
            # antigravity：model 為 Gemini 基底名稱（不帶層級後綴，agy 拒絕帶後綴的 model 與 --effort 並用），effort 必填且在頂層 agyEfforts 內，
            # family 固定為 gemini，entry 必填，不得有 selfRepair、profile、profileSettings。
            foreach ($forbiddenKey in @('selfRepair', 'profile', 'profileSettings')) {
                if ($null -ne $node.PSObject.Properties[$forbiddenKey]) { & $fail ('Antigravity 執行者 {0} 不得有 {1} 欄位' -f $id, $forbiddenKey) }
            }
            if ($model -cnotmatch $agyModelPattern) { & $fail ('執行者 {0} 的 model {1} 必須符合 {2}' -f $id, $model, $agyModelPattern) }
            if ($model -cmatch $agyModelSuffixPattern) { & $fail ('執行者 {0} 的 model {1} 不得以層級後綴結尾，層級請寫在 effort' -f $id, $model) }
            $effort = Get-ExecutorRegistryProperty $node 'effort'
            if ($effort -isnot [string] -or [string]::IsNullOrWhiteSpace($effort)) { & $fail ('執行者 {0} 缺少 effort' -f $id) }
            if ($agyEfforts -cnotcontains $effort) { & $fail ('執行者 {0} 的 effort {1} 不在 agyEfforts（{2}）內' -f $id, $effort, ($agyEfforts -join ', ')) }
            if ((Get-ExecutorRegistryProperty $node 'family') -cne 'gemini') { & $fail ('Antigravity 執行者 {0} 的 family 必須為 gemini' -f $id) }
            if ($entry -isnot [string] -or $entry -cnotmatch '^scripts/[A-Za-z0-9._-]+\.ps1$') { & $fail ('執行者 {0} 缺少 entry，或 entry 不符合 ^scripts/[A-Za-z0-9._-]+\.ps1$' -f $id) }
            # mcpServers：與 Codex 的 profileSettings.mcpServers 同結構（驗證共用 ConvertTo-ExecutorRegistryMcpServer），antigravity 執行者沒有 profileSettings，放在節點頂層。入口依它產生工作區的 MCP 設定。
            $agyMcpServers = ConvertTo-ExecutorRegistryMcpServer -ExecutorId $id -Node (Get-ExecutorRegistryProperty $node 'mcpServers') -FieldLabel 'mcpServers'
        }
        elseif ($null -ne $node.PSObject.Properties['effort']) {
            & $fail ('執行者 {0} 不得有 effort 欄位（只有 antigravity 執行者使用）' -f $id)
        }
        if ($platform -cne 'antigravity' -and $null -ne $node.PSObject.Properties['mcpServers']) {
            & $fail ('執行者 {0} 不得有頂層 mcpServers 欄位（只有 antigravity 執行者使用；Codex 執行者的 mcpServers 在 profileSettings 內）' -f $id)
        }
        if ($platform -ceq 'codex') {
            if ($profile -isnot [string] -or [string]::IsNullOrWhiteSpace($profile)) { & $fail ('執行者 {0} 缺少 profile' -f $id) }
            if ($profile -cnotmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$') { & $fail ('執行者 {0} 的 profile {1} 必須符合 ^[a-z0-9]+(?:-[a-z0-9]+)*$' -f $id, $profile) }
            if ($retiredProfiles -ccontains $profile) { & $fail ('執行者 {0} 的 profile {1} 是已退役的檔位名稱' -f $id, $profile) }
            if ($profiles.ContainsKey($profile)) { & $fail ('檔位 {0} 被多個執行者使用（{1}、{2}）' -f $profile, $profiles[$profile], $id) }
            $profiles[$profile] = $id
            $settingsNode = Get-ExecutorRegistryProperty $node 'profileSettings'
            if ($settingsNode -isnot [pscustomobject]) { & $fail ('執行者 {0} 缺少 profileSettings 物件' -f $id) }
            foreach ($property in $settingsNode.PSObject.Properties) {
                if ($profileSettingKeys -cnotcontains $property.Name -and $profileSettingOptionalKeys -cnotcontains $property.Name) { & $fail ('執行者 {0} 的 profileSettings 含未知欄位 {1}' -f $id, $property.Name) }
            }
            $profileSettings = [ordered]@{}
            foreach ($key in $profileSettingKeys) {
                $settingValue = Get-ExecutorRegistryProperty $settingsNode $key
                if ($settingValue -isnot [string] -or $settingValue -cnotmatch $modelPattern) { & $fail ('執行者 {0} 的 profileSettings.{1} 缺少或不是 {2} 的字串' -f $id, $key, $modelPattern) }
                if (($key -ceq 'effort' -or $key -ceq 'subagentEffort') -and $codexEfforts -cnotcontains $settingValue) { & $fail ('執行者 {0} 的 profileSettings.{1} 的值 {2} 不在 codexEfforts（{3}）內' -f $id, $key, $settingValue, ($codexEfforts -join ', ')) }
                $profileSettings[$key] = $settingValue
            }
            # fallbackModels：主要 model 在某帳號不被支援時依序改用的 model。選填，不得重複，不得含主要 model。
            if (-not (Test-ExecutorRegistryArrayProperty $settingsNode 'fallbackModels')) { & $fail ('執行者 {0} 的 profileSettings.fallbackModels 必須為陣列' -f $id) }
            $fallbackModels = Get-ExecutorRegistryList $settingsNode 'fallbackModels'
            foreach ($fallbackModel in $fallbackModels) {
                if ($fallbackModel -isnot [string] -or $fallbackModel -cnotmatch $modelPattern) { & $fail ('執行者 {0} 的 profileSettings.fallbackModels 必須為符合 {1} 的字串陣列' -f $id, $modelPattern) }
                if ($fallbackModel -ceq $profileSettings['model']) { & $fail ('執行者 {0} 的 profileSettings.fallbackModels 不得含主要 model {1}' -f $id, $fallbackModel) }
            }
            if (@($fallbackModels | Select-Object -Unique).Count -ne $fallbackModels.Count) { & $fail ('執行者 {0} 的 profileSettings.fallbackModels 有重複' -f $id) }
            $profileSettings['fallbackModels'] = [string[]]@($fallbackModels)
            # mcpServers：只在該檔位掛上的 MCP 伺服器，驗證規則見 ConvertTo-ExecutorRegistryMcpServer。
            $mcpServers = ConvertTo-ExecutorRegistryMcpServer -ExecutorId $id -Node (Get-ExecutorRegistryProperty $settingsNode 'mcpServers') -FieldLabel 'profileSettings.mcpServers'
            $profileSettings['mcpServers'] = $mcpServers
            if ($entry -isnot [string] -or $entry -cnotmatch '^scripts/[A-Za-z0-9._-]+\.ps1$') { & $fail ('執行者 {0} 缺少 entry，或 entry 不符合 ^scripts/[A-Za-z0-9._-]+\.ps1$' -f $id) }
        }
        elseif ($platform -ceq 'claude' -and $null -ne $node.PSObject.Properties['entry']) {
            & $fail ('Claude 執行者 {0} 不得有 entry 欄位' -f $id)
        }
        elseif ($platform -ceq 'claude' -and $null -ne $node.PSObject.Properties['profileSettings']) {
            & $fail ('Claude 執行者 {0} 不得有 profileSettings 欄位' -f $id)
        }
        $display = Get-ExecutorRegistryProperty $node 'display'
        $family = Get-ExecutorRegistryProperty $node 'family'
        if ($display -isnot [string] -or [string]::IsNullOrWhiteSpace($display)) { & $fail ('執行者 {0} 缺少 display' -f $id) }
        if ($family -isnot [string] -or [string]::IsNullOrWhiteSpace($family)) { & $fail ('執行者 {0} 缺少 family' -f $id) }
        $accepts = Get-ExecutorRegistryList $node 'accepts'
        if ($accepts.Count -eq 0 -or -not (Test-ExecutorRegistryStringArray $accepts)) { & $fail ('執行者 {0} 的 accepts 必須為非空字串陣列' -f $id) }
        foreach ($accept in $accepts) { if (-not $types.Contains($accept)) { & $fail ('執行者 {0} 受理未知類型 {1}' -f $id, $accept) } }
        $tags = Get-ExecutorRegistryList $node 'tags'
        if (-not (Test-ExecutorRegistryStringArray $tags)) { & $fail ('執行者 {0} 的 tags 必須為字串陣列' -f $id) }
        foreach ($tag in $tags) { if ($hard -notcontains $tag) { & $fail ('執行者 {0} 的 tags 含未知硬能力 {1}' -f $id, $tag) } }
        # onlyForTags：選填，硬能力標籤陣列且為該執行者 tags 的子集。任務有效標籤未涵蓋全部時該執行者排除（選派入口判定）。
        if (-not (Test-ExecutorRegistryArrayProperty $node 'onlyForTags')) { & $fail ('執行者 {0} 的 onlyForTags 必須為陣列' -f $id) }
        $onlyForTags = Get-ExecutorRegistryList $node 'onlyForTags'
        if (-not (Test-ExecutorRegistryStringArray $onlyForTags)) { & $fail ('執行者 {0} 的 onlyForTags 必須為字串陣列' -f $id) }
        foreach ($tag in $onlyForTags) { if ($tags -cnotcontains $tag) { & $fail ('執行者 {0} 的 onlyForTags 含不在 tags 內的標籤 {1}' -f $id, $tag) } }
        if (@($onlyForTags | Select-Object -Unique).Count -ne $onlyForTags.Count) { & $fail ('執行者 {0} 的 onlyForTags 有重複' -f $id) }
        # maxIncompleteByType：選填物件，鍵為該執行者 accepts 內的類型，值為 1 至 IncompleteLimit 的整數，覆寫該執行者在該類型任務中的未完成上限。
        $maxIncompleteByType = [ordered]@{}
        $byTypeNode = Get-ExecutorRegistryProperty $node 'maxIncompleteByType'
        if ($null -ne $node.PSObject.Properties['maxIncompleteByType']) {
            if ($byTypeNode -isnot [pscustomobject]) { & $fail ('執行者 {0} 的 maxIncompleteByType 必須為物件' -f $id) }
            foreach ($byTypeProperty in $byTypeNode.PSObject.Properties) {
                if ($accepts -cnotcontains $byTypeProperty.Name) { & $fail ('執行者 {0} 的 maxIncompleteByType 含不在 accepts 內的類型 {1}' -f $id, $byTypeProperty.Name) }
                $byTypeValue = $byTypeProperty.Value
                if (($byTypeValue -isnot [int] -and $byTypeValue -isnot [long]) -or [long]$byTypeValue -lt 1 -or [long]$byTypeValue -gt $incompleteLimit) { & $fail ('執行者 {0} 的 maxIncompleteByType.{1} 必須為 1 至 {2} 的整數' -f $id, $byTypeProperty.Name, $incompleteLimit) }
                $maxIncompleteByType[$byTypeProperty.Name] = [int]$byTypeValue
            }
        }
        # orderByType：選填物件，鍵為該執行者 accepts 內的類型，值為整數的排序值，只在該類型的候選排序使用；排序值在全表（order 與全部 orderByType 值）維持唯一，於全部執行者讀完後比對。
        $orderByType = [ordered]@{}
        if ($null -ne $node.PSObject.Properties['orderByType']) {
            $orderByTypeNode = Get-ExecutorRegistryProperty $node 'orderByType'
            if ($orderByTypeNode -isnot [pscustomobject]) { & $fail ('執行者 {0} 的 orderByType 必須為物件' -f $id) }
            foreach ($orderByTypeProperty in $orderByTypeNode.PSObject.Properties) {
                if ($accepts -cnotcontains $orderByTypeProperty.Name) { & $fail ('執行者 {0} 的 orderByType 含不在 accepts 內的類型 {1}' -f $id, $orderByTypeProperty.Name) }
                $orderByTypeValue = $orderByTypeProperty.Value
                if ($orderByTypeValue -isnot [int] -and $orderByTypeValue -isnot [long]) { & $fail ('執行者 {0} 的 orderByType.{1} 必須為整數' -f $id, $orderByTypeProperty.Name) }
                $orderByType[$orderByTypeProperty.Name] = [long]$orderByTypeValue
            }
        }
        $whenNode = Get-ExecutorRegistryProperty $node 'when'
        $when = [ordered]@{}
        $allowedFlags = @()
        foreach ($accept in $accepts) { $allowedFlags += @($types[$accept].RequiredFlags) }
        if ($null -ne $whenNode) {
            foreach ($property in $whenNode.PSObject.Properties) {
                if ($flags -notcontains $property.Name) { & $fail ('執行者 {0} 的 when 含未知旗標 {1}' -f $id, $property.Name) }
                if ($allowedFlags -notcontains $property.Name) { & $fail ('執行者 {0} 的 when 旗標 {1} 不屬於其受理類型的 requiredFlags' -f $id, $property.Name) }
                if ($property.Value -isnot [bool]) { & $fail ('執行者 {0} 的 when.{1} 必須為布林' -f $id, $property.Name) }
                $when[$property.Name] = $property.Value
            }
        }
        $executors.Add([pscustomobject]@{
                Id                  = $id
                Display             = $display
                Platform            = $platform
                Model               = $model
                Effort              = $effort
                McpServers          = $agyMcpServers
                OnlyForTags         = $onlyForTags
                SelfRepair          = $selfRepair
                Profile             = $profile
                ProfileSettings     = $profileSettings
                Entry               = $entry
                Family              = $family
                Accepts             = $accepts
                MaxIncompleteByType = $maxIncompleteByType
                OrderByType         = $orderByType
                Tags                = $tags
                When                = $when
                Order               = [long]$order
            })
    }

    $byId = @{}
    foreach ($executor in $executors) { $byId[$executor.Id] = $executor }
    # orderByType 的排序值與全部 order、其他 orderByType 值不得重複。
    $orderByTypeSeen = @{}
    foreach ($executor in $executors) {
        foreach ($orderByTypeName in $executor.OrderByType.Keys) {
            $orderByTypeValue = [long]$executor.OrderByType[$orderByTypeName]
            if ($orders.ContainsKey($orderByTypeValue) -or $orderByTypeSeen.ContainsKey($orderByTypeValue)) { & $fail ('排序值重複：{0}（執行者 {1} 的 orderByType.{2}）' -f $orderByTypeValue, $executor.Id, $orderByTypeName) }
            $orderByTypeSeen[$orderByTypeValue] = $true
        }
    }
    if ($agyEfforts.Count -eq 0 -and @($executors | Where-Object { $_.Platform -ceq 'antigravity' }).Count -gt 0) { & $fail '有 antigravity 執行者時 agyEfforts 必須存在且不得為空' }
    foreach ($typeName in $types.Keys) {
        if (@($executors | Where-Object { $_.Accepts -contains $typeName }).Count -eq 0) { & $fail ('類型 {0} 沒有任何執行者受理' -f $typeName) }
    }

    return [pscustomobject]@{
        HardTags        = $hard
        Flags           = $flags
        CodexEfforts    = $codexEfforts
        AgyEfforts      = $agyEfforts
        RetiredProfiles = $retiredProfiles
        MaxIncomplete   = [int]$maxIncomplete
        IncompleteLimit = [int]$incompleteLimit
        Types           = $types
        Executors       = @($executors | Sort-Object -Property Order)
        ById            = $byId
    }
}
