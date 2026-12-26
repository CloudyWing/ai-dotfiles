#Requires -Version 7.0
# agy 入口的流程編排：派遣檔、啟動前檢查、權限前置檢查、單次嘗試、紀錄、成本列、健康記錄與結果文件。
# 依賴 run-common 的 00、20、35、50、55、60 模組與 agy-run 的 10 至 50 模組、lib\executor-registry.ps1、lib\agy-health.ps1、lib\agy-settings.ps1，
# 由 scripts\Invoke-AgyRun.ps1 載入。入口只啟動一次 agy，不自動重試，重跑由協調者依「執行者轉移」計次。

# 全域設定含寫入類 allow 規則時的處置。固定為 enforce：發現即以 AgyPermissionRulesUnsafe 結束碼 3 停止，不啟動 agy（design 7 B3，使用者已拍板）。
$script:AgyPermissionPreflightMode = 'enforce'

# 每次執行注入 --settings 的 deny 規則，使 plan 模式之外多一道寫入與命令的硬性拒絕（design 2.4 第 2 道）。
$script:AgyDenySettingsJson = '{"permissions":{"deny":["write_file(*)","command(*)"]}}'

function New-AgySettingsJson {
    param([AllowNull()][AllowEmptyCollection()][string[]]$AllowRule = @())

    # 每次執行注入的設定檔內容。沒有 allow 規則時為固定的 deny-only 文字；test 在同樣的 deny 之外加入 mcp(aia-<名稱>/<工具>) allow（design 2.4），
    # 讀取主工作樹本機設定檔時另加單檔 read_file allow。deny 規則不因 allow 改變。
    # 呼叫端以子運算式取得空集合時會是 $null 或含 $null 的陣列，先濾掉 $null 與空白項目再計數，避免輸出 "allow":[null]（agy 把它視同沒有 allow）。
    $rules = [string[]]@(@($AllowRule) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    if ($rules.Count -eq 0) { return $script:AgyDenySettingsJson }
    $base = ConvertFrom-Json -InputObject $script:AgyDenySettingsJson -Depth 5
    return (ConvertTo-Json -InputObject ([ordered]@{ permissions = [ordered]@{ deny = @($base.permissions.deny); allow = $rules } }) -Depth 5 -Compress)
}

function Write-AgyDiagnostic {
    param([Parameter(Mandatory)][string]$Message)

    [Console]::Error.WriteLine($Message)
}

function ConvertTo-AgyIsoTime {
    param([Parameter(Mandatory)][DateTime]$Value)

    return $Value.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-AgyErrorExcerpt {
    param([AllowNull()][AllowEmptyString()][string]$Text)

    $trimmed = ([string]$Text).Trim()
    return $trimmed.Substring(0, [Math]::Min(300, $trimmed.Length))
}

function Get-AgyMainWorktreeReadRule {
    param([Parameter(Mandatory)][string]$ExecutionRoot)

    # 在連結 worktree 執行時，執行端依 instructions.md §2 Config Hierarchy 讀主工作樹根目錄的 AGENTS.local.md，該檔不在 cwd 與 --add-dir 內而被 agy 拒絕。
    # 只對主工作樹根目錄下確實存在的 AGENTS.local.md 與 .local\ai-context\csharp-style-project.md 各回傳一條單檔 read_file(<絕對路徑>) allow 規則，
    # 不放行目錄、不用萬用字元、不加 --add-dir。連結 worktree 以 git-dir 與 git-common-dir 不同判定；非 git 目錄、git 失敗、不是連結 worktree、
    # common-dir 不是 <主工作樹>\.git 或檔案不存在時回傳空陣列，不拋例外。
    $separators = [char[]]@('\', '/')
    try {
        $output = @(& git -C $ExecutionRoot rev-parse --path-format=absolute --git-dir --git-common-dir 2>$null)
        if ($LASTEXITCODE -ne 0) { return [string[]]@() }
        $paths = @($output | ForEach-Object { ([string]$_).Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($paths.Count -ne 2) { return [string[]]@() }
        foreach ($path in $paths) { if (-not [IO.Path]::IsPathFullyQualified($path)) { return [string[]]@() } }
        $gitDirectory = [IO.Path]::GetFullPath($paths[0]).TrimEnd($separators)
        $commonDirectory = [IO.Path]::GetFullPath($paths[1]).TrimEnd($separators)
        if ([string]::Equals($gitDirectory, $commonDirectory, [StringComparison]::OrdinalIgnoreCase)) { return [string[]]@() }
        if (-not [string]::Equals([IO.Path]::GetFileName($commonDirectory), '.git', [StringComparison]::OrdinalIgnoreCase)) { return [string[]]@() }
        $mainRoot = [IO.Path]::GetDirectoryName($commonDirectory)
        if ([string]::IsNullOrEmpty($mainRoot)) { return [string[]]@() }
        $rules = New-Object 'System.Collections.Generic.List[string]'
        foreach ($relative in @('AGENTS.local.md', '.local\ai-context\csharp-style-project.md')) {
            $candidate = [IO.Path]::GetFullPath((Join-Path $mainRoot $relative))
            if ([IO.File]::Exists($candidate)) { $rules.Add('read_file(' + $candidate + ')') }
        }
        return [string[]]@($rules.ToArray())
    }
    catch {
        return [string[]]@()
    }
}

function Get-AgyDispatchEndHash {
    param([Parameter(Mandatory)][string]$Path)

    # 嘗試結束時重算派遣檔雜湊，與啟動時那次讀取的值比對。檔案被刪除或讀不到時回傳 $null，呼叫端視為已變，入口不中止。
    try { return Get-RunSha256File -Path $Path }
    catch { return $null }
}

function Invoke-AgyAttempt {
    param(
        [Parameter(Mandatory)][object]$Order,
        [Parameter(Mandatory)][string]$AgyPath,
        [AllowNull()][AllowEmptyString()][string]$HealthDirectory,
        [AllowNull()][AllowEmptyString()][string]$HealthPathError,
        [Parameter(Mandatory)][string]$DispatchSha256,
        [Parameter(Mandatory)][int]$TimeoutSeconds,
        [Parameter(Mandatory)][string]$AiAgentsRoot,
        [Parameter(Mandatory)][string]$PermissionPreflight,
        [Nullable[DateTimeOffset]]$NowUtc = $null,
        [hashtable]$ExtraEnvironment = @{},
        [int]$PromptArgumentLimit = $script:AgyPromptArgumentLimit,

        # agy 狀態目錄（settings.json 所在目錄），generate 從其下 brain\<conversation_id> 取得影像。
        [AllowNull()][AllowEmptyString()][string]$AgyStateRoot,

        # machine.json 的路徑，test 取得機器相依的 MCP 指令（flaui-mcp 的 mcp_commands）用。由入口解析後傳入。
        [AllowNull()][AllowEmptyString()][string]$MachineConfigPath
    )

    # 一次嘗試：獨立的 runKey、輸出目錄、deny 設定檔、紀錄與成本列。
    $executor = $Order.executor
    $runId = New-RunId
    $runKey = $Order.dispatch_slug + '-' + $runId
    $runsDirectory = Join-Path $Order.report_line_root 'runs'
    $outputDirectory = Join-Path $runsDirectory $runKey
    $recordPath = Join-Path $runsDirectory ($runKey + '.record.json')
    $outputPath = Join-Path $runsDirectory ($runKey + '.output.json')
    $stderrPath = Join-Path $runsDirectory ($runKey + '.stderr.txt')
    $settingsFile = Join-Path $outputDirectory 'agy-settings.json'
    $reportPath = Join-Path $outputDirectory $Order.report_name
    $executorLine = [string]$executor.display + '；model: ' + [string]$executor.model + '，effort: ' + [string]$executor.effort

    $structured = [bool]$Order.task_setting.structured
    $imageMode = [bool]$Order.task_setting.images
    $mcpMode = [bool]$Order.task_setting.mcp
    $null = [IO.Directory]::CreateDirectory($outputDirectory)
    # test：cwd 為輸出目錄下的 workspace，入口在其中寫入 .agents\mcp_config.json（伺服器名 aia-<登錄表名稱>）；注入設定檔另含這些工具的 allow 規則。
    $workspaceDirectory = Join-Path $outputDirectory 'workspace'
    $strayMcpOutput = Join-Path $workspaceDirectory '.playwright-mcp'
    $mcpWorkspace = $null
    $strayBefore = $null
    if ($mcpMode) {
        $null = [IO.Directory]::CreateDirectory($workspaceDirectory)
        $mcpWorkspace = New-AgyMcpWorkspace -McpServer $executor.mcp_servers -WorkspaceDirectory $workspaceDirectory -PlaywrightOutputDirectory (Join-Path $outputDirectory 'playwright') -MachineConfigPath $MachineConfigPath
        $strayBefore = Get-RunDirectoryFileState -Path $strayMcpOutput
        foreach ($item in @($mcpWorkspace.unavailable)) { Write-AgyDiagnostic ('[agy-run] MCP 伺服器 ' + $item.server + ' 無法啟用（' + $item.reason + '），取證者會回報 blocked: tool-unavailable。') }
    }
    # allow 規則由 List 累積後以 ToArray 傳入，不經子運算式（空集合經子運算式會變成 $null）。read_allow_rules 另記在執行紀錄。
    $allowRules = New-Object 'System.Collections.Generic.List[string]'
    $readAllowRules = New-Object 'System.Collections.Generic.List[string]'
    if ($null -ne $mcpWorkspace) { foreach ($rule in @($mcpWorkspace.allow_rules)) { $allowRules.Add([string]$rule) } }
    if ($Order.task_setting.read_instructions) {
        foreach ($rule in @(Get-AgyMainWorktreeReadRule -ExecutionRoot ([string]$Order.execution_root))) { $readAllowRules.Add([string]$rule); $allowRules.Add([string]$rule) }
    }
    # 測試環境資料檔只以單檔 read_file(<絕對路徑>) allow 規則放行，不把所在目錄加入 --add-dir，使同目錄的其他檔案（含舊版留下的登入狀態檔）不因此可讀。
    if (-not [string]::IsNullOrWhiteSpace([string]$Order.test_context_file) -and [IO.File]::Exists([string]$Order.test_context_file)) {
        $contextRule = 'read_file(' + [string]$Order.test_context_file + ')'
        $readAllowRules.Add($contextRule)
        $allowRules.Add($contextRule)
    }
    # test：agy 的 browser_navigate 對任何網址都要求 execute_url 權限，只對派遣檔內文列出的本機位址（127.0.0.1、localhost）與派遣設定 external_urls 的主機注入放行。
    # external_urls 的規則寫出 443，避免連同該主機的其他 port 放行。agy 的比對涵蓋子網域，沒有只限單一主機的寫法，子網域由 prompt 的規定行約束。
    # 內文出現但沒有列入 external_urls 的網址與 file: 不放行。url_allow_rules 另記在執行紀錄。
    $urlAllowRules = New-Object 'System.Collections.Generic.List[string]'
    if ($mcpMode) {
        # 規則取自讀取派遣檔時留下的全文，與執行紀錄的雜湊出自同一次讀取。
        foreach ($rule in @(Get-AgyLoopbackUrlAllowRule -DispatchText ([string]$Order.dispatch_text))) { $urlAllowRules.Add([string]$rule); $allowRules.Add([string]$rule) }
        foreach ($hostName in @(Get-RunTestExternalHost -Url $Order.external_urls)) {
            $rule = 'execute_url(' + $hostName + ':443)'
            $urlAllowRules.Add($rule)
            $allowRules.Add($rule)
        }
    }
    $settingsJson = New-AgySettingsJson -AllowRule $allowRules.ToArray()
    [IO.File]::WriteAllText($settingsFile, $settingsJson, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
    # design：結構化輸出的 schema 檔與 Demo 目的地。目的地由 report_line_root 與 dispatch_slug 決定，啟動前檢查已驗證格式。
    $schemaFile = $null
    $demoDestination = $null
    if ($structured) {
        $schemaFile = Join-Path $outputDirectory 'demo-schema.json'
        [IO.File]::WriteAllText($schemaFile, $script:AgyDemoSchemaJson, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
        $demoDestination = Resolve-AgyDemoDestination -ReportLineRoot $Order.report_line_root -DispatchSlug $Order.dispatch_slug
    }

    $sourceExcludeRoots = @($Order.report_line_root)
    # 審查：沙盒外產生工作樹盤點檔，審查者只讀這份檔案。只有 RunWorktreeInventoryFailed 不停止審查：記錄警告後續行，prompt 不帶盤點檔行。
    $worktreeInventory = $null
    $inventoryError = $null
    $inventoryAttempted = [bool]$Order.task_setting.inventory
    if ($inventoryAttempted) {
        $inventoryFile = Join-Path $outputDirectory 'worktree-inventory.md'
        try {
            $worktreeInventory = Write-RunWorktreeInventory -ExecutionRoot $Order.execution_root -Target @($Order.targets) -OutputPath $inventoryFile -ExcludeRoot $sourceExcludeRoots
        }
        catch {
            if (-not ($_.Exception.Data.Contains('Code') -and [string]$_.Exception.Data['Code'] -ceq 'RunWorktreeInventoryFailed')) { throw }
            $inventoryError = $_.Exception.Message
            $worktreeInventory = $null
            if ([IO.File]::Exists($inventoryFile)) { [IO.File]::Delete($inventoryFile) }
            Write-AgyDiagnostic ('[agy-run] 工作樹盤點檔產生失敗，審查照常啟動且 prompt 不帶盤點檔：' + $inventoryError)
        }
    }
    $workingDirectory = if ($mcpMode) { $workspaceDirectory } else { $Order.execution_root }
    $addDir = New-Object 'System.Collections.Generic.List[string]'
    foreach ($rootName in @($Order.task_setting.add_dir_roots)) {
        $candidate = switch ([string]$rootName) { 'ai-agents' { $AiAgentsRoot } 'execution_root' { [string]$Order.execution_root } default { [string]$Order.report_line_root } }
        if ([IO.Directory]::Exists($candidate) -and -not $addDir.Contains($candidate)) { $addDir.Add($candidate) }
    }
    $startedAt = [DateTime]::UtcNow
    $sourceStart = Get-RunSourceState -ExecutionRoot $Order.execution_root -Target $Order.targets -ExcludeRoot $sourceExcludeRoots
    # 存活依據：初稿記入口行程（執行本腳本的 pwsh），子行程在 Start() 之後由回呼補記。入口自身的啟動時間讀不到時 owner 為 null，派工照常進行。
    $entryIdentity = Get-RunProcessIdentity -ProcessId $PID
    $processesRecord = New-RunProcessesRecord -OwnerRole 'entry' -Owner $entryIdentity -CaptureError '無法讀取入口行程的啟動時間'
    if ($null -eq $entryIdentity) { Write-AgyDiagnostic '[agy-run] 無法讀取入口行程的啟動時間，執行紀錄不含存活依據，讀取端沿用時限判定。' }
    $record = [ordered]@{
        schema = 'ai-agents.codex-run-record.v1'
        executor_platform = 'antigravity'
        executor_id = [string]$executor.id
        run_key = $runKey
        run_id = $runId
        line_slug = $Order.line_slug
        dispatch_slug = $Order.dispatch_slug
        task_type = $Order.task_type
        profile = $Order.profile
        dispatch_file = [ordered]@{ path = $Order.dispatch_file_path; sha256 = $DispatchSha256; sha256_end = $null }
        account = [ordered]@{ name = 'agy'; codex_home = $null }
        model = [string]$executor.model
        effort = [string]$executor.effort
        mode = 'plan'
        sandbox = 'not-used'
        permission_preflight = $PermissionPreflight
        permission_skip_signal = $null
        permission_denied_targets = $null
        read_allow_rules = [string[]]@($readAllowRules.ToArray())
        execution_root = $Order.execution_root
        output_dir = $outputDirectory
        report_path = $reportPath
        started_utc = ConvertTo-AgyIsoTime -Value $startedAt
        timeout_seconds = [int]$TimeoutSeconds
        ended_utc = $null
        duration_seconds = $null
        processes = $processesRecord
        source_state_start = $sourceStart
        source_state_end = $null
        source_changed = $null
        exit_code = $null
        result = $null
        failure_reason = $null
        terminated_by_entry = $null
        rejection_kind = $null
        usage = $null
        output_path = $outputPath
        stderr_path = $stderrPath
        report = $null
        review_report_check = $null
        health_error = $null
    }
    if ($structured) { $record['demo'] = $null }
    if ($imageMode) { $record['images'] = $null }
    if ($mcpMode) {
        $record['test_context_file'] = if ([string]::IsNullOrWhiteSpace([string]$Order.test_context_file)) { $null } else { [string]$Order.test_context_file }
        $record['external_urls'] = [string[]]@($Order.external_urls)
        $record['url_allow_rules'] = [string[]]@($urlAllowRules.ToArray())
        $record['mcp_servers'] = [ordered]@{ config_path = $mcpWorkspace.config_path; servers = @($mcpWorkspace.servers | ForEach-Object { [ordered]@{ name = $_.name; alias = $_.alias; tools = @($_.tools) } }); allow_rule_count = @($mcpWorkspace.allow_rules).Count }
        $record['mcp_servers_unavailable'] = @($mcpWorkspace.unavailable)
        $record['mcp_tool_calls'] = $null
        $record['screenshots'] = $null
        $record['artifacts'] = $null
        $record['mcp_stray_output'] = $null
    }
    if ($null -ne $worktreeInventory) {
        $record['worktree_inventory'] = [ordered]@{ path = $worktreeInventory.path; sha256 = $worktreeInventory.sha256; bytes = $worktreeInventory.bytes; head = $worktreeInventory.head; sha256_end = $null; error = $null }
    }
    elseif ($inventoryAttempted) {
        $record['worktree_inventory'] = [ordered]@{ path = $null; sha256 = $null; bytes = $null; head = $null; sha256_end = $null; error = $inventoryError }
    }
    try { Write-RunJsonAtomic -Path $recordPath -InputObject $record -Depth 8 }
    catch { throw (New-RunError -Code 'RunRecordWriteFailed' -Message ('執行紀錄初稿寫入失敗：' + $_.Exception.Message) -ExitCode 1) }

    $inventoryReference = if ($null -ne $worktreeInventory) { [string]$worktreeInventory.path } else { '' }
    $promptServers = if ($null -ne $mcpWorkspace) { @($mcpWorkspace.servers) } else { @() }
    $promptUnavailable = if ($null -ne $mcpWorkspace) { @($mcpWorkspace.unavailable) } else { @() }
    $prompt = New-AgyPrompt -Order $Order -OutputDirectory $outputDirectory -ReportPath $reportPath -ExecutorLine $executorLine -WorktreeInventoryPath $inventoryReference -AiAgentsRoot $AiAgentsRoot -McpServer $promptServers -McpUnavailable $promptUnavailable -TestContextFile ([string]$Order.test_context_file) -ExternalUrl $Order.external_urls
    $launch = Get-AgyArgument -Model ([string]$executor.model) -Effort ([string]$executor.effort) -SettingsFile $settingsFile -TimeoutSeconds $TimeoutSeconds -AddDir @($addDir.ToArray()) -JsonSchemaPath $schemaFile -Prompt $prompt -PromptArgumentLimit $PromptArgumentLimit
    Write-AgyDiagnostic ('[agy-run] 執行者 ' + $executor.id + '（model ' + $executor.model + '，effort ' + $executor.effort + '），runKey ' + $runKey)
    $exitCode = -1
    $duration = 0.0
    $launchFailed = $false
    $terminatedBy = $null
    # 子行程啟動後補記識別並重寫紀錄。寫入失敗只輸出診斷，不終止子行程、不重試；子行程已結束而取不到識別時 child 維持 null。
    $onChildStarted = {
        param($Started)
        try {
            $childIdentity = Get-RunProcessIdentity -Process $Started
            if ($null -ne $childIdentity) {
                $record['processes']['child'] = $childIdentity
                Write-RunJsonAtomic -Path $recordPath -InputObject $record -Depth 8
            }
        }
        catch {
            Write-AgyDiagnostic ('[agy-run] 子行程識別寫入執行紀錄失敗，不影響派工：' + $_.Exception.Message)
        }
    }
    try {
        $process = Invoke-AgyProcess -AgyPath $AgyPath -Argument $launch.Argument -StdinText $launch.StdinText -StdoutPath $outputPath -StderrPath $stderrPath -WorkingDirectory $workingDirectory -TimeoutSeconds $TimeoutSeconds -ExtraEnvironment $ExtraEnvironment -OnStarted $onChildStarted
        $exitCode = [int]$process.ExitCode
        $duration = [double]$process.DurationSeconds
        $terminatedBy = $process.TerminatedBy
    }
    catch {
        if ($_.Exception.Data.Contains('Code')) { throw }
        $launchFailed = $true
        $duration = ([DateTime]::UtcNow - $startedAt).TotalSeconds
        Write-AgyDiagnostic ('[agy-run] agy 行程無法啟動：' + $_.Exception.Message)
    }
    $endedAt = [DateTime]::UtcNow
    if ($terminatedBy -ceq 'timeout') { Write-AgyDiagnostic ('[agy-run] 超過總時限 ' + $TimeoutSeconds + ' 秒，已終止 agy 行程樹。') }

    # 來源狀態：執行期間被改時 source_changed 為 true。
    $sourceEnd = Get-RunSourceState -ExecutionRoot $Order.execution_root -Target $Order.targets -ExcludeRoot $sourceExcludeRoots
    $sourceChanged = (ConvertTo-Json -InputObject $sourceStart -Compress) -cne (ConvertTo-Json -InputObject $sourceEnd -Compress)
    $dispatchEndHash = Get-AgyDispatchEndHash -Path $Order.dispatch_file_path
    $dispatchChanged = ($dispatchEndHash -cne $DispatchSha256)
    if ($dispatchChanged) { Write-AgyDiagnostic ('[agy-run] 派遣檔在執行中被修改、刪除或無法讀取：' + $Order.dispatch_file_path) }
    # 原本 success 因派遣檔被改而改判時為 true，健康記錄仍依服務端的成功結果清除。
    $dispatchOverride = $false

    $recordNow = if ($null -ne $NowUtc) { [DateTimeOffset]$NowUtc } else { [DateTimeOffset]::UtcNow }
    $parsed = Read-AgyOutput -StdoutPath $outputPath -StderrPath $stderrPath
    # test：MCP 呼叫統計、桌面截圖與取證產物。失敗的執行同樣收集（截圖與呼叫紀錄是證據）。收集失敗不改變派遣結果，記入紀錄。
    $mcpToolCalls = $null
    $screenshots = $null
    $artifacts = $null
    $mcpStrayOutput = $null
    if ($mcpMode) {
        $callInfo = Get-AgyMcpToolCallSummary -StdoutPath $outputPath
        $mcpToolCalls = $callInfo.summary
        $conversationId = if (-not [string]::IsNullOrWhiteSpace([string]$callInfo.conversation_id)) { [string]$callInfo.conversation_id } else { [string](Get-RunJsonProperty -Object $parsed.result -Name 'conversation_id') }
        $screenshotFailure = $null
        $foundShots = $null
        $copiedShots = @()
        try {
            if (-not [string]::IsNullOrWhiteSpace($AgyStateRoot)) {
                $desktopSteps = [int[]]@($callInfo.done_steps | Where-Object { $_.tool -ceq 'windows_screenshot' } | ForEach-Object { $_.step_index })
                $foundShots = Get-AgyDesktopScreenshot -AgyStateRoot $AgyStateRoot -ConversationId $conversationId -StepIndex $desktopSteps
                $copiedShots = @(Copy-AgyDesktopScreenshot -Image @($foundShots.images) -OutputDirectory $outputDirectory)
            }
        }
        catch {
            $screenshotFailure = $_.Exception.Message
            Write-AgyDiagnostic ('[agy-run] 桌面截圖收集失敗：' + $screenshotFailure)
        }
        $screenshots = [ordered]@{ conversation_id = $conversationId; count = @($copiedShots).Count; files = @($copiedShots); skipped = [string[]]@($(if ($null -ne $foundShots) { $foundShots.skipped })); error = $screenshotFailure }
        $artifacts = [string[]]@(Get-AgyTestArtifact -OutputDirectory $outputDirectory -ReportName $Order.report_name)
        # workspace 根下的 .playwright-mcp 有檔案表示有截圖或快照沒有進輸出目錄（例如指定了明確檔名），回收時把它們移進輸出目錄或回報。
        $strayAfter = Get-RunDirectoryFileState -Path $strayMcpOutput
        if ($strayBefore.ok -and $strayAfter.ok) {
            $strayChanged = @($strayAfter.files.Keys | Where-Object { -not $strayBefore.files.ContainsKey($_) -or $strayBefore.files[$_] -cne $strayAfter.files[$_] } | Sort-Object)
            $mcpStrayOutput = [ordered]@{ path = $strayMcpOutput; state = 'determined'; exists = ($strayChanged.Count -gt 0); files = [string[]]$strayChanged; error = $null }
        }
        else {
            $strayError = if (-not $strayBefore.ok) { [string]$strayBefore.error } else { [string]$strayAfter.error }
            Write-AgyDiagnostic ('[agy-run] 無法列舉 ' + $strayMcpOutput + '，殘留狀態無法判定：' + $strayError)
            $mcpStrayOutput = [ordered]@{ path = $strayMcpOutput; state = 'indeterminate'; exists = $null; files = [string[]]@(); error = $strayError }
        }
    }
    if ($launchFailed) {
        $judge = [pscustomobject]@{ result = 'failed'; failure_reason = 'launch-failed'; rejection_kind = $null; permission_skip_signal = $null; permission_denied_targets = [string[]]@(); usage = (Get-AgyUsageSummary -Result $null); response = ''; limit_reset_utc = $null; error_text = $null }
    }
    else {
        # design：結構化輸出的 files 筆數交給判定表第 6 步，files 為空判為 demo-empty。
        $demoFiles = $null
        $structuredOutput = $null
        $fileCount = $null
        if ($structured) {
            $structuredOutput = Get-RunJsonProperty -Object $parsed.result -Name 'structured_output'
            $demoFiles = ConvertTo-AgyDemoFileList -StructuredOutput $structuredOutput
            $fileCount = @($demoFiles).Count
        }
        $judge = Get-AgyRunResult -Output $parsed -ExitCode $exitCode -TimedOut:($terminatedBy -ceq 'timeout') -StructuredFileCount $fileCount -NowUtc $recordNow
        if ($judge.result -ceq 'success') {
            # 報告由入口取 response（design 為結構化輸出的 summary）寫成 report_name，之後的審查報告檢查讀這份檔案。
            $reportBody = [string]$judge.response
            if ($structured) {
                $summaryText = [string](Get-RunJsonProperty -Object $structuredOutput -Name 'summary')
                $reportBody = if (-not [string]::IsNullOrWhiteSpace($summaryText)) { $summaryText } else { 'agy 未提供 summary。Demo 檔清單：' + ((@($demoFiles) | ForEach-Object { [string](Get-RunJsonProperty -Object $_ -Name 'path') }) -join '、') }
            }
            $null = Write-AgyReport -ReportPath $reportPath -Response $reportBody
            if ($sourceChanged) {
                $judge = Get-AgyRunResult -Output $parsed -ExitCode $exitCode -SourceChanged:$sourceChanged -StructuredFileCount $fileCount -NowUtc $recordNow
            }
            # 派遣檔被改時不採用成功結果：報告保留，之後的影像複製與 Demo 寫入因不是 success 而略過。
            if ($dispatchChanged -and $judge.result -ceq 'success') {
                $dispatchOverride = $true
                $judge = [pscustomobject]@{ result = 'failed'; failure_reason = 'dispatch-changed'; rejection_kind = $null; permission_skip_signal = $null; permission_denied_targets = [string[]]@(); usage = $judge.usage; response = $judge.response; limit_reset_utc = $null; error_text = $null }
            }
            if ($imageMode -and $judge.result -ceq 'success') {
                # generate：成功後從 agy 對話目錄取得影像並複製到輸出目錄；沒有取得任何影像視為失敗（agy 如實回報產生失敗時 status 仍是 SUCCESS）。
                $imageFailure = $null
                $found = $null
                $copied = @()
                try {
                    $found = Get-AgyGeneratedImage -AgyStateRoot $AgyStateRoot -ConversationId ([string](Get-RunJsonProperty -Object $parsed.result -Name 'conversation_id'))
                    if (@($found.images).Count -eq 0) { $imageFailure = 'image-missing' }
                    else { $copied = @(Copy-AgyGeneratedImage -Image @($found.images) -OutputDirectory $outputDirectory) }
                }
                catch {
                    $imageFailure = 'image-copy-failed'
                    Write-AgyDiagnostic ('[agy-run] 影像複製失敗：' + $_.Exception.Message)
                }
                $record['images'] = [ordered]@{ count = @($copied).Count; files = @($copied); skipped = $(if ($null -ne $found) { @($found.skipped) } else { @() }); failure = $imageFailure }
                if ($null -ne $imageFailure) {
                    Write-AgyDiagnostic ('[agy-run] 沒有可用的影像（' + $imageFailure + '）；agy 的回答見報告 ' + $reportPath)
                    $judge = [pscustomobject]@{ result = 'failed'; failure_reason = $imageFailure; rejection_kind = $null; permission_skip_signal = $null; permission_denied_targets = [string[]]@(); usage = $judge.usage; response = $judge.response; limit_reset_utc = $null; error_text = $null }
                }
            }
            if ($structured -and $judge.result -ceq 'success') {
                # 判定成功才寫 Demo 檔；驗證不過或被鎖時整批不寫，既有目的地保持原樣。
                $demoResult = Write-AgyDemoFile -Destination $demoDestination -File @($demoFiles) -NowUtc $recordNow
                $record['demo'] = [ordered]@{ destination = $demoDestination.destination; written = $demoResult.written; reason = $demoResult.reason; problems = @($demoResult.problems); files = @($demoResult.files); backup_path = $demoResult.backup_path }
                if (-not $demoResult.written) {
                    foreach ($problemLine in @($demoResult.problems)) { Write-AgyDiagnostic ('[agy-run] Demo 檔未寫入（' + $demoResult.reason + '）：' + $problemLine) }
                    $judge = [pscustomobject]@{ result = 'failed'; failure_reason = [string]$demoResult.reason; rejection_kind = $null; permission_skip_signal = $null; permission_denied_targets = [string[]]@(); usage = $judge.usage; response = $judge.response; limit_reset_utc = $null; error_text = $null }
                }
            }
        }
    }
    $result = [string]$judge.result
    $failureReason = $judge.failure_reason
    $reviewCheck = $null
    if ($result -ceq 'success' -and [string]$Order.task_setting.report_check -ceq 'review-manifest') {
        $checked = Test-RunReviewReport -ReportPath $reportPath
        $reviewCheck = [ordered]@{ valid = $checked.valid; errors = @($checked.errors) }
    }

    # 健康記錄：額度用完與 model 不支援寫入，成功時清除同鍵項目。寫入失敗不改變派遣結果。
    $healthError = $null
    try {
        if ($result -ceq 'rejected' -or $result -ceq 'success' -or $dispatchOverride) {
            if ([string]::IsNullOrWhiteSpace($HealthDirectory)) {
                if ($result -ceq 'rejected') { throw ('無法決定健康記錄位置：' + $HealthPathError) }
            }
            elseif ($result -ceq 'rejected' -and $judge.rejection_kind -ceq 'usage-limit') {
                $reset = $judge.limit_reset_utc
                $useReset = ($null -ne $reset -and ([DateTimeOffset]$reset) -gt $recordNow)
                $expiresAt = if ($useReset) { ([DateTimeOffset]$reset).ToUniversalTime() } else { $recordNow.ToUniversalTime().AddHours(1) }
                $expiresBasis = if ($useReset) { 'reset-time' } else { 'default' }
                $null = Register-AgyHealth -HealthDirectory $HealthDirectory -ExecutorId ([string]$executor.id) -Model ([string]$executor.model) -ReasonCode 'usage-limit' -NowUtc $recordNow `
                    -ExpiresAtUtc $expiresAt -ExpiresBasis $expiresBasis `
                    -Evidence ([ordered]@{ dispatch_slug = $Order.dispatch_slug; run_key = $runKey; output_path = $outputPath; error_excerpt = (Get-AgyErrorExcerpt -Text $judge.error_text) })
            }
            elseif ($result -ceq 'rejected' -and $judge.rejection_kind -ceq 'model-not-supported') {
                $null = Register-AgyHealth -HealthDirectory $HealthDirectory -ExecutorId ([string]$executor.id) -Model ([string]$executor.model) -ReasonCode 'model-not-supported' -NowUtc $recordNow `
                    -Evidence ([ordered]@{ dispatch_slug = $Order.dispatch_slug; run_key = $runKey; output_path = $outputPath; error_excerpt = (Get-AgyErrorExcerpt -Text $judge.error_text) })
            }
            elseif ($result -ceq 'success' -or $dispatchOverride) {
                $null = Clear-AgyHealthEntry -HealthDirectory $HealthDirectory -Model ([string]$executor.model) -NowUtc $recordNow
            }
        }
    }
    catch {
        $healthError = $_.Exception.Message
        Write-AgyDiagnostic ('[agy-run] 健康記錄寫入失敗，不影響派遣結果：' + $healthError)
    }
    if ($failureReason -ceq 'unauthorized') {
        Write-AgyDiagnostic '[agy-run] agy 登入已失效。請在互動終端機執行 agy 並完成登入後重跑（agy 沒有獨立的登入命令）。'
    }
    if ($failureReason -ceq 'permission-skipped') {
        foreach ($deniedTarget in @($judge.permission_denied_targets)) { Write-AgyDiagnostic ('[agy-run] 權限被拒：' + $deniedTarget) }
    }

    $reportInfo = New-Object System.IO.FileInfo -ArgumentList @($reportPath)
    $record['ended_utc'] = ConvertTo-AgyIsoTime -Value $endedAt
    $record['duration_seconds'] = $duration
    $record['source_state_end'] = $sourceEnd
    $record['source_changed'] = $sourceChanged
    $record['dispatch_file']['sha256_end'] = $dispatchEndHash
    if ($null -ne $worktreeInventory) {
        $inventoryEnd = try { if ([IO.File]::Exists($worktreeInventory.path)) { Get-RunSha256File -Path $worktreeInventory.path } else { $null } } catch { $null }
        $record['worktree_inventory']['sha256_end'] = $inventoryEnd
    }
    $record['exit_code'] = if ($launchFailed) { $null } else { $exitCode }
    $record['result'] = $result
    $record['failure_reason'] = $failureReason
    $record['terminated_by_entry'] = $terminatedBy
    $record['rejection_kind'] = $judge.rejection_kind
    $record['permission_skip_signal'] = $judge.permission_skip_signal
    $record['permission_denied_targets'] = [string[]]@($judge.permission_denied_targets)
    $record['usage'] = $judge.usage
    $record['report'] = [ordered]@{ exists = $reportInfo.Exists; bytes = if ($reportInfo.Exists) { $reportInfo.Length } else { 0 } }
    $record['review_report_check'] = $reviewCheck
    $record['health_error'] = $healthError
    if ($mcpMode) {
        $record['mcp_tool_calls'] = $mcpToolCalls
        $record['screenshots'] = $screenshots
        $record['artifacts'] = $artifacts
        $record['mcp_stray_output'] = $mcpStrayOutput
        if ($result -ceq 'success' -and [int]$mcpToolCalls.completed -eq 0) { Write-AgyDiagnostic '[agy-run] 結果為 success 但沒有任何完成的 MCP 工具呼叫，回收時須確認取證者的回報。' }
    }
    try {
        Write-RunJsonAtomic -Path $recordPath -InputObject $record -Depth 8
        $null = Add-RunCostRow -LedgerPath (Join-Path $Order.report_line_root 'cost-ledger.md') -LineSlug $Order.line_slug -DispatchSlug $Order.dispatch_slug -RunId $runId `
            -Cycle $Order.cycle -DurationSeconds $duration -Usage $judge.usage -ExitCode $exitCode -Result $result -TaskType $Order.task_type -AccountName 'agy' `
            -RejectionKind $judge.rejection_kind -EndedUtc $endedAt
    }
    catch {
        throw (New-RunError -Code 'RunRecordWriteFailed' -Message ('執行紀錄或成本列寫入失敗，已完成的報告保留於 ' + $reportPath + '：' + $_.Exception.Message) -ExitCode 1)
    }

    $attemptResult = [ordered]@{
        run_key = $runKey
        executor_id = [string]$executor.id
        model = [string]$executor.model
        effort = [string]$executor.effort
        result = $result
        failure_reason = $failureReason
        rejection_kind = $judge.rejection_kind
        permission_skip_signal = $judge.permission_skip_signal
        permission_denied_targets = [string[]]@($judge.permission_denied_targets)
        record_path = $recordPath
        report_path = $reportPath
        output_path = $outputPath
        stderr_path = $stderrPath
        source_changed = $sourceChanged
        dispatch_changed = $dispatchChanged
        review_report_check = $reviewCheck
        health_error = $healthError
        relogin_hint = $(if ($failureReason -ceq 'unauthorized') { '請在互動終端機執行 agy 並完成登入後重跑。' } else { $null })
    }
    if ($structured) { $attemptResult['demo'] = $record['demo'] }
    if ($imageMode) { $attemptResult['images'] = $record['images'] }
    if ($mcpMode) {
        $attemptResult['test_context_file'] = $record['test_context_file']
        $attemptResult['external_urls'] = $record['external_urls']
        $attemptResult['mcp_servers_unavailable'] = $record['mcp_servers_unavailable']
        $attemptResult['mcp_tool_calls'] = $mcpToolCalls
        $attemptResult['screenshots'] = $screenshots
        $attemptResult['artifacts'] = $artifacts
        $attemptResult['mcp_stray_output'] = $mcpStrayOutput
    }
    return [pscustomobject]$attemptResult
}

function Get-AgyFallbackSelection {
    param(
        [Parameter(Mandatory)][string]$TaskType,
        [Parameter(Mandatory)][string]$UnavailableExecutorId,
        [AllowNull()][AllowEmptyString()][string]$MachineConfigPath,
        [AllowNull()][AllowEmptyString()][string]$NowUtc,
        [AllowNull()][AllowEmptyString()][string]$RegistryPath
    )

    # 被服務端拒絕時，以選派入口取得下一位執行者（-Offline 為該 antigravity 執行者；review 以 -Tags external-review 重新選派，下一位是另一位外部審查者，沒有可用者時為 omitted，不改由 Claude 補審），協調者不必手動帶 -Offline 重新呼叫。
    # 選派入口只讀不寫；agy 健康記錄有效期間選派入口會略過被擋的 agy 執行者。無法執行或輸出不是 JSON 時回傳 $null，呼叫端照常回報原錯誤。
    try {
        $selectorPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Select-DispatchExecutor.ps1'
        if (-not [IO.File]::Exists($selectorPath)) { throw ('找不到選派入口：' + $selectorPath) }
        $hostPath = (Get-Process -Id $PID).Path
        $selectorArguments = @('-Type', $TaskType, '-Offline', $UnavailableExecutorId)
        # test 只做瀏覽器與桌面的 MCP 臨場操作，與 Codex 入口相同以 -Tags browse 重新選派。
        if ($TaskType -ceq 'test') { $selectorArguments += @('-Tags', 'browse') }
        if ($TaskType -ceq 'review') { $selectorArguments += @('-Tags', 'external-review') }
        if (-not [string]::IsNullOrWhiteSpace($MachineConfigPath)) { $selectorArguments += @('-MachineConfigPath', $MachineConfigPath) }
        if (-not [string]::IsNullOrWhiteSpace($RegistryPath)) { $selectorArguments += @('-RegistryPath', $RegistryPath) }
        if (-not [string]::IsNullOrWhiteSpace($NowUtc)) { $selectorArguments += @('-NowUtc', $NowUtc) }
        $output = @(& $hostPath -NoProfile -NonInteractive -File $selectorPath @selectorArguments 2>$null)
        $text = ($output | ForEach-Object { [string]$_ }) -join "`n"
        if ([string]::IsNullOrWhiteSpace($text)) { throw ('選派入口沒有輸出，結束碼 ' + $LASTEXITCODE) }
        return [ordered]@{ unavailable_executor = $UnavailableExecutorId; selection = (ConvertFrom-Json -InputObject $text) }
    }
    catch {
        Write-AgyDiagnostic ('[agy-run] 無法取得下一位執行者，請以 -Offline ' + $UnavailableExecutorId + ' 手動呼叫選派入口：' + $_.Exception.Message)
        return $null
    }
}

function Invoke-AgyRunMain {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$DispatchFile,

        [string]$AgyPath,

        [string]$MachineConfigPath,

        [string]$RegistryPath,

        # settings.json 的路徑（config.json 由它推得）。測試與診斷用，預設為 ~\.gemini\antigravity-cli\settings.json。
        [string]$SettingsPath,

        [ValidateRange(1, 86400)]
        [int]$TimeoutSeconds = 1800,

        # 判定健康記錄是否有效、計算 usage-limit 到期時間時使用的現在時間（ISO 8601）。測試與診斷用，預設為系統時鐘。
        [string]$NowUtc,

        # ~\.ai-agents 的位置。測試與診斷用。
        [string]$AiAgentsRoot = (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.ai-agents'),

        # prompt 超過此字元數時改走標準輸入。測試與診斷用。
        [int]$PromptArgumentLimit = $script:AgyPromptArgumentLimit,

        # 設給 agy 行程的額外環境變數。測試的假 agy 以此選擇情境。
        [hashtable]$ExtraEnvironment = @{}
    )

    # 回傳 ExitCode 與 Document（ai-agents.agy-run-result.v1）。診斷行寫 stderr，結果文件由入口輸出到 stdout。
    $attempt = $null
    $fallback = $null
    $errorInfo = $null
    $status = 'stopped'
    $exitCode = 1
    $taskType = $null
    $executorId = $null
    $healthDirectory = $null
    $machinePath = $null
    $nowOverride = $null
    $registryFull = $null
    try {
        # 只依「呼叫端是否提供 -NowUtc」判定：顯式提供空白或無法解析的值一律拒絕，與選派入口一致。
        if ($PSBoundParameters.ContainsKey('NowUtc')) {
            $parsedNow = if ([string]::IsNullOrWhiteSpace($NowUtc)) { $null } else { ConvertTo-AgyHealthTime -Value $NowUtc }
            if ($null -eq $parsedNow) { throw (New-RunError -Code 'RunNowUtcInvalid' -Message ('-NowUtc 無法解析為 ISO 8601 時間：' + $NowUtc) -ExitCode 2) }
            $nowOverride = $parsedNow
        }
        $registryFull = if ([string]::IsNullOrWhiteSpace($RegistryPath)) { Join-Path (Split-Path -Parent $PSScriptRoot) 'dispatch\executor-registry.json' } else { [IO.Path]::GetFullPath($RegistryPath) }
        $dispatchPath = [IO.Path]::GetFullPath($DispatchFile)
        $order = Read-AgyDispatchFile -Path $dispatchPath -RegistryPath $registryFull
        $taskType = [string]$order.task_type
        $executorId = [string]$order.executor.id
        Test-AgyPreStart -Order $order -AiAgentsRoot $AiAgentsRoot
        $agy = Get-AgyPath -ConfiguredPath $AgyPath

        # 權限前置檢查（enforce）：全域 settings.json 與 config.json 的 allow 規則含寫入類時不啟動 agy。無法解析時警告並繼續，每次注入的 deny 規則仍有效。
        $settingsPaths = if ([string]::IsNullOrWhiteSpace($SettingsPath)) { Get-AgySettingsPath } else { Get-AgySettingsPath -SettingsPath $SettingsPath }
        $preflight = Test-AgyPermissionSettings -SettingsPath ([string]$settingsPaths.settings) -ConfigPath ([string]$settingsPaths.config)
        $permissionPreflight = 'ok'
        if ($preflight.status -ceq 'mismatch') {
            $lines = @($preflight.findings | ForEach-Object { $_.file + '：' + $_.rule + ' (' + $_.reason + ')' })
            if ($script:AgyPermissionPreflightMode -ceq 'enforce') {
                throw (New-RunError -Code 'AgyPermissionRulesUnsafe' -Message ('agy 全域設定的 permissions.allow 含寫入類或無法辨識的規則，已停止，未啟動 agy：' + ($lines -join '；')) -ExitCode 3 -Details @($preflight.findings))
            }
            $permissionPreflight = $lines -join '；'
        }
        elseif ($preflight.status -ceq 'unknown') {
            $permissionPreflight = 'unknown'
            Write-AgyDiagnostic '[agy-run] agy 全域設定檔無法解析，無法檢查 allow 規則；仍會注入 deny 規則並使用 plan 模式。'
        }

        # test：全域 mcp_config.json 已有 aia-<名稱> 的伺服器時停止（入口以該前綴區隔工作區伺服器與使用者的伺服器，同名無法區隔）。無法解析時只警告，allow 規則只涵蓋 aia- 前綴，不影響全域伺服器。
        if ($order.task_setting.mcp) {
            $mcpNames = if ($null -ne $order.executor.mcp_servers) { @($order.executor.mcp_servers.Keys | ForEach-Object { [string]$_ }) } else { @() }
            $globalMcp = Get-AgyGlobalMcpConfigPath -ConfigPath ([string]$settingsPaths.config)
            $nameCheck = Test-AgyMcpNameConflict -GlobalMcpConfigPath $globalMcp -ServerName $mcpNames
            if (@($nameCheck.conflicts).Count -gt 0) {
                $aliases = @($nameCheck.conflicts | ForEach-Object { Get-AgyMcpServerAlias -Name $_ })
                throw (New-RunError -Code 'AgyMcpNameConflict' -Message ('全域 MCP 設定 ' + $globalMcp + ' 已有同名的伺服器（' + ($aliases -join '、') + '），無法與入口的工作區伺服器區隔，已停止，未啟動 agy。請改名或移除該伺服器。') -ExitCode 3 -Details @($aliases))
            }
            if ($nameCheck.state -ceq 'unparseable') { Write-AgyDiagnostic ('[agy-run] 全域 MCP 設定 ' + $globalMcp + ' 無法解析，無法確認伺服器名稱是否衝突；仍會啟動。') }
        }

        # 健康記錄位置：machine.json 同目錄。解析失敗不阻擋派工，只使健康記錄無法寫入。
        $healthPathError = $null
        $machinePath = $MachineConfigPath
        if ([string]::IsNullOrWhiteSpace($machinePath)) { $machinePath = Resolve-CodexMainMachineConfigPath -StartDirectory (Split-Path -Parent $PSScriptRoot) }
        if ([string]::IsNullOrWhiteSpace($machinePath)) { $healthPathError = '解不出主 checkout 的 machine.json 位置。' }
        else {
            try { $healthDirectory = Split-Path -Parent ([IO.Path]::GetFullPath($machinePath)) }
            catch { $healthPathError = $_.Exception.Message }
        }
        $null = [IO.Directory]::CreateDirectory((Join-Path $order.report_line_root 'runs'))
        $dispatchSha = [string]$order.dispatch_file_sha256
        $attempt = Invoke-AgyAttempt -Order $order -AgyPath $agy -HealthDirectory $healthDirectory -HealthPathError $healthPathError -DispatchSha256 $dispatchSha -TimeoutSeconds $TimeoutSeconds -AiAgentsRoot $AiAgentsRoot `
            -PermissionPreflight $permissionPreflight -NowUtc $nowOverride -ExtraEnvironment $ExtraEnvironment -PromptArgumentLimit $PromptArgumentLimit -AgyStateRoot (Split-Path -Parent ([string]$settingsPaths.settings)) -MachineConfigPath $machinePath
        $status = [string]$attempt.result
        $exitCode = switch ($status) { 'success' { 0 } 'rejected' { 4 } default { 1 } }
        if ($status -ceq 'rejected') {
            $errorInfo = [ordered]@{ code = 'AgyRejectedByService'; message = ('agy 被服務端拒絕：' + [string]$attempt.rejection_kind); details = @() }
            $fallback = Get-AgyFallbackSelection -TaskType $taskType -UnavailableExecutorId $executorId -MachineConfigPath $machinePath -NowUtc $NowUtc -RegistryPath $registryFull
        }
        elseif ($null -ne $attempt.health_error) {
            $errorInfo = [ordered]@{ code = 'AgyHealthWriteFailed'; message = [string]$attempt.health_error; details = @() }
        }
    }
    catch {
        $exception = $_.Exception
        if ($exception.Data.Contains('Code')) {
            $errorInfo = [ordered]@{ code = [string]$exception.Data['Code']; message = $exception.Message; details = @($exception.Data['Details']) }
            $exitCode = [int]$exception.Data['ExitCode']
        }
        else {
            $errorInfo = [ordered]@{ code = 'RunUnexpectedError'; message = $exception.Message; details = @() }
            $exitCode = 1
        }
        $status = 'stopped'
        $pathDetails = @(@($errorInfo.details) | Where-Object { $_ -is [pscustomobject] -and $null -ne $_.PSObject.Properties['path'] })
        if ($pathDetails.Count -gt 0) {
            Write-AgyDiagnostic ('[agy-run] ' + $errorInfo.code + '：' + $pathDetails.Count + ' 個路徑不合格')
            foreach ($detail in $pathDetails) { Write-AgyDiagnostic ('[agy-run]   ' + $detail.path + ' (' + $detail.reason + ')') }
        }
        else {
            Write-AgyDiagnostic ('[agy-run] ' + $errorInfo.message)
        }
    }
    $document = [ordered]@{
        schema = 'ai-agents.agy-run-result.v1'
        status = $status
        exit_code = $exitCode
        error = $errorInfo
        attempt = $attempt
        fallback = $fallback
    }
    return [pscustomobject]@{ ExitCode = $exitCode; Document = $document }
}
