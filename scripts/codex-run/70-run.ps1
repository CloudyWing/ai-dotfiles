#Requires -Version 7.0
# 一次發動的流程編排：派遣檔、啟動前檢查、MXC 偵測、逐帳號嘗試、紀錄、成本列與結果文件。
# 依賴 run-common 的 00、15、20、35、50、55、56（Get-RunTestLoginRuleLine）、57（Get-RunTestExternalUrlRuleLine、Get-RunTestDesktopCaptureRuleLine）、60 模組與 codex-run 的 10 至 45 模組，由 scripts\Invoke-CodexRun.ps1 載入。

function Write-RunDiagnostic {
    param([Parameter(Mandatory)][string]$Message)

    [Console]::Error.WriteLine($Message)
}

function Get-RunMcpToolCallSummary {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$EventStreamPath)

    # 事件流中已結束的 MCP 工具呼叫次數（item.completed 且 item.type 為 mcp_tool_call），依 item.status 分 completed 與 failed，並列出用到的伺服器。
    # 事件流不存在或無法解析的行略過。供測試取證確認 Codex 確實以 MCP 工具操作過。
    $completed = 0
    $failed = 0
    $servers = New-Object 'System.Collections.Generic.SortedSet[string]' -ArgumentList @([StringComparer]::Ordinal)
    if ([IO.File]::Exists($EventStreamPath)) {
        foreach ($line in [IO.File]::ReadLines($EventStreamPath)) {
            if ($line.IndexOf('mcp_tool_call', [StringComparison]::Ordinal) -lt 0) { continue }
            try { $parsed = ConvertFrom-Json -InputObject $line -Depth 20 } catch { continue }
            if ($parsed -isnot [pscustomobject] -or [string](Get-RunJsonProperty -Object $parsed -Name 'type') -cne 'item.completed') { continue }
            $item = Get-RunJsonProperty -Object $parsed -Name 'item'
            if ($item -isnot [pscustomobject] -or [string](Get-RunJsonProperty -Object $item -Name 'type') -cne 'mcp_tool_call') { continue }
            if ([string](Get-RunJsonProperty -Object $item -Name 'status') -ceq 'completed') { $completed++ } else { $failed++ }
            $server = [string](Get-RunJsonProperty -Object $item -Name 'server')
            if (-not [string]::IsNullOrWhiteSpace($server)) { $null = $servers.Add($server) }
        }
    }
    return [ordered]@{ completed = $completed; failed = $failed; servers = [string[]]@($servers) }
}

function New-RunPrompt {
    param(
        [Parameter(Mandatory)][object]$Order,
        [Parameter(Mandatory)][string]$OutputDirectory,
        [Parameter(Mandatory)][string]$ReportPath,
        [AllowNull()][AllowEmptyString()][string]$ReviewerLine,
        # 審查在沙盒外產生的工作樹盤點檔路徑；空值時 prompt 不列該行。
        [AllowNull()][AllowEmptyString()][string]$WorktreeInventoryPath,
        # 子行程環境已設定 GIT_DIR 與 GIT_WORK_TREE（submodule 或 linked worktree 子目錄）時為 true，prompt 多一行清除寫法說明。
        [bool]$GitDirApplied = $false
    )

    # 「審查者:」（審查以外為「執行者:」）行由執行端照抄到報告「## 總覽」第一行，使報告標明實際執行者與 model。
    $executorLabel = [string]$Order.task_setting.executor_label
    $lines = @(
        'LineContext'
        ('- lineSlug: ' + $Order.line_slug)
        ('- dispatchLineRoot: ' + (Split-Path -Parent $Order.dispatch_file_path))
        ('- reportLineRoot: ' + $Order.report_line_root)
        ('- executionRoot: ' + $Order.execution_root)
        ('輸出目錄: ' + $OutputDirectory)
        ('報告檔: ' + $ReportPath)
        if (-not [string]::IsNullOrWhiteSpace($WorktreeInventoryPath)) { '工作樹盤點檔: ' + $WorktreeInventoryPath }
        if (-not [string]::IsNullOrWhiteSpace($ReviewerLine)) { $executorLabel + ': ' + $ReviewerLine }
        ''
        ('請依角色規則檔 `' + $Order.role_file + '` 定義的角色，先完整讀取該檔，再讀取派遣檔 `' + $Order.dispatch_file_path + '` 依其內容執行。')
        if ($GitDirApplied) { 'git 環境：沙盒已設定 GIT_DIR 與 GIT_WORK_TREE，所有 git 命令都作用於 execution root 的 repository。`git -C <目錄>` 只改變工作目錄，不改變作用的 repository，且沙盒可能拒絕 git 切換目錄；對其他 repository（含 execution root 內的巢狀 repository）執行 git 時，一律以 `--git-dir=<git 目錄> --work-tree=<工作樹目錄>` 明確指定（命令列選項優先於環境變數）。' }
    )
    if ($Order.task_setting.mcp) {
        # 測試取證：命令唯讀，操作與取證只經 MCP 工具；受測對象由 Claude 端在派工前啟動。
        $lines += @(
            ''
            '測試取證規則：'
            '- 命令沙盒唯讀，不建置、不啟動或停止受測程式；受測對象已由 Claude 端啟動，只以 MCP 工具（網頁用 playwright，桌面用 flaui-mcp）操作與觀察。'
            ('- 網頁截圖一律使用工具預設的自動命名，不指定檔名，檔案才會存入輸出目錄 ' + $OutputDirectory + '；報告逐一列出截圖檔名與對應的驗收條件。')
            '- 桌面操作先以 windows_attach 附加派遣檔指定的視窗，不要列舉桌面上其他視窗。'
            Get-RunTestDesktopCaptureRuleLine -SaveDirectory $OutputDirectory
            '- 桌面程式不輸入帳密，工具範圍沒有輸入文字的工具；附加視窗後看到登入畫面時，報告寫 blocked: login-desktop 後停止，不回報 blocked: login-boundary。'
            Get-RunTestExternalUrlRuleLine -Url $Order.external_urls
            Get-RunTestLoginRuleLine -TestContextFile ([string]$Order.test_context_file)
        )
    }
    return (($lines -join "`n") + "`n")
}

function Test-RunGitRepository {
    param([Parameter(Mandatory)][string]$Directory)

    try {
        $probe = Invoke-RunGitBytes -WorkingDirectory $Directory -Argument @('rev-parse', '--is-inside-work-tree')
        return $probe.ExitCode -eq 0
    }
    catch { return $false }
}

