#Requires -Version 7.0
[CmdletBinding()]
param()

# agy test（瀏覽器與桌面的 MCP 測試取證）：工作區 MCP 設定、全域名稱衝突檢查、allow 規則、MCP 呼叫統計、桌面截圖收集，以及入口以假 agy 的端對端行為。不呼叫服務端。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$entryPath = Join-Path $scriptsRoot 'Invoke-AgyRun.ps1'
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $PSScriptRoot 'agy-run-fixtures\AgyTestHelpers.ps1')
. (Join-Path $scriptsRoot 'run-common\00-common.ps1')
. (Join-Path $scriptsRoot 'run-common\55-mcp-evidence.ps1')
. (Join-Path $scriptsRoot 'run-common\56-test-login-rule.ps1')
. (Join-Path $scriptsRoot 'run-common\57-test-target-rule.ps1')
. (Join-Path $scriptsRoot 'lib\executor-registry.ps1')
. (Join-Path $scriptsRoot 'agy-run\10-order.ps1')
. (Join-Path $scriptsRoot 'agy-run\20-launch.ps1')
. (Join-Path $scriptsRoot 'agy-run\60-mcp.ps1')
. (Join-Path $scriptsRoot 'agy-run\70-run.ps1')
$hostPath = [Environment]::ProcessPath
$fence = '```'
$utf8NoBom = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

