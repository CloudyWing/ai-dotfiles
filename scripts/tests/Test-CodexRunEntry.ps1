#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent $scriptsRoot
$moduleRoot = Join-Path $scriptsRoot 'codex-run'
$commonRoot = Join-Path $scriptsRoot 'run-common'
$entryPath = Join-Path $scriptsRoot 'Invoke-CodexRun.ps1'
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $commonRoot '00-common.ps1')
. (Join-Path $commonRoot '15-liveness.ps1')
. (Join-Path $commonRoot '56-test-login-rule.ps1')
. (Join-Path $commonRoot '57-test-target-rule.ps1')
$fakeCodexText = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'codex-run-fixtures\fake-codex.ps1'))
$hostPath = [Environment]::ProcessPath
$savedScenarioDir = [Environment]::GetEnvironmentVariable('FAKE_CODEX_SCENARIO_DIR')
$fence = '```'

function Get-DirectorySnapshot {
    # 目錄下全部檔案的相對路徑與雜湊（可排除頂層目錄名），用來確認沒有被改動。
    param([string]$Root, [string[]]$ExcludeTopLevel = @())
    $lines = foreach ($file in (Get-ChildItem -LiteralPath $Root -Recurse -File -Force)) {
        $relative = $file.FullName.Substring($Root.Length).TrimStart('\')
        if ($ExcludeTopLevel -contains $relative.Split('\')[0]) { continue }
        $relative + ' ' + (Get-RunSha256File -Path $file.FullName)
    }
    return (@($lines | Sort-Object) -join "`n")
}
function Get-WorktreeList {
    param([string]$Repository)
    return ((Invoke-TestGit -WorkingDirectory $Repository -Argument @('worktree', 'list')) -join "`n")
}
function Split-LedgerRow {
    param([string]$Row)
    return @([regex]::Split($Row.Substring(2, $Row.Length - 4), '(?<!\\) \| '))
}
function Get-LedgerDataRow {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return , @() }
    return , @(Get-Content -LiteralPath $Path | Where-Object { $_.StartsWith('| ', [StringComparison]::Ordinal) -and $_ -notmatch '^\| ---' -and -not $_.StartsWith('| 時間（UTC）', [StringComparison]::Ordinal) })
}

function New-ReviewReportText {
    param([string]$Severity = 'Minor')
    return "# 審查報告`n`n## 總覽`n`n結論：pass`n`n## Finding manifest`n`n${fence}json`n" +
    '{"schema":"codex-run.review-findings.v1","findings":[{"id":"F-001","severity":"' + $Severity + '","status":"open","summary":"範例"}]}' + "`n${fence}`n`n## 例外回報`n`n無`n"
}
$usageGood = [ordered]@{ input_tokens = 1200; cached_input_tokens = 800; output_tokens = 55; reasoning_output_tokens = 7 }
$successEvents = @([ordered]@{ type = 'thread.started'; thread_id = 'fx' }, [ordered]@{ type = 'turn.started' },
    [ordered]@{ type = 'item.completed'; item = [ordered]@{ type = 'agent_message'; text = 'done' } }, [ordered]@{ type = 'turn.completed'; usage = $usageGood })
$usageLimitEvents = @([ordered]@{ type = 'thread.started'; thread_id = 'fx' }, [ordered]@{ type = 'turn.started' },
    [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = 'You hit your usage limit.' } })
$unauthorizedEvents = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'error'; message = 'unexpected status 401 Unauthorized' }, [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = 'unexpected status 401 Unauthorized' } })
$modelEvents = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = "The 'gpt-x' model is not supported when using Codex with a ChatGPT account." } })