function ConvertTo-RunIsoTime {
    param([Parameter(Mandatory)][DateTime]$Value)

    return $Value.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-RunDispatchEndHash {
    param([Parameter(Mandatory)][string]$Path)

    # 嘗試結束時重算派遣檔雜湊，與啟動時那次讀取的值比對。檔案被刪除或讀不到時回傳 $null，呼叫端視為已變，入口不中止。
    try { return Get-RunSha256File -Path $Path }
    catch { return $null }
}

function Invoke-RunAttempt {
    param(
        [Parameter(Mandatory)][object]$Order,
        [Parameter(Mandatory)][object]$Candidate,
        [Parameter(Mandatory)][string]$CodexPath,
        [Parameter(Mandatory)][string]$MachineConfigPath,
        [Parameter(Mandatory)][string]$DispatchSha256,
        [Parameter(Mandatory)][bool]$IsGitRepository,
        [Parameter(Mandatory)][int]$TimeoutSeconds,
        [Parameter(Mandatory)][int]$TurnEndGraceSeconds,
        [AllowNull()][AllowEmptyString()][string]$ExecutorDisplay,
        # 記錄 usage-limit 到期時間時使用的現在時間。未提供時用系統時鐘，測試與診斷時指定。
        [Nullable[DateTimeOffset]]$NowUtc = $null
    )

    # 一個帳號搭配一個 model 的一次嘗試，各自有獨立的 runKey、輸出目錄、紀錄與成本列。
    # Candidate.model 是本次實際使用的 model；與 Candidate.primary_model 不同時為備援 model，以 -c model= 覆寫檔位設定。
    $modelSource = 'primary'
    $modelOverride = $null
    if (-not [string]::IsNullOrWhiteSpace([string]$Candidate.model) -and [string]$Candidate.model -cne [string]$Candidate.primary_model) {
        $modelSource = 'fallback'
        $modelOverride = [string]$Candidate.model
    }
    $reviewerLine = $null
    if (-not [string]::IsNullOrWhiteSpace($ExecutorDisplay)) {
        $reviewerLine = $ExecutorDisplay
        if (-not [string]::IsNullOrWhiteSpace([string]$Candidate.model)) { $reviewerLine += '；model: ' + [string]$Candidate.model + $(if ($modelSource -ceq 'fallback') { '（備援）' } else { '' }) }
    }
    $runId = New-RunId
    $runKey = $Order.dispatch_slug + '-' + $runId
    $runsDirectory = Join-Path $Order.report_line_root 'runs'
    $outputDirectory = Join-Path $runsDirectory $runKey
    $recordPath = Join-Path $runsDirectory ($runKey + '.record.json')
    $eventsPath = Join-Path $runsDirectory ($runKey + '.events.jsonl')
    $stderrPath = Join-Path $runsDirectory ($runKey + '.stderr.txt')
    $lastMessagePath = Join-Path $runsDirectory ($runKey + '.last-message.md')
    $reportPath = Join-Path $outputDirectory $Order.report_name

    # 影像產生把選定帳號的 generated_images 列為可讀（影像先產在該處，再由 Codex 複製到輸出目錄）。
    # 路徑會放進 -c 權限設定的參數，經 codex.cmd 的 %* 轉手；含 cmd 特殊字元時不依賴「參數含空白而被加引號」的巧合，
    # 在建立這次嘗試的輸出目錄與啟動 Codex exec 之前停止這次派工，與 Test-RunPreStart 的路徑檢查使用同一組判定與錯誤碼。
    $generatedImages = $null
    if ($Order.task_setting.generated_images) {
        $generatedImages = Join-Path $Candidate.codex_home 'generated_images'
        if (-not (Test-RunPathCmdSafe -Path $generatedImages)) {
            throw (New-RunError -Code 'RunPathsInvalid' -Message ('啟動前檢查有 1 個問題：' + $generatedImages + ' (unsafe-char)') -ExitCode 2 -Details @([pscustomobject]@{ path = $generatedImages; reason = 'unsafe-char' }))
        }
    }

    $null = [IO.Directory]::CreateDirectory($outputDirectory)

    # 目錄不存在時先建立，權限設定才有對應的目錄可授權。
    $extraReadRoots = @()
    if ($null -ne $generatedImages) {
        $null = [IO.Directory]::CreateDirectory($generatedImages)
        $extraReadRoots += $generatedImages
    }
    $workingDirectory = $Order.execution_root
    # 測試取證：測試環境資料檔以檔案單位開放唯讀；MCP 工具的輸出（Playwright 的自動命名截圖與快照）由環境變數導向輸出目錄，
    # 殘留在工作目錄根下的 .playwright-mcp 不納入來源雜湊（明確檔名的截圖仍可能寫到那裡，由 mcp_stray_output 記錄）。
    $readFiles = @()
    $extraEnvironment = @{}
    $sourceExcludeRoots = @($Order.report_line_root)
    $strayMcpOutput = Join-Path $Order.execution_root '.playwright-mcp'
    if ($Order.task_setting.mcp) {
        if (-not [string]::IsNullOrWhiteSpace([string]$Order.test_context_file)) { $readFiles = @([string]$Order.test_context_file) }
        $extraEnvironment['PLAYWRIGHT_MCP_OUTPUT_DIR'] = $outputDirectory
        $sourceExcludeRoots += $strayMcpOutput
    }
    # 審查：沙盒內的 git 命令取不到工作樹與索引，盤點改由入口在沙盒外產生並寫成輸出目錄內的檔案，審查者只讀這份檔案。
    # 只有 RunWorktreeInventoryFailed 不停止審查：記錄警告後續行，prompt 不帶盤點檔行，審查者依角色規則走替代路徑；其他錯誤照舊往外拋。
    $worktreeInventory = $null
    $inventoryError = $null
    $inventoryAttempted = ([string]$Order.task_type -ceq 'review')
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
            Write-RunDiagnostic ('[codex-run] 工作樹盤點檔產生失敗，審查照常啟動且 prompt 不帶盤點檔：' + $inventoryError)
        }
    }
    # 啟動前記錄 .playwright-mcp 的檔案狀態，結束時只把本次新增或變動的檔案標為殘留（先前殘留或他人使用的檔案不算）。
    $strayBefore = if ($Order.task_setting.mcp) { Get-RunDirectoryFileState -Path $strayMcpOutput } else { $null }
    # linked worktree、submodule 與 repository 子目錄作為執行目錄時，沙盒內的 git 讀不到 git 資料或被 chdir、擁有者檢查擋下；
    # 入口在沙盒外解出並驗證回指後，把唯讀範圍加入可讀範圍，環境變數（GIT_DIR、GIT_WORK_TREE 或 safe.directory）併入子行程環境。
    # 解析或驗證失敗不擋派工；執行目錄位於 git 工作樹內（主 checkout 根目錄除外）卻得不到設定時記錄警告，沙盒內的 git 命令可能失敗。
    $gitDirApplied = $false
    try {
        $gitSetting = Get-RunGitSandboxSetting -ExecutionRoot $Order.execution_root
        # 唯讀範圍會放進 -c 權限設定的參數，經 codex.cmd 的 %* 轉手；任一路徑含 cmd 特殊字元時整份 git 設定不套用（含環境變數，避免只套用一半），記錄警告後續行。
        $cmdUnsafeGitRoots = @(@($gitSetting.ReadRoots) | Where-Object { -not (Test-RunPathCmdSafe -Path ([string]$_)) })
        if ($cmdUnsafeGitRoots.Count -gt 0) {
            Write-RunDiagnostic ('[codex-run] git 中繼資料的唯讀範圍含 cmd 特殊字元（' + ($cmdUnsafeGitRoots -join '、') + '），不套用該份 git 設定，沙盒內的 git 命令可能失敗：' + $Order.execution_root)
            $gitSetting = [pscustomobject]@{ ReadRoots = [string[]]@(); Environment = @{} }
        }
        $gitReadRoots = @($gitSetting.ReadRoots)
        if ($gitReadRoots.Count -gt 0) { $extraReadRoots += $gitReadRoots }
        # 環境變數追加而非覆寫父行程與額外設定已有的 GIT_CONFIG_*；父行程已有 GIT_DIR 或 GIT_WORK_TREE 時整份環境變數不套用（唯讀範圍照常）。
        $gitEnvironment = Resolve-RunGitEnvironment -Setting $gitSetting.Environment -ExtraEnvironment $extraEnvironment
        foreach ($gitWarning in @($gitEnvironment.Warning)) { Write-RunDiagnostic ('[codex-run] ' + $gitWarning + '：' + $Order.execution_root) }
        foreach ($gitEnvName in @($gitEnvironment.Environment.Keys)) { $extraEnvironment[$gitEnvName] = [string]$gitEnvironment.Environment[$gitEnvName] }
        $gitDirApplied = $gitEnvironment.Environment.ContainsKey('GIT_DIR')
        if ($gitReadRoots.Count -eq 0 -and @($gitSetting.Environment.Keys).Count -eq 0 -and $cmdUnsafeGitRoots.Count -eq 0) {
            if (Test-Path -LiteralPath (Join-Path $Order.execution_root '.git') -PathType Leaf) {
                Write-RunDiagnostic ('[codex-run] 執行目錄的 .git 是指標檔（linked worktree 或 submodule），但 git 中繼資料解析或回指驗證失敗，沙盒內的 git 命令可能失敗：' + $Order.execution_root)
            }
            elseif (-not (Test-Path -LiteralPath (Join-Path $Order.execution_root '.git') -PathType Container)) {
                $insideWorkTree = @(& git -C $Order.execution_root rev-parse --is-inside-work-tree 2>$null)
                if ($LASTEXITCODE -eq 0 -and $insideWorkTree.Count -gt 0 -and ([string]$insideWorkTree[0]).Trim() -ceq 'true') {
                    Write-RunDiagnostic ('[codex-run] 執行目錄位於 git 工作樹內（linked worktree、submodule 或子目錄），但 git 中繼資料解析或回指驗證失敗，沙盒內的 git 命令可能失敗：' + $Order.execution_root)
                }
            }
        }
    }
    catch {
        Write-RunDiagnostic ('[codex-run] 解析執行目錄的 git 中繼資料時出錯，略過：' + $Order.execution_root)
    }
    $plan = Get-RunPermissionPlan -ExecutionRoot $workingDirectory -OutputDirectory $outputDirectory -ReportLineRoot $Order.report_line_root -ExtraReadRoot $extraReadRoots -ReadFile $readFiles
    $permission = [ordered]@{ name = $plan.name; read_roots = @($plan.read_roots); write_roots = @($plan.write_roots); deny_patterns = @($plan.deny_patterns) }
    if ($null -ne $plan.PSObject.Properties['read_files']) { $permission['read_files'] = @($plan.read_files) }
    $startedAt = [DateTime]::UtcNow
    $sourceStart = Get-RunSourceState -ExecutionRoot $Order.execution_root -Target $Order.targets -ExcludeRoot $sourceExcludeRoots
    # 存活依據：初稿記入口行程（執行本腳本的 pwsh），子行程在 Start() 之後由回呼補記。入口自身的啟動時間讀不到時 owner 為 null，派工照常進行。
    $entryIdentity = Get-RunProcessIdentity -ProcessId $PID
    $processesRecord = New-RunProcessesRecord -OwnerRole 'entry' -Owner $entryIdentity -CaptureError '無法讀取入口行程的啟動時間'
    if ($null -eq $entryIdentity) { Write-RunDiagnostic '[codex-run] 無法讀取入口行程的啟動時間，執行紀錄不含存活依據，讀取端沿用時限判定。' }
    $record = [ordered]@{
        schema = 'ai-agents.codex-run-record.v1'
        run_key = $runKey
        run_id = $runId
        line_slug = $Order.line_slug
        dispatch_slug = $Order.dispatch_slug
        task_type = $Order.task_type
        profile = $Order.profile
        dispatch_file = [ordered]@{ path = $Order.dispatch_file_path; sha256 = $DispatchSha256; sha256_end = $null }
        account = [ordered]@{ name = $Candidate.name; codex_home = $Candidate.codex_home }
        model = $Candidate.model
        model_source = $modelSource
        execution_root = $Order.execution_root
        output_dir = $outputDirectory
        report_path = $reportPath
        started_utc = ConvertTo-RunIsoTime -Value $startedAt
        # 本次實際套用的時限。初稿就寫入，執行中的派工可由紀錄判斷是否已超過時限，不必推測入口的預設值。
        timeout_seconds = [int]$TimeoutSeconds
        turn_end_grace_seconds = [int]$TurnEndGraceSeconds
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
        item_event_count = $null
        usage = $null
        last_message = [ordered]@{ path = $lastMessagePath; exists = $null; empty = $null }
        events_path = $eventsPath
        stderr_path = $stderrPath
        report = $null
        review_report_check = $null
        permission = $permission
    }
    if ($null -ne $worktreeInventory) {
        $record['worktree_inventory'] = [ordered]@{ path = $worktreeInventory.path; sha256 = $worktreeInventory.sha256; bytes = $worktreeInventory.bytes; head = $worktreeInventory.head; sha256_end = $null; error = $null }
    }
    elseif ($inventoryAttempted) {
        $record['worktree_inventory'] = [ordered]@{ path = $null; sha256 = $null; bytes = $null; head = $null; sha256_end = $null; error = $inventoryError }
    }
    if ($Order.task_setting.mcp) {
        $record['test_context_file'] = if ([string]::IsNullOrWhiteSpace([string]$Order.test_context_file)) { $null } else { [string]$Order.test_context_file }
        $record['external_urls'] = [string[]]@($Order.external_urls)
        $record['mcp_tool_calls'] = $null
        $record['artifacts'] = $null
        $record['mcp_stray_output'] = $null
    }
    try { Write-RunJsonAtomic -Path $recordPath -InputObject $record -Depth 8 }
    catch { throw (New-RunError -Code 'RunRecordWriteFailed' -Message ('執行紀錄初稿寫入失敗：' + $_.Exception.Message) -ExitCode 1) }

    $argument = New-RunExecArgument -ExecutionRoot $workingDirectory -Profile $Order.profile -OutputDirectory $outputDirectory -LastMessagePath $lastMessagePath -IsGitRepository $IsGitRepository -ReportLineRoot $Order.report_line_root -ModelOverride $modelOverride `
        -ExtraReadRoot $extraReadRoots -Search:([bool]$Order.task_setting.search) -ReadFile $readFiles
    $inventoryPath = if ($null -ne $worktreeInventory) { [string]$worktreeInventory.path } else { '' }
    $prompt = New-RunPrompt -Order $Order -OutputDirectory $outputDirectory -ReportPath $reportPath -ReviewerLine $reviewerLine -WorktreeInventoryPath $inventoryPath -GitDirApplied $gitDirApplied
    Write-RunDiagnostic ('[codex-run] 嘗試帳號 ' + $Candidate.name + $(if ($modelSource -ceq 'fallback') { '（備援 model ' + $modelOverride + '）' } else { '' }) + '，runKey ' + $runKey)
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
            Write-RunDiagnostic ('[codex-run] 子行程識別寫入執行紀錄失敗，不影響派工：' + $_.Exception.Message)
        }
    }
    try {
        $process = Invoke-RunCodexProcess -CodexPath $CodexPath -Argument $argument -Prompt $prompt -CodexHome $Candidate.codex_home -EventStreamPath $eventsPath -StderrPath $stderrPath -WorkingDirectory $workingDirectory `
            -LastMessagePath $lastMessagePath -TimeoutSeconds $TimeoutSeconds -TurnEndGraceSeconds $TurnEndGraceSeconds -ExtraEnvironment $extraEnvironment -OnStarted $onChildStarted
        $exitCode = [int]$process.ExitCode
        $duration = [double]$process.DurationSeconds
        $terminatedBy = $process.TerminatedBy
    }
    catch {
        if ($_.Exception.Data.Contains('Code')) { throw }
        $launchFailed = $true
        $duration = ([DateTime]::UtcNow - $startedAt).TotalSeconds
        Write-RunDiagnostic ('[codex-run] codex 行程無法啟動：' + $_.Exception.Message)
    }
    $endedAt = [DateTime]::UtcNow
    $sourceEnd = Get-RunSourceState -ExecutionRoot $Order.execution_root -Target $Order.targets -ExcludeRoot $sourceExcludeRoots
    $sourceChanged = (ConvertTo-Json -InputObject $sourceStart -Compress) -cne (ConvertTo-Json -InputObject $sourceEnd -Compress)
    $dispatchEndHash = Get-RunDispatchEndHash -Path $Order.dispatch_file_path
    $dispatchChanged = ($dispatchEndHash -cne $DispatchSha256)
    if ($dispatchChanged) { Write-RunDiagnostic ('[codex-run] 派遣檔在執行中被修改、刪除或無法讀取：' + $Order.dispatch_file_path) }

    if ($terminatedBy -ceq 'timeout') { Write-RunDiagnostic ('[codex-run] 超過總時限 ' + $TimeoutSeconds + ' 秒，已終止 codex 行程樹。') }
    if ($terminatedBy -ceq 'after-turn-end') { Write-RunDiagnostic ('[codex-run] 回合結束後 ' + $TurnEndGraceSeconds + ' 秒 codex 行程仍未結束，已由入口終止，結果依報告判定。') }
    # 被入口終止的行程，結束碼是終止所致，不拿來判讀事件流。
    $evidence = Get-RunEventEvidence -EventStreamPath $eventsPath -StderrPath $stderrPath -ExitCode $(if ($launchFailed -or $null -ne $terminatedBy) { $null } else { $exitCode })
    $judged = Get-RunResult -ExitCode $exitCode -LastMessagePath $lastMessagePath -ReportPath $reportPath -Evidence $evidence -TimedOut:($terminatedBy -ceq 'timeout') -TerminatedAfterTurnEnd:($terminatedBy -ceq 'after-turn-end')
    $result = $judged.result
    $failureReason = $judged.failure_reason
    if ($launchFailed) { $result = 'failed'; $failureReason = 'launch-failed' }
    $reviewCheck = $null
    if ($result -ceq 'success' -and [string]$Order.task_setting.report_check -ceq 'review-manifest') {
        $checked = Test-RunReviewReport -ReportPath $reportPath
        $reviewCheck = [ordered]@{ valid = $checked.valid; errors = @($checked.errors) }
    }

    $healthError = $null
    try {
        # 記錄與清除使用同一個現在時間；未提供 -NowUtc 時為系統時鐘。
        $recordNow = if ($null -ne $NowUtc) { [DateTimeOffset]$NowUtc } else { [DateTimeOffset]::UtcNow }
        if ($result -ceq 'rejected' -and $evidence.rejection_kind -ceq 'usage-limit') {
            # usage-limit 是帳號層級的拒絕，與是否已有進度、任務類型無關，一律記錄。到期取拒絕訊息的重設時間，沒有時為預設 1 小時。
            $expiry = Get-RunUsageLimitExpiry -LimitResetLocal ([string]$evidence.limit_reset_local) -NowUtc $recordNow
            $null = Register-RunAccountHealth -AccountName $Candidate.name -CodexHome $Candidate.codex_home -Profile $Order.profile -Model $Candidate.model -ReasonCode 'usage-limit' -MachineConfigPath $MachineConfigPath -NowUtc $recordNow `
                -ExpiresAtUtc $expiry.expires_at_utc -ExpiresBasis $expiry.basis `
                -Evidence ([ordered]@{ dispatch_slug = $Order.dispatch_slug; run_key = $runKey; event_stream_path = $eventsPath; limit_reset_raw = $evidence.limit_reset_raw; limit_reset_local = $evidence.limit_reset_local; item_event_count = $evidence.item_event_count })
        }
        elseif ($result -ceq 'rejected' -and $evidence.rejection_kind -ceq 'model-not-supported' -and (Test-RunFailoverEligible -Evidence $evidence)) {
            $null = Register-RunAccountHealth -AccountName $Candidate.name -CodexHome $Candidate.codex_home -Profile $Order.profile -Model $Candidate.model -ReasonCode 'model-not-supported' -MachineConfigPath $MachineConfigPath -NowUtc $recordNow `
                -Evidence ([ordered]@{ dispatch_slug = $Order.dispatch_slug; run_key = $runKey; event_stream_path = $eventsPath })
        }
        elseif ($result -ceq 'success') {
            $null = Clear-RunAccountHealth -AccountName $Candidate.name -CodexHome $Candidate.codex_home -Profile $Order.profile -Model $Candidate.model -MachineConfigPath $MachineConfigPath -NowUtc $recordNow
        }
    }
    catch {
        $healthError = $_.Exception.Message
        Write-RunDiagnostic ('[codex-run] 帳號健康狀態寫入失敗，不影響派遣結果：' + $healthError)
    }

    # 派遣檔被改時不採用成功結果。放在健康記錄之後：服務端確實正常回應過，帳號健康記錄依原本的 success 清除。其他結果維持原判定。
    if ($dispatchChanged -and $result -ceq 'success') {
        $result = 'failed'
        $failureReason = 'dispatch-changed'
        $reviewCheck = $null
    }

    $lastMessageInfo = New-Object System.IO.FileInfo -ArgumentList @($lastMessagePath)
    $reportInfo = New-Object System.IO.FileInfo -ArgumentList @($reportPath)
    $record['ended_utc'] = ConvertTo-RunIsoTime -Value $endedAt
    $record['duration_seconds'] = $duration
    $record['source_state_end'] = $sourceEnd
    $record['source_changed'] = $sourceChanged
    $record['dispatch_file']['sha256_end'] = $dispatchEndHash
    if ($null -ne $worktreeInventory) {
        # 盤點檔在執行期間被改或被刪時只記錄不一致（sha256_end 與 sha256 不同或為 null），不改變結果判定。盤點產生失敗時 path 為 null，不計算。
        $inventoryEnd = try { if ([IO.File]::Exists($worktreeInventory.path)) { Get-RunSha256File -Path $worktreeInventory.path } else { $null } } catch { $null }
        $record['worktree_inventory']['sha256_end'] = $inventoryEnd
    }
    $record['exit_code'] = if ($launchFailed) { $null } else { $exitCode }
    $record['result'] = $result
    $record['failure_reason'] = $failureReason
    $record['terminated_by_entry'] = $terminatedBy
    $record['rejection_kind'] = $evidence.rejection_kind
    $record['limit_reset_raw'] = $evidence.limit_reset_raw
    $record['limit_reset_local'] = $evidence.limit_reset_local
    $record['item_event_count'] = $evidence.item_event_count
    $record['usage'] = $evidence.usage
    $record['last_message'] = [ordered]@{ path = $lastMessagePath; exists = $lastMessageInfo.Exists; empty = (-not $lastMessageInfo.Exists) -or $lastMessageInfo.Length -eq 0 }
    $record['report'] = [ordered]@{ exists = $reportInfo.Exists; bytes = if ($reportInfo.Exists) { $reportInfo.Length } else { 0 } }
    $record['review_report_check'] = $reviewCheck
    $mcpToolCalls = $null
    $artifacts = $null
    $mcpStrayOutput = $null
    if ($Order.task_setting.mcp) {
        $mcpToolCalls = Get-RunMcpToolCallSummary -EventStreamPath $eventsPath
        $artifacts = Get-RunOutputArtifact -OutputDirectory $outputDirectory -ReportName $Order.report_name
        # 工作目錄根下的 .playwright-mcp 有檔案表示有截圖或快照沒有進輸出目錄（例如指定了明確檔名），回收時把它們移進輸出目錄或回報。
        $strayAfter = Get-RunDirectoryFileState -Path $strayMcpOutput
        if ($strayBefore.ok -and $strayAfter.ok) {
            $strayChanged = @($strayAfter.files.Keys | Where-Object { -not $strayBefore.files.ContainsKey($_) -or $strayBefore.files[$_] -cne $strayAfter.files[$_] } | Sort-Object)
            $mcpStrayOutput = [ordered]@{ path = $strayMcpOutput; state = 'determined'; exists = ($strayChanged.Count -gt 0); files = [string[]]$strayChanged; error = $null }
        }
        else {
            # 列舉失敗時無法判定是否有本次殘留：exists 為 null，state 為 indeterminate，並記下錯誤，回收時人工檢查該目錄。
            $strayError = if (-not $strayBefore.ok) { [string]$strayBefore.error } else { [string]$strayAfter.error }
            Write-RunDiagnostic ('[codex-run] 無法列舉 ' + $strayMcpOutput + '，殘留狀態無法判定：' + $strayError)
            $mcpStrayOutput = [ordered]@{ path = $strayMcpOutput; state = 'indeterminate'; exists = $null; files = [string[]]@(); error = $strayError }
        }
        $record['mcp_tool_calls'] = $mcpToolCalls
        $record['artifacts'] = $artifacts
        $record['mcp_stray_output'] = $mcpStrayOutput
    }
    try {
        Write-RunJsonAtomic -Path $recordPath -InputObject $record -Depth 8
        $null = Add-RunCostRow -LedgerPath (Join-Path $Order.report_line_root 'cost-ledger.md') -LineSlug $Order.line_slug -DispatchSlug $Order.dispatch_slug -RunId $runId `
            -Cycle $Order.cycle -DurationSeconds $duration -Usage $evidence.usage -ExitCode $exitCode -Result $result -TaskType $Order.task_type -AccountName $Candidate.name `
            -RejectionKind $evidence.rejection_kind -EndedUtc $endedAt
    }
    catch {
        throw (New-RunError -Code 'RunRecordWriteFailed' -Message ('執行紀錄或成本列寫入失敗，已完成的報告保留於 ' + $reportPath + '：' + $_.Exception.Message) -ExitCode 1)
    }

    $reloginCommand = $null
    if ($evidence.rejection_kind -ceq 'unauthorized') { $reloginCommand = Get-RunReloginCommand -CodexHome $Candidate.codex_home }
    $attemptResult = [ordered]@{
        run_key = $runKey
        account = $Candidate.name
        model = $Candidate.model
        model_source = $modelSource
        result = $result
        failure_reason = $failureReason
        rejection_kind = $evidence.rejection_kind
        record_path = $recordPath
        report_path = $reportPath
        last_message_path = $lastMessagePath
        events_path = $eventsPath
        stderr_path = $stderrPath
        source_changed = $sourceChanged
        dispatch_changed = $dispatchChanged
        review_report_check = $reviewCheck
        relogin_command = $reloginCommand
        failover_eligible = (Test-RunFailoverEligible -Evidence $evidence)
        retry_after_progress = ($result -ceq 'rejected' -and (Test-RunAccountRetryAfterProgress -Evidence $evidence -TaskType ([string]$Order.task_type)))
        health_error = $healthError
    }
    if ($Order.task_setting.mcp) {
        $attemptResult['mcp_tool_calls'] = $mcpToolCalls
        $attemptResult['artifacts'] = $artifacts
        $attemptResult['mcp_stray_output'] = $mcpStrayOutput
    }
    return [pscustomobject]$attemptResult
}

function Assert-RunProfileConsistency {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Profile,

        [Parameter(Mandatory)]
        [string[]]$AccountHome,

        [Parameter(Mandatory)]
        [string]$ProfileSourceRoot
    )

    # 啟動 Codex 前只讀比對實際要使用的帳號：帳號目錄的檔位設定檔必須是指向主 checkout 產生檔的 Symbolic Link 且內容相同，
    # 產生檔等於主 checkout 登錄表的預期內容，入口所在工作樹的登錄表設定也已落地到主 checkout。
    # 不一致時停止，不改任何檔案，訊息列出可整行貼到 pwsh 的修正命令。
    try {
        $findings = @(Test-CodexProfileConsistency -RegistryPath (Get-CodexProfileRegistryPath -RepoRoot $ProfileSourceRoot) -GeneratedDirectory (Get-CodexProfileGeneratedDirectory -RepoRoot $ProfileSourceRoot) -AccountHome @($AccountHome) -Profile $Profile -TreeRegistryPath (Get-CodexProfileRegistryPath -RepoRoot (Get-CodexProfileRepoRoot)))
    }
    catch {
        throw (New-RunError -Code 'CodexProfileDrift' -Message ('無法比對檔位設定檔，已停止，未啟動 Codex，未改任何檔案：' + $_.Exception.Message) -ExitCode 2)
    }
    if ($findings.Count -eq 0) { return }
    $lines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($finding in $findings) {
        $lines.Add('[' + $finding.code + '] ' + $finding.path + '：' + $finding.detail)
        foreach ($fixLine in @(Format-CodexProfileFixLine -Command $finding.fix_commands -Note $finding.fix_note)) { $lines.Add($fixLine) }
    }
    throw (New-RunError -Code 'CodexProfileDrift' -Message ('檔位 ' + $Profile + ' 的設定檔與主 checkout 的產生檔不一致，已停止，未啟動 Codex，未改任何檔案。以下每一行可直接貼到 pwsh 執行，# 開頭為說明：' + [Environment]::NewLine + ($lines -join [Environment]::NewLine)) -ExitCode 2)
}

function Assert-RunMcpAccountConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Profile,
        [Parameter(Mandatory)][string]$AccountHome,
        [Parameter(Mandatory)][string]$ProfileSourceRoot
    )

    # 測試取證：檔位檔只啟用 MCP 伺服器，指令路徑因機器而異，由帳號目錄 config.toml 提供。缺少時 Codex 載入檔位設定失敗，
    # 這裡先只讀檢查並以 CodexMcpConfigMissing 停止，不啟動 Codex、不改檔。登錄表讀不到時略過，檔位設定的問題由 Assert-RunProfileConsistency 回報。
    try {
        $spec = @(Read-CodexProfileSpec -RegistryPath (Get-CodexProfileRegistryPath -RepoRoot $ProfileSourceRoot) | Where-Object { $_.Profile -ceq $Profile })
    }
    catch { return }
    if ($spec.Count -eq 0) { return }
    $missing = @(Get-CodexMcpAccountConfigFinding -AccountHome $AccountHome -Spec $spec[0])
    if ($missing.Count -eq 0) { return }
    $setupPath = Join-Path $ProfileSourceRoot 'scripts\Setup-AIGlobalConfig.ps1'
    throw (New-RunError -Code 'CodexMcpConfigMissing' -Message ('帳號目錄 ' + (Join-Path $AccountHome 'config.toml') + ' 缺少 MCP 伺服器 ' + ($missing -join '、') + ' 的 command，檔位 ' + $Profile + ' 無法載入，已停止，未啟動 Codex，未改任何檔案。重跑 Setup 補上（以 pwsh 執行）：' + [Environment]::NewLine + '& ' + (ConvertTo-CodexProfileQuoted -Text $setupPath)) -ExitCode 2)
}

function Get-RunProfileExecutor {
    param(
        [Parameter(Mandatory)][string]$Profile,
        [Parameter(Mandatory)][string]$RegistryPath
    )

    # 登錄表內使用該檔位的 Codex 執行者（Id、Display、FallbackModels）。登錄表讀不到或沒有該檔位時回傳 $null，
    # 呼叫端視為沒有備援 model，也不產生下一位執行者；檔位設定本身的問題由派工前比對回報。
    try {
        $registry = Read-CodexProfileRegistry -RegistryPath $RegistryPath
        $executor = @($registry.Executors | Where-Object { $_.Platform -ceq 'codex' -and $_.Profile -ceq $Profile })
        if ($executor.Count -eq 0) { return $null }
        return [pscustomobject]@{ Id = [string]$executor[0].Id; Display = [string]$executor[0].Display; FallbackModels = [string[]]@($executor[0].ProfileSettings['fallbackModels']) }
    }
    catch { return $null }
}

function Get-RunFallbackSelection {
    param(
        [Parameter(Mandatory)][string]$TaskType,
        [Parameter(Mandatory)][string]$UnavailableExecutorId,
        [AllowNull()][AllowEmptyString()][string]$MachineConfigPath,
        [AllowNull()][AllowEmptyString()][string]$NowUtc
    )

    # 全部帳號不可用時，以選派入口取得下一位執行者，協調者不必手動帶 -Offline 重新呼叫。
    # review 以 -Tags external-review 重新選派：下一位是另一位外部審查者，沒有可用者時為 omitted（略過外部審查），不改由 Claude 補審。選派入口只讀不寫；健康記錄有效期間選派入口會略過被擋的執行者，到期或手動清除後才恢復選 Codex。
    # 帶入本次使用的 machine.json 路徑（與測試指定的現在時間），使選派入口讀到同一份帳號健康狀態，而不是另行解析路徑。
    # 選派入口無法執行或輸出不是 JSON 時回傳 $null，呼叫端照常回報原錯誤。
    try {
        $selectorPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Select-DispatchExecutor.ps1'
        if (-not [IO.File]::Exists($selectorPath)) { throw ('找不到選派入口：' + $selectorPath) }
        $hostPath = (Get-Process -Id $PID).Path
        # 經本入口的 test 只做 MCP 臨場操作（瀏覽器、桌面）。Codex 離線時帶 browse 標籤使選派入口改選 agy-test，agy-test 也不可用時選出 Sonnet（Sonnet 同時具 browse 與 desktop-control），由選出者以 MCP 工具承接。
        # 不含瀏覽器或桌面操作的測試（build-test）本來就不走本入口，由呼叫端以標籤選到 Claude 執行者。
        $selectorArguments = @('-Type', $TaskType, '-Offline', $UnavailableExecutorId)
        if ($TaskType -ceq 'test') { $selectorArguments += @('-Tags', 'browse') }
        if ($TaskType -ceq 'review') { $selectorArguments += @('-Tags', 'external-review') }
        if (-not [string]::IsNullOrWhiteSpace($MachineConfigPath)) { $selectorArguments += @('-MachineConfigPath', $MachineConfigPath) }
        if (-not [string]::IsNullOrWhiteSpace($NowUtc)) { $selectorArguments += @('-NowUtc', $NowUtc) }
        $output = @(& $hostPath -NoProfile -NonInteractive -File $selectorPath @selectorArguments 2>$null)
        $text = ($output | ForEach-Object { [string]$_ }) -join "`n"
        if ([string]::IsNullOrWhiteSpace($text)) { throw ('選派入口沒有輸出，結束碼 ' + $LASTEXITCODE) }
        return [ordered]@{ unavailable_executor = $UnavailableExecutorId; selection = (ConvertFrom-Json -InputObject $text) }
    }
    catch {
        Write-RunDiagnostic ('[codex-run] 無法取得下一位執行者，請以 -Offline ' + $UnavailableExecutorId + ' 手動呼叫選派入口：' + $_.Exception.Message)
        return $null
    }
}