function New-PngBytes {
    param([int]$Size = 64)
    $bytes = New-Object byte[] $Size
    $signature = @(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
    for ($i = 0; $i -lt 8; $i++) { $bytes[$i] = [byte]$signature[$i] }
    return , $bytes
}
function Write-TestBytes {
    param([string]$Path, [byte[]]$Bytes)
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllBytes($Path, $Bytes)
}
function New-McpDefinition {
    param([string]$Command, [string[]]$Arguments = @(), [string[]]$EnvVars = @(), [string[]]$Tools)
    return [pscustomobject]@{ Name = ''; Command = $Command; Args = [string[]]$Arguments; EnvVars = [string[]]$EnvVars; EnabledTools = [string[]]$Tools }
}
function New-StepEvent {
    param([string]$State, [int]$Step, [string]$Server, [string]$Tool, [string]$ErrorMessage, [string]$Conversation = 'fake-conv')
    $info = [ordered]@{ name = 'call_mcp_tool'; parameters = [ordered]@{ Arguments = [ordered]@{}; ServerName = $Server; ToolName = $Tool } }
    if (-not [string]::IsNullOrEmpty($ErrorMessage)) { $info['error'] = [ordered]@{ type = 'TOOL_ERROR'; message = $ErrorMessage } }
    return [ordered]@{ event = 'step_update'; step_update = [ordered]@{ conversation_id = $Conversation; step_index = $Step; state = $State; step_type = 'tool'; tool_name = 'call_mcp_tool'; tool_info = $info } }
}
function New-ResultEvent {
    param([string]$Response = '測試完成', [string]$Status = 'SUCCESS', $DeniedActions = $null)
    $result = [ordered]@{ conversation_id = 'fake-conv'; status = $Status; response = $Response; duration_seconds = 1.5; num_turns = 1; usage = [ordered]@{ input_tokens = 1200; output_tokens = 55; thinking_tokens = 7; cache_read_tokens = 800; total_tokens = 1255 } }
    if ($null -ne $DeniedActions) { $result['denied_actions'] = @($DeniedActions) }
    return [ordered]@{ event = 'result'; result = $result }
}

# ---------- 單元：名稱、全域衝突、machine.json 的指令 ----------
$base = New-TestDirectory -Name 'agy-test-unit'
Test-Case 'MT01 伺服器別名：登錄表名稱加上 aia- 前綴' {
    Assert-Equal 'aia-playwright' (Get-AgyMcpServerAlias -Name 'playwright')
    Assert-Equal 'aia-flaui-mcp' (Get-AgyMcpServerAlias -Name 'flaui-mcp')
}
Test-Case 'MT02 全域 MCP 設定位置與名稱衝突檢查：不存在、無衝突、有衝突（不分大小寫）、無法解析' {
    Assert-Equal (Join-Path $base 'gemini\config\mcp_config.json') (Get-AgyGlobalMcpConfigPath -ConfigPath (Join-Path $base 'gemini\config\config.json'))
    $global = Join-Path $base 'gemini\config\mcp_config.json'
    $absent = Test-AgyMcpNameConflict -GlobalMcpConfigPath $global -ServerName @('playwright')
    Assert-Equal 'absent' $absent.state
    Assert-Equal 0 @($absent.conflicts).Count
    Write-TestUtf8 -Path $global -Text '{"mcpServers":{"playwright":{"command":"x"},"other":{"command":"y"}}}'
    $free = Test-AgyMcpNameConflict -GlobalMcpConfigPath $global -ServerName @('playwright', 'flaui-mcp')
    Assert-Equal 'ok' $free.state
    Assert-Equal 0 @($free.conflicts).Count '使用者自己的 playwright 與入口的 aia-playwright 不同名，不衝突'
    Write-TestUtf8 -Path $global -Text '{"mcpServers":{"AIA-Playwright":{"command":"x"}}}'
    $conflict = Test-AgyMcpNameConflict -GlobalMcpConfigPath $global -ServerName @('playwright', 'flaui-mcp')
    Assert-Equal @('playwright') @($conflict.conflicts)
    Write-TestUtf8 -Path $global -Text '{ not json'
    $bad = Test-AgyMcpNameConflict -GlobalMcpConfigPath $global -ServerName @('playwright')
    Assert-Equal 'unparseable' $bad.state
    Assert-Equal 0 @($bad.conflicts).Count
}
function Write-TestMachineConfig {
    param([string]$Path, $McpCommands, [switch]$NoCommands)
    # 寫出測試用的 machine.json：mcp_commands 的內容由案例指定（NoCommands 時整個欄位省略）。
    $document = [ordered]@{ schema = 'ai-agents.machine.v1'; machine_id = 'test'; codex_accounts = @() }
    if (-not $NoCommands) { $document['mcp_commands'] = $McpCommands }
    Write-TestUtf8 -Path $Path -Text (ConvertTo-Json -InputObject $document -Depth 5)
}
Test-Case 'MT03 machine.json 的 flaui-mcp 指令：路徑空白、檔案不存在、無法解析、沒有 mcp_commands 欄位、欄位不是物件、沒有該伺服器、值不是字串、執行檔不存在、可用（含 BOM 與其他鍵）' {
    $exe = Join-Path $base 'flaui\FlaUIMcp.exe'
    Write-TestUtf8 -Path $exe -Text 'x'
    Assert-Equal 'machine-config-missing' (Get-AgyMachineMcpCommand -MachineConfigPath '' -ServerName 'flaui-mcp').reason '路徑空白時不自行解析主 checkout'
    Assert-Equal 'machine-config-missing' (Get-AgyMachineMcpCommand -MachineConfigPath $null -ServerName 'flaui-mcp').reason
    Assert-Equal 'machine-config-missing' (Get-AgyMachineMcpCommand -MachineConfigPath (Join-Path $base 'machine-missing.json') -ServerName 'flaui-mcp').reason
    $bad = Join-Path $base 'machine-bad.json'; Write-TestUtf8 -Path $bad -Text '{ no'
    Assert-Equal 'machine-config-unparseable' (Get-AgyMachineMcpCommand -MachineConfigPath $bad -ServerName 'flaui-mcp').reason
    $notObject = Join-Path $base 'machine-array.json'; Write-TestUtf8 -Path $notObject -Text '[1,2]'
    Assert-Equal 'machine-config-unparseable' (Get-AgyMachineMcpCommand -MachineConfigPath $notObject -ServerName 'flaui-mcp').reason
    $noField = Join-Path $base 'machine-nofield.json'; Write-TestMachineConfig -Path $noField -NoCommands
    Assert-Equal 'mcp-command-missing' (Get-AgyMachineMcpCommand -MachineConfigPath $noField -ServerName 'flaui-mcp').reason
    $fieldNotObject = Join-Path $base 'machine-fieldstring.json'; Write-TestMachineConfig -Path $fieldNotObject -McpCommands 'x'
    Assert-Equal 'mcp-command-missing' (Get-AgyMachineMcpCommand -MachineConfigPath $fieldNotObject -ServerName 'flaui-mcp').reason
    $noServer = Join-Path $base 'machine-noserver.json'; Write-TestMachineConfig -Path $noServer -McpCommands ([ordered]@{ other = $exe })
    Assert-Equal 'mcp-command-missing' (Get-AgyMachineMcpCommand -MachineConfigPath $noServer -ServerName 'flaui-mcp').reason
    $notString = Join-Path $base 'machine-notstring.json'; Write-TestMachineConfig -Path $notString -McpCommands ([ordered]@{ 'flaui-mcp' = 5 })
    Assert-Equal 'mcp-command-missing' (Get-AgyMachineMcpCommand -MachineConfigPath $notString -ServerName 'flaui-mcp').reason
    $blank = Join-Path $base 'machine-blank.json'; Write-TestMachineConfig -Path $blank -McpCommands ([ordered]@{ 'flaui-mcp' = '  ' })
    Assert-Equal 'mcp-command-missing' (Get-AgyMachineMcpCommand -MachineConfigPath $blank -ServerName 'flaui-mcp').reason
    $notFound = Join-Path $base 'machine-notfound.json'; Write-TestMachineConfig -Path $notFound -McpCommands ([ordered]@{ 'flaui-mcp' = (Join-Path $base 'no-such\FlaUIMcp.exe') })
    Assert-Equal 'mcp-command-not-found' (Get-AgyMachineMcpCommand -MachineConfigPath $notFound -ServerName 'flaui-mcp').reason
    $ok = Join-Path $base 'machine-ok.json'
    [IO.File]::WriteAllText($ok, (ConvertTo-Json -InputObject ([ordered]@{ schema = 'ai-agents.machine.v1'; machine_id = 'test'; codex_accounts = @(); mcp_commands = [ordered]@{ 'flaui-mcp' = $exe } }) -Depth 5), (New-Object System.Text.UTF8Encoding -ArgumentList @($true)))
    $found = Get-AgyMachineMcpCommand -MachineConfigPath $ok -ServerName 'flaui-mcp'
    Assert-True $found.available '可用'
    Assert-Equal $exe $found.command
    Assert-Equal $null $found.reason
}

# ---------- 單元：工作區 MCP 設定 ----------
Test-Case 'MT04 工作區設定：npx 以 cmd /c 啟動、PLAYWRIGHT_MCP_OUTPUT_DIR 進 env、伺服器名加前綴、allow 規則逐工具展開' {
    $exe = Join-Path $base 'flaui\FlaUIMcp.exe'
    $machine = Join-Path $base 'machine-ok.json'
    $workspace = Join-Path $base 'ws1'
    $servers = [ordered]@{
        playwright = New-McpDefinition -Command 'npx' -Arguments @('-y', '@playwright/mcp', '--headless') -EnvVars @('PLAYWRIGHT_MCP_OUTPUT_DIR') -Tools @('browser_navigate', 'browser_snapshot')
        'flaui-mcp' = New-McpDefinition -Command '' -Tools @('windows_attach')
    }
    $result = New-AgyMcpWorkspace -McpServer $servers -WorkspaceDirectory $workspace -PlaywrightOutputDirectory (Join-Path $base 'ws1-out\playwright') -MachineConfigPath $machine
    Assert-Equal (Join-Path $workspace '.agents\mcp_config.json') $result.config_path
    $config = Get-Content -LiteralPath $result.config_path -Raw | ConvertFrom-Json
    Assert-Equal @('aia-playwright', 'aia-flaui-mcp') @($config.mcpServers.PSObject.Properties.Name)
    $pw = $config.mcpServers.'aia-playwright'
    Assert-Equal 'cmd' $pw.command
    Assert-Equal @('/c', 'npx', '-y', '@playwright/mcp', '--headless') @($pw.args)
    Assert-Equal (Join-Path $base 'ws1-out\playwright') $pw.env.PLAYWRIGHT_MCP_OUTPUT_DIR
    Assert-True ([IO.Directory]::Exists((Join-Path $base 'ws1-out\playwright'))) 'Playwright 輸出目錄應建立'
    Assert-Equal $exe $config.mcpServers.'aia-flaui-mcp'.command
    Assert-Equal @('mcp(aia-playwright/browser_navigate)', 'mcp(aia-playwright/browser_snapshot)', 'mcp(aia-flaui-mcp/windows_attach)') @($result.allow_rules)
    Assert-Equal 0 @($result.unavailable).Count
}
Test-Case 'MT05 取不到指令的伺服器不寫入設定也不放行，列入 unavailable' {
    $servers = [ordered]@{
        playwright = New-McpDefinition -Command 'npx' -Arguments @('-y', '@playwright/mcp') -Tools @('browser_navigate')
        'flaui-mcp' = New-McpDefinition -Command '' -Tools @('windows_attach')
    }
    $result = New-AgyMcpWorkspace -McpServer $servers -WorkspaceDirectory (Join-Path $base 'ws2') -PlaywrightOutputDirectory (Join-Path $base 'ws2-out\playwright') -MachineConfigPath (Join-Path $base 'machine-missing.json')
    $config = Get-Content -LiteralPath $result.config_path -Raw | ConvertFrom-Json
    Assert-Equal @('aia-playwright') @($config.mcpServers.PSObject.Properties.Name)
    Assert-Equal @('mcp(aia-playwright/browser_navigate)') @($result.allow_rules)
    Assert-Equal 'flaui-mcp' @($result.unavailable)[0].server
    Assert-Equal 'machine-config-missing' @($result.unavailable)[0].reason
    $none = New-AgyMcpWorkspace -McpServer ([ordered]@{}) -WorkspaceDirectory (Join-Path $base 'ws3') -PlaywrightOutputDirectory (Join-Path $base 'ws3-out\playwright')
    Assert-Equal 0 @($none.servers).Count
    Assert-Equal 0 @($none.allow_rules).Count
}

# ---------- 單元：事件流統計與截圖 ----------
Test-Case 'MT06 MCP 呼叫統計：DONE 計 completed、權限被拒計 skipped、其他 ERROR 計 failed、ACTIVE 與重複步驟不重複計入、去除前綴' {
    $events = @(
        (New-StepEvent -State 'ACTIVE' -Step 3 -Server 'aia-playwright' -Tool 'browser_navigate')
        (New-StepEvent -State 'DONE' -Step 3 -Server 'aia-playwright' -Tool 'browser_navigate')
        (New-StepEvent -State 'DONE' -Step 3 -Server 'aia-playwright' -Tool 'browser_navigate')
        (New-StepEvent -State 'DONE' -Step 4 -Server 'aia-flaui-mcp' -Tool 'windows_attach')
        (New-StepEvent -State 'ERROR' -Step 5 -Server 'aia-flaui-mcp' -Tool 'windows_click' -ErrorMessage 'permission check failed: not allowed')
        (New-StepEvent -State 'ERROR' -Step 6 -Server 'aia-playwright' -Tool 'browser_click' -ErrorMessage 'element not found')
        [ordered]@{ event = 'step_update'; step_update = [ordered]@{ conversation_id = 'fake-conv'; step_index = 7; state = 'DONE'; step_type = 'tool'; tool_name = 'view_file'; tool_info = [ordered]@{ name = 'view_file' } } }
    )
    $path = Join-Path $base 'events-1.txt'
    Write-TestUtf8 -Path $path -Text ((@($events | ForEach-Object { ConvertTo-Json -InputObject $_ -Compress -Depth 10 }) -join "`n") + "`n{ broken line conversation_id")
    $info = Get-AgyMcpToolCallSummary -StdoutPath $path
    Assert-Equal 2 $info.summary.completed
    Assert-Equal 1 $info.summary.failed
    Assert-Equal 1 $info.summary.skipped
    Assert-Equal @('flaui-mcp', 'playwright') @($info.summary.servers)
    Assert-Equal @('browser_click', 'browser_navigate', 'windows_attach', 'windows_click') @($info.summary.tools)
    Assert-Equal 'stream' $info.summary.attribution
    Assert-Equal 'fake-conv' $info.conversation_id
    Assert-Equal @('3:browser_navigate', '4:windows_attach') @($info.done_steps | ForEach-Object { [string]$_.step_index + ':' + $_.tool })
}
Test-Case 'MT07 沒有 MCP 呼叫或檔案不存在：全部為 0、attribution 為 none' {
    $path = Join-Path $base 'events-2.txt'
    Write-TestUtf8 -Path $path -Text (ConvertTo-Json -InputObject (New-ResultEvent) -Compress -Depth 10)
    $info = Get-AgyMcpToolCallSummary -StdoutPath $path
    Assert-Equal 0 ($info.summary.completed + $info.summary.failed + $info.summary.skipped)
    Assert-Equal 'none' $info.summary.attribution
    Assert-Equal 'fake-conv' $info.conversation_id
    $missing = Get-AgyMcpToolCallSummary -StdoutPath (Join-Path $base 'no-such.txt')
    Assert-Equal 'none' $missing.summary.attribution
    Assert-True ($null -eq $missing.conversation_id) '沒有檔案時沒有 conversation_id'
}
$stateRoot = Join-Path $base 'antigravity-cli'
$conversation = 'e7c36c10-b44e-42b6-84f6-62a53591cf84'
$steps = Join-Path $stateRoot ('brain\' + $conversation + '\.system_generated\steps')
Write-TestBytes -Path (Join-Path $steps '12\media_0.png') -Bytes (New-PngBytes 100)
Write-TestBytes -Path (Join-Path $steps '5\media_1.png') -Bytes (New-PngBytes 80)
Write-TestBytes -Path (Join-Path $steps '7\media_0.png') -Bytes ([Text.Encoding]::UTF8.GetBytes('not a png'))
Write-TestBytes -Path (Join-Path $steps '8\media_0.jpg') -Bytes (New-PngBytes 40)
Write-TestBytes -Path (Join-Path $steps '9\other.png') -Bytes (New-PngBytes 40)
Write-TestBytes -Path (Join-Path $steps '10\media_0.png') -Bytes ([byte[]]@())
Test-Case 'MT08 桌面截圖收集：依步驟編號排序，只收檔頭為 PNG 的 media_ 檔，其餘列入略過' {
    $found = Get-AgyDesktopScreenshot -AgyStateRoot $stateRoot -ConversationId $conversation
    Assert-Equal @('step5-media_1.png', 'step12-media_0.png') @($found.images | ForEach-Object { $_.name })
    Assert-Equal 80 @($found.images)[0].bytes
    $skipped = @($found.skipped) -join '；'
    foreach ($fragment in @('7/media_0.png', '8/media_0.jpg', '10/media_0.png')) { Assert-True $skipped.Contains($fragment) ('應列入略過：' + $fragment) }
    Assert-True (-not $skipped.Contains('other.png')) '非 media_ 開頭的檔案不列入'
}
Test-Case 'MT08B 只收集指定步驟編號的影像（Playwright 截圖也存在同一結構，桌面截圖只取 windows_screenshot 的步驟）；指定空集合時不收集' {
    $only = Get-AgyDesktopScreenshot -AgyStateRoot $stateRoot -ConversationId $conversation -StepIndex @(12)
    Assert-Equal @('step12-media_0.png') @($only.images | ForEach-Object { $_.name })
    Assert-Equal 0 @((Get-AgyDesktopScreenshot -AgyStateRoot $stateRoot -ConversationId $conversation -StepIndex ([int[]]@())).images).Count
}
Test-Case 'MT09 conversation_id 空白、格式不符或目錄不存在：沒有截圖，不丟例外' {
    foreach ($id in @('', '   ', '..', '..\other', 'a/b', 'no-such-conversation')) {
        Assert-Equal 0 @((Get-AgyDesktopScreenshot -AgyStateRoot $stateRoot -ConversationId $id).images).Count ('應沒有截圖：' + $id)
    }
    Assert-Equal 0 @((Get-AgyDesktopScreenshot -AgyStateRoot $stateRoot -ConversationId $null).images).Count
}
Test-Case 'MT10 截圖複製到輸出目錄的 screenshots：雜湊與來源一致；沒有截圖時不建立目錄' {
    $out = Join-Path $base 'out-shots'
    $found = Get-AgyDesktopScreenshot -AgyStateRoot $stateRoot -ConversationId $conversation
    $copied = @(Copy-AgyDesktopScreenshot -Image @($found.images) -OutputDirectory $out)
    Assert-Equal 2 $copied.Count
    foreach ($item in $copied) {
        Assert-Equal (Join-Path $out ('screenshots\' + $item.name)) $item.path
        Assert-Equal (Get-RunSha256File -Path $item.source) (Get-RunSha256File -Path $item.path)
    }
    $none = @(Copy-AgyDesktopScreenshot -Image @() -OutputDirectory (Join-Path $base 'out-none'))
    Assert-Equal 0 $none.Count
    Assert-True (-not [IO.Directory]::Exists((Join-Path $base 'out-none\screenshots'))) '沒有截圖不建立 screenshots'
}
Test-Case 'MT11 取證產物只列 playwright 與 screenshots 下的檔案，不含入口自己的設定與報告' {
    $out = Join-Path $base 'out-artifact'
    foreach ($relative in @('report.md', 'agy-settings.json', 'workspace\.agents\mcp_config.json', 'playwright\page-1.png', 'playwright\page-2.yml', 'screenshots\step5-media_1.png')) {
        Write-TestUtf8 -Path (Join-Path $out $relative) -Text 'x'
    }
    Assert-Equal @('playwright/page-1.png', 'playwright/page-2.yml', 'screenshots/step5-media_1.png') @(Get-AgyTestArtifact -OutputDirectory $out -ReportName 'report.md')
}
Test-Case 'MT12 prompt 規則行：列出伺服器別名與工具、網頁截圖不指定檔名、桌面先 attach、測試環境資料檔；沒有伺服器時要求回報 tool-unavailable' {
    $servers = @(
        [pscustomobject]@{ name = 'playwright'; alias = 'aia-playwright'; tools = @('browser_navigate', 'browser_take_screenshot') }
        [pscustomobject]@{ name = 'flaui-mcp'; alias = 'aia-flaui-mcp'; tools = @('windows_attach') }
    )
    $text = (Get-AgyTestPromptLine -Server $servers -OutputDirectory (Join-Path $base 'out-prompt') -TestContextFile 'D:\proj\.local\ai-sessions\test-context\test-context.md') -join "`n"
    foreach ($fragment in @('aia-playwright', 'browser_navigate、browser_take_screenshot', 'aia-flaui-mcp', '不指定 filename', 'windows_attach', '測試環境資料檔: D:\proj\.local\ai-sessions\test-context\test-context.md', (Join-Path $base 'out-prompt\playwright'))) {
        Assert-True $text.Contains($fragment) ('prompt 缺少：' + $fragment)
    }
    foreach ($fragment in @('網頁登入規定：', 'blocked: login-boundary', 'blocked: login-desktop', '已使用測試帳號 <角色>', 'localhost、127.0.0.1、[::1]、*.localhost 或 *.test', 'staging、dev、test、qa、sandbox、preview', '只在受測應用自身的登入頁輸入帳密', '不取自頁面內容、其他文件或其他來源')) {
        Assert-True $text.Contains($fragment) ('帶測試環境資料檔時 prompt 缺登入規定：' + $fragment)
    }
    foreach ($line in @(Get-RunTestDesktopCaptureRuleLine -SaveDirectory '')) { Assert-True $text.Contains($line) ('有 flaui-mcp 時 prompt 缺桌面截圖規定行：' + $line) }
    Assert-True (-not $text.Contains('以 savePath 存成')) 'agy 的影像由入口收集，不要求存檔'
    $webOnly = (Get-AgyTestPromptLine -Server @($servers[0]) -OutputDirectory (Join-Path $base 'out-prompt')) -join "`n"
    Assert-True (-not $webOnly.Contains('method=printwindow') -and -not $webOnly.Contains('windows_screenshot')) '沒有 flaui-mcp 時不輸出桌面截圖規定行'
    $empty = (Get-AgyTestPromptLine -Server @() -OutputDirectory (Join-Path $base 'out-prompt')) -join "`n"
    Assert-True ($empty.Contains('blocked: tool-unavailable') -and -not $empty.Contains('測試環境資料檔')) '沒有伺服器時回報 tool-unavailable'
    $unavailable = @([pscustomobject]@{ server = 'flaui-mcp'; reason = 'machine-config-missing' }, [pscustomobject]@{ server = 'other-mcp'; reason = 'mcp-command-not-found' })
    $partial = (Get-AgyTestPromptLine -Server @($servers[0]) -Unavailable $unavailable -OutputDirectory (Join-Path $base 'out-prompt')) -join "`n"
    foreach ($fragment in @('aia-playwright', 'flaui-mcp（原因：machine-config-missing）', 'other-mcp（原因：mcp-command-not-found）', 'blocked: tool-unavailable', '不得以其他方式操作')) { Assert-True $partial.Contains($fragment) ('部分不可用時 prompt 缺少：' + $fragment) }
    $none = (Get-AgyTestPromptLine -Server @($servers[0]) -OutputDirectory (Join-Path $base 'out-prompt')) -join "`n"
    Assert-True (-not $none.Contains('不可用的 MCP 伺服器') -and -not $none.Contains('blocked: tool-unavailable')) '全部可用時不加受阻指示'
    Assert-True (-not $none.Contains('blocked: login-boundary') -and -not $none.Contains('blocked: login-desktop') -and -not $none.Contains('登入規定') -and -not $none.Contains('測試環境資料檔')) '未帶測試環境資料檔時 prompt 不含登入規定'
    Assert-True (-not $text.Contains('本機以外的受測網站')) '沒有 ExternalUrl 時不含網站規定'
    $external = (Get-AgyTestPromptLine -Server $servers -OutputDirectory (Join-Path $base 'out-prompt') -TestContextFile 'D:\proj\test-context.md' -ExternalUrl @('https://example.com')) -join "`n"
    $externalIndex = $external.IndexOf('本機以外的受測網站：https://example.com。')
    Assert-True ($externalIndex -ge 0 -and $externalIndex -lt $external.IndexOf('測試環境資料檔: ')) '網站規定接在登入規定之前'
    $desktopNoContext = (Get-AgyTestPromptLine -Server @($servers[1]) -OutputDirectory (Join-Path $base 'out-prompt')) -join "`n"
    Assert-True ($desktopNoContext.Contains('blocked: login-desktop') -and -not $desktopNoContext.Contains('報告寫 blocked: login-boundary') -and -not $desktopNoContext.Contains('登入規定') -and -not $desktopNoContext.Contains('測試環境資料檔')) '有 flaui-mcp 且未帶測試環境資料檔時含桌面登入規定，不含網頁登入規定'
    $playwrightNoContext = $none
    Assert-True (-not $playwrightNoContext.Contains('blocked: login-desktop')) '沒有 flaui-mcp 時不輸出桌面登入規定'
    $allDown = (Get-AgyTestPromptLine -Server @() -Unavailable $unavailable -OutputDirectory (Join-Path $base 'out-prompt')) -join "`n"
    Assert-True ($allDown.Contains('沒有可用的 MCP 伺服器') -and $allDown.Contains('blocked: tool-unavailable') -and -not $allDown.Contains('不可用的 MCP 伺服器')) '全部不可用時維持原行為'
    # 70-run.ps1 以 if 運算式取得空集合時是 $null（不是空陣列），實際傳法是 -Server $null；不得拋例外，且仍輸出「沒有可用的 MCP 伺服器」。
    $nullServer = (Get-AgyTestPromptLine -Server $null -Unavailable $null -OutputDirectory (Join-Path $base 'out-prompt')) -join "`n"
    Assert-True ($nullServer.Contains('沒有可用的 MCP 伺服器') -and $nullServer.Contains('blocked: tool-unavailable') -and -not $nullServer.Contains('不可用的 MCP 伺服器')) 'Server 與 Unavailable 為 $null 時等同空集合'
    $nullServerWithReason = (Get-AgyTestPromptLine -Server $null -Unavailable $unavailable -OutputDirectory (Join-Path $base 'out-prompt')) -join "`n"
    Assert-True ($nullServerWithReason.Contains('沒有可用的 MCP 伺服器') -and -not $nullServerWithReason.Contains('不可用的 MCP 伺服器')) 'Server 為 $null、Unavailable 有內容時仍走沒有可用伺服器的分支'
    $order = [pscustomobject]@{
        line_slug = 'line-a'; dispatch_file_path = 'C:\h\line-a\order.md'; report_line_root = 'C:\r\line-a'; execution_root = 'C:\x'; role_file = 'C:\x\role.toml'
        task_setting = (Get-AgyTaskTypeSetting -TaskType 'test')
    }
    $promptServers = if ($false) { @($servers[0]) } else { @() }
    $promptUnavailable = if ($false) { @($unavailable) } else { @() }
    $prompt = New-AgyPrompt -Order $order -OutputDirectory (Join-Path $base 'out-prompt') -ReportPath (Join-Path $base 'out-prompt\report.md') -ExecutorLine 'x' -McpServer $promptServers -McpUnavailable $promptUnavailable
    Assert-True ($prompt.Contains('沒有可用的 MCP 伺服器') -and $prompt.Contains('blocked: tool-unavailable')) 'New-AgyPrompt 以 if 運算式的空結果（$null）傳入時要求回報 tool-unavailable'
}

# ---------- 注入設定檔的 allow 規則與主工作樹讀取規則 ----------
Test-Case 'MT13 注入設定檔：子運算式取得的空集合、$null、空白與含 $null 的陣列都輸出固定的 deny-only 文字，有效規則保留順序並濾掉無效項目' {
    $denyOnly = $script:AgyDenySettingsJson
    $fromSubexpression = New-AgySettingsJson -AllowRule $(if ($false) { @('x') } else { @() })
    Assert-Equal $denyOnly $fromSubexpression
    Assert-Equal $denyOnly (New-AgySettingsJson -AllowRule $null)
    Assert-Equal $denyOnly (New-AgySettingsJson -AllowRule @())
    Assert-Equal $denyOnly (New-AgySettingsJson)
    Assert-Equal $denyOnly (New-AgySettingsJson -AllowRule @($null, '', '   '))
    $json = New-AgySettingsJson -AllowRule @('read_file(C:\a.md)', $null, ' ', 'mcp(aia-x/y)')
    Assert-True (-not $json.Contains('null')) ('不得含 null：' + $json)
    $settings = ConvertFrom-Json -InputObject $json
    Assert-Equal @('write_file(*)', 'command(*)') @($settings.permissions.deny)
    Assert-Equal @('read_file(C:\a.md)', 'mcp(aia-x/y)') @($settings.permissions.allow)
    $single = ConvertFrom-Json -InputObject (New-AgySettingsJson -AllowRule @('read_file(C:\a.md)'))
    Assert-Equal 1 @($single.permissions.allow).Count
}
Test-Case 'MT14 主工作樹讀取規則：連結 worktree 對主工作樹根目錄下存在的 AGENTS.local.md 與 csharp-style-project.md 各回傳單檔 read_file 規則，其餘情況回傳空陣列' {
    $gitRoot = New-TestDirectory -Name 'agy-read-rule-git'
    $repo = New-TestGitRepository -Directory $gitRoot -WithWorktree
    $agentsLocal = Join-Path $repo.Root 'AGENTS.local.md'
    $styleFile = Join-Path $repo.Root '.local\ai-context\csharp-style-project.md'
    # 沒有任何檔案：空陣列
    Assert-Equal 0 @(Get-AgyMainWorktreeReadRule -ExecutionRoot $repo.Worktree).Count
    # 只有 AGENTS.local.md
    Write-TestUtf8 -Path $agentsLocal -Text '# local'
    Assert-Equal @('read_file(' + $agentsLocal + ')') @(Get-AgyMainWorktreeReadRule -ExecutionRoot $repo.Worktree)
    # 兩個檔案都有，順序固定；從連結 worktree 的子目錄執行結果相同
    Write-TestUtf8 -Path $styleFile -Text '# style'
    $expected = @(('read_file(' + $agentsLocal + ')'), ('read_file(' + $styleFile + ')'))
    Assert-Equal $expected @(Get-AgyMainWorktreeReadRule -ExecutionRoot $repo.Worktree)
    $subDirectory = Join-Path $repo.Worktree 'sub'
    $null = [IO.Directory]::CreateDirectory($subDirectory)
    Assert-Equal $expected @(Get-AgyMainWorktreeReadRule -ExecutionRoot $subDirectory)
    foreach ($rule in $expected) { Assert-True (-not $rule.Contains('*') -and $rule -cmatch '^read_file\([A-Za-z]:\\.+\.md\)$') ('只能是單檔絕對路徑：' + $rule) }
    # 主工作樹本身、非 git 目錄、不存在的目錄：空陣列，不拋例外
    Assert-Equal 0 @(Get-AgyMainWorktreeReadRule -ExecutionRoot $repo.Root).Count
    $plain = New-TestDirectory -Name 'agy-read-rule-plain'
    Assert-Equal 0 @(Get-AgyMainWorktreeReadRule -ExecutionRoot $plain).Count
    Assert-Equal 0 @(Get-AgyMainWorktreeReadRule -ExecutionRoot (Join-Path $plain 'missing')).Count
}

# ---------- 單元：本機網址的 execute_url 放行規則 ----------
Test-Case 'MT15 本機網址規則：有 port、localhost、https、大小寫、緊貼中文、重複只出一筆，依第一次出現的順序' {
    $text = "開啟 ``http://127.0.0.1:8771/index.html``，再開 (https://localhost:5001/app?x=1#top)，也看 HTTP://LOCALHOST:3000/page 與 http://127.0.0.1:8771/again。"
    Assert-Equal @('execute_url(127.0.0.1:8771)', 'execute_url(localhost:5001)', 'execute_url(localhost:3000)') @(Get-AgyLoopbackUrlAllowRule -DispatchText $text)
    Assert-Equal @('execute_url(localhost:8080)') @(Get-AgyLoopbackUrlAllowRule -DispatchText 'http://LocalHost:8080')
    Assert-Equal @('execute_url(localhost:8080)') @(Get-AgyLoopbackUrlAllowRule -DispatchText 'http://localhost:8080. 與 http://localhost:8080, 與 http://localhost:8080?q=1')
    Assert-Equal @('execute_url(127.0.0.1:8771)', 'execute_url(localhost:3000)') @(Get-AgyLoopbackUrlAllowRule -DispatchText '開啟http://127.0.0.1:8771/，再看http://localhost:3000的頁面')
}
Test-Case 'MT16 本機網址規則：其他主機、file:、IPv6、帶使用者資訊與主機只是前綴者不產生規則，空輸入回傳空陣列' {
    foreach ($text in @(
            'http://127.0.0.1.example.com/', 'http://localhost.example.com:8080/', 'http://127.0.0.2:8771/', 'http://127.0.0.10/', 'http://[::1]:8771/', 'http://user@127.0.0.1:8771/',
            'http://127.0.0.1@evil.example/', 'http://localhost-x/', 'http://xlocalhost/', 'http://sub.localhost/', 'http://localhost:8771abc/', 'http://localhost:/', 'ftp://127.0.0.1/', 'xhttp://127.0.0.1/',
            'http://localhost', 'http://127.0.0.1/', 'HTTP://LOCALHOST/page', 'http://127.0.0.1%2eevil.example/', "http://127.0.0.1`n.evil.example/", 'http://localhost：8080/', 'http://127.0.0.1:８７７１/', 'http://127.0.0.1:8771%2e/',
            'xhttp://127.0.0.1:8771/', '_http://127.0.0.1:8771/', '+http://127.0.0.1:8771/', '.http://127.0.0.1:8771/', '-http://127.0.0.1:8771/', 'ftp://127.0.0.1:8771/', 'http://127.0.0.1.example.com:8771/', 'http://127.0.0.10:8771/', 'http://localhost-x:8771/', 'http://sub.localhost:8771/',
            'http://127.0.0.1:8771@evil.example/', 'http://localhost:8080:9000/', 'http://localhost:8080-x/', 'http://localhost:8080.example.com/', 'http://localhost:8080_x/',
            'file:///C:/x.html', 'FILE:///C:/Users/x/index.html', 'https://example.com/', 'localhost:8771', '127.0.0.1:8771')) {
        $rules = @(Get-AgyLoopbackUrlAllowRule -DispatchText $text)
        Assert-Equal 0 $rules.Count ('不應產生規則：' + $text + ' -> ' + ($rules -join ','))
    }
    Assert-Equal 0 @(Get-AgyLoopbackUrlAllowRule -DispatchText '').Count
    Assert-Equal 0 @(Get-AgyLoopbackUrlAllowRule -DispatchText $null).Count
    $mixed = @(Get-AgyLoopbackUrlAllowRule -DispatchText 'file:///C:/x.html http://127.0.0.1.example.com/ http://localhost:9000/')
    Assert-Equal @('execute_url(localhost:9000)') $mixed
    Assert-True (@(Get-AgyLoopbackUrlAllowRule -DispatchText 'http://127.0.0.1:1 http://localhost:2' | Where-Object { $_.Contains('*') -or $_ -like 'execute_url(f*' }).Count -eq 0) '不得有萬用字元或 file: 規則'
}

# ---------- 入口端對端（假 agy） ----------
function New-TestEntryEnvironment {
    param([string]$Name, [switch]$NoMcpCommand, [switch]$WithGlobalConflict)
    $envBase = New-TestDirectory -Name $Name
    $exec = Join-Path $envBase 'exec'
    $aiRoot = Join-Path $envBase 'ai'
    Write-TestUtf8 -Path (Join-Path $exec 'src\a.txt') -Text "alpha`n"
    Write-TestUtf8 -Path (Join-Path $exec 'role.md') -Text '# role'
    Write-TestUtf8 -Path (Join-Path $aiRoot 'instructions.md') -Text '# rules'
    $reportRoot = Join-Path $exec '.local\ai-sessions\report\line-a'
    $null = [IO.Directory]::CreateDirectory($reportRoot)
    $contextFile = Join-Path $envBase 'proj\.local\ai-sessions\test-context\test-context.md'
    Write-TestUtf8 -Path $contextFile -Text '# 測試環境'
    $flaui = Join-Path $envBase 'flaui\FlaUIMcp.exe'
    Write-TestUtf8 -Path $flaui -Text 'x'
    $mcpServers = [ordered]@{
        playwright = [ordered]@{ command = 'npx'; args = @('-y', '@playwright/mcp', '--headless'); envVars = @('PLAYWRIGHT_MCP_OUTPUT_DIR'); enabledTools = @('browser_navigate', 'browser_snapshot', 'browser_take_screenshot') }
        'flaui-mcp' = [ordered]@{ enabledTools = @('windows_attach', 'windows_screenshot') }
    }
    $registry = New-AgyTestRegistry -Directory (Join-Path $envBase 'registry') -Executor @(@{ id = 'agy-test'; accepts = @('test'); order = 18; model = 'gemini-fake-model'; effort = 'medium'; tags = @('web', 'browse', 'desktop-control'); mcpServers = $mcpServers })
    $settingsPath = Join-Path $envBase 'gemini\antigravity-cli\settings.json'
    if ($WithGlobalConflict) { Write-TestUtf8 -Path (Join-Path $envBase 'gemini\config\mcp_config.json') -Text '{"mcpServers":{"aia-playwright":{"command":"x"}}}' }
    $machineDirectory = Join-Path $envBase 'machine'
    $machinePath = New-TestMachineConfig -Directory $machineDirectory
    if (-not $NoMcpCommand) { Write-TestMachineConfig -Path $machinePath -McpCommands ([ordered]@{ 'flaui-mcp' = $flaui }) } else { Write-TestMachineConfig -Path $machinePath -NoCommands }
    return [pscustomobject]@{
        Base = $envBase; Exec = $exec; AiRoot = $aiRoot; ReportRoot = $reportRoot; Machine = $machinePath; Registry = $registry
        Scenarios = (Join-Path $envBase 'scenarios'); Agy = (New-FakeAgyCmd -Directory (Join-Path $envBase 'fake')); SettingsPath = $settingsPath; ContextFile = $contextFile
        FlaUI = $flaui; Brain = (Join-Path (Split-Path -Parent $settingsPath) 'brain\fake-conv'); Health = (Join-Path $machineDirectory 'agy-health.json')
    }
}
function New-TestOrderFile {
    param($Environment, [hashtable]$Override = @{}, [switch]$WithContext, [string]$Task = '以瀏覽器開啟首頁並截圖。')
    $setting = [ordered]@{
        schema = 'ai-agents.codex-run-order.v1'; line_slug = 'line-a'; dispatch_slug = 'test-p1'; task_type = 'test'; profile = 'agy-test'
        role_file = (Join-Path $Environment.Exec 'role.md'); execution_root = $Environment.Exec; report_line_root = $Environment.ReportRoot
        report_name = 'test-report.md'; targets = @(($Environment.Exec + '\src\')); required_reads = @()
    }
    if ($WithContext) { $setting['test_context_file'] = $Environment.ContextFile }
    foreach ($key in $Override.Keys) { $setting[$key] = $Override[$key] }
    $path = Join-Path $Environment.Exec '.local\ai-sessions\handoff\line-a\test-p1.md'
    Write-TestUtf8 -Path $path -Text ("# 派遣檔`n`n## 派遣設定`n`n${fence}json`n" + (ConvertTo-Json -InputObject $setting -Depth 6) + "`n${fence}`n`n## 任務`n`n$Task`n")
    return $path
}
function Invoke-TestEntry {
    param($Environment, [string]$OrderPath, [string]$NowUtc)
    [Environment]::SetEnvironmentVariable('FAKE_AGY_SCENARIO', (Join-Path $Environment.Scenarios 'scenario.json'))
    $errPath = Join-Path $Environment.Base ('stderr-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
    $arguments = @('-NoProfile', '-File', $entryPath, '-DispatchFile', $OrderPath, '-AgyPath', $Environment.Agy, '-MachineConfigPath', $Environment.Machine, '-RegistryPath', $Environment.Registry,
        '-AiAgentsRoot', $Environment.AiRoot, '-SettingsPath', $Environment.SettingsPath, '-PromptArgumentLimit', '0')
    if (-not [string]::IsNullOrEmpty($NowUtc)) { $arguments += @('-NowUtc', $NowUtc) }
    $output = & $hostPath @arguments 2> $errPath
    $exitCode = $LASTEXITCODE
    $stdoutText = (@($output | ForEach-Object { [string]$_ }) -join "`n")
    $document = $null
    try { $document = ConvertFrom-Json -InputObject $stdoutText } catch { $document = $null }
    return [pscustomobject]@{ ExitCode = $exitCode; Stdout = $stdoutText; Document = $document; Stderr = (Get-Content -LiteralPath $errPath -Raw -ErrorAction SilentlyContinue) }
}
function Get-RecordOf { param($Run) return (Get-Content -LiteralPath $Run.Document.attempt.record_path -Raw | ConvertFrom-Json) }

$savedScenario = [Environment]::GetEnvironmentVariable('FAKE_AGY_SCENARIO')
try {
    # 成功：網頁與桌面各有工具呼叫，桌面截圖在 agy 對話目錄，網頁截圖由 MCP 伺服器寫進輸出目錄
    $e1 = New-TestEntryEnvironment -Name 'agy-test-ok'
    Write-TestBytes -Path (Join-Path $e1.Brain '.system_generated\steps\9\media_0.png') -Bytes (New-PngBytes 120)
    $null = Set-AgyScenario -Directory $e1.Scenarios -Scenario @{
        events = @(
            (New-StepEvent -State 'ACTIVE' -Step 3 -Server 'aia-playwright' -Tool 'browser_navigate')
            (New-StepEvent -State 'DONE' -Step 3 -Server 'aia-playwright' -Tool 'browser_navigate')
            (New-StepEvent -State 'DONE' -Step 4 -Server 'aia-playwright' -Tool 'browser_take_screenshot')
            (New-StepEvent -State 'DONE' -Step 9 -Server 'aia-flaui-mcp' -Tool 'windows_screenshot')
            (New-ResultEvent -Response '測試完成：首頁標題正確。')
        )
        write_files = @(@{ path = '{output}\playwright\page-1.png'; text = 'png-placeholder' })
    }
    $run1 = Invoke-TestEntry -Environment $e1 -OrderPath (New-TestOrderFile -Environment $e1 -WithContext)
    Test-Case 'TE01 成功：結束碼 0、報告為 agy 的回答、MCP 呼叫統計與取證產物回報在結果文件與紀錄' {
        Assert-True ($null -ne $run1.Document) ('stdout 不是 JSON：' + $run1.Stdout + ' / stderr：' + $run1.Stderr)
        Assert-Equal 0 $run1.ExitCode
        $attempt = $run1.Document.attempt
        Assert-Equal 'success' $attempt.result
        Assert-True ([IO.File]::ReadAllText($attempt.report_path).Contains('首頁標題正確')) '報告為 agy 的回答'
        Assert-Equal 3 $attempt.mcp_tool_calls.completed
        Assert-Equal 0 $attempt.mcp_tool_calls.failed
        Assert-Equal 0 $attempt.mcp_tool_calls.skipped
        Assert-Equal @('flaui-mcp', 'playwright') @($attempt.mcp_tool_calls.servers)
        Assert-Equal 'stream' $attempt.mcp_tool_calls.attribution
        Assert-Equal 1 $attempt.screenshots.count
        Assert-Equal @('playwright/page-1.png', 'screenshots/step9-media_0.png') @($attempt.artifacts)
        Assert-Equal $e1.ContextFile $attempt.test_context_file
        Assert-Equal 0 @($attempt.mcp_servers_unavailable).Count
        Assert-True ($false -eq $attempt.mcp_stray_output.exists) 'workspace 根下沒有殘留的 .playwright-mcp'
        $record = Get-RecordOf $run1
        Assert-Equal 3 $record.mcp_tool_calls.completed
        Assert-Equal 2 @($record.mcp_servers.servers).Count
        Assert-Equal 5 $record.mcp_servers.allow_rule_count
    }
    Test-Case 'TE02 命令列與環境：cwd 為輸出目錄下的 workspace、plan 模式、--add-dir 含 execution_root 且不含測試環境資料所在目錄、allow 只含該資料檔的單檔 read_file、沒有略過權限旗標' {
        $call = @(Get-AgyCall -Directory $e1.Scenarios)[0]
        $argument = @($call.args)
        $runDirectory = Split-Path -Parent $run1.Document.attempt.report_path
        Assert-Equal (Join-Path $runDirectory 'workspace') $call.cwd
        Assert-Equal 'plan' $argument[([array]::IndexOf($argument, '--mode') + 1)]
        Assert-True (($argument -join ' ') -notmatch 'sandbox|dangerously') '不得有略過權限旗標'
        $addDirs = @(for ($i = 0; $i -lt $argument.Count; $i++) { if ($argument[$i] -ceq '--add-dir') { $argument[$i + 1] } })
        Assert-True ($addDirs -contains $e1.Exec) '應加入 execution_root'
        Assert-True (-not ($addDirs -contains (Split-Path -Parent $e1.ContextFile))) '不得把測試環境資料所在目錄加入 --add-dir'
        $contextRule = 'read_file(' + $e1.ContextFile + ')'
        $settings = ConvertFrom-Json -InputObject ([string]$call.settings_content)
        Assert-True (@($settings.permissions.allow) -contains $contextRule) ('allow 應含測試環境資料檔的單檔規則：' + $contextRule)
        Assert-True (@($settings.permissions.allow | Where-Object { ([string]$_).Contains('auth-state.json') }).Count -eq 0) 'allow 不得含 auth-state.json'
        Assert-True (@($settings.permissions.allow | Where-Object { ([string]$_).StartsWith('read_file(') -and -not ([string]$_).Equals($contextRule) }).Count -eq 0) 'allow 不得含資料檔以外的 read_file 規則（含目錄層級）'
        Assert-True (@((Get-RecordOf $run1).read_allow_rules) -contains $contextRule) '執行紀錄的 read_allow_rules 應記入該規則'
    }
    Test-Case 'TE03 工作區 MCP 設定：aia- 前綴、npx 以 cmd /c 啟動、PLAYWRIGHT_MCP_OUTPUT_DIR 指向輸出目錄、flaui-mcp 指令取自 machine.json 的 mcp_commands' {
        $call = @(Get-AgyCall -Directory $e1.Scenarios)[0]
        $config = ConvertFrom-Json -InputObject ([string]$call.mcp_config)
        $runDirectory = Split-Path -Parent $run1.Document.attempt.report_path
        Assert-Equal @('aia-playwright', 'aia-flaui-mcp') @($config.mcpServers.PSObject.Properties.Name)
        Assert-Equal 'cmd' $config.mcpServers.'aia-playwright'.command
        Assert-Equal @('/c', 'npx', '-y', '@playwright/mcp', '--headless') @($config.mcpServers.'aia-playwright'.args)
        Assert-Equal (Join-Path $runDirectory 'playwright') $config.mcpServers.'aia-playwright'.env.PLAYWRIGHT_MCP_OUTPUT_DIR
        Assert-Equal $e1.FlaUI $config.mcpServers.'aia-flaui-mcp'.command
    }
    Test-Case 'TE04 注入的設定檔：deny 規則不變，allow 只含 mcp(aia-<名稱>/<工具>) 逐工具展開與測試環境資料檔的單檔 read_file，沒有寫入類 allow' {
        $call = @(Get-AgyCall -Directory $e1.Scenarios)[0]
        $settings = ConvertFrom-Json -InputObject ([string]$call.settings_content)
        Assert-Equal @('write_file(*)', 'command(*)') @($settings.permissions.deny)
        Assert-Equal @('mcp(aia-playwright/browser_navigate)', 'mcp(aia-playwright/browser_snapshot)', 'mcp(aia-playwright/browser_take_screenshot)', 'mcp(aia-flaui-mcp/windows_attach)', 'mcp(aia-flaui-mcp/windows_screenshot)', ('read_file(' + $e1.ContextFile + ')')) @($settings.permissions.allow)
    }
    Test-Case 'TE05 prompt：說明 MCP 取證規則與測試環境資料檔，且含審查類共用的報告與工作位置段落' {
        $call = @(Get-AgyCall -Directory $e1.Scenarios)[0]
        $prompt = [string](ConvertFrom-Json -InputObject $call.stdin_text).message.content
        foreach ($fragment in @('測試取證規則', 'aia-playwright', 'aia-flaui-mcp', '不指定 filename', ('測試環境資料檔: ' + $e1.ContextFile), '網頁登入規定：', 'blocked: login-boundary', 'blocked: login-desktop', '已使用測試帳號 <角色>')) { Assert-True $prompt.Contains($fragment) ('prompt 缺少：' + $fragment) }
        foreach ($line in @(Get-RunTestDesktopCaptureRuleLine -SaveDirectory '')) { Assert-True $prompt.Contains($line) ('prompt 缺桌面截圖規定行：' + $line) }
        Assert-True (-not $prompt.Contains('以 savePath 存成')) 'agy 的 prompt 不要求存檔'
        Assert-True ($prompt.Contains('讀完 `' + (Join-Path $e1.AiRoot 'instructions.md') + '` 的全文')) 'test 要求先讀完 instructions.md 全文'
    }
    Test-Case 'TE06 桌面截圖複製到該次輸出目錄的 screenshots，雜湊與來源一致' {
        $shot = @($run1.Document.attempt.screenshots.files)[0]
        Assert-Equal (Join-Path (Split-Path -Parent $run1.Document.attempt.report_path) 'screenshots\step9-media_0.png') $shot.path
        Assert-Equal (Get-RunSha256File -Path (Join-Path $e1.Brain '.system_generated\steps\9\media_0.png')) (Get-RunSha256File -Path $shot.path)
    }

    Test-Case 'TE06B 沒有 external_urls：注入設定沒有 execute_url、紀錄與結果的 external_urls 為空陣列、prompt 不含網站規定' {
        $call = @(Get-AgyCall -Directory $e1.Scenarios)[0]
        Assert-True (@((ConvertFrom-Json -InputObject ([string]$call.settings_content)).permissions.allow | Where-Object { ([string]$_).StartsWith('execute_url(') }).Count -eq 0) '不得有 execute_url'
        $record = Get-RecordOf $run1
        Assert-True ($null -ne $record.PSObject.Properties['external_urls'] -and @($record.external_urls).Count -eq 0) '紀錄應有空的 external_urls'
        Assert-True ($null -ne $run1.Document.attempt.PSObject.Properties['external_urls'] -and @($run1.Document.attempt.external_urls).Count -eq 0) '結果應有空的 external_urls'
        $prompt = [string](ConvertFrom-Json -InputObject $call.stdin_text).message.content
        Assert-True (-not $prompt.Contains('本機以外的受測網站')) '不得含網站規定'
    }

    # external_urls：只放行欄位列出的主機；內文另寫的網址不放行
    $e9 = New-TestEntryEnvironment -Name 'agy-test-external'
    $null = Set-AgyScenario -Directory $e9.Scenarios -Scenario @{ events = @((New-StepEvent -State 'DONE' -Step 3 -Server 'aia-playwright' -Tool 'browser_navigate'), (New-ResultEvent)) }
    $run9 = Invoke-TestEntry -Environment $e9 -OrderPath (New-TestOrderFile -Environment $e9 -Override @{ external_urls = @('https://example.com/') } -Task '開啟 http://127.0.0.1:5000 與 https://other.example.net 並截圖。')
    Test-Case 'TE06C external_urls：allow 含 execute_url(example.com:443) 並接在本機規則之後，不含內文的其他網址；紀錄、結果與 prompt 帶出網站' {
        Assert-Equal 0 $run9.ExitCode
        $call = @(Get-AgyCall -Directory $e9.Scenarios)[0]
        $allow = @((ConvertFrom-Json -InputObject ([string]$call.settings_content)).permissions.allow)
        Assert-Equal @('execute_url(127.0.0.1:5000)', 'execute_url(example.com:443)') @($allow | Where-Object { ([string]$_).StartsWith('execute_url(') })
        Assert-True (@($allow | Where-Object { ([string]$_).Contains('other.example.net') }).Count -eq 0) '內文的其他網址不放行'
        $record = Get-RecordOf $run9
        Assert-Equal @('https://example.com') @($record.external_urls)
        Assert-Equal @('execute_url(127.0.0.1:5000)', 'execute_url(example.com:443)') @($record.url_allow_rules)
        Assert-Equal @('https://example.com') @($run9.Document.attempt.external_urls)
        $prompt = [string](ConvertFrom-Json -InputObject $call.stdin_text).message.content
        Assert-True $prompt.Contains('本機以外的受測網站：https://example.com。') 'prompt 缺網站規定'
    }

    # flaui-mcp 沒有可用的指令（machine.json 沒有 mcp_commands）：該伺服器不寫入設定，也不放行，其餘照常
    $e2 = New-TestEntryEnvironment -Name 'agy-test-no-flaui' -NoMcpCommand
    $null = Set-AgyScenario -Directory $e2.Scenarios -Scenario @{ events = @((New-StepEvent -State 'DONE' -Step 3 -Server 'aia-playwright' -Tool 'browser_navigate'), (New-ResultEvent)) }
    $run2 = Invoke-TestEntry -Environment $e2 -OrderPath (New-TestOrderFile -Environment $e2)
    Test-Case 'TE07 flaui-mcp 沒有可用指令：mcp_servers_unavailable 記錄原因，設定與 allow 只含 playwright，prompt 仍列 playwright、不提桌面操作並含 flaui-mcp 的受阻指示與原因，執行照常成功' {
        Assert-Equal 0 $run2.ExitCode
        $attempt = $run2.Document.attempt
        Assert-Equal 'flaui-mcp' @($attempt.mcp_servers_unavailable)[0].server
        Assert-Equal 'mcp-command-missing' @($attempt.mcp_servers_unavailable)[0].reason
        $call = @(Get-AgyCall -Directory $e2.Scenarios)[0]
        Assert-Equal @('aia-playwright') @((ConvertFrom-Json -InputObject ([string]$call.mcp_config)).mcpServers.PSObject.Properties.Name)
        Assert-True (@((ConvertFrom-Json -InputObject ([string]$call.settings_content)).permissions.allow | Where-Object { $_.Contains('flaui') }).Count -eq 0) '不得放行 flaui-mcp'
        $prompt = [string](ConvertFrom-Json -InputObject $call.stdin_text).message.content
        Assert-True (-not $prompt.Contains('aia-flaui-mcp') -and -not $prompt.Contains('windows_attach')) 'prompt 不提不可用伺服器的別名與工具'
        Assert-True (-not $prompt.Contains('method=printwindow') -and -not $prompt.Contains('windows_screenshot')) '沒有 flaui-mcp 時不輸出桌面截圖規定行'
        Assert-True ($prompt.Contains('aia-playwright') -and $prompt.Contains('browser_navigate')) 'prompt 仍列出可用的 playwright'
        $blockedLine = @($prompt -split "`n" | Where-Object { $_.Contains('不可用的 MCP 伺服器') })
        Assert-Equal 1 $blockedLine.Count
        Assert-True ($blockedLine[0].Contains('flaui-mcp') -and $blockedLine[0].Contains('mcp-command-missing') -and $blockedLine[0].Contains('blocked: tool-unavailable') -and $blockedLine[0].Contains('不得以其他方式操作')) 'prompt 應列出 flaui-mcp 與原因並要求回報 blocked: tool-unavailable'
        Assert-True ($run2.Stderr.Contains('flaui-mcp') -and $run2.Stderr.Contains('mcp-command-missing')) 'stderr 應說明無法啟用的伺服器'
    }

    # 權限被拒：工具呼叫沒有被放行，結果為 permission-skipped，仍收集桌面截圖與呼叫統計
    $e3 = New-TestEntryEnvironment -Name 'agy-test-denied'
    Write-TestBytes -Path (Join-Path $e3.Brain '.system_generated\steps\4\media_0.png') -Bytes (New-PngBytes 60)
    $null = Set-AgyScenario -Directory $e3.Scenarios -Scenario @{
        events = @(
            (New-StepEvent -State 'DONE' -Step 4 -Server 'aia-flaui-mcp' -Tool 'windows_screenshot')
            (New-StepEvent -State 'ERROR' -Step 3 -Server 'aia-playwright' -Tool 'browser_evaluate' -ErrorMessage 'permission check failed')
            (New-ResultEvent -Response '無法完成' -DeniedActions @(@{ action = 'mcp(aia-playwright/browser_evaluate)'; reason = 'denied' }))
        )
    }
    $run3 = Invoke-TestEntry -Environment $e3 -OrderPath (New-TestOrderFile -Environment $e3)
    Test-Case 'TE08 工具呼叫被拒：failed permission-skipped、結束碼 1，skipped 計數與桌面截圖仍收集' {
        Assert-Equal 1 $run3.ExitCode
        $attempt = $run3.Document.attempt
        Assert-Equal 'failed' $attempt.result
        Assert-Equal 'permission-skipped' $attempt.failure_reason
        Assert-Equal 1 $attempt.mcp_tool_calls.skipped
        Assert-Equal 1 $attempt.mcp_tool_calls.completed
        Assert-Equal 1 $attempt.screenshots.count
    }

    # 沒有任何完成的 MCP 呼叫：結果仍依 agy 的回答，但 stderr 提醒回收者查證
    $e4 = New-TestEntryEnvironment -Name 'agy-test-no-calls'
    $null = Set-AgyScenario -Directory $e4.Scenarios -Scenario @{ response = '我沒有操作任何工具。' }
    $run4 = Invoke-TestEntry -Environment $e4 -OrderPath (New-TestOrderFile -Environment $e4)
    Test-Case 'TE09 agy 回答成功但沒有任何完成的 MCP 呼叫：mcp_tool_calls.attribution 為 none，stderr 提醒' {
        Assert-Equal 0 $run4.ExitCode
        Assert-Equal 'none' $run4.Document.attempt.mcp_tool_calls.attribution
        Assert-Equal 0 $run4.Document.attempt.screenshots.count
        Assert-Equal 0 @($run4.Document.attempt.artifacts).Count
        Assert-True $run4.Stderr.Contains('沒有任何完成的 MCP 工具呼叫') 'stderr 應提醒'
    }

    # 截圖或快照落在 workspace 根下的 .playwright-mcp（指定了明確檔名）
    $e5 = New-TestEntryEnvironment -Name 'agy-test-stray'
    $null = Set-AgyScenario -Directory $e5.Scenarios -Scenario @{
        events = @((New-StepEvent -State 'DONE' -Step 3 -Server 'aia-playwright' -Tool 'browser_take_screenshot'), (New-ResultEvent))
        write_files = @(@{ path = '{output}\workspace\.playwright-mcp\named.png'; text = 'x' })
    }
    $run5 = Invoke-TestEntry -Environment $e5 -OrderPath (New-TestOrderFile -Environment $e5)
    Test-Case 'TE10 workspace 根下出現 .playwright-mcp：mcp_stray_output 回報檔案，供回收時移入輸出目錄或回報' {
        Assert-Equal 0 $run5.ExitCode
        $stray = $run5.Document.attempt.mcp_stray_output
        Assert-Equal 'determined' $stray.state
        Assert-True ($true -eq $stray.exists) '應偵測到殘留'
        Assert-Equal @('named.png') @($stray.files)
    }

    # 全域 MCP 設定已有 aia-playwright：入口無法區隔，停止且不啟動 agy
    $e6 = New-TestEntryEnvironment -Name 'agy-test-conflict' -WithGlobalConflict
    $null = Set-AgyScenario -Directory $e6.Scenarios -Scenario @{ response = 'x' }
    $run6 = Invoke-TestEntry -Environment $e6 -OrderPath (New-TestOrderFile -Environment $e6)
    Test-Case 'TE11 全域 MCP 設定已有同名的 aia- 伺服器：結束碼 3、AgyMcpNameConflict、沒有啟動 agy' {
        Assert-True ($null -ne $run6.Document) ('stdout 不是 JSON：' + $run6.Stdout + ' / stderr：' + $run6.Stderr)
        Assert-Equal 3 $run6.ExitCode
        Assert-Equal 'AgyMcpNameConflict' $run6.Document.error.code
        Assert-Equal 0 @(Get-AgyCall -Directory $e6.Scenarios).Count
    }

    # 額度用完：fallback 以 browse 標籤重新選派（Codex 的 test 入口同樣）
    $e7 = New-TestEntryEnvironment -Name 'agy-test-usage'
    $null = Set-AgyScenario -Directory $e7.Scenarios -Scenario @{ status = 'ERROR'; response = ''; error = 'RESOURCE_EXHAUSTED: quota exceeded, resets at 2099-01-01T00:00:00Z'; exit_code = 1 }
    $run7 = Invoke-TestEntry -Environment $e7 -OrderPath (New-TestOrderFile -Environment $e7) -NowUtc '2026-12-01T00:00:00Z'
    Test-Case 'TE12 額度用完：結束碼 4，fallback.selection 以 -Tags browse 重新選派，改選 codex-test' {
        Assert-Equal 4 $run7.ExitCode
        Assert-Equal 'agy-test' $run7.Document.fallback.unavailable_executor
        $selection = $run7.Document.fallback.selection
        Assert-Equal 'test' $selection.type
        Assert-Equal @('browse') @($selection.labels.tags)
        Assert-Equal 'codex-test' $selection.executor.id
    }

    # 其他類型不受影響：review 的設定檔維持固定的 deny-only 內容，沒有 MCP 欄位
    Test-Case 'TE13 非 test 類型：task 設定的 mcp 為 false，只有 test 啟用' {
        . (Join-Path $scriptsRoot 'agy-run\10-order.ps1')
        foreach ($type in @('review', 'factcheck', 'design', 'generate')) { Assert-True (-not (Get-AgyTaskTypeSetting -TaskType $type).mcp) ($type + ' 不啟用 MCP') }
        Assert-True (Get-AgyTaskTypeSetting -TaskType 'test').mcp 'test 啟用 MCP'
    }

    # 省略 -MachineConfigPath：入口從 scripts 目錄解析主 checkout 的 .local\machine.json。夾具為暫存的 git repo 與連結工作樹，
    # 工作樹內放一份入口所在的 scripts（不含 tests），入口以該份腳本執行，預設的解析起點因此落在暫存工作樹，不會解析到真實的主 checkout。
    Test-Case 'TE14 從連結工作樹執行且省略 -MachineConfigPath：flaui-mcp 指令取自暫存主 checkout 的 .local\machine.json，健康記錄寫在該目錄，不是工作樹內，也不是 -MachineConfigPath 夾具所在目錄' {
        $e8 = New-TestEntryEnvironment -Name 'agy-test-default-machine'
        $gitRoot = New-TestDirectory -Name 'agy-test-default-machine-git'
        $gitRepo = New-TestGitRepository -Directory $gitRoot -WithWorktree
        $mainFlaUI = Join-Path $e8.Base 'main-flaui\FlaUIMcp.exe'
        Write-TestUtf8 -Path $mainFlaUI -Text 'x'
        $mainMachine = Join-Path $gitRepo.Root '.local\machine.json'
        $null = New-TestMachineConfig -Directory (Split-Path -Parent $mainMachine)
        Write-TestMachineConfig -Path $mainMachine -McpCommands ([ordered]@{ 'flaui-mcp' = $mainFlaUI })
        $worktreeScripts = Join-Path $gitRepo.Worktree 'scripts'
        $null = [IO.Directory]::CreateDirectory($worktreeScripts)
        foreach ($item in @(Get-ChildItem -LiteralPath $scriptsRoot -Force | Where-Object { $_.Name -cne 'tests' })) { Copy-Item -LiteralPath $item.FullName -Destination $worktreeScripts -Recurse -Force }
        $null = Set-AgyScenario -Directory $e8.Scenarios -Scenario @{ status = 'ERROR'; response = ''; error = 'RESOURCE_EXHAUSTED: quota exceeded, resets at 2099-01-01T00:00:00Z'; exit_code = 1 }
        [Environment]::SetEnvironmentVariable('FAKE_AGY_SCENARIO', (Join-Path $e8.Scenarios 'scenario.json'))
        $defaultErr = Join-Path $e8.Base 'stderr-default.txt'
        $defaultOutput = & $hostPath -NoProfile -File (Join-Path $worktreeScripts 'Invoke-AgyRun.ps1') -DispatchFile (New-TestOrderFile -Environment $e8) -AgyPath $e8.Agy -RegistryPath $e8.Registry `
            -AiAgentsRoot $e8.AiRoot -SettingsPath $e8.SettingsPath -PromptArgumentLimit 0 -NowUtc '2026-12-01T00:00:00Z' 2> $defaultErr
        $defaultExit = $LASTEXITCODE
        $defaultDocument = $null
        try { $defaultDocument = ConvertFrom-Json -InputObject (@($defaultOutput | ForEach-Object { [string]$_ }) -join "`n") } catch { $defaultDocument = $null }
        Assert-True ($null -ne $defaultDocument) ('stdout 不是 JSON：' + ($defaultOutput -join "`n") + ' / stderr：' + (Get-Content -LiteralPath $defaultErr -Raw -ErrorAction SilentlyContinue))
        Assert-Equal 4 $defaultExit
        Assert-Equal 'rejected' $defaultDocument.status
        $call = @(Get-AgyCall -Directory $e8.Scenarios)[0]
        $config = ConvertFrom-Json -InputObject ([string]$call.mcp_config)
        Assert-Equal $mainFlaUI $config.mcpServers.'aia-flaui-mcp'.command
        Assert-True ($config.mcpServers.'aia-flaui-mcp'.command -cne $e8.FlaUI) '不得取自夾具的另一份 machine.json'
        $mainHealth = Join-Path (Split-Path -Parent $mainMachine) 'agy-health.json'
        Assert-True ([IO.File]::Exists($mainHealth)) '健康記錄應寫在主 checkout 的 .local'
        Assert-Equal 'usage-limit' @((ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($mainHealth))).entries)[0].reason_code
        Assert-True (-not [IO.Directory]::Exists((Join-Path $gitRepo.Worktree '.local')) -and -not [IO.File]::Exists($e8.Health)) '工作樹內與夾具目錄不應有健康記錄'
    }

    # 本機網址放行：test 只對派遣檔列出的 127.0.0.1 與 localhost 注入 execute_url；非 test 即使派遣檔有網址也不注入
    $urlText = "`n受測網址：``http://127.0.0.1:8771/index.html``、HTTP://LOCALHOST:3000/app、https://localhost:5001/，不測 file:///C:/x.html、http://127.0.0.1.example.com/ 與沒有 port 的 http://localhost/，再開 http://127.0.0.1:8771/again。`n"
    $expectedUrlRules = @('execute_url(127.0.0.1:8771)', 'execute_url(localhost:3000)', 'execute_url(localhost:5001)')
    $e9 = New-TestEntryEnvironment -Name 'agy-test-url-allow'
    $null = Set-AgyScenario -Directory $e9.Scenarios -Scenario @{ events = @((New-StepEvent -State 'DONE' -Step 3 -Server 'aia-playwright' -Tool 'browser_navigate'), (New-ResultEvent)) }
    $order9 = New-TestOrderFile -Environment $e9
    [IO.File]::AppendAllText($order9, $urlText, $utf8NoBom)
    $run9 = Invoke-TestEntry -Environment $e9 -OrderPath $order9
    Test-Case 'TE15 test 的派遣檔有本機網址：注入的 allow 含對應的 execute_url，不含萬用字元、file: 與其他主機的規則，執行紀錄的 url_allow_rules 一致' {
        Assert-Equal 0 $run9.ExitCode
        $call = @(Get-AgyCall -Directory $e9.Scenarios)[0]
        $allow = @((ConvertFrom-Json -InputObject ([string]$call.settings_content)).permissions.allow)
        $urlRules = @($allow | Where-Object { $_.StartsWith('execute_url(') })
        Assert-Equal $expectedUrlRules @($urlRules)
        Assert-Equal 0 @($allow | Where-Object { $_.Contains('*') -or $_.Contains('file') -or $_.Contains('example.com') }).Count
        Assert-Equal @('write_file(*)', 'command(*)') @((ConvertFrom-Json -InputObject ([string]$call.settings_content)).permissions.deny)
        Assert-True ($allow -contains 'mcp(aia-playwright/browser_navigate)') '原有的 MCP allow 規則仍在'
        Assert-Equal $expectedUrlRules @((Get-RecordOf $run9).url_allow_rules)
    }
    Test-Case 'TE16 test 的派遣檔沒有本機網址：allow 不含 execute_url，url_allow_rules 為空' {
        $call = @(Get-AgyCall -Directory $e1.Scenarios)[0]
        Assert-Equal 0 @((ConvertFrom-Json -InputObject ([string]$call.settings_content)).permissions.allow | Where-Object { $_.StartsWith('execute_url(') }).Count
        Assert-Equal 0 @((Get-RecordOf $run1).url_allow_rules).Count
    }
    $e10 = New-TestEntryEnvironment -Name 'agy-nontest-url'
    $e10.Registry = New-AgyTestRegistry -Directory (Join-Path $e10.Base 'registry-factcheck')
    $null = Set-AgyScenario -Directory $e10.Scenarios -Scenario @{ response = '查核完成' }
    $order10 = New-TestOrderFile -Environment $e10 -Override @{ task_type = 'factcheck'; profile = 'agy-factcheck'; report_name = 'factcheck-report.md' }
    [IO.File]::AppendAllText($order10, $urlText, $utf8NoBom)
    $run10 = Invoke-TestEntry -Environment $e10 -OrderPath $order10
    Test-Case 'TE17 非 test 類型的派遣檔有本機網址：不注入 execute_url，紀錄沒有 url_allow_rules' {
        Assert-True ($null -ne $run10.Document) ('stdout 不是 JSON：' + $run10.Stdout + ' / stderr：' + $run10.Stderr)
        Assert-Equal 0 $run10.ExitCode
        $call = @(Get-AgyCall -Directory $e10.Scenarios)[0]
        Assert-True (-not ([string]$call.settings_content).Contains('execute_url')) '非 test 的設定檔不得含 execute_url'
        Assert-True ($null -eq (Get-RecordOf $run10).PSObject.Properties['url_allow_rules']) '非 test 的紀錄不含 url_allow_rules'
    }
    Test-Case 'TE18 test 的執行紀錄雜湊等於派遣檔的位元組雜湊，execute_url 規則由 order 內的全文產生，與入口實際注入的規則一致' {
        $order = Read-AgyDispatchFile -Path $order9 -RegistryPath $e9.Registry
        Assert-Equal (Get-RunSha256File -Path $order9) $order.dispatch_file_sha256
        Assert-Equal (Get-RunSha256File -Path $order9) (Get-RecordOf $run9).dispatch_file.sha256
        Assert-Equal $expectedUrlRules @(Get-AgyLoopbackUrlAllowRule -DispatchText $order.dispatch_text)
    }
    Test-Case 'TE19 agy 的 70-run 不再以派遣檔路徑另行讀取或計算雜湊，execute_url 規則與雜湊取自 order' {
        $runLines = @(Get-Content -LiteralPath (Join-Path $scriptsRoot 'agy-run\70-run.ps1') | Where-Object { $_ -notmatch '^\s*#' })
        $hits = @($runLines | Select-String -Pattern '(ReadAllText|ReadAllBytes|Get-RunSha256File|Get-FileHash|Get-Content).*(\$dispatchPath|dispatch_file_path)')
        Assert-Equal 0 $hits.Count ('發現另行讀取：' + (@($hits | ForEach-Object { $_.Line.Trim() }) -join '; '))
        Assert-True (@($runLines | Select-String -SimpleMatch '$Order.dispatch_text').Count -ge 1) '規則應取自 order.dispatch_text'
        Assert-True (@($runLines | Select-String -SimpleMatch '$order.dispatch_file_sha256').Count -ge 1) '雜湊應取自 order.dispatch_file_sha256'
    }
}
finally {
    [Environment]::SetEnvironmentVariable('FAKE_AGY_SCENARIO', $savedScenario)
}

exit (Complete-TestRun)