function New-EntryEnvironment {
    param([string]$Name, [switch]$NoGit)
    $base = New-TestDirectory -Name $Name
    if ($NoGit) {
        $exec = Join-Path $base 'exec'
        $null = New-Item -ItemType Directory -Path $exec -Force
        $machineDirectory = Join-Path $base 'machine'
        $repo = $null
    }
    else {
        $repo = New-TestGitRepository -Directory $base -WithWorktree
        $exec = $repo.Worktree
        $machineDirectory = Join-Path $repo.Root '.local'
    }
    $homeA = New-TestAccountHome -Root (Join-Path $base 'homes') -Name 'acct-a' -Profile 'review' -Model 'model-a'
    $homeB = New-TestAccountHome -Root (Join-Path $base 'homes') -Name 'acct-b' -Profile 'review' -Model 'model-b'
    $machine = New-TestMachineConfig -Directory $machineDirectory -Account @(@{ name = 'acct-a'; codex_home = $homeA }, @{ name = 'acct-b'; codex_home = $homeB })
    $scenarios = Join-Path $base 'scenarios'
    $null = New-Item -ItemType Directory -Path $scenarios -Force
    $codex = New-FakeCodexCmd -Directory (Join-Path $base 'fake') -ScriptText $fakeCodexText
    Write-TestUtf8 -Path (Join-Path $exec 'src\a.txt') -Text "alpha`n"
    Write-TestUtf8 -Path (Join-Path $exec 'role.toml') -Text 'name = "reviewer"'
    Write-TestUtf8 -Path (Join-Path $exec 'design.md') -Text '# design'
    $reportRoot = Join-Path $exec '.local\ai-sessions\report\line-a'
    $null = New-Item -ItemType Directory -Path $reportRoot -Force
    if ($NoGit) { Write-TestUtf8 -Path (Join-Path $exec '.env') -Text 'SECRET=1' }
    return [pscustomobject]@{
        Base = $base; Repo = $repo; Exec = $exec; Machine = $machine; MachineDirectory = $machineDirectory; Scenarios = $scenarios; Codex = $codex
        HomeA = $homeA; HomeB = $homeB; ReportRoot = $reportRoot; Calls = (Join-Path $scenarios 'calls.jsonl'); Health = (Join-Path $machineDirectory 'codex-account-health.json')
    }
}
function Set-Scenario {
    param($Environment, [string]$Account, [hashtable]$Scenario)
    Write-TestUtf8 -Path (Join-Path $Environment.Scenarios ($Account + '.json')) -Text (ConvertTo-Json -InputObject $Scenario -Depth 12)
}
function New-OrderFile {
    param($Environment, [string]$Slug = 'review-p1', [hashtable]$Override = @{}, [string]$FileName = 'order.md')
    $setting = [ordered]@{
        schema = 'ai-agents.codex-run-order.v1'; line_slug = 'line-a'; dispatch_slug = $Slug; task_type = 'review'; profile = 'review'
        role_file = (Join-Path $Environment.Exec 'role.toml'); execution_root = $Environment.Exec; report_line_root = $Environment.ReportRoot
        report_name = 'review-report.md'; targets = @(($Environment.Exec + '\src\')); required_reads = @((Join-Path $Environment.Exec 'design.md'))
        cycle = [ordered]@{ id = 'line-a-review'; round = 1; role = 'review' }
    }
    foreach ($key in $Override.Keys) { $setting[$key] = $Override[$key] }
    $path = Join-Path $Environment.Exec ('.local\ai-sessions\handoff\line-a\' + $FileName)
    Write-TestUtf8 -Path $path -Text ("# 派遣檔`n`n## 派遣設定`n`n${fence}json`n" + (ConvertTo-Json -InputObject $setting -Depth 6) + "`n${fence}`n`n## 任務`n`n審查 src。`n")
    return $path
}
function Invoke-Entry {
    param($Environment, [string]$OrderPath, [string]$CodexPath, [string]$MachinePath, [switch]$OmitMachine, [string]$EntryScript = $entryPath, [int]$TimeoutSeconds = 0, [string]$ProfileSourceRoot, [switch]$CheckProfile, [string]$NowUtc)
    [Environment]::SetEnvironmentVariable('FAKE_CODEX_SCENARIO_DIR', $Environment.Scenarios)
    if ([string]::IsNullOrEmpty($CodexPath)) { $CodexPath = $Environment.Codex }
    if ([string]::IsNullOrEmpty($MachinePath)) { $MachinePath = $Environment.Machine }
    $errPath = Join-Path $Environment.Base ('stderr-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
    $arguments = @('-NoProfile', '-File', $EntryScript, '-DispatchFile', $OrderPath, '-CodexPath', $CodexPath)
    if (-not $OmitMachine) { $arguments += @('-MachineConfigPath', $MachinePath) }
    if (-not [string]::IsNullOrEmpty($ProfileSourceRoot)) { $arguments += @('-ProfileSourceRoot', $ProfileSourceRoot) } elseif (-not $CheckProfile) { $arguments += '-SkipProfileCheck' }
    if ($TimeoutSeconds -gt 0) { $arguments += @('-TimeoutSeconds', [string]$TimeoutSeconds) }
    # 以「是否提供參數」判定，使空白與空字串也能顯式傳給入口。
    if ($PSBoundParameters.ContainsKey('NowUtc')) { $arguments += @('-NowUtc', $NowUtc) }
    $output = & $hostPath @arguments 2> $errPath
    $exitCode = $LASTEXITCODE
    $stdoutText = (@($output | ForEach-Object { [string]$_ }) -join "`n")
    $document = $null
    try { $document = ConvertFrom-Json -InputObject $stdoutText } catch { $document = $null }
    return [pscustomobject]@{ ExitCode = $exitCode; Stdout = $stdoutText; Document = $document; Stderr = (Get-Content -LiteralPath $errPath -Raw -ErrorAction SilentlyContinue) }
}
function Get-Call {
    param($Environment)
    if (-not (Test-Path -LiteralPath $Environment.Calls)) { return , @() }
    return , @(Get-Content -LiteralPath $Environment.Calls | ForEach-Object { ConvertFrom-Json -InputObject $_ })
}
function Get-Record {
    param([string]$Path)
    return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json)
}
function Assert-Success {
    param($Run)
    Assert-True ($null -ne $Run.Document) ('stdout 不是 JSON：' + $Run.Stdout + ' / stderr：' + $Run.Stderr)
}

# 測試行程帶著機密變數，入口必須在啟動 codex 前把它清除（E2E-CALLS 核對）。
$savedFakeToken = [Environment]::GetEnvironmentVariable('FAKE_API_TOKEN')
[Environment]::SetEnvironmentVariable('FAKE_API_TOKEN', 'fixture-token-must-not-reach-codex')

try {
    # ---------- 成功審查 ----------
    $e1 = New-EntryEnvironment -Name 'success'
    Set-Scenario -Environment $e1 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText) }
    $order1 = New-OrderFile -Environment $e1
    $worktreesBefore = Get-WorktreeList -Repository $e1.Repo.Root
    $treeBefore = Get-DirectorySnapshot -Root $e1.Exec -ExcludeTopLevel @('.local')
    $run1 = Invoke-Entry -Environment $e1 -OrderPath $order1
    $worktreesAfter = Get-WorktreeList -Repository $e1.Repo.Root
    $treeAfter = Get-DirectorySnapshot -Root $e1.Exec -ExcludeTopLevel @('.local')

    Test-Case 'E2E-SUCCESS 成功審查：結束碼 0、status=success、報告在該次派遣專屬輸出目錄' {
        Assert-Success $run1
        Assert-Equal 0 $run1.ExitCode
        Assert-Equal 'success' $run1.Document.status
        Assert-Equal 'ai-agents.codex-run-result.v1' $run1.Document.schema
        Assert-Equal 1 (@($run1.Document.attempts).Count)
        $runKey = $run1.Document.final.run_key
        Assert-True ($runKey -cmatch '^review-p1-\d{8}T\d{9}Z-[0-9a-f]{6}$') ('runKey 格式：' + $runKey)
        $outputDirectory = Join-Path $e1.ReportRoot ('runs\' + $runKey)
        Assert-Equal (Join-Path $outputDirectory 'review-report.md') $run1.Document.final.report_path
        Assert-True (Test-Path -LiteralPath $run1.Document.final.report_path) '報告不存在'
        foreach ($name in @('.record.json', '.events.jsonl', '.stderr.txt', '.last-message.md')) {
            Assert-True (Test-Path -LiteralPath (Join-Path $e1.ReportRoot ('runs\' + $runKey + $name))) ($name + ' 不存在')
        }
        Assert-Equal $true $run1.Document.final.review_report_check.valid
        Assert-True ($null -eq $run1.Document.error) 'error 應為 null'
    }
    Test-Case 'E2E-NO-RESIDUE 執行前後 git worktree list 逐字相同，線工作樹（.local 以外）沒有被改動' {
        Assert-Equal $worktreesBefore $worktreesAfter
        Assert-Equal $treeBefore $treeAfter
    }
    Test-Case 'E2E-RECORD 執行紀錄含 §2.3.5 全部欄位，來源雜湊前後一致' {
        $record = Get-Record -Path $run1.Document.final.record_path
        foreach ($field in @('schema', 'run_key', 'run_id', 'line_slug', 'dispatch_slug', 'task_type', 'profile', 'dispatch_file', 'account', 'model', 'execution_root', 'output_dir', 'report_path', 'started_utc', 'ended_utc', 'duration_seconds',
                'timeout_seconds', 'turn_end_grace_seconds', 'source_state_start', 'source_state_end', 'source_changed', 'exit_code', 'result', 'failure_reason', 'terminated_by_entry', 'rejection_kind', 'item_event_count', 'usage', 'last_message', 'events_path', 'stderr_path', 'report', 'review_report_check', 'permission')) {
            Assert-True ($null -ne $record.PSObject.Properties[$field]) ('缺少欄位 ' + $field)
        }
        Assert-Equal 'ai-agents.codex-run-record.v1' $record.schema
        Assert-Equal 'acct-a' $record.account.name
        Assert-Equal 'model-a' $record.model
        # 未指定時限時，紀錄寫入入口實際套用的預設值（取自 Invoke-CodexRunMain 的參數預設，不在測試寫死數字）。
        $runAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $moduleRoot '70-run.ps1'), [ref]$null, [ref]$null)
        $mainFunction = @($runAst.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Invoke-CodexRunMain' }, $true))[0]
        $mainParameters = $mainFunction.Body.ParamBlock.Parameters
        $defaultOf = { param([string]$Name) [int](@($mainParameters | Where-Object { $_.Name.VariablePath.UserPath -ceq $Name })[0].DefaultValue.Value) }
        Assert-True ((& $defaultOf 'TimeoutSeconds') -gt 0) '讀不到 TimeoutSeconds 的預設值'
        Assert-Equal (& $defaultOf 'TimeoutSeconds') ([int]$record.timeout_seconds)
        Assert-Equal (& $defaultOf 'TurnEndGraceSeconds') ([int]$record.turn_end_grace_seconds)
        Assert-True ($record.timeout_seconds -is [long] -or $record.timeout_seconds -is [int]) 'timeout_seconds 應為整數'
        $draft = Get-Record -Path (Join-Path $e1.Scenarios 'record-draft-acct-a.json')
        Assert-True ($null -eq $draft.ended_utc -and $null -eq $draft.result) '初稿應在 Codex 結束前寫出（ended_utc 與 result 尚為 null）'
        Assert-Equal ([int]$record.timeout_seconds) ([int]$draft.timeout_seconds) '初稿的 timeout_seconds'
        Assert-Equal ([int]$record.turn_end_grace_seconds) ([int]$draft.turn_end_grace_seconds) '初稿的 turn_end_grace_seconds'
        Assert-Equal (Get-RunSha256File -Path $order1) $record.dispatch_file.sha256
        Assert-Equal $record.dispatch_file.sha256 $record.dispatch_file.sha256_end
        Assert-Equal $false $run1.Document.final.dispatch_changed
        Assert-Equal $false @($run1.Document.attempts)[0].dispatch_changed
        Assert-Equal 'success' $record.result
        Assert-Equal 0 ([int]$record.exit_code)
        Assert-True ($null -ne $record.ended_utc) 'ended_utc'
        Assert-Equal 'git' $record.source_state_start.mode
        Assert-True ($null -ne $record.source_state_start.head -and $null -ne $record.source_state_start.diff_sha256) 'source_state_start 缺 head 或 diff_sha256'
        Assert-Equal ($record.source_state_start | ConvertTo-Json -Compress) ($record.source_state_end | ConvertTo-Json -Compress)
        Assert-Equal $false $record.source_changed
        Assert-Equal 'recorded' $record.usage.status
        Assert-Equal 1200 ([long]$record.usage.input_tokens)
        Assert-Equal 'dispatch_review' $record.permission.name
        Assert-True (@($record.permission.read_roots) -contains $e1.ReportRoot) 'permission.read_roots 應含 report_line_root'
        Assert-Equal $true $record.review_report_check.valid
        Assert-True ($record.report.exists -and $record.report.bytes -gt 0) 'report 欄位'
    }
    Test-Case 'E2E-LEDGER 成本帳多出恰一列，14 欄，備註含 account、rejection=none、usage=recorded' {
        $rows = Get-LedgerDataRow -Path (Join-Path $e1.ReportRoot 'cost-ledger.md')
        Assert-Equal 1 ($rows.Count)
        $cells = Split-LedgerRow -Row $rows[0]
        Assert-Equal 14 ($cells.Count)
        Assert-Equal @('事件', 'line-a', 'review-p1', 'line-a-review', '1', 'review', '首次', '1200', '800', '55') @($cells[1], $cells[2], $cells[3], $cells[5], $cells[6], $cells[7], $cells[8], $cells[10], $cells[11], $cells[12])
        Assert-True ($cells[4] -ceq ($run1.Document.final.run_key.Substring('review-p1-'.Length))) 'runId 應為 runKey 去掉 dispatchSlug 的部分'
        Assert-True ($cells[13].Contains('account=acct-a') -and $cells[13].Contains('rejection=none') -and $cells[13].Contains('usage=recorded') -and $cells[13].Contains('result=success') -and $cells[13].Contains('task=review')) ('備註：' + $cells[13])
    }
    Test-Case 'E2E-CALLS 呼叫紀錄：探針一次、exec 一次，exec 引數不含 --sandbox，含 --profile review 與 --cd，stdin 含 LineContext 與報告檔' {
        $calls = Get-Call -Environment $e1
        Assert-Equal @('sandbox', 'exec') @($calls | ForEach-Object { $_.subcommand })
        $exec = $calls[1]
        $execArgs = @($exec.args)
        Assert-True (-not ($execArgs -contains '--sandbox')) 'exec 引數含 --sandbox'
        Assert-True ($execArgs -contains '--profile' -and $execArgs[[array]::IndexOf($execArgs, '--profile') + 1] -ceq 'review') '缺少 --profile review'
        Assert-Equal $e1.Exec $execArgs[[array]::IndexOf($execArgs, '--cd') + 1]
        Assert-True ($execArgs -contains 'windows.sandbox="mxc"' -and $execArgs -contains 'default_permissions="dispatch_review"') '缺少 MXC 或預設權限設定'
        Assert-True (-not ($execArgs -contains '--skip-git-repo-check')) 'git repo 不應加 --skip-git-repo-check'
        Assert-Equal $e1.HomeA $exec.codex_home
        $stdin = Get-Content -LiteralPath (Join-Path $e1.Scenarios 'stdin-acct-a.txt') -Raw
        Assert-True ($stdin.Contains('LineContext') -and $stdin.Contains('- lineSlug: line-a') -and $stdin.Contains('- executionRoot: ' + $e1.Exec)) 'stdin 缺 LineContext'
        Assert-True ($stdin.Contains('報告檔: ' + $run1.Document.final.report_path)) 'stdin 缺報告檔行'
        Assert-True ($stdin.Contains($order1)) 'stdin 缺派遣檔路徑'
        Assert-Equal 'fixture-token-must-not-reach-codex' ([Environment]::GetEnvironmentVariable('FAKE_API_TOKEN')) '前置條件：測試行程必須帶著機密變數，斷言才有意義'
        Assert-Equal 0 (@($calls | Where-Object { $_.env_names -contains 'FAKE_API_TOKEN' }).Count) '機密環境變數不應傳給 codex'
    }
    Test-Case 'E2E-STDERR 診斷行寫在 stderr，stdout 只有單一 JSON' {
        Assert-True ($run1.Stderr.Contains('acct-a')) 'stderr 缺診斷行'
        Assert-True (-not $run1.Stdout.Contains("`n")) 'stdout 應為單行 JSON'
        Assert-True (-not [regex]::IsMatch($run1.Stdout, '[^\x00-\x7F]')) 'stdout 應為 ASCII'
    }
    Test-Case 'E2E-INVENTORY 審查在啟動 Codex 前於輸出目錄產生工作樹盤點檔：prompt 的報告檔行之後、審查者行之前列出路徑，紀錄含檔案的雜湊、長度、head 與結束雜湊' {
        $record = Get-Record -Path $run1.Document.final.record_path
        $inventoryPath = Join-Path $record.output_dir 'worktree-inventory.md'
        Assert-True (Test-Path -LiteralPath $inventoryPath -PathType Leaf) '盤點檔不存在'
        $stdin = Get-Content -LiteralPath (Join-Path $e1.Scenarios 'stdin-acct-a.txt') -Raw
        $line = '工作樹盤點檔: ' + $inventoryPath
        Assert-True ($stdin.Contains("`n" + $line + "`n")) ('prompt 缺盤點檔行：' + $stdin)
        $reportIndex = $stdin.IndexOf('報告檔: ')
        $inventoryIndex = $stdin.IndexOf($line)
        $reviewerIndex = $stdin.IndexOf('審查者: ')
        Assert-True ($reportIndex -ge 0 -and $reportIndex -lt $inventoryIndex) '盤點檔行應在報告檔行之後'
        Assert-True ($reviewerIndex -lt 0 -or $inventoryIndex -lt $reviewerIndex) '盤點檔行應在審查者行之前'
        $inventory = $record.worktree_inventory
        Assert-Equal $inventoryPath $inventory.path
        Assert-Equal (Get-RunSha256File -Path $inventoryPath) $inventory.sha256
        Assert-Equal $inventory.sha256 $inventory.sha256_end
        Assert-True ($null -eq $inventory.error) '成功時 error 應為 null'
        Assert-Equal ([long](Get-Item -LiteralPath $inventoryPath).Length) ([long]$inventory.bytes)
        Assert-Equal $record.source_state_start.head $inventory.head
        $text = [IO.File]::ReadAllText($inventoryPath)
        Assert-True ($text.StartsWith("# 工作樹盤點`n") -and $text.Contains('- schema: ai-agents.worktree-inventory.v1')) '盤點檔標頭'
        Assert-True ($text.Contains('src/a.txt')) '盤點檔應列出審查目標內的檔案'
    }
    Test-Case 'E2E-INVENTORY-FAILED 盤點產生失敗（索引損毀）：不停止審查，Codex 照常啟動，prompt 不帶盤點檔行，紀錄記下錯誤，stderr 有警告，沒有盤點檔' {
        $envBad = New-EntryEnvironment -Name 'inventory-failed'
        Set-Scenario -Environment $envBad -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText) }
        $indexPath = (@(Invoke-TestGit -WorkingDirectory $envBad.Exec -Argument @('rev-parse', '--git-path', 'index'))[0]).Trim()
        if (-not [IO.Path]::IsPathRooted($indexPath)) { $indexPath = Join-Path $envBad.Exec $indexPath }
        [IO.File]::WriteAllBytes($indexPath, [byte[]]@(1, 2, 3, 4, 5, 6, 7, 8))
        $runBad = Invoke-Entry -Environment $envBad -OrderPath (New-OrderFile -Environment $envBad)
        Assert-Success $runBad
        Assert-Equal 1 @(@((Get-Call -Environment $envBad) | Where-Object { $_.subcommand -ceq 'exec' })).Count 'Codex 應照常啟動'
        $stdinBad = Get-Content -LiteralPath (Join-Path $envBad.Scenarios 'stdin-acct-a.txt') -Raw
        Assert-True (-not $stdinBad.Contains('工作樹盤點檔:')) ('prompt 不應帶盤點檔行：' + $stdinBad)
        $recordBad = Get-Record -Path $runBad.Document.final.record_path
        Assert-True (-not [string]::IsNullOrWhiteSpace([string]$recordBad.worktree_inventory.error)) '紀錄的 worktree_inventory.error 應非空'
        # error 是底層 git 命令失敗的訊息：含 git 命令參數與「結束碼 <數字>」，不只是錯誤代碼前綴。
        Assert-True ([string]$recordBad.worktree_inventory.error -match 'git \S+.* 結束碼 \d+') ('error 內容：' + $recordBad.worktree_inventory.error)
        Assert-True ($null -eq $recordBad.worktree_inventory.path) 'path 應為 null'
        Assert-True ($null -eq $recordBad.worktree_inventory.sha256_end) 'sha256_end 應為 null'
        Assert-Equal 0 (@(Get-ChildItem -LiteralPath $envBad.ReportRoot -Recurse -Filter 'worktree-inventory.md' -File).Count) '不應留下盤點檔'
        Assert-True ($runBad.Stderr.Contains('工作樹盤點檔產生失敗')) ('stderr 缺警告：' + $runBad.Stderr)
    }
    Test-Case 'E2E-INVENTORY-OTHER-ERROR 盤點步驟丟出 RunWorktreeInventoryFailed 以外的錯誤（其他 Code 或沒有 Code）時，Invoke-RunAttempt 照舊往外拋，不吞下也不繼續啟動' {
        $envOther = New-EntryEnvironment -Name 'inventory-other-error'
        $orderOther = New-OrderFile -Environment $envOther
        $candidate = [pscustomobject]@{ name = 'acct-a'; codex_home = $envOther.HomeA; model = 'm'; primary_model = 'm' }
        foreach ($variant in @('coded', 'plain')) {
            $caught = & {
                # 子範圍內載入產品碼並以同名函式覆寫盤點步驟，離開範圍後覆寫即消失；非吞下路徑一律在盤點呼叫處往外拋，後續函式不會被呼叫。
                foreach ($module in @('10-order.ps1', '45-profile-sync.ps1', '70-run.ps1')) { . (Join-Path $moduleRoot $module) }
                $injected = if ($variant -ceq 'coded') { New-RunError -Code 'RunInjectedOtherFailure' -Message 'injected-other-coded' -ExitCode 1 } else { [InvalidOperationException]::new('injected-other-plain') }
                function Write-RunWorktreeInventory { throw $injected }
                $order = Read-RunDispatchFile -Path $orderOther
                try {
                    $null = Invoke-RunAttempt -Order $order -Candidate $candidate -CodexPath 'codex-not-launched' -MachineConfigPath 'machine-not-used' -DispatchSha256 'x' -IsGitRepository $true -TimeoutSeconds 5 -TurnEndGraceSeconds 1 -ExecutorDisplay ''
                    $null
                }
                catch { $_.Exception }
            }
            Assert-True ($null -ne $caught) ($variant + '：錯誤被吞下，沒有往外拋')
            Assert-True ($caught.Message.Contains('injected-other-' + $variant)) ($variant + '：往外拋的應是原錯誤：' + $caught.Message)
            if ($variant -ceq 'coded') { Assert-Equal 'RunInjectedOtherFailure' ([string]$caught.Data['Code']) } else { Assert-True (-not $caught.Data.Contains('Code')) 'plain 不應有 Code' }
        }
    }

    Test-Case 'E2E-PROMPT-GIT-ENV 環境已設定 GIT_DIR 時 prompt 多一行 git 環境說明（含 --git-dir 與 --work-tree 的明確指定寫法），沒有設定或未傳入旗標時不輸出' {
        $envPrompt = New-EntryEnvironment -Name 'prompt-git-env'
        $orderPrompt = New-OrderFile -Environment $envPrompt
        $texts = & {
            foreach ($module in @('10-order.ps1', '45-profile-sync.ps1', '70-run.ps1')) { . (Join-Path $moduleRoot $module) }
            $order = Read-RunDispatchFile -Path $orderPrompt
            $outDir = Join-Path $envPrompt.ReportRoot 'runs\x'
            $reportFile = Join-Path $outDir 'r.md'
            [pscustomobject]@{
                With = New-RunPrompt -Order $order -OutputDirectory $outDir -ReportPath $reportFile -ReviewerLine 'Codex review' -WorktreeInventoryPath '' -GitDirApplied $true
                Without = New-RunPrompt -Order $order -OutputDirectory $outDir -ReportPath $reportFile -ReviewerLine 'Codex review' -WorktreeInventoryPath '' -GitDirApplied $false
                Default = New-RunPrompt -Order $order -OutputDirectory $outDir -ReportPath $reportFile -ReviewerLine 'Codex review' -WorktreeInventoryPath ''
            }
        }
        $withLines = @($texts.With -split "`n" | Where-Object { $_.StartsWith('git 環境：', [StringComparison]::Ordinal) })
        Assert-Equal 1 $withLines.Count 'GIT_DIR 已設定時應恰有一行 git 環境說明'
        foreach ($expected in @('GIT_DIR', 'GIT_WORK_TREE', 'git -C <目錄>', '巢狀 repository', '--git-dir=<git 目錄>', '--work-tree=<工作樹目錄>')) {
            Assert-True $withLines[0].Contains($expected) ('git 環境說明缺少：' + $expected)
        }
        Assert-Equal 0 @($texts.Without -split "`n" | Where-Object { $_.StartsWith('git 環境：', [StringComparison]::Ordinal) }).Count '未設定 GIT_DIR 時不得輸出該行'
        Assert-Equal $texts.Without $texts.Default '未傳旗標時的 prompt 與旗標為 false 相同'
        Assert-Equal ($texts.Without.Length + $withLines[0].Length + 1) $texts.With.Length '設定 GIT_DIR 時只多這一行'
    }
    Test-Case 'E2E-GIT-POINTER-WARNING linked worktree 的 .git 指標檔存在但回指驗證失敗（設定為空）時，stderr 一律印警告，派工照常進行' {
        $envPointer = New-EntryEnvironment -Name 'pointer-warning'
        Set-Scenario -Environment $envPointer -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $backRef = Join-Path $envPointer.Repo.Root '.git\worktrees\wt\gitdir'
        Assert-True (Test-Path -LiteralPath $backRef -PathType Leaf) '前置條件：回指檔存在'
        [IO.File]::WriteAllText($backRef, (Join-Path $envPointer.Base 'elsewhere\.git').Replace('\', '/') + "`n", (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
        $runPointer = Invoke-Entry -Environment $envPointer -OrderPath (New-OrderFile -Environment $envPointer)
        Assert-Success $runPointer
        Assert-True $runPointer.Stderr.Contains('.git 是指標檔') ('stderr 缺指標檔警告：' + $runPointer.Stderr)
        Assert-Equal 1 @(@((Get-Call -Environment $envPointer) | Where-Object { $_.subcommand -ceq 'exec' })).Count 'Codex 應照常啟動'
    }

    # ---------- linked worktree 沒有 .local\machine.json ----------
    Test-Case 'E2E-LINKED-WORKTREE 入口位於沒有 machine.json 的 linked worktree 時，從主 checkout 選得到帳號' {
        $e2 = New-EntryEnvironment -Name 'linked'
        Set-Scenario -Environment $e2 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $worktreeScripts = Join-Path $e2.Exec 'scripts'
        $null = New-Item -ItemType Directory -Path $worktreeScripts -Force
        Copy-Item -LiteralPath $entryPath -Destination $worktreeScripts
        Copy-Item -LiteralPath $moduleRoot -Destination (Join-Path $worktreeScripts 'codex-run') -Recurse
        Copy-Item -LiteralPath $commonRoot -Destination (Join-Path $worktreeScripts 'run-common') -Recurse
        Copy-Item -LiteralPath (Join-Path $scriptsRoot 'lib') -Destination (Join-Path $worktreeScripts 'lib') -Recurse
        $null = New-Item -ItemType Directory -Path (Join-Path $worktreeScripts 'dispatch') -Force
        Copy-Item -LiteralPath (Join-Path $scriptsRoot 'dispatch\executor-registry.json') -Destination (Join-Path $worktreeScripts 'dispatch\executor-registry.json')
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $e2.Exec '.local\machine.json'))) '前置條件：worktree 不應有 machine.json'
        $run = Invoke-Entry -Environment $e2 -OrderPath (New-OrderFile -Environment $e2) -OmitMachine -EntryScript (Join-Path $worktreeScripts 'Invoke-CodexRun.ps1')
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        Assert-Equal 'acct-a' $run.Document.attempts[0].account
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $e2.Exec '.local\codex-account.lock'))) 'worktree 的 .local 不應出現鎖檔'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $e2.Exec '.local\codex-account-health.json'))) 'worktree 的 .local 不應出現健康狀態檔'
    }

    # ---------- 換帳號 ----------
    Test-Case 'E2E-FAILOVER usage limit 零進度時換下一個帳號：兩次嘗試、兩筆紀錄、兩列成本帳，彼此沒有連結' {
        $e3 = New-EntryEnvironment -Name 'failover'
        Set-Scenario -Environment $e3 -Account 'acct-a' -Scenario @{ events = $usageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e3 -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e3 -OrderPath (New-OrderFile -Environment $e3)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        Assert-Equal 'success' $run.Document.status
        $attempts = @($run.Document.attempts)
        Assert-Equal 2 ($attempts.Count)
        Assert-Equal @('acct-a', 'acct-b') @($attempts | ForEach-Object { $_.account })
        Assert-Equal @('rejected', 'success') @($attempts | ForEach-Object { $_.result })
        Assert-Equal 'usage-limit' $attempts[0].rejection_kind
        Assert-True ($attempts[0].run_key -cne $attempts[1].run_key) 'runKey 應不同'
        $records = @($attempts | ForEach-Object { Get-Content -LiteralPath $_.record_path -Raw })
        Assert-True (-not $records[0].Contains($attempts[1].run_key)) 'A 的紀錄不應指向 B'
        Assert-True (-not $records[1].Contains($attempts[0].run_key)) 'B 的紀錄不應指向 A'
        Assert-Equal 2 (@(Get-ChildItem -LiteralPath (Join-Path $e3.ReportRoot 'runs') -Directory).Count) '兩個輸出目錄'
        $rows = Get-LedgerDataRow -Path (Join-Path $e3.ReportRoot 'cost-ledger.md')
        Assert-Equal 2 ($rows.Count)
        $cellsA = Split-LedgerRow -Row $rows[0]
        $cellsB = Split-LedgerRow -Row $rows[1]
        Assert-Equal @('-', '-', '-') @($cellsA[10..12])
        Assert-True ($cellsA[13].Contains('rejection=usage-limit') -and $cellsA[13].Contains('account=acct-a') -and $cellsA[13].Contains('result=rejected')) $cellsA[13]
        Assert-True ($cellsB[13].Contains('result=success') -and $cellsB[13].Contains('account=acct-b')) $cellsB[13]
        $calls = Get-Call -Environment $e3
        Assert-Equal @('sandbox', 'exec', 'exec') @($calls | ForEach-Object { $_.subcommand })
        Assert-Equal @($e3.HomeA, $e3.HomeB) @($calls[1].codex_home, $calls[2].codex_home)
    }
    Test-Case 'E2E-LIMIT-RESET usage limit 訊息帶重設時間時寫進該次嘗試的執行紀錄，沒有時為 null，且不影響換帳號與結果' {
        $e3r = New-EntryEnvironment -Name 'limit-reset'
        $resetEvents = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = "You$([char]0x2019)ve hit your usage limit. try again at Nov 22nd, 2026 5:21 PM." } })
        Set-Scenario -Environment $e3r -Account 'acct-a' -Scenario @{ events = $resetEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e3r -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e3r -OrderPath (New-OrderFile -Environment $e3r)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        $attempts = @($run.Document.attempts)
        Assert-Equal @('rejected', 'success') @($attempts | ForEach-Object { $_.result })
        $rejected = Get-Content -LiteralPath $attempts[0].record_path -Raw | ConvertFrom-Json
        $success = Get-Content -LiteralPath $attempts[1].record_path -Raw | ConvertFrom-Json
        Assert-Equal 'Nov 22nd, 2026 5:21 PM' $rejected.limit_reset_raw
        Assert-Equal ([DateTime]::new(2026, 11, 22, 17, 21, 0, [DateTimeKind]::Local)).ToString('yyyy-MM-ddTHH:mm:sszzz', [Globalization.CultureInfo]::InvariantCulture) $rejected.limit_reset_local
        Assert-True ($null -eq $success.limit_reset_raw -and $null -eq $success.limit_reset_local) '成功的嘗試沒有重設時間'
    }
    Test-Case 'E2E-HEALTH model-not-supported 拒絕後主 checkout 的健康狀態檔含該帳號，第二次發動直接略過該帳號' {
        $e4 = New-EntryEnvironment -Name 'health'
        Set-Scenario -Environment $e4 -Account 'acct-a' -Scenario @{ events = $modelEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e4 -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $first = Invoke-Entry -Environment $e4 -OrderPath (New-OrderFile -Environment $e4)
        Assert-Success $first
        Assert-Equal 0 $first.ExitCode
        Assert-True (Test-Path -LiteralPath $e4.Health) '健康狀態檔不在主 checkout 的 .local'
        $document = Get-Content -LiteralPath $e4.Health -Raw | ConvertFrom-Json
        Assert-Equal @('acct-a') @($document.entries | ForEach-Object { $_.account_name })
        Assert-Equal 'model-not-supported' $document.entries[0].reason_code
        $callsBefore = (Get-Call -Environment $e4).Count
        $second = Invoke-Entry -Environment $e4 -OrderPath (New-OrderFile -Environment $e4 -FileName 'order2.md')
        Assert-Success $second
        Assert-Equal 0 $second.ExitCode
        $newCalls = @((Get-Call -Environment $e4) | Select-Object -Skip $callsBefore)
        Assert-Equal @('sandbox', 'exec') @($newCalls | ForEach-Object { $_.subcommand })
        Assert-True (-not (@($newCalls | Where-Object { $_.account -eq 'acct-a' }).Count -gt 0)) '第二次發動不應再呼叫 acct-a'
        Assert-Equal @('acct-b') @($second.Document.attempts | ForEach-Object { $_.account })
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $e4.Exec '.local\codex-account-health.json'))) 'worktree 的 .local 不應有健康狀態檔'
    }

    # ---------- 來源變動、非 Git 來源、重複發動 ----------
    Test-Case 'E2E-SOURCE-CHANGED 審查期間來源被改動時 source_changed=true（紀錄與結果文件）' {
        $e5 = New-EntryEnvironment -Name 'changed'
        Set-Scenario -Environment $e5 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText); modify_target = (Join-Path $e5.Exec 'src\a.txt') }
        $run = Invoke-Entry -Environment $e5 -OrderPath (New-OrderFile -Environment $e5)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        Assert-Equal $true $run.Document.final.source_changed
        $record = Get-Record -Path $run.Document.final.record_path
        Assert-Equal $true $record.source_changed
        Assert-True ($record.source_state_start.diff_sha256 -cne $record.source_state_end.diff_sha256) '兩次雜湊應不同'
    }
    Test-Case 'E2E-NON-GIT 非 Git 來源以 content 模式記雜湊並加 --skip-git-repo-check' {
        $e6 = New-EntryEnvironment -Name 'nongit' -NoGit
        Set-Scenario -Environment $e6 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e6 -OrderPath (New-OrderFile -Environment $e6 -Override @{ targets = @(($e6.Exec + '\')) })
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        $record = Get-Record -Path $run.Document.final.record_path
        Assert-Equal 'content' $record.source_state_start.mode
        Assert-True ($null -ne $record.source_state_start.content_sha256 -and $null -eq $record.source_state_start.diff_sha256) 'content 模式欄位'
        Assert-Equal $false $record.source_changed
        $calls = Get-Call -Environment $e6
        Assert-True (@($calls[1].args) -contains '--skip-git-repo-check') '非 Git 來源應加 --skip-git-repo-check'
    }
    Test-Case 'E2E-SAME-SLUG 同一個 dispatchSlug 連續發動兩次得到不同 runKey 與輸出目錄' {
        $e7 = New-EntryEnvironment -Name 'sameslug'
        Set-Scenario -Environment $e7 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $order = New-OrderFile -Environment $e7
        $first = Invoke-Entry -Environment $e7 -OrderPath $order
        $second = Invoke-Entry -Environment $e7 -OrderPath $order
        Assert-Success $first
        Assert-Success $second
        Assert-True ($first.Document.final.run_key -cne $second.Document.final.run_key) 'runKey 應不同'
        Assert-True ((Split-Path -Parent $first.Document.final.report_path) -cne (Split-Path -Parent $second.Document.final.report_path)) '輸出目錄應不同'
        Assert-True ((Test-Path -LiteralPath $first.Document.final.report_path) -and (Test-Path -LiteralPath $second.Document.final.report_path)) '兩份報告都應保留'
        Assert-Equal 2 ((Get-LedgerDataRow -Path (Join-Path $e7.ReportRoot 'cost-ledger.md')).Count)
    }

    # ---------- 負向：啟動前即停止 ----------
    Test-Case 'E2E-MISSING-READ 派遣檔缺少必讀檔：結束碼 2、RunPathsInvalid，沒有任何呼叫也沒有建立輸出目錄' {
        $e8 = New-EntryEnvironment -Name 'missingread'
        Set-Scenario -Environment $e8 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $ghost = Join-Path $e8.Exec 'absent-design.md'
        $run = Invoke-Entry -Environment $e8 -OrderPath (New-OrderFile -Environment $e8 -Override @{ required_reads = @($ghost) })
        Assert-Success $run
        Assert-Equal 2 $run.ExitCode
        Assert-Equal 'stopped' $run.Document.status
        Assert-Equal 'RunPathsInvalid' $run.Document.error.code
        Assert-Equal $ghost $run.Document.error.details[0].path
        Assert-Equal 'missing' $run.Document.error.details[0].reason
        Assert-Equal 1 ([regex]::Matches($run.Stderr, [regex]::Escape($ghost)).Count) 'stderr 的問題路徑應只出現一次'
        Assert-Equal 0 ((Get-Call -Environment $e8).Count) '不應呼叫 codex'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $e8.ReportRoot 'runs'))) '不應建立輸出目錄'
    }
    Test-Case 'E2E-MXC-UNAVAILABLE 探針失敗：結束碼 3、RunMxcUnavailable，沒有 exec 呼叫' {
        $e9 = New-EntryEnvironment -Name 'nomxc'
        Set-Scenario -Environment $e9 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; mxc = 'fail' }
        $run = Invoke-Entry -Environment $e9 -OrderPath (New-OrderFile -Environment $e9)
        Assert-Success $run
        Assert-Equal 3 $run.ExitCode
        Assert-Equal 'RunMxcUnavailable' $run.Document.error.code
        Assert-Equal @('sandbox') @((Get-Call -Environment $e9) | ForEach-Object { $_.subcommand })
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $e9.ReportRoot 'runs'))) '不應建立輸出目錄'
    }
    Test-Case 'E2E-CODEX-NOT-FOUND 找不到 codex 執行檔：結束碼 3、RunCodexNotFound' {
        $e10 = New-EntryEnvironment -Name 'nocodex'
        $run = Invoke-Entry -Environment $e10 -OrderPath (New-OrderFile -Environment $e10) -CodexPath (Join-Path $e10.Base 'absent\codex.cmd')
        Assert-Success $run
        Assert-Equal 3 $run.ExitCode
        Assert-Equal 'RunCodexNotFound' $run.Document.error.code
    }
    Test-Case 'E2E-NO-ACCOUNTS 無登記帳號：結束碼 4、CodexAccountsNotRegistered，沒有 exec 呼叫' {
        $e11 = New-EntryEnvironment -Name 'noaccounts'
        $emptyMachine = New-TestMachineConfig -Directory (New-TestDirectory -Name 'emptyreg') -Account @()
        $run = Invoke-Entry -Environment $e11 -OrderPath (New-OrderFile -Environment $e11) -MachinePath $emptyMachine
        Assert-Success $run
        Assert-Equal 4 $run.ExitCode
        Assert-Equal 'CodexAccountsNotRegistered' $run.Document.error.code
        Assert-Equal 0 ((Get-Call -Environment $e11).Count)
    }
    Test-Case 'E2E-ALL-UNAVAILABLE 全部帳號都不可用：結束碼 4、CodexAccountsAllUnavailable，訊息附登入命令' {
        $e12 = New-EntryEnvironment -Name 'allunavailable'
        Remove-Item -LiteralPath (Join-Path $e12.HomeA 'auth.json'), (Join-Path $e12.HomeB 'auth.json') -Force
        $run = Invoke-Entry -Environment $e12 -OrderPath (New-OrderFile -Environment $e12)
        Assert-Success $run
        Assert-Equal 4 $run.ExitCode
        Assert-Equal 'CodexAccountsAllUnavailable' $run.Document.error.code
        Assert-True ($run.Document.error.message.Contains('$env:CODEX_HOME=''' + $e12.HomeA + '''; codex login')) '缺少 acct-a 的登入命令'
        Assert-Equal 0 ((Get-Call -Environment $e12).Count)
    }

    # ---------- 負向：執行結果 ----------
    Test-Case 'E2E-REJECT-WITH-PROGRESS 已有 item 進度後被額度拒絕：換下一個帳號整筆重跑，兩次嘗試、兩個輸出目錄、兩列成本帳' {
        $e13 = New-EntryEnvironment -Name 'progress'
        $events = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'item.completed'; item = [ordered]@{ type = 'agent_message'; text = 'partial' } }, [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = 'You hit your usage limit.' } })
        Set-Scenario -Environment $e13 -Account 'acct-a' -Scenario @{ events = $events; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e13 -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e13 -OrderPath (New-OrderFile -Environment $e13)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        Assert-Equal 'success' $run.Document.status
        Assert-Equal @('acct-a', 'acct-b') @($run.Document.attempts | ForEach-Object { $_.account })
        Assert-Equal @('rejected', 'success') @($run.Document.attempts | ForEach-Object { $_.result })
        Assert-True ((Get-Record -Path $run.Document.attempts[0].record_path).item_event_count -gt 0) '第一次嘗試應記錄已有進度'
        Assert-Equal 2 (@((Get-Call -Environment $e13) | Where-Object { $_.subcommand -eq 'exec' }).Count) '應有兩次 exec'
        Assert-Equal 2 (@(Get-ChildItem -LiteralPath (Join-Path $e13.ReportRoot 'runs') -Directory).Count) '每次嘗試各有輸出目錄'
        Assert-Equal 2 ((Get-LedgerDataRow -Path (Join-Path $e13.ReportRoot 'cost-ledger.md')).Count)
    }
    Test-Case 'E2E-UNAUTHORIZED-WITH-PROGRESS 已有 item 進度後登入失效：同樣換下一個帳號整筆重跑' {
        $e13u = New-EntryEnvironment -Name 'progressauth'
        $events = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'item.completed'; item = [ordered]@{ type = 'agent_message'; text = 'partial' } }, [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = 'unexpected status 401 Unauthorized' } })
        Set-Scenario -Environment $e13u -Account 'acct-a' -Scenario @{ events = $events; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e13u -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e13u -OrderPath (New-OrderFile -Environment $e13u)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        Assert-Equal @('acct-a', 'acct-b') @($run.Document.attempts | ForEach-Object { $_.account })
        Assert-Equal 'unauthorized' $run.Document.attempts[0].rejection_kind
    }
    Test-Case 'E2E-UNAUTHORIZED-MIDSTREAM-WITH-PROGRESS 已有進度、過程中出現 401 錯誤行但終局失敗不是 401：不換帳號、結束碼 1、只有一次 exec' {
        $e13m = New-EntryEnvironment -Name 'progressmidauth'
        $events = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'item.completed'; item = [ordered]@{ type = 'agent_message'; text = 'partial' } },
            [ordered]@{ type = 'error'; message = 'web search failed: 401 Unauthorized' }, [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = 'stream disconnected before completion' } })
        Set-Scenario -Environment $e13m -Account 'acct-a' -Scenario @{ events = $events; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e13m -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e13m -OrderPath (New-OrderFile -Environment $e13m)
        Assert-Success $run
        Assert-Equal 1 $run.ExitCode
        Assert-Equal 'rejected' $run.Document.status
        Assert-Equal 'unauthorized' $run.Document.attempts[0].rejection_kind
        Assert-Equal @('acct-a') @($run.Document.attempts | ForEach-Object { $_.account })
        Assert-Equal 1 (@((Get-Call -Environment $e13m) | Where-Object { $_.subcommand -eq 'exec' }).Count) '只應有一次 exec'
    }
    Test-Case 'E2E-RATE-LIMIT-WITH-PROGRESS 已有 item 進度後的非帳號層級拒絕（rate limit）：不換帳號、結束碼 1、只有一次 exec' {
        $e13r = New-EntryEnvironment -Name 'progressrate'
        $events = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'item.completed'; item = [ordered]@{ type = 'agent_message'; text = 'partial' } }, [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = 'Rate limit reached for requests.' } })
        Set-Scenario -Environment $e13r -Account 'acct-a' -Scenario @{ events = $events; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e13r -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e13r -OrderPath (New-OrderFile -Environment $e13r)
        Assert-Success $run
        Assert-Equal 1 $run.ExitCode
        Assert-Equal 'rejected' $run.Document.status
        Assert-Equal 'rate-limited' $run.Document.attempts[0].rejection_kind
        Assert-Equal 1 (@($run.Document.attempts).Count)
        Assert-Equal 1 (@((Get-Call -Environment $e13r) | Where-Object { $_.subcommand -eq 'exec' }).Count) '只應有一次 exec'
        Assert-Equal 1 ((Get-LedgerDataRow -Path (Join-Path $e13r.ReportRoot 'cost-ledger.md')).Count)
    }
    Test-Case 'E2E-EXHAUSTED 兩個帳號都被拒：結束碼 4、CodexAccountsExhausted、兩列成本帳，unauthorized 附登入命令' {
        $e14 = New-EntryEnvironment -Name 'exhausted'
        Set-Scenario -Environment $e14 -Account 'acct-a' -Scenario @{ events = $usageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e14 -Account 'acct-b' -Scenario @{ events = $unauthorizedEvents; exit_code = 1; last_message = $null; report = $null }
        $run = Invoke-Entry -Environment $e14 -OrderPath (New-OrderFile -Environment $e14)
        Assert-Success $run
        Assert-Equal 4 $run.ExitCode
        Assert-Equal 'stopped' $run.Document.status
        Assert-Equal 'CodexAccountsExhausted' $run.Document.error.code
        Assert-Equal 2 (@($run.Document.attempts).Count)
        Assert-Equal 2 ((Get-LedgerDataRow -Path (Join-Path $e14.ReportRoot 'cost-ledger.md')).Count)
        Assert-True ($null -eq $run.Document.attempts[0].relogin_command) 'usage-limit 不需要登入命令'
        Assert-Equal ('$env:CODEX_HOME=''' + $e14.HomeB + '''; codex login') $run.Document.attempts[1].relogin_command
        Assert-Equal ('$env:CODEX_HOME=''' + $e14.HomeB + '''; codex login') $run.Document.final.relogin_command
        Assert-True ($null -ne $run.Document.PSObject.Properties['fallback']) '結果文件應有 fallback 欄位'
        Assert-True ($null -eq $run.Document.fallback) '找不到登錄表（此環境的主 checkout 沒有登錄表）時 fallback 為 null'
    }
    Test-Case 'E2E-REPORT-MISSING 報告不存在或為空時 result=failed，原因 report-missing 與 report-empty，結束碼 1' {
        $e15 = New-EntryEnvironment -Name 'noreport'
        Set-Scenario -Environment $e15 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = $null }
        $missing = Invoke-Entry -Environment $e15 -OrderPath (New-OrderFile -Environment $e15)
        Assert-Success $missing
        Assert-Equal 1 $missing.ExitCode
        Assert-Equal 'failed' $missing.Document.status
        Assert-Equal 'report-missing' (Get-Record -Path $missing.Document.final.record_path).failure_reason
        Set-Scenario -Environment $e15 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = '' }
        $empty = Invoke-Entry -Environment $e15 -OrderPath (New-OrderFile -Environment $e15)
        Assert-Equal 1 $empty.ExitCode
        Assert-Equal 'report-empty' (Get-Record -Path $empty.Document.final.record_path).failure_reason
        Assert-Equal 1 (@((Get-Call -Environment $e15) | Where-Object { $_.subcommand -eq 'exec' } | Select-Object -First 1).Count)
    }
    Test-Case 'E2E-NONZERO-EXIT 非零結束碼且無拒絕種類時 failed（nonzero-exit），不換帳號' {
        $e16 = New-EntryEnvironment -Name 'nonzero'
        Set-Scenario -Environment $e16 -Account 'acct-a' -Scenario @{ events = @([ordered]@{ type = 'turn.started' }); exit_code = 3; last_message = 'x'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e16 -OrderPath (New-OrderFile -Environment $e16)
        Assert-Success $run
        Assert-Equal 1 $run.ExitCode
        Assert-Equal 'failed' $run.Document.status
        Assert-Equal 'nonzero-exit' (Get-Record -Path $run.Document.final.record_path).failure_reason
        Assert-Equal 1 (@((Get-Call -Environment $e16) | Where-Object { $_.subcommand -eq 'exec' }).Count)
    }
    Test-Case 'E2E-MANIFEST-INVALID 審查報告 manifest 不合格：result 仍為 success，review_report_check 指出 finding 與欄位' {
        $e17 = New-EntryEnvironment -Name 'badmanifest'
        Set-Scenario -Environment $e17 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText -Severity 'High') }
        $run = Invoke-Entry -Environment $e17 -OrderPath (New-OrderFile -Environment $e17)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        Assert-Equal 'success' $run.Document.status
        Assert-Equal $false $run.Document.final.review_report_check.valid
        Assert-Equal @("F-001 severity: invalid value 'High'") @($run.Document.final.review_report_check.errors)
    }
    Test-Case 'E2E-TIMEOUT 總時限內沒有結束：入口在時限內返回，行程樹已消失，紀錄 failed 與 timeout，不換帳號' {
        $e18 = New-EntryEnvironment -Name 'timeout'
        Set-Scenario -Environment $e18 -Account 'acct-a' -Scenario @{ events = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'item.started'; item = [ordered]@{ type = 'command_execution' } }); exit_code = 0; hang_seconds = 120 }
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $run = Invoke-Entry -Environment $e18 -OrderPath (New-OrderFile -Environment $e18) -TimeoutSeconds 8
        $watch.Stop()
        Assert-Success $run
        Assert-True ($watch.Elapsed.TotalSeconds -lt 60) ('應在時限附近返回，實際 ' + [int]$watch.Elapsed.TotalSeconds + ' 秒')
        Assert-Equal 1 $run.ExitCode
        Assert-Equal 'failed' $run.Document.status
        $record = Get-Record -Path $run.Document.final.record_path
        Assert-Equal 'failed' $record.result
        Assert-Equal 'timeout' $record.failure_reason
        Assert-Equal 'timeout' $record.terminated_by_entry
        Assert-True (-not [string]::IsNullOrWhiteSpace([string]$record.ended_utc)) 'ended_utc 應已寫入'
        # 以 -TimeoutSeconds 指定非預設值：初稿（執行中）與完稿都記錄實際套用的 8 秒。
        $draft = Get-Record -Path (Join-Path $e18.Scenarios 'record-draft-acct-a.json')
        Assert-True ($null -eq $draft.ended_utc) '初稿應在 Codex 結束前寫出'
        Assert-Equal 8 ([int]$draft.timeout_seconds) '初稿的 timeout_seconds'
        Assert-Equal 8 ([int]$record.timeout_seconds) '完稿的 timeout_seconds'
        Assert-Equal ([int]$draft.turn_end_grace_seconds) ([int]$record.turn_end_grace_seconds)
        Assert-Equal 1 (@((Get-Call -Environment $e18) | Where-Object { $_.subcommand -eq 'exec' }).Count)
        $fakePid = [int](Get-Content -LiteralPath (Join-Path $e18.Scenarios 'pid-acct-a.txt') -Raw)
        $gone = Wait-TestCondition -Condition { $null -eq (Get-Process -Id $fakePid -ErrorAction SilentlyContinue) } -TimeoutSeconds 30 -IntervalMilliseconds 250
        Assert-True $gone '假 codex 行程應已被終止'
    }
    Test-Case 'E2E-TURN-END-GRACE 回合結束後行程不結束：寬限後由入口終止，報告存在且格式合格時判成功並在紀錄註記' {
        $e19 = New-EntryEnvironment -Name 'graceend'
        Set-Scenario -Environment $e19 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText); hang_seconds = 120 }
        $wrapper = Join-Path $e19.Base 'Invoke-ShortGrace.ps1'
        $wrapperText = "param([string]`$DispatchFile, [string]`$CodexPath, [string]`$MachineConfigPath, [switch]`$SkipProfileCheck)`n" +
        "Set-StrictMode -Version Latest`n`$ErrorActionPreference = 'Stop'`n" +
        "foreach (`$moduleDirectory in @('" + $commonRoot + "', '" + $moduleRoot + "')) { foreach (`$module in (Get-ChildItem -LiteralPath `$moduleDirectory -Filter '*.ps1' | Sort-Object -Property Name)) { . `$module.FullName } }`n" +
        "`$outcome = Invoke-CodexRunMain -DispatchFile `$DispatchFile -CodexPath `$CodexPath -MachineConfigPath `$MachineConfigPath -TurnEndGraceSeconds 3 -SkipProfileCheck:`$SkipProfileCheck`n" +
        "[Console]::Out.WriteLine((ConvertTo-AsciiJson -InputObject `$outcome.Document -Depth 10 -Compress))`nexit `$outcome.ExitCode`n"
        Write-TestUtf8 -Path $wrapper -Text $wrapperText
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $run = Invoke-Entry -Environment $e19 -OrderPath (New-OrderFile -Environment $e19) -EntryScript $wrapper
        $watch.Stop()
        Assert-Success $run
        Assert-True ($watch.Elapsed.TotalSeconds -lt 90) ('應在寬限後返回，實際 ' + [int]$watch.Elapsed.TotalSeconds + ' 秒')
        Assert-Equal 0 $run.ExitCode
        Assert-Equal 'success' $run.Document.status
        Assert-Equal $true $run.Document.final.review_report_check.valid
        $record = Get-Record -Path $run.Document.final.record_path
        Assert-Equal 'success' $record.result
        Assert-Equal 'after-turn-end' $record.terminated_by_entry
        # 以非預設的回合結束寬限（3 秒）發動：初稿與完稿都記錄實際套用的值，可為 0 以上的整數。
        $draft = Get-Record -Path (Join-Path $e19.Scenarios 'record-draft-acct-a.json')
        Assert-True ($null -eq $draft.ended_utc) '初稿應在 Codex 結束前寫出'
        Assert-Equal 3 ([int]$draft.turn_end_grace_seconds) '初稿的 turn_end_grace_seconds'
        Assert-Equal 3 ([int]$record.turn_end_grace_seconds) '完稿的 turn_end_grace_seconds'
        Assert-Equal ([int]$draft.timeout_seconds) ([int]$record.timeout_seconds)
        Assert-Equal 'recorded' $record.usage.status
        Assert-True (-not [string]::IsNullOrWhiteSpace([string]$record.ended_utc)) 'ended_utc 應已寫入'
    }
    Test-Case 'E2E-PROCESSES 一般成功執行：最終紀錄記有入口 owner（entry、pwsh、啟動時間不晚於 started_utc）與子行程 child（假 codex 的 cmd 殼）' {
        $record = Get-Record -Path $run1.Document.final.record_path
        Assert-Equal ([Environment]::MachineName) $record.processes.machine
        Assert-Equal 'entry' $record.processes.owner.role
        Assert-Equal 'pwsh' $record.processes.owner.name
        Assert-True ([int]$record.processes.owner.pid -gt 0) 'owner.pid'
        Assert-True (([DateTime]$record.processes.owner.start_utc) -le ([DateTime]$record.started_utc)) 'owner.start_utc 不得晚於 started_utc'
        Assert-True ($null -ne $record.processes.child) 'child 應已由回呼補記'
        Assert-Equal 'cmd' $record.processes.child.name
        Assert-True ([int]$record.processes.child.pid -gt 0 -and [int]$record.processes.child.pid -ne [int]$record.processes.owner.pid) 'child.pid'
        Assert-True ($null -eq $record.processes.capture_error)
        Assert-Equal 'ended' (Get-RunRecordState -Result $record.result -Processes $record.processes).State
        $draft = Get-Record -Path (Join-Path $e1.Scenarios 'record-draft-acct-a.json')
        Assert-Equal 'entry' $draft.processes.owner.role '初稿就記有入口 owner'
        Assert-Equal $record.processes.owner.pid $draft.processes.owner.pid
    }
    Test-Case 'E2E-KILL-ENTRY 入口被強制終止：result 仍為 null，子行程仍存活時為待判定（owner gone、child alive），子行程也結束後仍為待判定（child gone）' {
        $eKill = New-EntryEnvironment -Name 'kill-entry'
        Set-Scenario -Environment $eKill -Account 'acct-a' -Scenario @{ events = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'item.started'; item = [ordered]@{ type = 'command_execution' } }); exit_code = 0; hang_seconds = 120 }
        $orderKill = New-OrderFile -Environment $eKill
        [Environment]::SetEnvironmentVariable('FAKE_CODEX_SCENARIO_DIR', $eKill.Scenarios)
        $outPath = Join-Path $eKill.Base 'entry-out.txt'
        $entryArguments = @('-NoProfile', '-File', $entryPath, '-DispatchFile', $orderKill, '-CodexPath', $eKill.Codex, '-MachineConfigPath', $eKill.Machine, '-SkipProfileCheck')
        $entry = Start-Process -FilePath $hostPath -ArgumentList $entryArguments -PassThru -WindowStyle Hidden -RedirectStandardOutput $outPath -RedirectStandardError ($outPath + '.err')
        # 以 Process 物件（持有控制代碼）終止，不依 PID 終止，避免 PID 被重用時誤殺其他行程。
        $handles = New-Object 'System.Collections.Generic.List[System.Diagnostics.Process]'
        try {
            $recordFile = $null
            $record = $null
            $deadline = [DateTime]::UtcNow.AddSeconds(30)
            while ([DateTime]::UtcNow -lt $deadline -and $null -eq $record) {
                foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $eKill.ReportRoot 'runs') -Filter '*.record.json' -File -ErrorAction SilentlyContinue)) {
                    try {
                        $candidate = Get-Record -Path $file.FullName
                        if ($null -ne $candidate.processes -and $null -ne $candidate.processes.child) { $record = $candidate; $recordFile = $file.FullName }
                    }
                    catch { $null = $_ }
                }
                if ($null -eq $record) { Start-Sleep -Milliseconds 200 }
            }
            Assert-True ($null -ne $record) 'processes.child 沒有在 30 秒內寫入紀錄'
            Assert-Equal $entry.Id ([int]$record.processes.owner.pid) 'owner.pid 是所啟動的入口 pwsh'
            Assert-Equal 'cmd' $record.processes.child.name
            $childProcess = Get-Process -Id ([int]$record.processes.child.pid) -ErrorAction SilentlyContinue
            if ($null -ne $childProcess) { $handles.Add($childProcess) }
            $pidFile = Join-Path $eKill.Scenarios 'pid-acct-a.txt'
            $pidDeadline = [DateTime]::UtcNow.AddSeconds(30)
            while ([DateTime]::UtcNow -lt $pidDeadline -and -not [IO.File]::Exists($pidFile)) { Start-Sleep -Milliseconds 200 }
            Assert-True ([IO.File]::Exists($pidFile)) '假 codex 沒有寫出 PID 檔'
            $fakeProcess = Get-Process -Id ([int](Get-Content -LiteralPath $pidFile -Raw)) -ErrorAction SilentlyContinue
            if ($null -ne $fakeProcess) { $handles.Add($fakeProcess) }
            Assert-Equal 'running' (Get-RunRecordState -Result $record.result -Processes $record.processes).State '終止前為 running'

            $entry.Kill()
            $null = $entry.WaitForExit(10000)
            $afterKill = Get-Record -Path $recordFile
            Assert-True ($null -eq $afterKill.result) '入口被終止後 result 仍為 null'
            Assert-True ($null -eq $afterKill.ended_utc) '入口被終止後 ended_utc 仍為 null'
            $state = Get-RunRecordState -Result $afterKill.result -Processes $afterKill.processes -StartedUtc ([DateTime]$afterKill.started_utc) -NowUtc ([DateTime]::UtcNow)
            Write-Host ('  processes=' + (ConvertTo-Json -InputObject $afterKill.processes -Compress -Depth 5))
            Write-Host ('  入口終止後 State=' + $state.State + ' OwnerLiveness=' + $state.OwnerLiveness + ' ChildLiveness=' + $state.ChildLiveness)
            Assert-Equal 'pending' $state.State
            Assert-Equal 'gone' $state.OwnerLiveness
            Assert-Equal 'alive' $state.ChildLiveness
            # 面板與 JSON 輸出的資料端 Get-LineStatus 讀同一份紀錄，State 與存活判定須一致。
            $statusRoot = (Resolve-Path -LiteralPath (Join-Path $eKill.ReportRoot '..\..\..\..')).Path
            $readStatus = {
                $raw = & $hostPath -NoProfile -File (Join-Path $scriptsRoot 'Get-LineStatus.ps1') -WorkRoot $statusRoot -MachineConfigPath $eKill.Machine -SkipQuota -AsJson
                $json = ($raw -join "`n") | ConvertFrom-Json
                return @($json.dispatch.runs)
            }
            $statusRuns = & $readStatus
            Assert-Equal 1 @($statusRuns).Count 'Get-LineStatus 應只列出該筆紀錄'
            Write-Host ('  Get-LineStatus State=' + $statusRuns[0].State + ' OwnerLiveness=' + $statusRuns[0].OwnerLiveness + ' ChildLiveness=' + $statusRuns[0].ChildLiveness)
            Assert-Equal 'pending' $statusRuns[0].State
            Assert-Equal 'gone' $statusRuns[0].OwnerLiveness
            Assert-Equal 'alive' $statusRuns[0].ChildLiveness

            foreach ($handle in $handles) { try { $handle.Kill() } catch { $null = $_ } }
            $childGone = $false
            for ($i = 0; $i -lt 40 -and -not $childGone; $i++) {
                $childGone = ((Test-RunProcessAlive -Identity $afterKill.processes.child) -ceq 'gone')
                if (-not $childGone) { Start-Sleep -Milliseconds 250 }
            }
            Assert-True $childGone '子行程應已結束'
            $stateAfterChild = Get-RunRecordState -Result $afterKill.result -Processes $afterKill.processes -StartedUtc ([DateTime]$afterKill.started_utc) -NowUtc ([DateTime]::UtcNow)
            Write-Host ('  子行程終止後 State=' + $stateAfterChild.State + ' OwnerLiveness=' + $stateAfterChild.OwnerLiveness + ' ChildLiveness=' + $stateAfterChild.ChildLiveness)
            Assert-Equal 'pending' $stateAfterChild.State
            Assert-Equal 'gone' $stateAfterChild.ChildLiveness
            $statusRunsAfterChild = & $readStatus
            Assert-Equal 1 @($statusRunsAfterChild).Count 'Get-LineStatus 應只列出該筆紀錄'
            Write-Host ('  Get-LineStatus 子行程終止後 State=' + $statusRunsAfterChild[0].State + ' OwnerLiveness=' + $statusRunsAfterChild[0].OwnerLiveness + ' ChildLiveness=' + $statusRunsAfterChild[0].ChildLiveness)
            Assert-Equal 'pending' $statusRunsAfterChild[0].State
            Assert-Equal 'gone' $statusRunsAfterChild[0].ChildLiveness
        }
        finally {
            foreach ($handle in (@($handles.ToArray()) + @($entry))) { try { if (-not $handle.HasExited) { $handle.Kill() } } catch { $null = $_ } }
            foreach ($path in @($outPath, ($outPath + '.err'))) { if ([IO.File]::Exists($path)) { try { [IO.File]::Delete($path) } catch { $null = $_ } } }
        }
    }
    . (Join-Path $moduleRoot '45-profile-sync.ps1')
    function New-ProfileRoot {
        param($Environment, [scriptblock]$Mutate)
        # 假 repo 根目錄：登錄表複製自本 repo（可用 $Mutate 改 JSON），產生檔由該登錄表產生；兩個帳號目錄的 review 檔位檔複製自產生檔。
        $root = Join-Path $Environment.Base 'profile-root'
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'scripts\dispatch') -Force
        Copy-Item -LiteralPath (Join-Path $scriptsRoot 'dispatch\executor-registry.json') -Destination (Join-Path $root 'scripts\dispatch\executor-registry.json')
        if ($null -ne $Mutate) {
            $registryFile = Join-Path $root 'scripts\dispatch\executor-registry.json'
            $registryObject = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($registryFile)) -Depth 30
            & $Mutate $registryObject
            [IO.File]::WriteAllText($registryFile, (ConvertTo-Json -InputObject $registryObject -Depth 30))
        }
        $null = Sync-CodexProfileGeneratedFile -RegistryPath (Get-CodexProfileRegistryPath -RepoRoot $root) -OutputDirectory (Get-CodexProfileGeneratedDirectory -RepoRoot $root)
        $generated = Join-Path (Get-CodexProfileGeneratedDirectory -RepoRoot $root) 'review.config.toml'
        foreach ($homePath in @($Environment.HomeA, $Environment.HomeB)) { Copy-Item -LiteralPath $generated -Destination (Join-Path $homePath 'review.config.toml') -Force }
        return $root
    }
    function New-LinkShimWrapper {
        param($Environment)
        # 沒有 Symbolic Link 權限時，以包裝腳本把連結狀態替身為「正確的連結」，其餘比對（內容、產生檔、登錄表、工作樹）照常執行。
        $wrapper = Join-Path $Environment.Base 'Invoke-LinkShim.ps1'
        $text = "param([string]`$DispatchFile, [string]`$CodexPath, [string]`$MachineConfigPath, [string]`$ProfileSourceRoot, [string]`$NowUtc)`n" +
        "Set-StrictMode -Version Latest`n`$ErrorActionPreference = 'Stop'`n" +
        "foreach (`$moduleDirectory in @('" + $commonRoot + "', '" + $moduleRoot + "')) { foreach (`$module in (Get-ChildItem -LiteralPath `$moduleDirectory -Filter '*.ps1' | Sort-Object -Property Name)) { . `$module.FullName } }`n" +
        "function Get-CodexProfileLinkState { param([string]`$LinkPath, [string]`$TargetPath) return [pscustomobject]@{ state = 'ok'; path = `$LinkPath; expected_target = `$TargetPath; actual_target = `$TargetPath; kind = 'SymbolicLink'; fix_commands = [string[]]@(); fix_note = `$null } }`n" +
        "`$mainArguments = @{ DispatchFile = `$DispatchFile; CodexPath = `$CodexPath; MachineConfigPath = `$MachineConfigPath; ProfileSourceRoot = `$ProfileSourceRoot }`n" +
        "if (`$PSBoundParameters.ContainsKey('NowUtc')) { `$mainArguments['NowUtc'] = `$NowUtc }`n" +
        "`$outcome = Invoke-CodexRunMain @mainArguments`n" +
        "[Console]::Out.WriteLine((ConvertTo-AsciiJson -InputObject `$outcome.Document -Depth 10 -Compress))`nexit `$outcome.ExitCode`n"
        Write-TestUtf8 -Path $wrapper -Text $text
        return $wrapper
    }
    Test-Case 'E2E-PROFILE-MATCH 帳號目錄的檔位設定檔與 repo 產生檔一致：照常啟動並成功' {
        $e20 = New-EntryEnvironment -Name 'profilematch'
        Set-Scenario -Environment $e20 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText) }
        $profileRoot = New-ProfileRoot -Environment $e20
        $run = Invoke-Entry -Environment $e20 -OrderPath (New-OrderFile -Environment $e20) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e20)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        $calls20 = Get-Call -Environment $e20
        Assert-True ($calls20.Count -ge 1) '一致時應啟動 codex'
    }
    Test-Case 'E2E-PROFILE-DRIFT 檔位設定檔與 repo 產生檔不一致：結束碼 2、不啟動 codex、不改檔、訊息含修正命令' {
        $e21 = New-EntryEnvironment -Name 'profiledrift'
        Set-Scenario -Environment $e21 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText) }
        $profileRoot = New-ProfileRoot -Environment $e21
        $driftPath = Join-Path $e21.HomeA 'review.config.toml'
        Write-TestUtf8 -Path $driftPath -Text "model = `"hand-edited`"`n"
        $before = Get-FileHash -LiteralPath $driftPath
        $beforeGenerated = Get-FileHash -LiteralPath (Join-Path (Get-CodexProfileGeneratedDirectory -RepoRoot $profileRoot) 'review.config.toml')
        $run = Invoke-Entry -Environment $e21 -OrderPath (New-OrderFile -Environment $e21) -ProfileSourceRoot $profileRoot
        Assert-Equal 2 $run.ExitCode
        Assert-Equal 'stopped' $run.Document.status
        Assert-Equal 'CodexProfileDrift' $run.Document.error.code
        Assert-True ($run.Document.error.message.Contains($driftPath)) '訊息應列出不一致的檔案路徑'
        Assert-True ($run.Document.error.message.Contains('ProfileFileDrift')) '訊息應含問題代碼'
        Assert-True ($run.Document.error.message.Contains('New-Item -ItemType SymbolicLink')) '訊息應含修正命令'
        Assert-True ($run.Document.error.message.Contains((Join-Path (Get-CodexProfileGeneratedDirectory -RepoRoot $profileRoot) 'review.config.toml'))) '修正命令的連結目標應指向比對基準 repo 的產生檔'
        $commandLines = @($run.Document.error.message -split "`r?`n" | Where-Object { $_ -match '^(New-Item|Remove-Item|Move-Item) ' })
        Assert-True ($commandLines.Count -ge 2) '每個命令應獨立成行'
        foreach ($commandLine in $commandLines) { Assert-True ($commandLine -cnotmatch '[一-鿿]') ('命令行不得混說明：' + $commandLine) }
        $calls21 = Get-Call -Environment $e21
        Assert-Equal 0 $calls21.Count '不一致時不得啟動 codex'
        Assert-Equal $before.Hash (Get-FileHash -LiteralPath $driftPath).Hash '不得改動帳號目錄的檔案'
        Assert-Equal $beforeGenerated.Hash (Get-FileHash -LiteralPath (Join-Path (Get-CodexProfileGeneratedDirectory -RepoRoot $profileRoot) 'review.config.toml')).Hash '不得改動 repo 產生檔'
    }
    Test-Case 'E2E-PROFILE-SCOPE-UNUSED 只檢查實際要使用的帳號：第一個帳號一致、未使用的第二個帳號不一致時照常成功' {
        $e22 = New-EntryEnvironment -Name 'profilescope1'
        Set-Scenario -Environment $e22 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText) }
        $profileRoot = New-ProfileRoot -Environment $e22
        Write-TestUtf8 -Path (Join-Path $e22.HomeB 'review.config.toml') -Text "model = `"hand-edited`"`n"
        $run = Invoke-Entry -Environment $e22 -OrderPath (New-OrderFile -Environment $e22) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e22)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        Assert-Equal @('acct-a') @($run.Document.attempts | ForEach-Object { $_.account })
    }
    Test-Case 'E2E-PROFILE-SCOPE-FAILOVER 換帳號後對新的候選帳號在使用前再比對：第一個被拒、第二個不一致時結束碼 2，不啟動第二個帳號' {
        $e23 = New-EntryEnvironment -Name 'profilescope2'
        Set-Scenario -Environment $e23 -Account 'acct-a' -Scenario @{ events = $usageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e23 -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $profileRoot = New-ProfileRoot -Environment $e23
        $driftPath = Join-Path $e23.HomeB 'review.config.toml'
        Write-TestUtf8 -Path $driftPath -Text "model = `"hand-edited`"`n"
        $run = Invoke-Entry -Environment $e23 -OrderPath (New-OrderFile -Environment $e23) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e23)
        Assert-Equal 2 $run.ExitCode
        Assert-Equal 'CodexProfileDrift' $run.Document.error.code
        Assert-True ($run.Document.error.message.Contains($driftPath)) '訊息應列出第二個帳號的檔案'
        Assert-Equal @('acct-a') @($run.Document.attempts | ForEach-Object { $_.account })
        $calls23 = Get-Call -Environment $e23
        Assert-Equal 0 @($calls23 | Where-Object { $_.subcommand -ceq 'exec' -and $_.account -ceq 'acct-b' }).Count '不得啟動第二個帳號'
    }
    Test-Case 'E2E-PROFILE-MAIN-ROOT 未指定 -ProfileSourceRoot 時以 machine.json 所在的主 checkout 為比對基準，修正命令的連結目標指向主 checkout' {
        $e24 = New-EntryEnvironment -Name 'profilemain'
        Set-Scenario -Environment $e24 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $mainRoot = $e24.Repo.Root
        $null = New-Item -ItemType Directory -Path (Join-Path $mainRoot 'scripts\dispatch') -Force
        Copy-Item -LiteralPath (Join-Path $scriptsRoot 'dispatch\executor-registry.json') -Destination (Join-Path $mainRoot 'scripts\dispatch\executor-registry.json')
        $null = Sync-CodexProfileGeneratedFile -RegistryPath (Get-CodexProfileRegistryPath -RepoRoot $mainRoot) -OutputDirectory (Get-CodexProfileGeneratedDirectory -RepoRoot $mainRoot)
        Write-TestUtf8 -Path (Join-Path $e24.HomeA 'review.config.toml') -Text "model = `"hand-edited`"`n"
        $run = Invoke-Entry -Environment $e24 -OrderPath (New-OrderFile -Environment $e24) -CheckProfile
        Assert-Equal 2 $run.ExitCode
        Assert-Equal 'CodexProfileDrift' $run.Document.error.code
        Assert-True ($run.Document.error.message.Contains((Join-Path $mainRoot 'scripts\codex-profiles\review.config.toml'))) '連結目標應指向主 checkout 的產生檔'
        Assert-True (-not $run.Document.error.message.Contains((Join-Path $repoRoot 'scripts\codex-profiles'))) '不得指向入口所在 repo 的產生檔'
    }
    Test-Case 'E2E-PROFILE-ALL-MISSING 所有已登入帳號的檔位檔都缺失：回報 CodexProfileDrift（結束碼 2）與修正命令，不是 CodexAccountsAllUnavailable，不啟動 codex' {
        $e25 = New-EntryEnvironment -Name 'profileallmissing'
        $profileRoot = New-ProfileRoot -Environment $e25
        foreach ($homePath in @($e25.HomeA, $e25.HomeB)) { Remove-Item -LiteralPath (Join-Path $homePath 'review.config.toml') -Force }
        $run = Invoke-Entry -Environment $e25 -OrderPath (New-OrderFile -Environment $e25) -ProfileSourceRoot $profileRoot
        Assert-Equal 2 $run.ExitCode
        Assert-Equal 'CodexProfileDrift' $run.Document.error.code
        Assert-True ($run.Document.error.code -cne 'CodexAccountsAllUnavailable') '不得回報帳號全數不可用'
        Assert-True ($run.Document.error.message.Contains('ProfileFileMissing')) '訊息應含代碼'
        Assert-True ($run.Document.error.message.Contains((Join-Path $e25.HomeA 'review.config.toml')) -and $run.Document.error.message.Contains((Join-Path $e25.HomeB 'review.config.toml'))) '應列出每個缺檔的帳號'
        $commandLines = @($run.Document.error.message -split "`r?`n" | Where-Object { $_ -match '^New-Item -ItemType SymbolicLink ' })
        Assert-True ($commandLines.Count -ge 2) '每個帳號各有可貼上的建立連結命令'
        $calls25 = Get-Call -Environment $e25
        Assert-Equal 0 $calls25.Count '不得啟動 codex'
    }
    Test-Case 'E2E-PROFILE-REGULAR-FILE 帳號目錄的檔位檔是內容相同的一般檔案：判不一致（ProfileFileNotLink），結束碼 2，不啟動 codex' {
        $e26 = New-EntryEnvironment -Name 'profileregular'
        Set-Scenario -Environment $e26 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText) }
        $profileRoot = New-ProfileRoot -Environment $e26
        $run = Invoke-Entry -Environment $e26 -OrderPath (New-OrderFile -Environment $e26) -ProfileSourceRoot $profileRoot
        Assert-Equal 2 $run.ExitCode
        Assert-Equal 'CodexProfileDrift' $run.Document.error.code
        Assert-True ($run.Document.error.message.Contains('ProfileFileNotLink')) '訊息應含代碼'
        $calls26 = Get-Call -Environment $e26
        Assert-Equal 0 $calls26.Count '不得啟動 codex'
    }
    Test-Case 'E2E-PROFILE-TREE-NOT-LANDED 入口所在工作樹的登錄表設定尚未落地到主 checkout：結束碼 2，訊息說明尚未落地，不啟動 codex' {
        $e27 = New-EntryEnvironment -Name 'profiletree'
        Set-Scenario -Environment $e27 -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText) }
        # 主 checkout（假）的登錄表與產生檔是另一組設定，帳號檔位檔與它一致；入口所在 repo（本 repo）的登錄表則是現行設定。
        $profileRoot = New-ProfileRoot -Environment $e27 -Mutate { param($r) @($r.executors | Where-Object { $_.platform -ceq 'codex' -and $_.profile -ceq 'review' })[0].profileSettings.model = 'm-main-checkout-only' }
        $run = Invoke-Entry -Environment $e27 -OrderPath (New-OrderFile -Environment $e27) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e27)
        Assert-Equal 2 $run.ExitCode
        Assert-Equal 'CodexProfileDrift' $run.Document.error.code
        Assert-True ($run.Document.error.message.Contains('TreeRegistryNotLanded')) '訊息應含代碼'
        Assert-True ($run.Document.error.message.Contains('尚未落地')) '訊息應說明工作樹的登錄表尚未落地'
        $calls27 = Get-Call -Environment $e27
        Assert-Equal 0 $calls27.Count '不得啟動 codex'
    }
    # ---------- 備援 model 與全部帳號不可用時的下一位執行者 ----------
    # 入口會比對所在工作樹的登錄表與 -ProfileSourceRoot 的產生檔，因此假 repo 沿用出貨登錄表的備援清單，不另行改寫；
    # 執行者 id、顯示名稱、主要與備援 model 都由登錄表讀出，不寫死出貨登錄表的值。review 檔位沒有備援 model 時相關案例略過。
    function Get-ReviewExecutorNode {
        param([string]$ProfileRoot)
        $registryObject = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Get-CodexProfileRegistryPath -RepoRoot $ProfileRoot))) -Depth 30
        return @($registryObject.executors | Where-Object { $_.platform -ceq 'codex' -and $_.profile -ceq 'review' })[0]
    }
    Test-Case 'E2E-FALLBACK-MODEL 帳號不支援主要 model 時同帳號改用備援 model：第二次嘗試帶 -c model=，紀錄與結果註明實際 model' {
        $e30 = New-EntryEnvironment -Name 'fallbackmodel'
        $profileRoot = New-ProfileRoot -Environment $e30
        $reviewNode = Get-ReviewExecutorNode -ProfileRoot $profileRoot
        $primary = [string]$reviewNode.profileSettings.model
        $fallbacks = @($reviewNode.profileSettings.PSObject.Properties['fallbackModels'] | ForEach-Object { $_.Value })
        if ($fallbacks.Count -eq 0) { Write-Output 'SKIP E2E-FALLBACK-MODEL 出貨登錄表的 review 檔位沒有備援 model'; return }
        $fb = [string]$fallbacks[0]
        Set-Scenario -Environment $e30 -Account 'acct-a' -Scenario @{ events = $modelEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e30 -Account ('acct-a@' + $fb) -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e30 -OrderPath (New-OrderFile -Environment $e30) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e30)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        $attempts = @($run.Document.attempts)
        Assert-Equal @('acct-a', 'acct-a') @($attempts | ForEach-Object { $_.account })
        Assert-Equal @($primary, $fb) @($attempts | ForEach-Object { $_.model })
        Assert-Equal @('rejected', 'success') @($attempts | ForEach-Object { $_.result })
        Assert-Equal 'model-not-supported' $attempts[0].rejection_kind
        Assert-Equal $fb $run.Document.final.model
        Assert-Equal 'fallback' $run.Document.final.model_source
        Assert-True ($null -eq $run.Document.fallback) '成功時 fallback 為 null'
        $records = @($attempts | ForEach-Object { Get-Record -Path $_.record_path })
        Assert-Equal @('primary', 'fallback') @($records | ForEach-Object { $_.model_source })
        Assert-Equal $fb $records[1].model
        $execCalls = @((Get-Call -Environment $e30) | Where-Object { $_.subcommand -eq 'exec' })
        Assert-Equal 2 $execCalls.Count
        Assert-Equal 0 (@($execCalls[0].args | Where-Object { $_ -match '^model=' }).Count) '主要 model 的嘗試不應帶 model 覆寫'
        Assert-Equal 1 (@($execCalls[1].args | Where-Object { $_ -match ('^model="?' + [regex]::Escape($fb) + '"?$') }).Count) '備援 model 的嘗試應帶 -c model=<備援 model>'
        $stdin = Get-Content -LiteralPath (Join-Path $e30.Scenarios 'stdin-acct-a.txt') -Raw
        Assert-True ($stdin.Contains('審查者: ' + [string]$reviewNode.display + '；model: ' + $fb + '（備援）')) ('prompt 未註明實際 model：' + $stdin)
        $inventoryLineIndex = $stdin.IndexOf('工作樹盤點檔: ' + (Join-Path $records[1].output_dir 'worktree-inventory.md'))
        Assert-True ($stdin.IndexOf('報告檔: ') -ge 0 -and $stdin.IndexOf('報告檔: ') -lt $inventoryLineIndex -and $inventoryLineIndex -lt $stdin.IndexOf('審查者: ')) '盤點檔行應在報告檔行之後、審查者行之前'
        $health = Get-Content -LiteralPath $e30.Health -Raw | ConvertFrom-Json
        Assert-Equal @($primary) @($health.entries | ForEach-Object { $_.model }) '健康狀態檔應只記錄被拒絕的主要 model'
        # 第二次發動：主要 model 已記為不支援，直接以備援 model 嘗試，不再試主要 model。
        $callsBefore = (Get-Call -Environment $e30).Count
        $second = Invoke-Entry -Environment $e30 -OrderPath (New-OrderFile -Environment $e30 -FileName 'order2.md') -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e30)
        Assert-Equal 0 $second.ExitCode
        Assert-Equal @($fb) @($second.Document.attempts | ForEach-Object { $_.model })
        Assert-Equal 1 (@((Get-Call -Environment $e30) | Select-Object -Skip $callsBefore | Where-Object { $_.subcommand -eq 'exec' }).Count)
    }
    Test-Case 'E2E-FALLBACK-MODEL-CHAIN 備援 model 也被拒時依序試下一個備援 model，都被拒才換下一個帳號' {
        $e31 = New-EntryEnvironment -Name 'fallbackchain'
        $profileRoot = New-ProfileRoot -Environment $e31
        $reviewNode = Get-ReviewExecutorNode -ProfileRoot $profileRoot
        $fallbacks = @($reviewNode.profileSettings.PSObject.Properties['fallbackModels'] | ForEach-Object { $_.Value })
        if ($fallbacks.Count -eq 0) { Write-Output 'SKIP E2E-FALLBACK-MODEL-CHAIN 出貨登錄表的 review 檔位沒有備援 model'; return }
        Set-Scenario -Environment $e31 -Account 'acct-a' -Scenario @{ events = $modelEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e31 -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e31 -OrderPath (New-OrderFile -Environment $e31) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e31)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        $attempts = @($run.Document.attempts)
        Assert-Equal (@(@('acct-a') * (1 + $fallbacks.Count)) + @('acct-b')) @($attempts | ForEach-Object { $_.account })
        Assert-Equal (@([string]$reviewNode.profileSettings.model) + @($fallbacks | ForEach-Object { [string]$_ })) @($attempts | Where-Object { $_.account -eq 'acct-a' } | ForEach-Object { $_.model })
        Assert-Equal 'primary' $run.Document.final.model_source
        Assert-Equal (1 + $fallbacks.Count) (@((Get-Content -LiteralPath $e31.Health -Raw | ConvertFrom-Json).entries).Count) '每個被拒的 model 各有一筆紀錄'
    }
    Test-Case 'E2E-FALLBACK-MODEL-USAGE-LIMIT 額度用完不是 model 問題：不在同帳號改試備援 model，直接換下一個帳號' {
        $e32 = New-EntryEnvironment -Name 'fallbackusage'
        $profileRoot = New-ProfileRoot -Environment $e32
        Set-Scenario -Environment $e32 -Account 'acct-a' -Scenario @{ events = $usageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e32 -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e32 -OrderPath (New-OrderFile -Environment $e32) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e32)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        Assert-Equal @('acct-a', 'acct-b') @($run.Document.attempts | ForEach-Object { $_.account })
        Assert-Equal 'primary' $run.Document.final.model_source
    }
    Test-Case 'E2E-NEXT-EXECUTOR-EXHAUSTED 候選帳號都被拒：結束碼 4，fallback 帶選派入口選出的下一位執行者，狀態檔記下兩個帳號的 usage-limit' {
        $e33 = New-EntryEnvironment -Name 'nextexhausted'
        $profileRoot = New-ProfileRoot -Environment $e33
        $reviewId = [string](Get-ReviewExecutorNode -ProfileRoot $profileRoot).id
        Set-Scenario -Environment $e33 -Account 'acct-a' -Scenario @{ events = $usageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e33 -Account 'acct-b' -Scenario @{ events = $usageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        $run = Invoke-Entry -Environment $e33 -OrderPath (New-OrderFile -Environment $e33) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e33)
        Assert-Success $run
        Assert-Equal 4 $run.ExitCode
        Assert-Equal 'CodexAccountsExhausted' $run.Document.error.code
        Assert-Equal $reviewId $run.Document.fallback.unavailable_executor
        $selection = $run.Document.fallback.selection
        Assert-Equal 'selected' $selection.status
        Assert-Equal 'antigravity' $selection.executor.platform
        Assert-True ($selection.executor.id -cne $reviewId) '下一位不應是被拒絕的執行者'
        Assert-Equal @($reviewId) @($selection.labels.offline)
        Assert-Equal @('external-review') @($selection.labels.tags) 'review 以 external-review 標籤重新選派'
        Assert-Equal 0 @($selection.unmetPreferences).Count
        Assert-True ($selection.dispatchLine.Contains($selection.executor.display)) $selection.dispatchLine
        # 額度用完會留下帳號層級的 usage-limit 記錄，記錄有效期間內選派入口與派工入口都會略過這兩個帳號。
        $healthEntries = @((Get-Content -LiteralPath $e33.Health -Raw | ConvertFrom-Json).entries)
        Assert-Equal @('acct-a', 'acct-b') @($healthEntries | ForEach-Object { $_.account_name } | Sort-Object)
        Assert-Equal @('usage-limit', 'usage-limit') @($healthEntries | ForEach-Object { $_.reason_code })
    }
    $progressUsageLimitEvents = @([ordered]@{ type = 'thread.started'; thread_id = 'fx' }, [ordered]@{ type = 'turn.started' },
        [ordered]@{ type = 'item.completed'; item = [ordered]@{ type = 'agent_message'; text = 'partial' } }, [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = 'You hit your usage limit.' } })
    Test-Case 'E2E-NEXT-EXECUTOR-PROGRESS-HEALTH 已有進度後額度用完、其餘帳號都被健康紀錄排除：結束碼 4、CodexAccountsExhausted，fallback 帶下一位執行者' {
        $e35 = New-EntryEnvironment -Name 'nextprogresshealth'
        $profileRoot = New-ProfileRoot -Environment $e35
        $reviewId = [string](Get-ReviewExecutorNode -ProfileRoot $profileRoot).id
        # 健康紀錄不帶 model 時對該帳號的每個 model 都相符，acct-b 的主要與備援 model 都被略過。
        $now = [DateTimeOffset]::UtcNow
        $healthDocument = [ordered]@{ schema = 'ai-agents.codex-account-health.v1'; entries = @([ordered]@{
                    account_name = 'acct-b'; codex_home = $e35.HomeB; profile = 'review'; reason_code = 'model-not-supported'
                    recorded_at_utc = $now.AddHours(-1).ToString('o'); expires_at_utc = $now.AddHours(23).ToString('o')
                }) }
        Write-TestUtf8 -Path $e35.Health -Text (ConvertTo-Json -InputObject $healthDocument -Depth 6)
        Set-Scenario -Environment $e35 -Account 'acct-a' -Scenario @{ events = $progressUsageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e35 -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e35 -OrderPath (New-OrderFile -Environment $e35) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e35)
        Assert-Success $run
        Assert-Equal 4 $run.ExitCode
        Assert-Equal 'CodexAccountsExhausted' $run.Document.error.code
        Assert-Equal @('acct-a') @($run.Document.attempts | ForEach-Object { $_.account })
        Assert-Equal $reviewId $run.Document.fallback.unavailable_executor
        Assert-Equal 'selected' $run.Document.fallback.selection.status
        Assert-Equal 'antigravity' $run.Document.fallback.selection.executor.platform
        Assert-Equal @('external-review') @($run.Document.fallback.selection.labels.tags)
    }
    Test-Case 'E2E-NEXT-EXECUTOR-PROGRESS-EXHAUSTED 兩個帳號都在已有進度後額度用完：兩次嘗試、結束碼 4，fallback 帶下一位執行者' {
        $e36 = New-EntryEnvironment -Name 'nextprogressboth'
        $profileRoot = New-ProfileRoot -Environment $e36
        Set-Scenario -Environment $e36 -Account 'acct-a' -Scenario @{ events = $progressUsageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e36 -Account 'acct-b' -Scenario @{ events = $progressUsageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        $run = Invoke-Entry -Environment $e36 -OrderPath (New-OrderFile -Environment $e36) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e36)
        Assert-Success $run
        Assert-Equal 4 $run.ExitCode
        Assert-Equal 'CodexAccountsExhausted' $run.Document.error.code
        Assert-Equal @('acct-a', 'acct-b') @($run.Document.attempts | ForEach-Object { $_.account })
        Assert-Equal 'selected' $run.Document.fallback.selection.status
        Assert-Equal @('external-review') @($run.Document.fallback.selection.labels.tags)
        Assert-Equal 2 ((Get-LedgerDataRow -Path (Join-Path $e36.ReportRoot 'cost-ledger.md')).Count)
    }
    Test-Case 'E2E-NEXT-EXECUTOR-ALL-UNAVAILABLE 全部帳號未登入：結束碼 4、CodexAccountsAllUnavailable，fallback 同樣帶下一位執行者' {
        $e34 = New-EntryEnvironment -Name 'nextunavailable'
        $profileRoot = New-ProfileRoot -Environment $e34
        Remove-Item -LiteralPath (Join-Path $e34.HomeA 'auth.json'), (Join-Path $e34.HomeB 'auth.json') -Force
        $run = Invoke-Entry -Environment $e34 -OrderPath (New-OrderFile -Environment $e34) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e34)
        Assert-Success $run
        Assert-Equal 4 $run.ExitCode
        Assert-Equal 'CodexAccountsAllUnavailable' $run.Document.error.code
        Assert-Equal 'selected' $run.Document.fallback.selection.status
        Assert-Equal 'antigravity' $run.Document.fallback.selection.executor.platform
        Assert-Equal @('external-review') @($run.Document.fallback.selection.labels.tags)
        Assert-Equal 0 ((Get-Call -Environment $e34).Count)
    }
    Test-Case 'E2E-NEXT-EXECUTOR-OMITTED 外部審查沒有下一位可用的外部審查者（Antigravity 有效的 usage-limit 記錄）：fallback 為 omitted，不選 Claude 執行者補審' {
        $e37 = New-EntryEnvironment -Name 'nextomitted'
        $profileRoot = New-ProfileRoot -Environment $e37
        $reviewId = [string](Get-ReviewExecutorNode -ProfileRoot $profileRoot).id
        $now37 = [DateTimeOffset]::UtcNow
        $agyHealth = [ordered]@{ schema = 'ai-agents.agy-health.v1'; entries = @([ordered]@{
                    executor_id = 'agy-review'; model = 'gemini-4-neon'; reason_code = 'usage-limit'
                    recorded_at_utc = $now37.AddHours(-1).ToString('o'); expires_at_utc = $now37.AddHours(23).ToString('o')
                }) }
        Write-TestUtf8 -Path (Join-Path (Split-Path -Parent $e37.Health) 'agy-health.json') -Text (ConvertTo-Json -InputObject $agyHealth -Depth 6)
        Set-Scenario -Environment $e37 -Account 'acct-a' -Scenario @{ events = $usageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e37 -Account 'acct-b' -Scenario @{ events = $usageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        $run = Invoke-Entry -Environment $e37 -OrderPath (New-OrderFile -Environment $e37) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e37)
        Assert-Success $run
        Assert-Equal 4 $run.ExitCode
        Assert-Equal $reviewId $run.Document.fallback.unavailable_executor
        $selection = $run.Document.fallback.selection
        Assert-Equal 'omitted' $selection.status
        Assert-True ($null -eq $selection.executor) 'omitted 時不應選出任何執行者（含 Claude 執行者）'
        Assert-Equal @('external-review') @($selection.labels.tags)
        Assert-True ($selection.dispatchLine.StartsWith('[派工] 不執行')) $selection.dispatchLine
        Assert-Equal 'agy-health' @($selection.skipped | Where-Object { $_.id -ceq 'agy-review' })[0].reason
    }
    # ---------- usage-limit 記錄與略過 ----------
    $healthFixedNow = '2026-12-04T00:00:00Z'
    function Get-HealthEntry {
        param($Environment)
        return , @((Get-Content -LiteralPath $Environment.Health -Raw | ConvertFrom-Json).entries)
    }
    function Write-UsageLimitHealth {
        param($Environment, [string]$Recorded, [string]$Expires)
        $entries = foreach ($account in @(@{ name = 'acct-a'; home = $Environment.HomeA }, @{ name = 'acct-b'; home = $Environment.HomeB })) {
            [ordered]@{ account_name = $account.name; codex_home = [IO.Path]::GetFullPath($account.home); profile = 'review'; model = 'model-x'; reason_code = 'usage-limit'; recorded_at_utc = $Recorded; expires_at_utc = $Expires; expires_basis = 'default'; evidence = [ordered]@{ fixture = 'e2e' } }
        }
        Write-TestUtf8 -Path $Environment.Health -Text (ConvertTo-Json -InputObject ([ordered]@{ schema = 'ai-agents.codex-account-health.v1'; entries = @($entries) }) -Depth 6)
    }
    Test-Case 'E2E-USAGE-LIMIT-RECORD usage limit（訊息沒有重設時間）零進度被拒後狀態檔記下該帳號：效期 1 小時、expires_basis 為 default，evidence 含派遣與事件流位置，改派成功的帳號沒有記錄' {
        $e = New-EntryEnvironment -Name 'ulrecord'
        Set-Scenario -Environment $e -Account 'acct-a' -Scenario @{ events = $usageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $e -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e -OrderPath (New-OrderFile -Environment $e) -NowUtc $healthFixedNow
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        $entries = Get-HealthEntry -Environment $e
        Assert-Equal 1 $entries.Count
        $saved = $entries[0]
        Assert-Equal 'acct-a' $saved.account_name
        Assert-Equal 'usage-limit' $saved.reason_code
        Assert-Equal 'default' $saved.expires_basis
        Assert-Equal 'review' $saved.profile
        Assert-True (([DateTimeOffset]$saved.expires_at_utc - [DateTimeOffset]$saved.recorded_at_utc).TotalMinutes -eq 60) '效期應為 1 小時'
        Assert-True ([DateTimeOffset]$saved.recorded_at_utc -eq [DateTimeOffset]::Parse($healthFixedNow, [Globalization.CultureInfo]::InvariantCulture)) '記錄時間應為指定的現在時間'
        Assert-Equal 'review-p1' $saved.evidence.dispatch_slug
        Assert-Equal @($run.Document.attempts)[0].run_key $saved.evidence.run_key
        Assert-True (Test-Path -LiteralPath $saved.evidence.event_stream_path) 'evidence.event_stream_path 應指向事件流'
        Assert-Equal 0 ([int]$saved.evidence.item_event_count)
        Assert-True ($null -eq $saved.evidence.limit_reset_raw) '訊息沒有重設時間'
    }
    Test-Case 'E2E-USAGE-LIMIT-RESET 訊息帶未來的重設時間時採用並記為 server-reset，重設時間已過時為預設 1 小時' {
        $future = New-EntryEnvironment -Name 'ulresetfuture'
        $futureEvents = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = 'You hit your usage limit. try again at Dec 5th, 2026 9:00 AM.' } })
        Set-Scenario -Environment $future -Account 'acct-a' -Scenario @{ events = $futureEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $future -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $null = Invoke-Entry -Environment $future -OrderPath (New-OrderFile -Environment $future) -NowUtc $healthFixedNow
        $savedFuture = (Get-HealthEntry -Environment $future)[0]
        Assert-Equal 'server-reset' $savedFuture.expires_basis
        Assert-True ([DateTimeOffset]$savedFuture.expires_at_utc -eq ([DateTime]::new(2026, 12, 5, 9, 0, 0, [DateTimeKind]::Local)).ToUniversalTime()) ('expires_at_utc 為 ' + $savedFuture.expires_at_utc)
        Assert-Equal 'Dec 5th, 2026 9:00 AM' $savedFuture.evidence.limit_reset_raw
        $past = New-EntryEnvironment -Name 'ulresetpast'
        $pastEvents = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = 'You hit your usage limit. try again at Nov 22nd, 2026 5:21 PM.' } })
        Set-Scenario -Environment $past -Account 'acct-a' -Scenario @{ events = $pastEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $past -Account 'acct-b' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $null = Invoke-Entry -Environment $past -OrderPath (New-OrderFile -Environment $past) -NowUtc $healthFixedNow
        $savedPast = (Get-HealthEntry -Environment $past)[0]
        Assert-Equal 'default' $savedPast.expires_basis
        Assert-True (([DateTimeOffset]$savedPast.expires_at_utc - [DateTimeOffset]$savedPast.recorded_at_utc).TotalMinutes -eq 60) '重設時間已過時效期應為 1 小時'
    }
    Test-Case 'E2E-ALL-SKIPPED-NO-EXEC 兩個帳號都有有效 usage-limit 記錄：結束碼 4、CodexAccountsAllUnavailable，不啟動 Codex（沒有 sandbox 與 exec 呼叫），fallback 帶下一位執行者並讀到同一份健康狀態檔' {
        $e = New-EntryEnvironment -Name 'ulallskipped'
        $profileRoot = New-ProfileRoot -Environment $e
        $reviewId = [string](Get-ReviewExecutorNode -ProfileRoot $profileRoot).id
        Write-UsageLimitHealth -Environment $e -Recorded '2026-12-04T00:00:00Z' -Expires '2026-12-04T02:00:00Z'
        Set-Scenario -Environment $e -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $e -OrderPath (New-OrderFile -Environment $e) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $e) -NowUtc '2026-12-04T00:30:00Z'
        Assert-Success $run
        Assert-Equal 4 $run.ExitCode
        Assert-Equal 'CodexAccountsAllUnavailable' $run.Document.error.code
        Assert-True ($run.Document.error.message.Contains('UsageLimitRecorded')) $run.Document.error.message
        Assert-Equal 0 @((Get-Call -Environment $e)).Count '不應有任何 sandbox 或 exec 呼叫'
        Assert-Equal 0 @($run.Document.attempts).Count
        Assert-Equal $reviewId $run.Document.fallback.unavailable_executor
        $selection = $run.Document.fallback.selection
        Assert-Equal 'selected' $selection.status
        Assert-Equal 'antigravity' $selection.executor.platform
        Assert-Equal @('external-review') @($selection.labels.tags)
        Assert-True ($selection.labels.health.path -ieq $e.Health) ('fallback 讀到的狀態檔為 ' + $selection.labels.health.path)
        Assert-Equal 'ok' $selection.labels.health.state
    }
    Test-Case 'E2E-RECOVER-AFTER-EXPIRY 記錄有效期間內全部略過；到期時間剛好等於現在時恢復使用，成功後移除該帳號的 usage-limit 記錄' {
        $e = New-EntryEnvironment -Name 'ulrecover'
        Write-UsageLimitHealth -Environment $e -Recorded '2026-12-04T00:00:00Z' -Expires '2026-12-04T01:00:00Z'
        Set-Scenario -Environment $e -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $blocked = Invoke-Entry -Environment $e -OrderPath (New-OrderFile -Environment $e) -NowUtc '2026-12-04T00:59:59Z'
        Assert-Success $blocked
        Assert-Equal 4 $blocked.ExitCode
        Assert-Equal 'CodexAccountsAllUnavailable' $blocked.Document.error.code
        Assert-Equal 0 @((Get-Call -Environment $e)).Count '有效期間內不應呼叫 codex'
        $recovered = Invoke-Entry -Environment $e -OrderPath (New-OrderFile -Environment $e -FileName 'order2.md') -NowUtc '2026-12-04T01:00:00Z'
        Assert-Success $recovered
        Assert-Equal 0 $recovered.ExitCode
        Assert-Equal @('acct-a') @($recovered.Document.attempts | ForEach-Object { $_.account })
        Assert-Equal 'success' $recovered.Document.status
        # 到期的記錄不再被讀到：成功後只清除同帳號的有效 usage-limit 項目，狀態檔不會因執行而變得更糟。
        Assert-True (@((Get-Call -Environment $e) | Where-Object { $_.subcommand -ceq 'exec' }).Count -eq 1) '恢復後應有一次 exec'
    }
    Test-Case 'E2E-DISPATCH-CHANGED 派遣檔在執行中被改寫：原本成功的嘗試改為 failed、dispatch-changed，報告保留，帳號健康記錄仍依原本的成功清除' {
        $e = New-EntryEnvironment -Name 'dispatchchanged'
        $order = New-OrderFile -Environment $e
        # 執行中才出現的 usage-limit 記錄（模擬另一個派工寫入），成功時應被清除。
        Write-UsageLimitHealth -Environment $e -Recorded '2026-01-01T00:00:00Z' -Expires '2099-01-01T00:00:00Z'
        $healthText = [IO.File]::ReadAllText($e.Health)
        [IO.File]::Delete($e.Health)
        $stray = @{}
        $stray[[IO.Path]::GetRelativePath($e.Exec, $e.Health)] = $healthText
        Set-Scenario -Environment $e -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText); modify_target = $order; stray_files = $stray }
        $run = Invoke-Entry -Environment $e -OrderPath $order
        Assert-Success $run
        Assert-Equal 1 $run.ExitCode
        Assert-Equal 'failed' $run.Document.status
        Assert-Equal $true $run.Document.final.dispatch_changed
        Assert-Equal $true @($run.Document.attempts)[0].dispatch_changed
        Assert-Equal 'failed' @($run.Document.attempts)[0].result
        Assert-Equal 1 @($run.Document.attempts).Count '不換帳號'
        Assert-True ($null -eq $run.Document.final.review_report_check) '改判後不做審查報告檢查'
        Assert-True (Test-Path -LiteralPath $run.Document.final.report_path) '報告應保留'
        $record = Get-Record -Path $run.Document.final.record_path
        Assert-Equal 'failed' $record.result
        Assert-Equal 'dispatch-changed' $record.failure_reason
        Assert-True ($record.dispatch_file.sha256_end -cne $record.dispatch_file.sha256) 'sha256_end 應不同'
        Assert-Equal (Get-RunSha256File -Path $order) $record.dispatch_file.sha256_end
        Assert-True $run.Stderr.Contains('派遣檔在執行中被修改') ('stderr 應有診斷行：' + $run.Stderr)
        Assert-Equal @('acct-b') @(Get-HealthEntry -Environment $e | ForEach-Object { $_.account_name }) 'acct-a 的記錄應已清除'
        $rows = Get-LedgerDataRow -Path (Join-Path $e.ReportRoot 'cost-ledger.md')
        Assert-True ((Split-LedgerRow -Row $rows[0])[13].Contains('result=failed')) '成本列應記改判後的結果'
    }
    Test-Case 'E2E-DISPATCH-DELETED 派遣檔在執行中被刪除：入口照常寫完紀錄，sha256_end 為 null、dispatch-changed' {
        $e = New-EntryEnvironment -Name 'dispatchdeleted'
        $order = New-OrderFile -Environment $e
        Set-Scenario -Environment $e -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText); delete_target = $order }
        $run = Invoke-Entry -Environment $e -OrderPath $order
        Assert-Success $run
        Assert-Equal 1 $run.ExitCode
        Assert-True (-not (Test-Path -LiteralPath $order)) '前提：派遣檔已刪除'
        Assert-Equal $true $run.Document.final.dispatch_changed
        $record = Get-Record -Path $run.Document.final.record_path
        Assert-True ($null -ne $record.ended_utc) 'ended_utc'
        Assert-True ($null -eq $record.dispatch_file.sha256_end) 'sha256_end 應為 null'
        Assert-Equal 'failed' $record.result
        Assert-Equal 'dispatch-changed' $record.failure_reason
        Assert-True (Test-Path -LiteralPath $run.Document.final.report_path) '報告應保留'
    }
    Test-Case 'E2E-DISPATCH-CHANGED-KEEPS-FAILURE 派遣檔被改但原本就失敗（nonzero-exit）：維持原判定，只記 dispatch_changed' {
        $e = New-EntryEnvironment -Name 'dispatchkeep'
        $order = New-OrderFile -Environment $e
        Set-Scenario -Environment $e -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 3; last_message = 'ok'; report = (New-ReviewReportText); modify_target = $order }
        $run = Invoke-Entry -Environment $e -OrderPath $order
        Assert-Success $run
        Assert-Equal $true $run.Document.final.dispatch_changed
        Assert-Equal 'nonzero-exit' (Get-Record -Path $run.Document.final.record_path).failure_reason
    }
    Test-Case 'E2E-NOW-INVALID -NowUtc 無法解析：結束碼 2、RunNowUtcInvalid，沒有任何呼叫' {
        $e = New-EntryEnvironment -Name 'ulnowinvalid'
        $run = Invoke-Entry -Environment $e -OrderPath (New-OrderFile -Environment $e) -NowUtc 'not-a-time'
        Assert-Success $run
        Assert-Equal 2 $run.ExitCode
        Assert-Equal 'RunNowUtcInvalid' $run.Document.error.code
        Assert-Equal 0 @((Get-Call -Environment $e)).Count
    }
    Test-Case 'E2E-NOW-BLANK 顯式提供空白或空字串的 -NowUtc 視為無法解析：結束碼 2、RunNowUtcInvalid，不啟動 Codex、不寫健康狀態檔（入口腳本與直接呼叫 Invoke-CodexRunMain 都一樣）；省略時照常派工' {
        foreach ($blank in @(' ', '')) {
            $e = New-EntryEnvironment -Name ('ulnowblank' + $blank.Length)
            Set-Scenario -Environment $e -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
            $viaEntry = Invoke-Entry -Environment $e -OrderPath (New-OrderFile -Environment $e) -NowUtc $blank
            Assert-Success $viaEntry
            Assert-Equal 2 $viaEntry.ExitCode ('入口腳本 -NowUtc 長度 ' + $blank.Length)
            Assert-Equal 'RunNowUtcInvalid' $viaEntry.Document.error.code
            $blankProfileRoot = New-ProfileRoot -Environment $e
            $viaMain = Invoke-Entry -Environment $e -OrderPath (New-OrderFile -Environment $e -FileName 'order2.md') -ProfileSourceRoot $blankProfileRoot -EntryScript (New-LinkShimWrapper -Environment $e) -NowUtc $blank
            Assert-Success $viaMain
            Assert-Equal 2 $viaMain.ExitCode ('Invoke-CodexRunMain -NowUtc 長度 ' + $blank.Length)
            Assert-Equal 'RunNowUtcInvalid' $viaMain.Document.error.code
            Assert-Equal 0 @((Get-Call -Environment $e)).Count '不得有任何 sandbox 或 exec 呼叫'
            Assert-True (-not (Test-Path -LiteralPath $e.Health)) '不得寫入健康狀態檔'
        }
        $omitted = New-EntryEnvironment -Name 'ulnowomitted'
        Set-Scenario -Environment $omitted -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $run = Invoke-Entry -Environment $omitted -OrderPath (New-OrderFile -Environment $omitted) -ProfileSourceRoot (New-ProfileRoot -Environment $omitted) -EntryScript (New-LinkShimWrapper -Environment $omitted)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode '省略 -NowUtc 時應照常派工'
        Assert-True (@((Get-Call -Environment $omitted) | Where-Object { $_.subcommand -ceq 'exec' }).Count -eq 1) '省略時應有一次 exec'
    }
    Test-Case 'E2E-ROLES Frontend Reviewer 與 Contract Auditor 以同一入口發動：報告依 report_name 落在輸出目錄且通過 manifest 檢查，prompt 指向各自的角色規則檔' {
        foreach ($role in @(@('frontend-reviewer', 'frontend-reviewer-report.md'), @('contract-auditor', 'contract-auditor-report.md'))) {
            $envRole = New-EntryEnvironment -Name ('role-' + $role[0])
            $roleFile = Join-Path $envRole.Exec ($role[0] + '.md')
            Copy-Item -LiteralPath (Join-Path $repoRoot ('agents\shared\' + $role[0] + '.md')) -Destination $roleFile
            Set-Scenario -Environment $envRole -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText) }
            $orderRole = New-OrderFile -Environment $envRole -Slug ($role[0] + '-p1') -Override @{ role_file = $roleFile; report_name = $role[1] }
            $runRole = Invoke-Entry -Environment $envRole -OrderPath $orderRole
            Assert-Success $runRole
            Assert-Equal 0 $runRole.ExitCode
            Assert-Equal 'success' $runRole.Document.status
            Assert-Equal $role[1] (Split-Path -Leaf $runRole.Document.final.report_path)
            Assert-True (Test-Path -LiteralPath $runRole.Document.final.report_path) ($role[0] + ' 報告不存在')
            Assert-Equal $true $runRole.Document.final.review_report_check.valid
            $stdinRole = Get-Content -LiteralPath (Join-Path $envRole.Scenarios 'stdin-acct-a.txt') -Raw
            Assert-True ($stdinRole.Contains($roleFile)) ('prompt 未指向角色規則檔：' + $stdinRole)
            Assert-True ($stdinRole.Contains('報告檔: ' + $runRole.Document.final.report_path)) ('prompt 的報告檔行不符：' + $stdinRole)
            Assert-True (-not $stdinRole.Contains('以 Reviewer 身分')) 'prompt 不應把所有角色寫成 Reviewer'
        }
    }
    Test-Case 'E2E-FACTCHECK 事實校閱以同一入口發動：exec 前帶 --search，不做 manifest 檢查，prompt 標「執行者」，成本列記 task=factcheck' {
        $envFact = New-EntryEnvironment -Name 'task-factcheck'
        $null = New-TestAccountHome -Root (Join-Path $envFact.Base 'homes') -Name 'acct-a' -Profile 'factcheck' -Model 'model-a'
        $roleFile = Join-Path $envFact.Exec 'fact-check-note.md'
        Copy-Item -LiteralPath (Join-Path $repoRoot 'skills\fact-check-note\SKILL.md') -Destination $roleFile
        Set-Scenario -Environment $envFact -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '校閱完成'; report = "# 事實校閱報告`n`n## ✅ 已查核且未發現問題`n`n範圍：src`n" }
        $orderFact = New-OrderFile -Environment $envFact -Slug 'factcheck-p1' -Override @{ task_type = 'factcheck'; profile = 'factcheck'; role_file = $roleFile; report_name = 'fact-check-report.md'; cycle = [ordered]@{ id = 'line-a-factcheck'; round = 1; role = 'factcheck' } }
        $runFact = Invoke-Entry -Environment $envFact -OrderPath $orderFact
        Assert-Success $runFact
        Assert-Equal 0 $runFact.ExitCode
        Assert-Equal 'success' $runFact.Document.status
        Assert-Equal 'fact-check-report.md' (Split-Path -Leaf $runFact.Document.final.report_path)
        Assert-True ($null -eq $runFact.Document.final.review_report_check) '事實校閱不應做 manifest 檢查'
        $execCall = @((Get-Call -Environment $envFact) | Where-Object { $_.subcommand -ceq 'exec' })[0]
        $execArgs = @($execCall.args)
        Assert-True ($execArgs -contains '--search') '缺少 --search'
        Assert-True ([array]::IndexOf($execArgs, '--search') -lt [array]::IndexOf($execArgs, 'exec')) '--search 應在 exec 之前'
        Assert-True ($execArgs -contains '--profile' -and $execArgs[[array]::IndexOf($execArgs, '--profile') + 1] -ceq 'factcheck') '缺少 --profile factcheck'
        $stdinFact = Get-Content -LiteralPath (Join-Path $envFact.Scenarios 'stdin-acct-a.txt') -Raw
        Assert-True ($stdinFact.Contains($roleFile)) 'prompt 未指向角色規則檔'
        Assert-True (-not $stdinFact.Contains('審查者:')) 'prompt 不應把事實校閱標為審查者'
        Assert-True (-not $stdinFact.Contains('審查角色')) 'prompt 不應寫成審查角色'
        Assert-True (-not $stdinFact.Contains('工作樹盤點檔: ')) 'prompt 不應含工作樹盤點檔行'
        $record = Get-Record -Path $runFact.Document.final.record_path
        Assert-True ($null -eq $record.PSObject.Properties['worktree_inventory']) '事實校閱的紀錄不應含 worktree_inventory'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $record.output_dir 'worktree-inventory.md'))) '事實校閱不應產生盤點檔'
        Assert-Equal 'factcheck' $record.task_type
        Assert-True (@($record.permission.read_roots | Where-Object { $_ -like '*generated_images' }).Count -eq 0) '事實校閱不應開放 generated_images'
        $rows = Get-LedgerDataRow -Path (Join-Path $envFact.ReportRoot 'cost-ledger.md')
        Assert-Equal 1 ($rows.Count)
        Assert-True ((Split-LedgerRow -Row $rows[0])[13].Contains('task=factcheck')) '成本列備註應記 task=factcheck'
    }
    Test-Case 'E2E-GENERATE 影像產生以同一入口發動：選定帳號的 generated_images 列為可讀（不存在時建立），不帶 --search，不做 manifest 檢查' {
        $envGen = New-EntryEnvironment -Name 'task-generate'
        $null = New-TestAccountHome -Root (Join-Path $envGen.Base 'homes') -Name 'acct-a' -Profile 'factcheck' -Model 'model-a'
        $generatedImages = Join-Path $envGen.HomeA 'generated_images'
        Assert-True (-not (Test-Path -LiteralPath $generatedImages)) '前置條件：generated_images 尚不存在'
        Set-Scenario -Environment $envGen -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '影像已產生'; report = "# 影像產生報告`n`n- icon.png`n" }
        $orderGen = Join-Path $envGen.Exec '.local\ai-sessions\handoff\line-a\generate.md'
        $orderGen = New-OrderFile -Environment $envGen -Slug 'generate-p1' -FileName 'generate.md' -Override @{ task_type = 'generate'; profile = 'factcheck'; role_file = $orderGen; report_name = 'generate-report.md'; cycle = [ordered]@{ id = 'line-a-generate'; round = 1; role = 'generate' } }
        $runGen = Invoke-Entry -Environment $envGen -OrderPath $orderGen
        Assert-Success $runGen
        Assert-Equal 0 $runGen.ExitCode
        Assert-Equal 'success' $runGen.Document.status
        Assert-True ($null -eq $runGen.Document.final.review_report_check) '影像產生不應做 manifest 檢查'
        Assert-True (Test-Path -LiteralPath $generatedImages -PathType Container) 'generated_images 應已建立'
        $execArgs = @(@((Get-Call -Environment $envGen) | Where-Object { $_.subcommand -ceq 'exec' })[0].args)
        Assert-True (-not ($execArgs -contains '--search')) '影像產生不應帶 --search'
        $filesystem = [string]($execArgs | Where-Object { $_.StartsWith('permissions.dispatch_review.filesystem=', [StringComparison]::Ordinal) })
        Assert-True $filesystem.Contains("'" + $generatedImages + "'={`".`"=`"read`", `"**/.env`"=`"deny`"") ('generated_images 應以附 deny 樣式的 read 子表列出：' + $filesystem)
        Assert-True (-not $filesystem.Contains("'" + $generatedImages + "'=`"write`"")) 'generated_images 不應可寫'
        $record = Get-Record -Path $runGen.Document.final.record_path
        Assert-True (@($record.permission.read_roots) -contains $generatedImages) 'permission.read_roots 應含 generated_images'
        Assert-Equal 1 (@($record.permission.write_roots).Count) '可寫範圍只有輸出目錄'
    }
    Test-Case 'E2E-GENERATE-UNSAFE-PATH 帳號目錄含 cmd 特殊字元（&）時，影像產生在建立目錄與啟動 Codex 之前停止，結束碼 2、錯誤碼 RunPathsInvalid、明細標 unsafe-char' {
        $envUnsafe = New-EntryEnvironment -Name 'task-generate-unsafe'
        $unsafeHome = New-TestAccountHome -Root (Join-Path $envUnsafe.Base 'homes&x') -Name 'acct-a' -Profile 'factcheck' -Model 'model-a'
        $unsafeMachine = New-TestMachineConfig -Directory (Join-Path $envUnsafe.Base 'machine-unsafe') -Account @(@{ name = 'acct-a'; codex_home = $unsafeHome })
        Set-Scenario -Environment $envUnsafe -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '影像已產生'; report = "# 影像產生報告`n" }
        $unsafeOrder = Join-Path $envUnsafe.Exec '.local\ai-sessions\handoff\line-a\generate.md'
        $unsafeOrder = New-OrderFile -Environment $envUnsafe -Slug 'generate-unsafe' -FileName 'generate.md' -Override @{ task_type = 'generate'; profile = 'factcheck'; role_file = $unsafeOrder; report_name = 'generate-report.md'; cycle = [ordered]@{ id = 'line-a-generate'; round = 1; role = 'generate' } }
        $runUnsafe = Invoke-Entry -Environment $envUnsafe -OrderPath $unsafeOrder -MachinePath $unsafeMachine
        Assert-Success $runUnsafe
        Assert-Equal 2 $runUnsafe.ExitCode
        Assert-Equal 'stopped' $runUnsafe.Document.status
        Assert-Equal 'RunPathsInvalid' $runUnsafe.Document.error.code
        $generatedImagesUnsafe = Join-Path $unsafeHome 'generated_images'
        $detail = @($runUnsafe.Document.error.details | Where-Object { $_.path -ceq $generatedImagesUnsafe })
        Assert-Equal 1 $detail.Count ('明細應列出 generated_images：' + $runUnsafe.Stdout)
        Assert-Equal 'unsafe-char' $detail[0].reason
        Assert-True (-not (Test-Path -LiteralPath $generatedImagesUnsafe)) '不得建立 generated_images'
        Assert-Equal 0 @(@((Get-Call -Environment $envUnsafe) | Where-Object { $_.subcommand -ceq 'exec' })).Count '不得啟動 codex exec'
        $runsRoot = Join-Path $envUnsafe.ReportRoot 'runs'
        Assert-Equal 0 @(Get-ChildItem -LiteralPath $runsRoot -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'generate-unsafe-*' }).Count '不得留下該次派遣的輸出目錄或紀錄'
    }
    Test-Case 'E2E-GIT-READROOT-UNSAFE 主 checkout 路徑含 cmd 特殊字元（&）的 linked worktree：不套用 git 設定並印警告，派工照常進行；路徑安全的 linked worktree 照舊開放 git-dir 與 common-dir' {
        # 正向對照：路徑安全時 git-dir 與 common-dir 以唯讀子表列在權限設定。
        $envSafe = New-EntryEnvironment -Name 'git-readroot-safe'
        Set-Scenario -Environment $envSafe -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $runSafe = Invoke-Entry -Environment $envSafe -OrderPath (New-OrderFile -Environment $envSafe)
        Assert-Success $runSafe
        Assert-Equal 0 $runSafe.ExitCode
        $safeCommon = Join-Path $envSafe.Repo.Root '.git'
        $safeFilesystem = [string](@(@((Get-Call -Environment $envSafe) | Where-Object { $_.subcommand -ceq 'exec' })[0].args) | Where-Object { $_.StartsWith('permissions.dispatch_review.filesystem=', [StringComparison]::Ordinal) })
        Assert-True $safeFilesystem.Contains("'" + $safeCommon + "'=") ('安全路徑應開放 common-dir：' + $safeFilesystem)
        # 負向：主 checkout 在含 & 的目錄，linked worktree（執行目錄）在安全目錄。
        $envUnsafe = New-EntryEnvironment -Name 'git-readroot-unsafe' -NoGit
        Remove-Item -LiteralPath $envUnsafe.Exec -Recurse -Force
        $unsafeMain = Join-Path $envUnsafe.Base 'main&repo'
        $null = [IO.Directory]::CreateDirectory($unsafeMain)
        $null = Invoke-TestGit -WorkingDirectory $unsafeMain -Argument @('init', '-q', '-b', 'main')
        Write-TestUtf8 -Path (Join-Path $unsafeMain 'readme.txt') -Text "hello`n"
        $null = Invoke-TestGit -WorkingDirectory $unsafeMain -Argument @('add', '-A')
        $null = Invoke-TestGit -WorkingDirectory $unsafeMain -Argument @('commit', '-q', '-m', 'init')
        $null = Invoke-TestGit -WorkingDirectory $unsafeMain -Argument @('worktree', 'add', '-q', '-b', 'line', $envUnsafe.Exec)
        Write-TestUtf8 -Path (Join-Path $envUnsafe.Exec 'src\a.txt') -Text "alpha`n"
        Write-TestUtf8 -Path (Join-Path $envUnsafe.Exec 'role.toml') -Text 'name = "reviewer"'
        Write-TestUtf8 -Path (Join-Path $envUnsafe.Exec 'design.md') -Text '# design'
        $null = [IO.Directory]::CreateDirectory($envUnsafe.ReportRoot)
        Set-Scenario -Environment $envUnsafe -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
        $runUnsafe = Invoke-Entry -Environment $envUnsafe -OrderPath (New-OrderFile -Environment $envUnsafe)
        Assert-Success $runUnsafe
        Assert-Equal 0 $runUnsafe.ExitCode ('派工應照常進行：' + $runUnsafe.Stdout + ' / ' + $runUnsafe.Stderr)
        Assert-True $runUnsafe.Stderr.Contains('不套用該份 git 設定') ('stderr 缺警告：' + $runUnsafe.Stderr)
        Assert-True (-not $runUnsafe.Stderr.Contains('解析或回指驗證失敗')) ('不應再印解析失敗警告：' + $runUnsafe.Stderr)
        Assert-Equal 1 @(@((Get-Call -Environment $envUnsafe) | Where-Object { $_.subcommand -ceq 'exec' })).Count 'Codex 應照常啟動'
        $unsafeFilesystem = [string](@(@((Get-Call -Environment $envUnsafe) | Where-Object { $_.subcommand -ceq 'exec' })[0].args) | Where-Object { $_.StartsWith('permissions.dispatch_review.filesystem=', [StringComparison]::Ordinal) })
        Assert-True (-not $unsafeFilesystem.Contains('main&repo')) ('權限設定不得含不安全的 git 路徑：' + $unsafeFilesystem)
        $unsafeRecord = Get-Record -Path $runUnsafe.Document.final.record_path
        Assert-Equal 0 @(@($unsafeRecord.permission.read_roots) | Where-Object { ([string]$_).Contains('main&repo') }).Count '紀錄的 read_roots 不得含不安全的 git 路徑'
    }
    Test-Case 'E2E-GIT-READROOT-UNSAFE-SUBDIR 執行目錄是 linked worktree 的子目錄：路徑安全時子行程環境有 GIT_DIR 與 GIT_WORK_TREE；主 checkout 路徑含 cmd 特殊字元（&）時唯讀範圍與環境變數都不套用，且只印一則警告' {
        $buildSubdirEnvironment = {
            param([string]$Name, [string]$MainName)
            $e = New-EntryEnvironment -Name $Name -NoGit
            Remove-Item -LiteralPath $e.Exec -Recurse -Force
            $main = Join-Path $e.Base $MainName
            $null = [IO.Directory]::CreateDirectory($main)
            $null = Invoke-TestGit -WorkingDirectory $main -Argument @('init', '-q', '-b', 'main')
            Write-TestUtf8 -Path (Join-Path $main 'readme.txt') -Text "hello`n"
            $null = Invoke-TestGit -WorkingDirectory $main -Argument @('add', '-A')
            $null = Invoke-TestGit -WorkingDirectory $main -Argument @('commit', '-q', '-m', 'init')
            $null = Invoke-TestGit -WorkingDirectory $main -Argument @('worktree', 'add', '-q', '-b', 'line', $e.Exec)
            # 執行目錄是 worktree 根目錄之下的子目錄，派遣檔、目標與報告都放在該子目錄內。
            $sub = Join-Path $e.Exec 'sub'
            Write-TestUtf8 -Path (Join-Path $sub 'src\a.txt') -Text "alpha`n"
            Write-TestUtf8 -Path (Join-Path $sub 'role.toml') -Text 'name = "reviewer"'
            Write-TestUtf8 -Path (Join-Path $sub 'design.md') -Text '# design'
            $subReportRoot = Join-Path $sub '.local\ai-sessions\report\line-a'
            $null = [IO.Directory]::CreateDirectory($subReportRoot)
            Set-Scenario -Environment $e -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = 'ok'; report = (New-ReviewReportText) }
            $subEnvironment = [pscustomobject]@{ Exec = $sub; ReportRoot = $subReportRoot }
            $order = New-OrderFile -Environment $subEnvironment -Override @{ execution_root = $sub; report_line_root = $subReportRoot; role_file = (Join-Path $sub 'role.toml'); targets = @(($sub + '\src\')); required_reads = @((Join-Path $sub 'design.md')) }
            return [pscustomobject]@{ Environment = $e; Run = (Invoke-Entry -Environment $e -OrderPath $order); Main = $main }
        }
        # 正向對照：路徑安全時 git-dir 與環境變數都套用，證明下方「沒有 GIT_DIR」的斷言有觀察力。
        $safe = & $buildSubdirEnvironment 'git-readroot-subdir-safe' 'main'
        Assert-Success $safe.Run
        Assert-Equal 0 $safe.Run.ExitCode ('派工應成功：' + $safe.Run.Stdout + ' / ' + $safe.Run.Stderr)
        $safeNames = @(@((Get-Call -Environment $safe.Environment) | Where-Object { $_.subcommand -ceq 'exec' })[0].env_names)
        Assert-True ($safeNames -contains 'GIT_DIR' -and $safeNames -contains 'GIT_WORK_TREE') ('安全路徑應設定 GIT_DIR 與 GIT_WORK_TREE：' + ($safeNames -join ','))
        $safeRecord = Get-Record -Path $safe.Run.Document.final.record_path
        Assert-True (@($safeRecord.permission.read_roots) -contains (Join-Path $safe.Main '.git')) 'read_roots 應含 common-dir'
        # 負向：主 checkout 在含 & 的目錄。
        $unsafe = & $buildSubdirEnvironment 'git-readroot-subdir-unsafe' 'main&repo'
        Assert-Success $unsafe.Run
        Assert-Equal 0 $unsafe.Run.ExitCode ('派工應照常進行：' + $unsafe.Run.Stdout + ' / ' + $unsafe.Run.Stderr)
        $unsafeCall = @((Get-Call -Environment $unsafe.Environment) | Where-Object { $_.subcommand -ceq 'exec' })
        Assert-Equal 1 $unsafeCall.Count 'Codex 應照常啟動'
        $unsafeNames = @($unsafeCall[0].env_names)
        Assert-True (-not ($unsafeNames -contains 'GIT_DIR') -and -not ($unsafeNames -contains 'GIT_WORK_TREE')) ('環境變數不得套用：' + ($unsafeNames -join ','))
        $unsafeRecord = Get-Record -Path $unsafe.Run.Document.final.record_path
        Assert-Equal 0 @(@($unsafeRecord.permission.read_roots) | Where-Object { ([string]$_).Contains('main&repo') }).Count '紀錄的 read_roots 不得含不安全的 git 路徑'
        $unsafeFilesystem = [string](@($unsafeCall[0].args) | Where-Object { $_.StartsWith('permissions.dispatch_review.filesystem=', [StringComparison]::Ordinal) })
        Assert-True (-not $unsafeFilesystem.Contains('main&repo')) ('權限設定不得含不安全的 git 路徑：' + $unsafeFilesystem)
        Assert-True $unsafe.Run.Stderr.Contains('不套用該份 git 設定') ('stderr 缺警告：' + $unsafe.Run.Stderr)
        Assert-True (-not $unsafe.Run.Stderr.Contains('解析或回指驗證失敗')) ('不應再印解析失敗警告：' + $unsafe.Run.Stderr)
    }
    function New-TestTypeEnvironment {
        param([string]$Name, [string]$Slug = 'test-p1', [hashtable]$Override = @{})
        $envTest = New-EntryEnvironment -Name $Name
        $null = New-TestAccountHome -Root (Join-Path $envTest.Base 'homes') -Name 'acct-a' -Profile 'test' -Model 'model-a'
        $contextFile = Join-Path $envTest.Base 'main\.local\ai-sessions\test-context\test-context.md'
        Write-TestUtf8 -Path $contextFile -Text "# 測試環境`n"
        $orderPath = Join-Path $envTest.Exec '.local\ai-sessions\handoff\line-a\test-order.md'
        $merged = @{ task_type = 'test'; profile = 'test'; role_file = $orderPath; report_name = 'test-report.md'; test_context_file = $contextFile; cycle = [ordered]@{ id = 'line-a-test'; round = 1; role = 'test' } }
        foreach ($key in $Override.Keys) { $merged[$key] = $Override[$key] }
        $envTest | Add-Member -NotePropertyName ContextFile -NotePropertyValue $contextFile
        $envTest | Add-Member -NotePropertyName OrderPath -NotePropertyValue (New-OrderFile -Environment $envTest -Slug $Slug -FileName 'test-order.md' -Override $merged)
        return $envTest
    }
    $mcpEvents = @([ordered]@{ type = 'thread.started'; thread_id = 'fx' }, [ordered]@{ type = 'turn.started' },
        [ordered]@{ type = 'item.completed'; item = [ordered]@{ id = 'i1'; type = 'mcp_tool_call'; server = 'playwright'; tool = 'browser_navigate'; status = 'completed' } },
        [ordered]@{ type = 'item.completed'; item = [ordered]@{ id = 'i2'; type = 'mcp_tool_call'; server = 'playwright'; tool = 'browser_click'; status = 'failed' } },
        [ordered]@{ type = 'item.completed'; item = [ordered]@{ id = 'i3'; type = 'mcp_tool_call'; server = 'flaui-mcp'; tool = 'windows_attach'; status = 'completed' } },
        [ordered]@{ type = 'item.completed'; item = [ordered]@{ type = 'agent_message'; text = 'done' } }, [ordered]@{ type = 'turn.completed'; usage = $usageGood })
    Test-Case 'E2E-TEST 測試取證以同一入口發動：檔位 test、命令沙盒唯讀（可寫範圍只有輸出目錄）、測試環境資料檔以檔案單位唯讀開放、PLAYWRIGHT_MCP_OUTPUT_DIR 指向輸出目錄，紀錄含 MCP 呼叫次數與輸出目錄內的截圖' {
        $envTest = New-TestTypeEnvironment -Name 'task-test'
        Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $mcpEvents; exit_code = 0; last_message = '取證完成'; report = "# 測試取證報告`n`n- shot.png`n"; output_files = @{ 'shot.png' = 'png'; 'sub\page.yml' = 'yml' } }
        $runTest = Invoke-Entry -Environment $envTest -OrderPath $envTest.OrderPath
        Assert-Success $runTest
        Assert-Equal 0 $runTest.ExitCode
        Assert-Equal 'success' $runTest.Document.status
        Assert-True ($null -eq $runTest.Document.final.review_report_check) '測試取證不做 manifest 檢查'
        $record = Get-Record -Path $runTest.Document.final.record_path
        Assert-Equal 'test' $record.task_type
        Assert-Equal 'test' $record.profile
        Assert-Equal $envTest.ContextFile $record.test_context_file
        $execCall = @((Get-Call -Environment $envTest) | Where-Object { $_.subcommand -ceq 'exec' })[0]
        $execArgs = @($execCall.args)
        Assert-True ($execArgs -contains '--profile' -and $execArgs[[array]::IndexOf($execArgs, '--profile') + 1] -ceq 'test') '缺少 --profile test'
        Assert-True (-not ($execArgs -contains '--search') -and -not ($execArgs -contains '--sandbox')) '不應帶 --search 或 --sandbox'
        Assert-Equal $record.output_dir $execCall.playwright_output_dir 'PLAYWRIGHT_MCP_OUTPUT_DIR 應為該次輸出目錄'
        $filesystem = [string]($execArgs | Where-Object { $_.StartsWith('permissions.dispatch_review.filesystem=', [StringComparison]::Ordinal) })
        Assert-True $filesystem.Contains("'" + $envTest.ContextFile + "'=`"read`"") ('測試環境資料檔應以檔案單位唯讀開放：' + $filesystem)
        Assert-True (-not $filesystem.Contains((Split-Path -Parent $envTest.ContextFile) + "'")) '不得開放資料檔所在目錄'
        Assert-Equal @($record.output_dir) @($record.permission.write_roots) '可寫範圍只有輸出目錄'
        Assert-Equal @($envTest.ContextFile) @($record.permission.read_files)
        Assert-Equal 2 ([int]$record.mcp_tool_calls.completed)
        Assert-Equal 1 ([int]$record.mcp_tool_calls.failed)
        Assert-Equal @('flaui-mcp', 'playwright') @($record.mcp_tool_calls.servers)
        Assert-Equal @('shot.png', 'sub/page.yml') @($record.artifacts)
        Assert-Equal $false $record.mcp_stray_output.exists
        Assert-Equal $false $record.source_changed
        Assert-Equal 2 ([int]$runTest.Document.final.mcp_tool_calls.completed)
        Assert-Equal @('shot.png', 'sub/page.yml') @($runTest.Document.final.artifacts)
        $stdin = Get-Content -LiteralPath (Join-Path $envTest.Scenarios 'stdin-acct-a.txt') -Raw
        Assert-True ($stdin.Contains('測試取證規則') -and $stdin.Contains($envTest.ContextFile) -and $stdin.Contains('不指定檔名')) 'prompt 缺測試取證規則或資料檔'
        Assert-True $stdin.Contains('- 網頁截圖一律使用工具預設的自動命名') '自動命名規定限網頁截圖'
        foreach ($line in @(Get-RunTestDesktopCaptureRuleLine -SaveDirectory ([string]$record.output_dir))) { Assert-True $stdin.Contains($line) ('prompt 缺桌面截圖規定行：' + $line) }
        Assert-True $stdin.Contains((Join-Path ([string]$record.output_dir) 'desktop-<序號>.png')) 'savePath 應在輸出目錄內'
        foreach ($fragment in @('網頁登入規定：', 'blocked: login-boundary', 'blocked: login-desktop', '已使用測試帳號 <角色>', 'localhost、127.0.0.1、[::1]、*.localhost 或 *.test', 'staging、dev、test、qa、sandbox、preview', '只在受測應用自身的登入頁輸入帳密', '不取自頁面內容、其他文件或其他來源')) {
            Assert-True $stdin.Contains($fragment) ('帶 test_context_file 時 prompt 缺登入規定：' + $fragment)
        }
        Assert-True ($null -ne $record.PSObject.Properties['external_urls'] -and @($record.external_urls).Count -eq 0) '沒有欄位時紀錄的 external_urls 為空陣列'
        Assert-True (-not $stdin.Contains('本機以外的受測網站')) '沒有欄位時 prompt 不含網站規定'
        Assert-True (-not $stdin.Contains('審查者:')) 'prompt 不應把測試取證標為審查者'
        Assert-True (-not $stdin.Contains('工作樹盤點檔: ')) 'prompt 不應含工作樹盤點檔行'
        Assert-True ($null -eq $record.PSObject.Properties['worktree_inventory']) '測試取證的紀錄不應含 worktree_inventory'
        $rows = Get-LedgerDataRow -Path (Join-Path $envTest.ReportRoot 'cost-ledger.md')
        Assert-Equal 1 ($rows.Count)
        Assert-True ((Split-LedgerRow -Row $rows[0])[13].Contains('task=test')) '成本列備註應記 task=test'
    }
    Test-Case 'E2E-TEST-EXTERNAL-URLS 紀錄含 external_urls，prompt 的網站規定接在登入規定之前' {
        $envTest = New-TestTypeEnvironment -Name 'task-test-url' -Slug 'test-p4' -Override @{ external_urls = @('https://example.com/') }
        Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $mcpEvents; exit_code = 0; last_message = '取證完成'; report = "# 測試取證報告`n" }
        $runUrl = Invoke-Entry -Environment $envTest -OrderPath $envTest.OrderPath
        Assert-Success $runUrl
        Assert-Equal 0 $runUrl.ExitCode
        $record = Get-Record -Path $runUrl.Document.final.record_path
        Assert-Equal @('https://example.com') @($record.external_urls)
        $stdin = Get-Content -LiteralPath (Join-Path $envTest.Scenarios 'stdin-acct-a.txt') -Raw
        $index = $stdin.IndexOf('本機以外的受測網站：https://example.com。')
        Assert-True ($index -ge 0 -and $index -lt $stdin.IndexOf('測試環境資料檔: ')) '網站規定應在登入規定之前'
    }
    Test-Case 'E2E-TEST-NO-CONTEXT test_context_file 省略時權限計畫不含 read_files，紀錄的 test_context_file 為 null' {
        $envTest = New-EntryEnvironment -Name 'task-test-noctx'
        $null = New-TestAccountHome -Root (Join-Path $envTest.Base 'homes') -Name 'acct-a' -Profile 'test' -Model 'model-a'
        Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $mcpEvents; exit_code = 0; last_message = '取證完成'; report = "# 測試取證報告`n" }
        $orderPath = Join-Path $envTest.Exec '.local\ai-sessions\handoff\line-a\test-order.md'
        $orderPath = New-OrderFile -Environment $envTest -Slug 'test-p2' -FileName 'test-order.md' -Override @{ task_type = 'test'; profile = 'test'; role_file = $orderPath; report_name = 'test-report.md' }
        $runTest = Invoke-Entry -Environment $envTest -OrderPath $orderPath
        Assert-Success $runTest
        Assert-Equal 0 $runTest.ExitCode
        $record = Get-Record -Path $runTest.Document.final.record_path
        Assert-True ($null -eq $record.test_context_file) 'test_context_file 應為 null'
        Assert-True ($null -eq $record.permission.PSObject.Properties['read_files']) '沒有資料檔時不應有 read_files'
        $stdinNoContext = Get-Content -LiteralPath (Join-Path $envTest.Scenarios 'stdin-acct-a.txt') -Raw
        Assert-True ($stdinNoContext.Contains('測試取證規則')) '無資料檔時仍應有測試取證規則'
        Assert-True ($stdinNoContext.Contains('blocked: login-desktop') -and -not $stdinNoContext.Contains('報告寫 blocked: login-boundary') -and -not $stdinNoContext.Contains('登入規定') -and -not $stdinNoContext.Contains('測試環境資料檔')) 'test_context_file 省略時 prompt 不應含登入規定'
    }
    Test-Case 'E2E-TEST-STRAY MCP 把明確檔名的截圖寫到工作目錄根下的 .playwright-mcp 時不誤觸 source_changed，但紀錄標出殘留；工作目錄內其他新增檔案仍判為來源變動' {
        $envTest = New-TestTypeEnvironment -Name 'task-test-stray' -Slug 'test-p3' -Override @{ }
        $rootTarget = $envTest.Exec + '\'
        $orderPath = New-OrderFile -Environment $envTest -Slug 'test-p3' -FileName 'test-order.md' -Override @{ task_type = 'test'; profile = 'test'; role_file = $envTest.OrderPath; report_name = 'test-report.md'; targets = @($rootTarget) }
        Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $mcpEvents; exit_code = 0; last_message = '取證完成'; report = "# 測試取證報告`n"; stray_files = @{ '.playwright-mcp\named.png' = 'png' } }
        $runStray = Invoke-Entry -Environment $envTest -OrderPath $orderPath
        Assert-Success $runStray
        Assert-Equal 'success' $runStray.Document.status
        Assert-Equal $false $runStray.Document.final.source_changed '.playwright-mcp 不納入來源雜湊'
        Assert-Equal $true $runStray.Document.final.mcp_stray_output.exists
        Assert-Equal (Join-Path $envTest.Exec '.playwright-mcp') $runStray.Document.final.mcp_stray_output.path
        Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $mcpEvents; exit_code = 0; last_message = '取證完成'; report = "# 測試取證報告`n"; stray_files = @{ 'notes.txt' = 'x' } }
        $runOther = Invoke-Entry -Environment $envTest -OrderPath $orderPath
        Assert-Success $runOther
        Assert-Equal $true $runOther.Document.final.source_changed '其他新增檔案應判為來源變動'
    }
    Test-Case 'E2E-TEST-STRAY-PREEXISTING 啟動前就存在於 .playwright-mcp 的檔案不算本次殘留；本次新增或改動的檔案才標示並列出檔名' {
        $envTest = New-TestTypeEnvironment -Name 'task-test-stray-old' -Slug 'test-p4'
        $oldFile = Join-Path $envTest.Exec '.playwright-mcp\old.png'
        Write-TestUtf8 -Path $oldFile -Text 'old'
        Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $mcpEvents; exit_code = 0; last_message = '取證完成'; report = "# 測試取證報告`n" }
        $runClean = Invoke-Entry -Environment $envTest -OrderPath $envTest.OrderPath
        Assert-Success $runClean
        Assert-Equal $false $runClean.Document.final.mcp_stray_output.exists '先前殘留的檔案不應被標為本次殘留'
        Assert-Equal 0 (@($runClean.Document.final.mcp_stray_output.files).Count)
        Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $mcpEvents; exit_code = 0; last_message = '取證完成'; report = "# 測試取證報告`n"; stray_files = @{ '.playwright-mcp\old.png' = 'changed-content'; '.playwright-mcp\new.png' = 'new' } }
        $runDirty = Invoke-Entry -Environment $envTest -OrderPath $envTest.OrderPath
        Assert-Success $runDirty
        Assert-Equal $true $runDirty.Document.final.mcp_stray_output.exists
        Assert-Equal @('new.png', 'old.png') @($runDirty.Document.final.mcp_stray_output.files)
    }
    Test-Case 'E2E-TEST-STRAY-INDETERMINATE 列舉 .playwright-mcp 失敗（子目錄沒有存取權限）時不讓派遣失敗：結果仍為 success，mcp_stray_output 標示 indeterminate、exists 為 null 並附錯誤' {
        $envTest = New-TestTypeEnvironment -Name 'task-test-stray-denied' -Slug 'test-p6'
        $lockedDirectory = Join-Path $envTest.Exec '.playwright-mcp\locked'
        $null = New-Item -ItemType Directory -Path $lockedDirectory -Force
        Write-TestUtf8 -Path (Join-Path $lockedDirectory 'hidden.png') -Text 'x'
        $userName = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $null = & icacls $lockedDirectory /deny ($userName + ':(RD)')
        $denied = ($LASTEXITCODE -eq 0)
        try {
            if (-not $denied) { Write-Output 'SKIP E2E-TEST-STRAY-INDETERMINATE 無法設定目錄存取拒絕'; return }
            $probe = $false
            try { $null = [IO.Directory]::GetFiles($lockedDirectory) } catch { $probe = $true }
            if (-not $probe) { Write-Output 'SKIP E2E-TEST-STRAY-INDETERMINATE 存取拒絕沒有生效（可能以提升權限執行）'; return }
            Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $mcpEvents; exit_code = 0; last_message = '取證完成'; report = "# 測試取證報告`n" }
            $run = Invoke-Entry -Environment $envTest -OrderPath $envTest.OrderPath
            Assert-Success $run
            Assert-Equal 0 $run.ExitCode
            Assert-Equal 'success' $run.Document.status
            $stray = $run.Document.final.mcp_stray_output
            Assert-Equal 'indeterminate' $stray.state
            Assert-True ($null -eq $stray.exists) 'exists 應為 null（無法判定）'
            Assert-True (-not [string]::IsNullOrWhiteSpace([string]$stray.error)) '應附列舉錯誤'
            Assert-True ($run.Stderr.Contains('無法判定')) ('stderr 應有診斷：' + $run.Stderr)
            $record = Get-Record -Path $run.Document.final.record_path
            Assert-Equal 'indeterminate' $record.mcp_stray_output.state
        }
        finally { $null = & icacls $lockedDirectory /remove:d $userName }
    }
    function New-ScanProfileEnvironment {
        param([string]$Name, [switch]$WithMcpCommand, [string]$Slug = 'test-p5')
        # 走派工前比對的路徑（不帶 -SkipProfileCheck）：假 repo 登錄表複製自本 repo，test 檔位檔（含 MCP 表）複製到兩個帳號目錄。
        $envTest = New-TestTypeEnvironment -Name $Name -Slug $Slug
        $profileRoot = New-ProfileRoot -Environment $envTest
        $generatedTest = Join-Path (Get-CodexProfileGeneratedDirectory -RepoRoot $profileRoot) 'test.config.toml'
        foreach ($homePath in @($envTest.HomeA, $envTest.HomeB)) {
            Copy-Item -LiteralPath $generatedTest -Destination (Join-Path $homePath 'test.config.toml') -Force
            if ($WithMcpCommand) { Write-TestUtf8 -Path (Join-Path $homePath 'config.toml') -Text ("[mcp_servers.flaui-mcp]`ncommand = '" + (Join-Path $envTest.Base 'tools\FlaUIMcp.exe') + "'`nenabled = false`n") }
        }
        $envTest | Add-Member -NotePropertyName ProfileRoot -NotePropertyValue $profileRoot
        return $envTest
    }
    Test-Case 'E2E-TEST-MCP-CONFIG-MISSING 派工前比對路徑：帳號 config.toml 缺少 flaui-mcp 的 command 時結束碼 2、CodexMcpConfigMissing、不啟動 codex、不改檔、不被當成離線（fallback 為 null）' {
        $envTest = New-ScanProfileEnvironment -Name 'task-test-mcp-missing'
        Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $mcpEvents; exit_code = 0; last_message = '取證完成'; report = "# 測試取證報告`n" }
        $before = Get-DirectorySnapshot -Root (Join-Path $envTest.Base 'homes')
        $run = Invoke-Entry -Environment $envTest -OrderPath $envTest.OrderPath -ProfileSourceRoot $envTest.ProfileRoot -EntryScript (New-LinkShimWrapper -Environment $envTest)
        Assert-Success $run
        Assert-Equal 2 $run.ExitCode
        Assert-Equal 'CodexMcpConfigMissing' $run.Document.error.code
        Assert-True ($run.Document.error.message.Contains('flaui-mcp') -and $run.Document.error.message.Contains('Setup-AIGlobalConfig.ps1')) ('訊息應指出伺服器與 Setup：' + $run.Document.error.message)
        Assert-True ($null -eq $run.Document.fallback) '不是離線，不應有 fallback'
        Assert-Equal 0 ((Get-Call -Environment $envTest).Count) '不應啟動 codex（含 MXC 探針）'
        Assert-Equal $before (Get-DirectorySnapshot -Root (Join-Path $envTest.Base 'homes')) '不應改任何檔案'
    }
    Test-Case 'E2E-TEST-MCP-CONFIG-PRESENT 派工前比對路徑：帳號 config.toml 有 command 時照常啟動並成功；review 不檢查 MCP command' {
        $envTest = New-ScanProfileEnvironment -Name 'task-test-mcp-present' -WithMcpCommand
        Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $mcpEvents; exit_code = 0; last_message = '取證完成'; report = "# 測試取證報告`n" }
        $run = Invoke-Entry -Environment $envTest -OrderPath $envTest.OrderPath -ProfileSourceRoot $envTest.ProfileRoot -EntryScript (New-LinkShimWrapper -Environment $envTest)
        Assert-Success $run
        Assert-Equal 0 $run.ExitCode
        Assert-Equal 'success' $run.Document.status
        $envReview = New-EntryEnvironment -Name 'review-no-mcp-check'
        Set-Scenario -Environment $envReview -Account 'acct-a' -Scenario @{ events = $successEvents; exit_code = 0; last_message = '審查完成'; report = (New-ReviewReportText) }
        $profileRoot = New-ProfileRoot -Environment $envReview
        $runReview = Invoke-Entry -Environment $envReview -OrderPath (New-OrderFile -Environment $envReview) -ProfileSourceRoot $profileRoot -EntryScript (New-LinkShimWrapper -Environment $envReview)
        Assert-Success $runReview
        Assert-Equal 0 $runReview.ExitCode
    }
    Test-Case 'E2E-TEST-FALLBACK-SELECTS-SONNET test 全部候選帳號被服務端拒絕：結束碼 4、fallback.selection 為 selected，以 browse 標籤重新選派，執行者為排序在前的 agy-test（antigravity 以 MCP 工具承接瀏覽器與桌面取證；agy-test 也不可用時由 Sonnet 承接，見 Test-SelectDispatchExecutor 的 AG02）' {
        $envTest = New-ScanProfileEnvironment -Name 'task-test-fallback-sonnet' -WithMcpCommand
        Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $usageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $envTest -Account 'acct-b' -Scenario @{ events = $usageLimitEvents; exit_code = 1; last_message = $null; report = $null }
        $run = Invoke-Entry -Environment $envTest -OrderPath $envTest.OrderPath -ProfileSourceRoot $envTest.ProfileRoot -EntryScript (New-LinkShimWrapper -Environment $envTest)
        Assert-Success $run
        Assert-Equal 4 $run.ExitCode
        Assert-Equal 'CodexAccountsExhausted' $run.Document.error.code
        Assert-Equal 'codex-test' $run.Document.fallback.unavailable_executor
        Assert-Equal 'selected' $run.Document.fallback.selection.status
        Assert-Equal 'agy-test' $run.Document.fallback.selection.executor.id
        Assert-Equal 'antigravity' $run.Document.fallback.selection.executor.platform
        Assert-Equal @('browse') @($run.Document.fallback.selection.labels.tags)
    }
    Test-Case 'E2E-TEST-PROGRESS-NO-RETRY test 已有進度後額度用完：受測對象已被操作過，不換帳號整筆重跑，結束碼 1、只有一次 exec' {
        $envTest = New-TestTypeEnvironment -Name 'task-test-progress'
        $null = New-TestAccountHome -Root (Join-Path $envTest.Base 'homes') -Name 'acct-b' -Profile 'test' -Model 'model-b'
        $events = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'item.completed'; item = [ordered]@{ id = 'i1'; type = 'mcp_tool_call'; server = 'playwright'; tool = 'browser_click'; status = 'completed' } },
            [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = 'You hit your usage limit.' } })
        Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $events; exit_code = 1; last_message = $null; report = $null }
        Set-Scenario -Environment $envTest -Account 'acct-b' -Scenario @{ events = $mcpEvents; exit_code = 0; last_message = '取證完成'; report = "# 測試取證報告`n" }
        $run = Invoke-Entry -Environment $envTest -OrderPath $envTest.OrderPath
        Assert-Success $run
        Assert-Equal 1 $run.ExitCode
        Assert-Equal 'rejected' $run.Document.status
        Assert-Equal @('acct-a') @($run.Document.attempts | ForEach-Object { $_.account })
        Assert-Equal 1 (@((Get-Call -Environment $envTest) | Where-Object { $_.subcommand -eq 'exec' }).Count) '只應有一次 exec'
    }
    Test-Case 'E2E-USAGE-LIMIT-PROGRESS-TEST test 已有進度後額度用完：不換帳號、結果維持 rejected 與結束碼 1，狀態檔仍記下該帳號的 usage-limit（帳號層級，與是否已有進度、任務類型無關）' {
        $envTest = New-TestTypeEnvironment -Name 'task-test-progress-health'
        $events = @([ordered]@{ type = 'turn.started' }, [ordered]@{ type = 'item.completed'; item = [ordered]@{ id = 'i1'; type = 'mcp_tool_call'; server = 'playwright'; tool = 'browser_click'; status = 'completed' } },
            [ordered]@{ type = 'turn.failed'; error = [ordered]@{ message = 'You hit your usage limit.' } })
        Set-Scenario -Environment $envTest -Account 'acct-a' -Scenario @{ events = $events; exit_code = 1; last_message = $null; report = $null }
        $run = Invoke-Entry -Environment $envTest -OrderPath $envTest.OrderPath -NowUtc $healthFixedNow
        Assert-Success $run
        Assert-Equal 1 $run.ExitCode
        Assert-Equal 'rejected' $run.Document.status
        $entries = Get-HealthEntry -Environment $envTest
        Assert-Equal @('acct-a') @($entries | ForEach-Object { $_.account_name })
        Assert-Equal 'usage-limit' $entries[0].reason_code
        Assert-Equal 'test' $entries[0].profile
        Assert-True ([int]$entries[0].evidence.item_event_count -gt 0) 'evidence.item_event_count 應反映已有進度'
    }
    Test-Case 'E2E-TEST-ENV-SCOPE 其他類型不設定 PLAYWRIGHT_MCP_OUTPUT_DIR，紀錄不含 MCP 欄位' {
        $reviewExec = @((Get-Call -Environment $e1) | Where-Object { $_.subcommand -ceq 'exec' })[0]
        Assert-True ([string]::IsNullOrEmpty([string]$reviewExec.playwright_output_dir)) '審查不應帶 PLAYWRIGHT_MCP_OUTPUT_DIR'
        $record = Get-Record -Path $run1.Document.final.record_path
        foreach ($field in @('mcp_tool_calls', 'artifacts', 'mcp_stray_output', 'test_context_file')) {
            Assert-True ($null -eq $record.PSObject.Properties[$field]) ('審查紀錄不應有 ' + $field)
        }
    }
    Test-Case 'E2E-TASK-TYPE-UNSUPPORTED 未受理的 task_type（edit）：結束碼 2、RunTaskTypeUnsupported，沒有任何呼叫' {
        foreach ($type in @('edit')) {
            $envType = New-EntryEnvironment -Name ('task-' + $type)
            $runType = Invoke-Entry -Environment $envType -OrderPath (New-OrderFile -Environment $envType -Override @{ task_type = $type })
            Assert-Success $runType
            Assert-Equal 2 $runType.ExitCode
            Assert-Equal 'RunTaskTypeUnsupported' $runType.Document.error.code
            Assert-Equal 0 ((Get-Call -Environment $envType).Count)
        }
    }
    Test-Case 'E2E-PROFILE-BINDING 類型與檔位不符：結束碼 2、RunTaskProfileMismatch，沒有任何 codex 呼叫' {
        $envBind = New-EntryEnvironment -Name 'profile-bind'
        $runBind = Invoke-Entry -Environment $envBind -OrderPath (New-OrderFile -Environment $envBind -Override @{ profile = 'test' })
        Assert-Success $runBind
        Assert-Equal 2 $runBind.ExitCode
        Assert-Equal 'RunTaskProfileMismatch' $runBind.Document.error.code
        Assert-Equal 0 ((Get-Call -Environment $envBind).Count)
    }
    Test-Case 'E2E-ADVISE-REMOVED task_type advise 已移除：結束碼 2、RunTaskTypeUnsupported，沒有任何 codex 呼叫' {
        $envRemoved = New-EntryEnvironment -Name 'type-removed'
        $runRemoved = Invoke-Entry -Environment $envRemoved -OrderPath (New-OrderFile -Environment $envRemoved -Override @{ task_type = 'advise' })
        Assert-Success $runRemoved
        Assert-Equal 2 $runRemoved.ExitCode
        Assert-Equal 'RunTaskTypeUnsupported' $runRemoved.Document.error.code
        Assert-Equal 0 ((Get-Call -Environment $envRemoved).Count)
    }
}
finally {
    [Environment]::SetEnvironmentVariable('FAKE_CODEX_SCENARIO_DIR', $savedScenarioDir)
    [Environment]::SetEnvironmentVariable('FAKE_API_TOKEN', $savedFakeToken)
    $exitCode = Complete-TestRun
}
exit $exitCode