function Invoke-CodexRunMain {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$DispatchFile,

        [string]$CodexPath,

        [string]$MachineConfigPath,

        [ValidateRange(1, 86400)]
        [int]$TimeoutSeconds = 1800,

        # 回合結束後的寬限秒數。入口不對外提供，供測試縮短。
        [ValidateRange(0, 3600)]
        [int]$TurnEndGraceSeconds = 60,

        # 檔位設定檔比對的 repo 根目錄（含 scripts\dispatch\executor-registry.json 與 scripts\codex-profiles）。測試與診斷用，預設為主 checkout（machine.json 所在 repo）。
        [string]$ProfileSourceRoot,

        # 略過派工前的檔位設定檔比對。測試與診斷用；略過時於 stderr 留下一行紀錄。
        [switch]$SkipProfileCheck,

        # 判定帳號健康記錄是否有效、計算 usage-limit 到期時間時使用的現在時間（ISO 8601）。測試與診斷用，預設為系統時鐘。
        [string]$NowUtc
    )

    # 回傳 ExitCode 與 Document（ai-agents.codex-run-result.v1）。診斷行寫 stderr，結果文件由入口輸出到 stdout。
    $attempts = New-Object 'System.Collections.Generic.List[object]'
    $final = $null
    $fallback = $null
    $profileExecutor = $null
    $taskType = $null
    $errorInfo = $null
    $status = 'stopped'
    $exitCode = 1
    $machinePath = $null
    $nowOverride = $null
    try {
        if (-not [OperatingSystem]::IsWindows()) {
            throw (New-RunError -Code 'RunPlatformUnsupported' -Message '新入口只支援 Windows（MXC 沙盒）。' -ExitCode 3)
        }
        # 只依「呼叫端是否提供 -NowUtc」判定，不依值是否為空白：顯式提供空白或無法解析的值一律拒絕，與選派入口一致。
        if ($PSBoundParameters.ContainsKey('NowUtc')) {
            $parsedNow = if ([string]::IsNullOrWhiteSpace($NowUtc)) { $null } else { ConvertTo-RunHealthTime -Value $NowUtc }
            if ($null -eq $parsedNow) { throw (New-RunError -Code 'RunNowUtcInvalid' -Message ('-NowUtc 無法解析為 ISO 8601 時間：' + $NowUtc) -ExitCode 2) }
            $nowOverride = $parsedNow
        }
        $dispatchPath = [IO.Path]::GetFullPath($DispatchFile)
        $order = Read-RunDispatchFile -Path $dispatchPath
        Test-RunPreStart -Order $order
        $codex = Get-RunCodexPath -ConfiguredPath $CodexPath
        $machinePath = $MachineConfigPath
        if ([string]::IsNullOrWhiteSpace($machinePath)) { $machinePath = Resolve-RunMachineConfigPath }
        $profileRoot = $ProfileSourceRoot
        if ([string]::IsNullOrWhiteSpace($profileRoot)) { $profileRoot = Split-Path -Parent (Split-Path -Parent $machinePath) }
        # 備援 model 與執行者名稱取自主 checkout 的登錄表，與派工前比對使用同一份。
        $taskType = [string]$order.task_type
        $profileExecutor = Get-RunProfileExecutor -Profile $order.profile -RegistryPath (Get-CodexProfileRegistryPath -RepoRoot $profileRoot)
        $fallbackModels = if ($null -ne $profileExecutor) { [string[]]@($profileExecutor.FallbackModels) } else { [string[]]@() }
        $executorDisplay = if ($null -ne $profileExecutor) { [string]$profileExecutor.Display } else { $null }
        $selection = if ($null -ne $nowOverride) { Get-RunAccountCandidate -Profile $order.profile -MachineConfigPath $machinePath -FallbackModel $fallbackModels -NowUtc $nowOverride }
        else { Get-RunAccountCandidate -Profile $order.profile -MachineConfigPath $machinePath -FallbackModel $fallbackModels }
        if (@($selection.candidates).Count -eq 0 -and -not $SkipProfileCheck) {
            # 已登入的帳號因檔位設定檔缺失而被排除時，這是本機檔位設定問題，不是 Codex 帳號全數不可用；
            # 以 CodexProfileDrift 回報修正命令，避免呼叫端誤判為 Codex 離線而改派。
            $missingProfileHomes = @(@($selection.skipped) | Where-Object { $_.reason_code -ceq 'ProfileConfigMissing' } | ForEach-Object { [string]$_.codex_home })
            if ($missingProfileHomes.Count -gt 0) {
                Assert-RunProfileConsistency -Profile $order.profile -AccountHome $missingProfileHomes -ProfileSourceRoot $profileRoot
            }
        }
        if (@($selection.candidates).Count -eq 0) {
            throw (New-RunError -Code 'CodexAccountsAllUnavailable' -Message ('所有登記帳號都不可用：' + (Format-RunAccountSkippedSummary -Skipped $selection.skipped)) -ExitCode 4)
        }
        foreach ($skippedItem in @($selection.skipped)) {
            Write-RunDiagnostic ('[codex-run] 略過帳號 ' + $skippedItem.name + '：' + $skippedItem.reason_code)
        }
        if ($SkipProfileCheck) {
            Write-RunDiagnostic '[codex-run] 已略過檔位設定檔比對（-SkipProfileCheck）。'
        }
        else {
            # 只檢查實際要使用的帳號；換帳號後對新的候選帳號在使用前再檢查，未使用的候選帳號不一致不阻擋。
            Assert-RunProfileConsistency -Profile $order.profile -AccountHome ([string]$selection.candidates[0].codex_home) -ProfileSourceRoot $profileRoot
            if ($order.task_setting.mcp) { Assert-RunMcpAccountConfig -Profile $order.profile -AccountHome ([string]$selection.candidates[0].codex_home) -ProfileSourceRoot $profileRoot }
        }
        if (-not (Test-RunMxc -CodexPath $codex -CodexHome $selection.candidates[0].codex_home)) {
            throw (New-RunError -Code 'RunMxcUnavailable' -Message '偵測不到 MXC 沙盒（codex sandbox 探針失敗）。新入口不改用其他沙盒，也不在沒有沙盒的情況下啟動 Codex。' -ExitCode 3)
        }
        $null = [IO.Directory]::CreateDirectory((Join-Path $order.report_line_root 'runs'))
        $dispatchSha = [string]$order.dispatch_file_sha256
        $isGit = Test-RunGitRepository -Directory $order.execution_root

        $lastAttempt = $null
        $exhausted = $false
        $candidateIndex = 0
        foreach ($candidate in @($selection.candidates)) {
            if ($candidateIndex -gt 0 -and -not $SkipProfileCheck) {
                Assert-RunProfileConsistency -Profile $order.profile -AccountHome ([string]$candidate.codex_home) -ProfileSourceRoot $profileRoot
                if ($order.task_setting.mcp) { Assert-RunMcpAccountConfig -Profile $order.profile -AccountHome ([string]$candidate.codex_home) -ProfileSourceRoot $profileRoot }
            }
            $candidateIndex++
            # 同一帳號依序嘗試可用的 model：被服務端以 model not supported 拒絕且尚無進度時改試下一個 model，
            # 其他拒絕種類（額度、未授權等）換 model 無效，改試下一個帳號。同一帳號的同一個 model 不重送。
            $settled = $false
            foreach ($model in @($candidate.models)) {
                $attemptCandidate = [pscustomobject]@{ name = $candidate.name; codex_home = $candidate.codex_home; model = $model; primary_model = $candidate.primary_model }
                $lastAttempt = Invoke-RunAttempt -Order $order -Candidate $attemptCandidate -CodexPath $codex -MachineConfigPath $machinePath -DispatchSha256 $dispatchSha -IsGitRepository $isGit -TimeoutSeconds $TimeoutSeconds -TurnEndGraceSeconds $TurnEndGraceSeconds -ExecutorDisplay $executorDisplay -NowUtc $nowOverride
                $attempts.Add([ordered]@{
                        run_key = $lastAttempt.run_key
                        account = $lastAttempt.account
                        model = $lastAttempt.model
                        result = $lastAttempt.result
                        rejection_kind = $lastAttempt.rejection_kind
                        record_path = $lastAttempt.record_path
                        relogin_command = $lastAttempt.relogin_command
                        dispatch_changed = $lastAttempt.dispatch_changed
                    })
                $final = [ordered]@{
                    run_key = $lastAttempt.run_key
                    model = $lastAttempt.model
                    model_source = $lastAttempt.model_source
                    report_path = $lastAttempt.report_path
                    record_path = $lastAttempt.record_path
                    last_message_path = $lastAttempt.last_message_path
                    events_path = $lastAttempt.events_path
                    stderr_path = $lastAttempt.stderr_path
                    source_changed = $lastAttempt.source_changed
                    dispatch_changed = $lastAttempt.dispatch_changed
                    review_report_check = $lastAttempt.review_report_check
                    relogin_command = $lastAttempt.relogin_command
                }
                if ($order.task_setting.mcp) {
                    $final['mcp_tool_calls'] = $lastAttempt.mcp_tool_calls
                    $final['artifacts'] = $lastAttempt.artifacts
                    $final['mcp_stray_output'] = $lastAttempt.mcp_stray_output
                }
                if ($lastAttempt.result -ceq 'rejected' -and $lastAttempt.failover_eligible) {
                    $exhausted = $true
                    if ($lastAttempt.rejection_kind -ceq 'model-not-supported') { continue }
                    break
                }
                # 已有進度後被帳號層級拒絕：換 model 無效，改在下一個帳號整筆重跑；沒有下一個帳號時回報 CodexAccountsExhausted。
                if ($lastAttempt.retry_after_progress) {
                    $exhausted = $true
                    break
                }
                $exhausted = $false
                $settled = $true
                break
            }
            if ($settled) { break }
        }
        if ($exhausted) {
            throw (New-RunError -Code 'CodexAccountsExhausted' -Message ('所有候選帳號都被服務端拒絕：' + (@($attempts | ForEach-Object { $_.account + $(if ([string]::IsNullOrWhiteSpace([string]$_.model)) { '' } else { '(' + $_.model + ')' }) + ':' + $_.rejection_kind }) -join '; ')) -ExitCode 4)
        }
        $status = [string]$lastAttempt.result
        $exitCode = if ($status -ceq 'success') { 0 } else { 1 }
        if ($null -ne $lastAttempt.health_error) {
            $errorInfo = [ordered]@{ code = 'CodexAccountHealthWriteFailed'; message = [string]$lastAttempt.health_error; details = @() }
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
        if (($errorInfo.code -ceq 'CodexAccountsAllUnavailable' -or $errorInfo.code -ceq 'CodexAccountsExhausted') -and $null -ne $profileExecutor -and -not [string]::IsNullOrWhiteSpace($taskType)) {
            $fallback = Get-RunFallbackSelection -TaskType $taskType -UnavailableExecutorId $profileExecutor.Id -MachineConfigPath $machinePath -NowUtc $NowUtc
        }
        $pathDetails = @(@($errorInfo.details) | Where-Object { $_ -is [pscustomobject] -and $null -ne $_.PSObject.Properties['path'] })
        if ($pathDetails.Count -gt 0) {
            # 訊息本文已含每個路徑，stderr 改為摘要加逐行明細，每個路徑只出現一次。
            Write-RunDiagnostic ('[codex-run] ' + $errorInfo.code + '：' + $pathDetails.Count + ' 個路徑不合格')
            foreach ($detail in $pathDetails) { Write-RunDiagnostic ('[codex-run]   ' + $detail.path + ' (' + $detail.reason + ')') }
        }
        else {
            Write-RunDiagnostic ('[codex-run] ' + $errorInfo.message)
        }
    }
    $document = [ordered]@{
        schema = 'ai-agents.codex-run-result.v1'
        status = $status
        exit_code = $exitCode
        error = $errorInfo
        attempts = @($attempts.ToArray())
        final = $final
        fallback = $fallback
    }
    return [pscustomobject]@{ ExitCode = $exitCode; Document = $document }
}
