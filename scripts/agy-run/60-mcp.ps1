#Requires -Version 7.0
# agy 入口 test（測試取證）的 MCP 支援：工作區 MCP 設定、全域名稱衝突檢查、allow 規則、事件流的 MCP 呼叫統計與桌面截圖收集。
# 依賴 run-common\00-common.ps1（Get-RunJsonProperty、Get-RunSha256File）、55-mcp-evidence.ps1（Get-RunOutputArtifact）、56-test-login-rule.ps1（Get-RunTestLoginRuleLine）與 57-test-target-rule.ps1（Get-RunTestExternalUrlRuleLine、Get-RunTestDesktopCaptureRuleLine）。
# 登錄表 mcpServers 的名稱在 agy 內一律加前綴 aia-（design 2.4），與使用者全域 mcp_config.json 的伺服器名稱區隔。

$script:AgyMcpServerPrefix = 'aia-'

# 事件流中工具步驟 ERROR 的訊息符合此樣式時，視為權限被拒（該次 MCP 呼叫沒有被放行），計入 skipped 而非 failed。
$script:AgyMcpPermissionDeniedPattern = 'permission check failed|Permission denied'

# 桌面截圖（windows_screenshot 的內嵌影像）由 agy 存在對話目錄的 .system_generated\steps\<n>\media_*.png。
$script:AgyScreenshotMaxFiles = 20
$script:AgyScreenshotMaxBytes = 20MB

function Get-AgyMcpServerAlias {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    return $script:AgyMcpServerPrefix + $Name
}

function Get-AgyGlobalMcpConfigPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ConfigPath)

    # 使用者全域 MCP 設定與 config.json 同層（~\.gemini\config\mcp_config.json）。入口只讀。
    return Join-Path (Split-Path -Parent $ConfigPath) 'mcp_config.json'
}

function Test-AgyMcpNameConflict {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$GlobalMcpConfigPath,

        # 登錄表 mcpServers 的名稱（未加前綴）。
        [AllowEmptyCollection()][string[]]$ServerName = @()
    )

    # 唯讀檢查全域設定是否已有 aia-<名稱> 的伺服器。回傳 { state; conflicts }，state 為 absent（檔案不存在）、ok、unparseable（無法解析，無法確認是否衝突）。
    if (-not [IO.File]::Exists($GlobalMcpConfigPath)) { return [pscustomobject]@{ state = 'absent'; conflicts = [string[]]@() } }
    try {
        $text = [IO.File]::ReadAllText($GlobalMcpConfigPath, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
        if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
        $document = ConvertFrom-Json -InputObject $text -AsHashtable -Depth 20
        if ($document -isnot [System.Collections.IDictionary]) { throw 'not-object' }
        $existing = @()
        if ($document.Contains('mcpServers') -and $document['mcpServers'] -is [System.Collections.IDictionary]) { $existing = @($document['mcpServers'].Keys | ForEach-Object { [string]$_ }) }
        $conflicts = @($ServerName | Where-Object { $alias = Get-AgyMcpServerAlias -Name $_; @($existing | Where-Object { $_ -ieq $alias }).Count -gt 0 })
        return [pscustomobject]@{ state = 'ok'; conflicts = [string[]]$conflicts }
    }
    catch {
        return [pscustomobject]@{ state = 'unparseable'; conflicts = [string[]]@() }
    }
}

function Get-AgyMachineMcpCommand {
    [CmdletBinding()]
    param(
        # machine.json 的路徑。入口（Invoke-AgyRunMain）以參數或主 checkout 的位置解析後傳入；空白時視為找不到，本函式不自行解析主 checkout。
        [AllowNull()][AllowEmptyString()][string]$MachineConfigPath,

        [Parameter(Mandatory)][string]$ServerName
    )

    # 機器相依的 MCP 伺服器指令（登錄表省略 command 者，例如 flaui-mcp）唯讀取自 machine.json 的 mcp_commands.<名稱>（值為絕對路徑字串），
    # 由 Register-McpServer.ps1 -FlaUI 寫入。以共用唯讀方式開檔，不讀取 Claude 或 Codex 的設定。
    # 回傳 { available; command; reason }，reason 為 machine-config-missing、machine-config-unparseable、mcp-command-missing、mcp-command-not-found。
    $none = { param($Reason) [pscustomobject]@{ available = $false; command = $null; reason = $Reason } }
    if ([string]::IsNullOrWhiteSpace($MachineConfigPath)) { return (& $none 'machine-config-missing') }
    $document = $null
    try {
        $path = [IO.Path]::GetFullPath($MachineConfigPath)
        if (-not [IO.File]::Exists($path)) { return (& $none 'machine-config-missing') }
        $stream = New-Object System.IO.FileStream -ArgumentList @($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $reader = New-Object System.IO.StreamReader -ArgumentList @($stream, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
            $text = $reader.ReadToEnd()
        }
        finally { $stream.Dispose() }
        $document = ConvertFrom-Json -InputObject $text -AsHashtable -Depth 50
        if ($document -isnot [System.Collections.IDictionary]) { throw 'not-object' }
    }
    catch { return (& $none 'machine-config-unparseable') }
    $commands = if ($document.Contains('mcp_commands')) { $document['mcp_commands'] } else { $null }
    $command = if ($commands -is [System.Collections.IDictionary] -and $commands.Contains($ServerName)) { $commands[$ServerName] } else { $null }
    if ($command -isnot [string] -or [string]::IsNullOrWhiteSpace($command)) { return (& $none 'mcp-command-missing') }
    # 絕對路徑須存在；只有檔名的指令交給 PATH 解析，入口不判斷。
    if ([IO.Path]::IsPathRooted($command) -and -not [IO.File]::Exists($command)) { return (& $none 'mcp-command-not-found') }
    return [pscustomobject]@{ available = $true; command = $command; reason = $null }
}

function New-AgyMcpWorkspace {
    [CmdletBinding()]
    param(
        # 登錄表 antigravity 執行者的 McpServers（ConvertTo-ExecutorRegistryMcpServer 的輸出）。
        [Parameter(Mandatory)][AllowNull()][object]$McpServer,

        [Parameter(Mandatory)][string]$WorkspaceDirectory,

        # Playwright 的 PLAYWRIGHT_MCP_OUTPUT_DIR，截圖與快照落在這個目錄。
        [Parameter(Mandatory)][string]$PlaywrightOutputDirectory,

        # machine.json 的路徑，取得機器相依的 MCP 指令（flaui-mcp）用；空白時這類伺服器視為取不到指令。
        [AllowNull()][AllowEmptyString()][string]$MachineConfigPath
    )

    # 在 WorkspaceDirectory\.agents\mcp_config.json 寫出工作區的 MCP 設定，伺服器名為 aia-<登錄表名稱>。
    # 回傳 { config_path; servers; unavailable; allow_rules }。servers 每筆為 { name; alias; tools }，allow_rules 為 mcp(aia-<名稱>/<工具>) 逐項展開。
    # 取不到 command 的伺服器（登錄表省略 command，且 machine.json 的 mcp_commands 沒有可用的指令）不寫入設定，記入 unavailable，也不產生 allow 規則。
    $configured = [ordered]@{}
    $servers = New-Object 'System.Collections.Generic.List[object]'
    $unavailable = New-Object 'System.Collections.Generic.List[object]'
    $allowRules = New-Object 'System.Collections.Generic.List[string]'
    $onWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    foreach ($name in @($McpServer.Keys)) {
        $definition = $McpServer[$name]
        $command = $definition.Command
        $arguments = @($definition.Args)
        if ([string]::IsNullOrWhiteSpace([string]$command)) {
            $resolved = Get-AgyMachineMcpCommand -MachineConfigPath $MachineConfigPath -ServerName $name
            if (-not $resolved.available) { $unavailable.Add([pscustomobject]@{ server = [string]$name; reason = [string]$resolved.reason }); continue }
            $command = [string]$resolved.command
        }
        elseif ($onWindows -and [string]$command -ceq 'npx') {
            # npx 在 Windows 是 .cmd，工作區的 MCP 設定以 cmd /c 啟動（T1 實測形式）。
            $arguments = @('/c', 'npx') + $arguments
            $command = 'cmd'
        }
        $entry = [ordered]@{ command = [string]$command; args = [string[]]$arguments }
        $environment = [ordered]@{}
        foreach ($variable in @($definition.EnvVars)) {
            if ($variable -ceq 'PLAYWRIGHT_MCP_OUTPUT_DIR') { $environment[$variable] = $PlaywrightOutputDirectory; continue }
            $value = [Environment]::GetEnvironmentVariable($variable)
            if (-not [string]::IsNullOrEmpty($value)) { $environment[$variable] = $value }
        }
        if ($environment.Count -gt 0) { $entry['env'] = $environment }
        $alias = Get-AgyMcpServerAlias -Name $name
        $configured[$alias] = $entry
        $servers.Add([pscustomobject]@{ name = [string]$name; alias = $alias; tools = [string[]]@($definition.EnabledTools) })
        foreach ($tool in @($definition.EnabledTools)) { $allowRules.Add('mcp(' + $alias + '/' + $tool + ')') }
    }
    $configDirectory = Join-Path $WorkspaceDirectory '.agents'
    $configPath = Join-Path $configDirectory 'mcp_config.json'
    $null = [IO.Directory]::CreateDirectory($configDirectory)
    $null = [IO.Directory]::CreateDirectory($PlaywrightOutputDirectory)
    [IO.File]::WriteAllText($configPath, (ConvertTo-Json -InputObject ([ordered]@{ mcpServers = $configured }) -Depth 8), (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
    return [pscustomobject]@{ config_path = $configPath; servers = @($servers.ToArray()); unavailable = @($unavailable.ToArray()); allow_rules = [string[]]@($allowRules.ToArray()) }
}

function Get-AgyLoopbackUrlAllowRule {
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$DispatchText)

    # 從派遣檔全文找出本機網址（scheme 為 http 或 https，主機為 127.0.0.1 或 localhost，且寫出 port），回傳 execute_url(<主機>:<port>) 規則，供 agy 的 browser_navigate 通過權限檢查。
    # agy 以 host:port 比對 execute_url，只寫主機的規則會放行該主機所有 port，因此沒有寫 port 的網址不產生規則，只放行派遣檔寫出的位址。localhost 與 127.0.0.1 分開比對，主機一律輸出小寫。
    # 主機與 port 須完整比對，port 只取半形數字，前後的邊界只以 ASCII 字元判定（網址緊貼中文時仍會比對）；127.0.0.1.example.com、localhost.example.com、127.0.0.10、127.0.0.1@其他主機、[::1] 與全形冒號或數字都不產生規則。
    # 不產生萬用字元與 file: 規則。依第一次出現的順序、不重複；沒有符合者回傳空陣列（呼叫端以 @() 包住取用，避免空集合變成 $null）。
    $rules = New-Object 'System.Collections.Generic.List[string]'
    if (-not [string]::IsNullOrEmpty($DispatchText)) {
        $pattern = '(?<![A-Za-z0-9_+.\-])https?://(?<host>127\.0\.0\.1|localhost):(?<port>[0-9]{1,5})(?![A-Za-z0-9_@:%\-])(?!\.[A-Za-z0-9])'
        foreach ($match in [regex]::Matches($DispatchText, $pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
            $rule = 'execute_url(' + $match.Groups['host'].Value.ToLowerInvariant() + ':' + $match.Groups['port'].Value + ')'
            if (-not $rules.Contains($rule)) { $rules.Add($rule) }
        }
    }
    return [string[]]@($rules.ToArray())
}

function Get-AgyMcpToolCallSummary {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$StdoutPath)

    # 事件流（stream-json）中 call_mcp_tool 的終態：state 為 DONE 計 completed；ERROR 且訊息為權限被拒計 skipped，其餘 ERROR 計 failed（工具自身的錯誤，例如指定的處理序不明確）。
    # ACTIVE 不計。每個步驟（conversation_id 加 step_index）只計一次。servers 與 tools 為去除前綴 aia- 後的登錄表名稱與工具名稱（排序、不重複）。
    # attribution：stream（至少有一次呼叫，歸屬於本次事件流）、none（沒有任何呼叫）。回傳 { summary; conversation_id; done_steps }，conversation_id 取事件流中第一個出現的值（逾時而沒有 result 事件時仍可取得），done_steps 為 DONE 呼叫的 { step_index; server; tool }（agy 把工具回傳的影像存在以步驟編號命名的目錄，Playwright 的截圖也在其中，桌面截圖要靠它篩出）。
    $completed = 0
    $failed = 0
    $skipped = 0
    $serverSet = New-Object 'System.Collections.Generic.SortedSet[string]' -ArgumentList @([StringComparer]::Ordinal)
    $toolSet = New-Object 'System.Collections.Generic.SortedSet[string]' -ArgumentList @([StringComparer]::Ordinal)
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    $conversationId = $null
    $doneSteps = New-Object 'System.Collections.Generic.List[object]'
    if ([IO.File]::Exists($StdoutPath)) {
        foreach ($line in [IO.File]::ReadLines($StdoutPath, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))) {
            if ([string]::IsNullOrWhiteSpace($line) -or $line.IndexOf('conversation_id', [StringComparison]::Ordinal) -lt 0) { continue }
            try { $parsed = ConvertFrom-Json -InputObject $line -Depth 50 } catch { continue }
            if ($parsed -isnot [pscustomobject]) { continue }
            $step = Get-RunJsonProperty -Object $parsed -Name 'step_update'
            $resultEvent = Get-RunJsonProperty -Object $parsed -Name 'result'
            $holder = if ($step -is [pscustomobject]) { $step } elseif ($resultEvent -is [pscustomobject]) { $resultEvent } else { $parsed }
            $candidateId = [string](Get-RunJsonProperty -Object $holder -Name 'conversation_id')
            if ($null -eq $conversationId -and -not [string]::IsNullOrWhiteSpace($candidateId)) { $conversationId = $candidateId }
            if ($step -isnot [pscustomobject]) { continue }
            if ([string](Get-RunJsonProperty -Object $step -Name 'step_type') -cne 'tool' -or [string](Get-RunJsonProperty -Object $step -Name 'tool_name') -cne 'call_mcp_tool') { continue }
            $state = [string](Get-RunJsonProperty -Object $step -Name 'state')
            if ($state -cne 'DONE' -and $state -cne 'ERROR') { continue }
            if (-not $seen.Add($candidateId + '|' + [string](Get-RunJsonProperty -Object $step -Name 'step_index'))) { continue }
            $toolInfo = Get-RunJsonProperty -Object $step -Name 'tool_info'
            $parameters = Get-RunJsonProperty -Object $toolInfo -Name 'parameters'
            $server = [string](Get-RunJsonProperty -Object $parameters -Name 'ServerName')
            $tool = [string](Get-RunJsonProperty -Object $parameters -Name 'ToolName')
            if ($server.StartsWith($script:AgyMcpServerPrefix, [StringComparison]::Ordinal)) { $server = $server.Substring($script:AgyMcpServerPrefix.Length) }
            if (-not [string]::IsNullOrWhiteSpace($server)) { $null = $serverSet.Add($server) }
            if (-not [string]::IsNullOrWhiteSpace($tool)) { $null = $toolSet.Add($tool) }
            if ($state -ceq 'DONE') { $completed++; $doneSteps.Add([pscustomobject]@{ step_index = [int](Get-RunJsonProperty -Object $step -Name 'step_index'); server = $server; tool = $tool }); continue }
            $message = [string](Get-RunJsonProperty -Object (Get-RunJsonProperty -Object $toolInfo -Name 'error') -Name 'message')
            if ($message -match $script:AgyMcpPermissionDeniedPattern) { $skipped++ } else { $failed++ }
        }
    }
    $summary = [ordered]@{
        completed = $completed
        failed = $failed
        skipped = $skipped
        servers = [string[]]@($serverSet)
        tools = [string[]]@($toolSet)
        attribution = $(if (($completed + $failed + $skipped) -gt 0) { 'stream' } else { 'none' })
    }
    return [pscustomobject]@{ summary = $summary; conversation_id = $conversationId; done_steps = @($doneSteps.ToArray()) }
}

function Get-AgyDesktopScreenshot {
    [CmdletBinding()]
    param(
        # agy 狀態目錄（settings.json 所在的 antigravity-cli 目錄）。
        [Parameter(Mandatory)][string]$AgyStateRoot,

        [AllowNull()][AllowEmptyString()][string]$ConversationId,

        # 只收集這些步驟編號的影像。agy 也會把 Playwright 截圖的影像存進同一個結構（與 playwright 目錄內的檔案重複），桌面截圖只取 windows_screenshot 的步驟。省略時收集全部步驟。
        [int[]]$StepIndex
    )

    # 取得 <AgyStateRoot>\brain\<conversation_id>\.system_generated\steps\<n>\media_*.png 中檔頭為 PNG 簽章的檔案（桌面 windows_screenshot 的影像）。
    # 回傳 { images; skipped }，images 每筆含 name（step<n>-<原檔名>）、source、bytes、sha256。conversation_id 格式不符、目錄不存在時 images 為空。
    $images = New-Object 'System.Collections.Generic.List[object]'
    $skipped = New-Object 'System.Collections.Generic.List[string]'
    if ([string]::IsNullOrWhiteSpace($ConversationId) -or $ConversationId -cnotmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,63}$') { return [pscustomobject]@{ images = @(); skipped = @() } }
    $steps = Join-Path (Join-Path (Join-Path (Join-Path $AgyStateRoot 'brain') $ConversationId) '.system_generated') 'steps'
    if (-not [IO.Directory]::Exists($steps)) { return [pscustomobject]@{ images = @(); skipped = @() } }
    foreach ($directory in @(Get-ChildItem -LiteralPath $steps -Directory | Sort-Object -Property { if ($_.Name -match '^\d+$') { [int]$_.Name } else { [int]::MaxValue } }, Name)) {
        if ($PSBoundParameters.ContainsKey('StepIndex') -and ($directory.Name -cnotmatch '^\d+$' -or @($StepIndex) -notcontains [int]$directory.Name)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $directory.FullName -File -Filter 'media_*' | Sort-Object -Property Name)) {
            $label = $directory.Name + '/' + $file.Name
            if ($file.Extension.ToLowerInvariant() -cne '.png') { $skipped.Add($label + '（副檔名不是 .png）'); continue }
            if ($file.Length -le 0 -or $file.Length -gt $script:AgyScreenshotMaxBytes) { $skipped.Add($label + '（大小不合格）'); continue }
            $bytes = [IO.File]::ReadAllBytes($file.FullName)
            $isPng = $bytes.Length -ge 8 -and $bytes[0] -eq 0x89 -and $bytes[1] -eq 0x50 -and $bytes[2] -eq 0x4E -and $bytes[3] -eq 0x47 -and $bytes[4] -eq 0x0D -and $bytes[5] -eq 0x0A -and $bytes[6] -eq 0x1A -and $bytes[7] -eq 0x0A
            if (-not $isPng) { $skipped.Add($label + '（檔頭不是 PNG）'); continue }
            if ($images.Count -ge $script:AgyScreenshotMaxFiles) { $skipped.Add($label + '（超過 ' + $script:AgyScreenshotMaxFiles + ' 張上限）'); continue }
            $images.Add([pscustomobject]@{ name = 'step' + $directory.Name + '-' + $file.Name; source = $file.FullName; bytes = [long]$bytes.Length; sha256 = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() })
        }
    }
    return [pscustomobject]@{ images = @($images.ToArray()); skipped = [string[]]@($skipped.ToArray()) }
}

function Copy-AgyDesktopScreenshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Image,
        [Parameter(Mandatory)][string]$OutputDirectory
    )

    # 把 Get-AgyDesktopScreenshot 取得的影像複製到 <OutputDirectory>\screenshots，複製後重算雜湊，與來源不同時丟出例外。回傳 { name; path; bytes; sha256; source }。
    if (@($Image).Count -eq 0) { return @() }
    $target = Join-Path $OutputDirectory 'screenshots'
    $null = [IO.Directory]::CreateDirectory($target)
    $copied = New-Object 'System.Collections.Generic.List[object]'
    foreach ($item in @($Image)) {
        $destination = Join-Path $target ([string]$item.name)
        [IO.File]::Copy([string]$item.source, $destination, $true)
        $hash = Get-RunSha256File -Path $destination
        if ($hash -cne [string]$item.sha256) { throw ('截圖複製後雜湊不一致：' + $destination) }
        $copied.Add([pscustomobject]@{ name = [string]$item.name; path = $destination; bytes = [long]$item.bytes; sha256 = $hash; source = [string]$item.source })
    }
    return @($copied.ToArray())
}

function Get-AgyTestArtifact {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$OutputDirectory,
        [Parameter(Mandatory)][string]$ReportName
    )

    # 取證產物：輸出目錄下 playwright（網頁截圖與快照）與 screenshots（桌面截圖）內的檔案，以相對於輸出目錄的路徑列出。
    # 入口自己寫的 agy-settings.json 與 workspace\.agents\mcp_config.json 不是取證產物，不列入。
    return [string[]]@(Get-RunOutputArtifact -OutputDirectory $OutputDirectory -ReportName $ReportName | Where-Object { $_.StartsWith('playwright/', [StringComparison]::Ordinal) -or $_.StartsWith('screenshots/', [StringComparison]::Ordinal) })
}

function Get-AgyTestPromptLine {
    [CmdletBinding()]
    param(
        # New-AgyMcpWorkspace 回傳的 servers。
        [AllowEmptyCollection()][object[]]$Server = @(),

        # New-AgyMcpWorkspace 回傳的 unavailable（{ server; reason }）。
        [AllowEmptyCollection()][object[]]$Unavailable = @(),

        [Parameter(Mandatory)][string]$OutputDirectory,

        [AllowNull()][AllowEmptyString()][string]$TestContextFile,

        [AllowNull()][AllowEmptyCollection()][string[]]$ExternalUrl = @()
    )

    # 測試取證 prompt 的規則行。受測對象已由 Claude 端啟動，agy 只經 MCP 工具操作與取證。
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.Add('')
    $lines.Add('測試取證規則：')
    $lines.Add('- 不執行命令、不建置、不啟動或停止受測程式；受測對象已由 Claude 端啟動，只以 MCP 工具操作與觀察。')
    # 呼叫端以 if 運算式傳入空陣列時會變成 $null，先濾掉 $null 再判斷。
    $serverItems = @($Server | Where-Object { $null -ne $_ })
    $unavailableItems = @($Unavailable | Where-Object { $null -ne $_ })
    if ($serverItems.Count -gt 0) {
        $lines.Add('- 可用的 MCP 伺服器（以 call_mcp_tool 呼叫，ServerName 填下列名稱，ToolName 只限列出的工具；先以讀檔工具讀取 MCP 工具說明的檔案不受限）：')
        foreach ($item in $serverItems) { $lines.Add('  - ' + $item.alias + '（工具：' + (@($item.tools) -join '、') + '）') }
        if ($unavailableItems.Count -gt 0) {
            $unavailableText = (@($unavailableItems | ForEach-Object { [string]$_.server + '（原因：' + [string]$_.reason + '）' }) -join '、')
            $lines.Add('- 不可用的 MCP 伺服器：' + $unavailableText + '。需要這些伺服器的驗收項目不得以其他方式操作，直接在報告回報 blocked: tool-unavailable 與上列原因；其他伺服器的驗收項目照常取證。')
        }
    }
    else {
        $lines.Add('- 沒有可用的 MCP 伺服器。不得嘗試任何其他方式操作，直接在報告回報 blocked: tool-unavailable 與原因。')
    }
    $playwright = @($serverItems | Where-Object { $_.name -ceq 'playwright' })
    if ($playwright.Count -gt 0) {
        $lines.Add('- 網頁截圖一律呼叫 browser_take_screenshot 且不指定 filename，檔案才會存入輸出目錄 ' + (Join-Path $OutputDirectory 'playwright') + '；報告逐一列出截圖檔名與對應的驗收條件。')
    }
    $desktop = @($serverItems | Where-Object { $_.name -ceq 'flaui-mcp' })
    if ($desktop.Count -gt 0) {
        $lines.Add('- 桌面操作先以 windows_attach 附加派遣檔指定的處理序（pid 或 processName），不要操作其他視窗；桌面截圖用 windows_screenshot，入口會自動收集，報告以呼叫順序說明每張截圖對應的驗收條件。派遣檔沒有給 pid 或 processName 時，該項回報 blocked: 缺少處理序資訊。')
        foreach ($captureRuleLine in @(Get-RunTestDesktopCaptureRuleLine -SaveDirectory '')) { $lines.Add($captureRuleLine) }
        $lines.Add('- 桌面程式不輸入帳密，工具範圍沒有輸入文字的工具；附加視窗後看到登入畫面時，報告寫 blocked: login-desktop 後停止，不回報 blocked: login-boundary。')
    }
    foreach ($externalRuleLine in @(Get-RunTestExternalUrlRuleLine -Url $ExternalUrl)) { $lines.Add($externalRuleLine) }
    foreach ($loginRuleLine in @(Get-RunTestLoginRuleLine -TestContextFile $TestContextFile)) { $lines.Add($loginRuleLine) }
    return [string[]]@($lines.ToArray())
}
