#Requires -Version 7.0
[CmdletBinding()]
param()

# agy 入口（scripts\Invoke-AgyRun.ps1）的端對端測試：以假 agy 執行，涵蓋審查、事實校閱、各種失敗與拒絕。不呼叫服務端。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$entryPath = Join-Path $scriptsRoot 'Invoke-AgyRun.ps1'
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $PSScriptRoot 'agy-run-fixtures\AgyTestHelpers.ps1')
. (Join-Path $scriptsRoot 'run-common\00-common.ps1')
. (Join-Path $scriptsRoot 'run-common\15-liveness.ps1')
$hostPath = [Environment]::ProcessPath
$fence = '```'

function New-ReviewReportText {
    param([string]$Severity = 'Minor')
    return "# 審查報告`n`n## 總覽`n`n審查者: Agy agy-review；model: gemini-fake-model，effort: high`n`n結論：pass`n`n## Finding manifest`n`n${fence}json`n" +
    '{"schema":"codex-run.review-findings.v1","findings":[{"id":"F-001","severity":"' + $Severity + '","status":"open","summary":"範例"}]}' + "`n${fence}`n`n## 例外回報`n`n無`n"
}
function New-EntryEnvironment {
    param([string]$Name)
    $base = New-TestDirectory -Name $Name
    $exec = Join-Path $base 'exec'
    $aiRoot = Join-Path $base 'ai'
    $machineDirectory = Join-Path $base 'machine'
    Write-TestUtf8 -Path (Join-Path $exec 'src\a.txt') -Text "alpha`n"
    Write-TestUtf8 -Path (Join-Path $exec 'role.md') -Text '# role'
    Write-TestUtf8 -Path (Join-Path $exec 'design.md') -Text '# design'
    Write-TestUtf8 -Path (Join-Path $aiRoot 'instructions.md') -Text '# rules'
    $reportRoot = Join-Path $exec '.local\ai-sessions\report\line-a'
    $null = [IO.Directory]::CreateDirectory($reportRoot)
    $scenarios = Join-Path $base 'scenarios'
    return [pscustomobject]@{
        Base = $base; Exec = $exec; AiRoot = $aiRoot; ReportRoot = $reportRoot; MachineDirectory = $machineDirectory
        Machine = (New-TestMachineConfig -Directory $machineDirectory); Registry = (New-AgyTestRegistry -Directory (Join-Path $base 'registry'))
        Scenarios = $scenarios; Agy = (New-FakeAgyCmd -Directory (Join-Path $base 'fake')); Health = (Join-Path $machineDirectory 'agy-health.json')
        SettingsPath = (Join-Path $base 'gemini\antigravity-cli\settings.json'); Ledger = (Join-Path $reportRoot 'cost-ledger.md')
    }
}
function Set-Scenario {
    param($Environment, [hashtable]$Scenario)
    $null = Set-AgyScenario -Directory $Environment.Scenarios -Scenario $Scenario
}
function New-OrderFile {
    param($Environment, [string]$TaskType = 'review', [string]$Profile = 'agy-review', [hashtable]$Override = @{}, [string]$Slug = 'review-p1')
    $setting = [ordered]@{
        schema = 'ai-agents.codex-run-order.v1'; line_slug = 'line-a'; dispatch_slug = $Slug; task_type = $TaskType; profile = $Profile
        role_file = (Join-Path $Environment.Exec 'role.md'); execution_root = $Environment.Exec; report_line_root = $Environment.ReportRoot
        report_name = 'review-report.md'; targets = @(($Environment.Exec + '\src\')); required_reads = @((Join-Path $Environment.Exec 'design.md'))
        cycle = [ordered]@{ id = 'line-a-review'; round = 1; role = 'review' }
    }
    if ($TaskType -ceq 'factcheck') { $setting['report_name'] = 'factcheck-report.md' }
    foreach ($key in $Override.Keys) { $setting[$key] = $Override[$key] }
    foreach ($key in @($setting.Keys)) { if ($null -eq $setting[$key]) { $setting.Remove($key) } }
    $path = Join-Path $Environment.Exec ('.local\ai-sessions\handoff\line-a\' + $Slug + '.md')
    Write-TestUtf8 -Path $path -Text ("# 派遣檔`n`n## 派遣設定`n`n${fence}json`n" + (ConvertTo-Json -InputObject $setting -Depth 6) + "`n${fence}`n`n## 任務`n`n執行。`n")
    return $path
}
function Invoke-Entry {
    param($Environment, [string]$OrderPath, [string]$AgyPath, [int]$TimeoutSeconds = 0, [string]$NowUtc, [switch]$NoSettings, [switch]$Stdin)
    [Environment]::SetEnvironmentVariable('FAKE_AGY_SCENARIO', (Join-Path $Environment.Scenarios 'scenario.json'))
    if ([string]::IsNullOrEmpty($AgyPath)) { $AgyPath = $Environment.Agy }
    $errPath = Join-Path $Environment.Base ('stderr-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
    $arguments = @('-NoProfile', '-File', $entryPath, '-DispatchFile', $OrderPath, '-AgyPath', $AgyPath, '-MachineConfigPath', $Environment.Machine, '-RegistryPath', $Environment.Registry, '-AiAgentsRoot', $Environment.AiRoot)
    if (-not $NoSettings) { $arguments += @('-SettingsPath', $Environment.SettingsPath) }
    if ($TimeoutSeconds -gt 0) { $arguments += @('-TimeoutSeconds', [string]$TimeoutSeconds) }
    if ($PSBoundParameters.ContainsKey('NowUtc')) { $arguments += @('-NowUtc', $NowUtc) }
    # 假 agy 經 cmd.exe 轉手，多行 prompt 無法以命令列引數傳遞，一律走標準輸入。
    $arguments += @('-PromptArgumentLimit', '0')
    $output = & $hostPath @arguments 2> $errPath
    $exitCode = $LASTEXITCODE
    $stdoutText = (@($output | ForEach-Object { [string]$_ }) -join "`n")
    $document = $null
    try { $document = ConvertFrom-Json -InputObject $stdoutText } catch { $document = $null }
    return [pscustomobject]@{ ExitCode = $exitCode; Stdout = $stdoutText; Document = $document; Stderr = (Get-Content -LiteralPath $errPath -Raw -ErrorAction SilentlyContinue) }
}
function Get-Record { param([string]$Path) return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json) }
function Assert-Json { param($Run) Assert-True ($null -ne $Run.Document) ('stdout 不是 JSON：' + $Run.Stdout + ' / stderr：' + $Run.Stderr) }
function Get-LedgerRow {
    param([string]$Path)
    if (-not [IO.File]::Exists($Path)) { return @() }
    return @(Get-Content -LiteralPath $Path | Where-Object { $_.StartsWith('| ', [StringComparison]::Ordinal) -and $_ -notmatch '^\| ---' -and -not $_.StartsWith('| 時間（UTC）', [StringComparison]::Ordinal) })
}

$savedFakeToken = [Environment]::GetEnvironmentVariable('FAKE_API_TOKEN')
[Environment]::SetEnvironmentVariable('FAKE_API_TOKEN', 'fixture-token-must-not-reach-agy')
try {
    # ---------- 成功審查 ----------
    $e1 = New-EntryEnvironment -Name 'success'
    Set-Scenario -Environment $e1 -Scenario @{ response = (New-ReviewReportText) }
    $run1 = Invoke-Entry -Environment $e1 -OrderPath (New-OrderFile -Environment $e1)
    Test-Case 'AE01 成功審查：結束碼 0、status=success、報告由入口依 response 寫入該次專屬輸出目錄' {
        Assert-Json $run1
        Assert-Equal 0 $run1.ExitCode
        Assert-Equal 'success' $run1.Document.status
        Assert-Equal 'ai-agents.agy-run-result.v1' $run1.Document.schema
        Assert-True ($null -eq $run1.Document.error) 'error 應為 null'
        $attempt = $run1.Document.attempt
        Assert-True ($attempt.run_key -cmatch '^review-p1-\d{8}T\d{9}Z-[0-9a-f]{6}$') ('runKey 格式：' + $attempt.run_key)
        Assert-Equal (Join-Path $e1.ReportRoot ('runs\' + $attempt.run_key + '\review-report.md')) $attempt.report_path
        Assert-Equal (New-ReviewReportText) ([IO.File]::ReadAllText($attempt.report_path)) '報告內容應等於 response'
        Assert-Equal $true $attempt.review_report_check.valid
        Assert-Equal 'gemini-fake-model' $attempt.model
        Assert-Equal 'high' $attempt.effort
    }
    Test-Case 'AE02 啟動命令列：plan 模式、model 與 effort、--settings、stream-json、不含 --sandbox 與略過權限旗標，工作目錄為 execution_root' {
        $call = @(Get-AgyCall -Directory $e1.Scenarios)[0]
        $argument = @($call.args)
        Assert-Equal 'gemini-fake-model' $argument[([array]::IndexOf($argument, '--model') + 1)]
        Assert-Equal 'high' $argument[([array]::IndexOf($argument, '--effort') + 1)]
        Assert-Equal 'plan' $argument[([array]::IndexOf($argument, '--mode') + 1)]
        Assert-Equal 'stream-json' $argument[([array]::IndexOf($argument, '--output-format') + 1)]
        Assert-True ($argument -contains '--print-timeout') '缺 --print-timeout'
        Assert-True (($argument -join ' ') -notmatch 'sandbox|dangerously') '不得有 --sandbox 與略過權限旗標'
        Assert-Equal $e1.Exec $call.cwd
        Assert-True ($argument -contains '--add-dir') '審查應附 --add-dir'
        Assert-Equal @('--input-format', 'stream-json', '-p=') @($argument[-3..-1])
    }
    Test-Case 'AE03 每次注入的 deny 設定檔：write_file 與 command 全部拒絕，位於該次輸出目錄' {
        $call = @(Get-AgyCall -Directory $e1.Scenarios)[0]
        Assert-Equal (Join-Path $e1.ReportRoot ('runs\' + $run1.Document.attempt.run_key + '\agy-settings.json')) $call.settings_path
        $settings = ConvertFrom-Json -InputObject $call.settings_content
        Assert-Equal @('write_file(*)', 'command(*)') @($settings.permissions.deny)
    }
    Test-Case 'AE03b 非 test 且不在連結 worktree：注入的設定檔就是固定的 deny-only 文字（沒有 allow 項目，更不是 allow:[null]），紀錄的 read_allow_rules 為空陣列' {
        $call = @(Get-AgyCall -Directory $e1.Scenarios)[0]
        Assert-Equal '{"permissions":{"deny":["write_file(*)","command(*)"]}}' ([string]$call.settings_content)
        $record = Get-Record -Path $run1.Document.attempt.record_path
        Assert-True ($null -ne $record.PSObject.Properties['read_allow_rules']) '紀錄應有 read_allow_rules'
        Assert-Equal 0 @($record.read_allow_rules).Count
    }
    Test-Case 'AE04 prompt 經 stdin 到達：含 LineContext、輸出目錄、報告檔、盤點檔、審查者行與角色檔' {
        $stdin = ConvertFrom-Json -InputObject (@(Get-AgyCall -Directory $e1.Scenarios)[0].stdin_text)
        Assert-Equal 'user' $stdin.event
        $prompt = [string]$stdin.message.content
        foreach ($fragment in @('LineContext', '- lineSlug: line-a', ('輸出目錄: ' + (Split-Path -Parent $run1.Document.attempt.report_path)), '工作樹盤點檔: ', '審查者: Agy agy-review；model: gemini-fake-model，effort: high', (Join-Path $e1.Exec 'role.md'), (Join-Path $e1.AiRoot 'instructions.md'))) {
            Assert-True $prompt.Contains($fragment) ('prompt 缺少：' + $fragment)
        }
    }
    Test-Case 'AE05 機密環境變數不到達 agy' {
        $call = @(Get-AgyCall -Directory $e1.Scenarios)[0]
        Assert-True (@($call.env_names) -notcontains 'FAKE_API_TOKEN') '機密環境變數不得到達 agy'
    }
    Test-Case 'AE06 執行紀錄：欄位齊備、初稿在 agy 結束前寫出、雜湊與來源狀態' {
        $record = Get-Record -Path $run1.Document.attempt.record_path
        Assert-Equal 'ai-agents.codex-run-record.v1' $record.schema
        Assert-Equal 'antigravity' $record.executor_platform
        Assert-Equal 'agy-review' $record.executor_id
        Assert-Equal 'agy' $record.account.name
        Assert-Equal 'plan' $record.mode
        Assert-Equal 'not-used' $record.sandbox
        Assert-Equal 'ok' $record.permission_preflight
        Assert-Equal 'success' $record.result
        Assert-Equal 0 ([int]$record.exit_code)
        Assert-Equal $false $record.source_changed
        Assert-Equal 'recorded' $record.usage.status
        Assert-Equal (Get-RunSha256File -Path (Join-Path $e1.Exec '.local\ai-sessions\handoff\line-a\review-p1.md')) $record.dispatch_file.sha256
        Assert-Equal $record.dispatch_file.sha256 $record.dispatch_file.sha256_end
        Assert-Equal $false $run1.Document.attempt.dispatch_changed
        Assert-True ($record.report.exists -eq $true -and [long]$record.report.bytes -gt 0) 'report 欄位'
        $draft = Get-Record -Path (Join-Path $e1.Scenarios 'record-draft.json')
        Assert-True ($null -eq $draft.ended_utc -and $null -eq $draft.result) '初稿應在 agy 結束前寫出（ended_utc 與 result 尚為 null）'
        Assert-Equal $record.run_key $draft.run_key
    }
    Test-Case 'AE07 成本列：帳號欄為 agy，每次執行一列' {
        $rows = @(Get-LedgerRow -Path $e1.Ledger)
        Assert-Equal 1 $rows.Count
        Assert-True $rows[0].Contains('account=agy;') ('成本列備註應含帳號 agy：' + $rows[0])
        Assert-True $rows[0].Contains('review-p1') '成本列應含 dispatch slug'
    }
    Test-Case 'AE08 stdout 只有單一 JSON 結果文件，stderr 有診斷行' {
        Assert-Equal 1 @($run1.Stdout -split "`n" | Where-Object { $_.Length -gt 0 }).Count
        Assert-True $run1.Stderr.Contains('[agy-run]') 'stderr 應有診斷行'
    }

    # ---------- 事實校閱 ----------
    $e2 = New-EntryEnvironment -Name 'factcheck'
    Set-Scenario -Environment $e2 -Scenario @{ response = '# 事實校閱' }
    $run2 = Invoke-Entry -Environment $e2 -OrderPath (New-OrderFile -Environment $e2 -TaskType 'factcheck' -Profile 'agy-factcheck' -Slug 'factcheck-p1')
    Test-Case 'AE09 事實校閱成功：不做審查報告結構檢查、不產生工作樹盤點' {
        Assert-Json $run2
        Assert-Equal 'success' $run2.Document.status
        Assert-True ($null -eq $run2.Document.attempt.review_report_check) '事實校閱沒有審查報告檢查'
        $prompt = [string](ConvertFrom-Json -InputObject (@(Get-AgyCall -Directory $e2.Scenarios)[0].stdin_text)).message.content
        Assert-True (-not $prompt.Contains('工作樹盤點檔')) '不應列盤點檔'
        Assert-True $prompt.Contains('執行者: Agy agy-factcheck') '應使用執行者標籤'
    }

    # ---------- 審查報告結構不合 ----------
    $e3 = New-EntryEnvironment -Name 'badreview'
    Set-Scenario -Environment $e3 -Scenario @{ response = '只有一句話，沒有 manifest' }
    $run3 = Invoke-Entry -Environment $e3 -OrderPath (New-OrderFile -Environment $e3)
    Test-Case 'AE10 審查報告結構不合：入口仍回成功並附 review_report_check.valid=false 供協調者判定' {
        Assert-Json $run3
        Assert-Equal 'success' $run3.Document.status
        Assert-Equal $false $run3.Document.attempt.review_report_check.valid
        Assert-True (@($run3.Document.attempt.review_report_check.errors).Count -gt 0) '應列出錯誤'
    }

    # ---------- 失敗種類 ----------
    $e4 = New-EntryEnvironment -Name 'denied'
    Set-Scenario -Environment $e4 -Scenario @{ response = '被擋'; denied_actions = @(@{ action = 'write_file'; display_name = 'Edit' }) }
    $run4 = Invoke-Entry -Environment $e4 -OrderPath (New-OrderFile -Environment $e4)
    Test-Case 'AE11 權限被拒：結束碼 1、failed、permission-skipped、紀錄含訊號，不寫健康記錄' {
        Assert-Json $run4
        Assert-Equal 1 $run4.ExitCode
        Assert-Equal 'failed' $run4.Document.status
        Assert-Equal 'permission-skipped' $run4.Document.attempt.failure_reason
        Assert-Equal 'denied_actions' $run4.Document.attempt.permission_skip_signal
        Assert-Equal 'permission-skipped' (Get-Record -Path $run4.Document.attempt.record_path).failure_reason
        Assert-True (-not (Test-Path -LiteralPath $e4.Health)) '權限被拒不寫健康記錄'
    }
    $e4b = New-EntryEnvironment -Name 'denied-target'
    $deniedPath = Join-Path $e4b.Base 'main\AGENTS.local.md'
    # agy 的真實格式：引號內是 Go %q 跳脫的字串（反斜線加倍），後段的目標沒有跳脫。
    $deniedMessage = 'permission check failed for read_file "' + $deniedPath.Replace('\', '\\') + '": user denied permission for read_file(' + $deniedPath + ')' + "`nDo not attempt to circumvent this denial by rephrasing the command."
    Set-Scenario -Environment $e4b -Scenario @{ response = '被擋'; tool_errors = @(@{ tool_name = 'read_file'; message = $deniedMessage }) }
    $run4b = Invoke-Entry -Environment $e4b -OrderPath (New-OrderFile -Environment $e4b)
    Test-Case 'AE11b 權限被拒的目標：結果文件與執行紀錄的 permission_denied_targets 含 <tool>(<target>)，stderr 逐一列出被拒目標' {
        Assert-Json $run4b
        Assert-Equal 'permission-skipped' $run4b.Document.attempt.failure_reason
        $expectedTarget = 'read_file(' + $deniedPath + ')'
        Assert-Equal @($expectedTarget) @($run4b.Document.attempt.permission_denied_targets)
        Assert-Equal @($expectedTarget) @((Get-Record -Path $run4b.Document.attempt.record_path).permission_denied_targets)
        Assert-True $run4b.Stderr.Contains('[agy-run] 權限被拒：' + $expectedTarget) ('stderr 應列出被拒目標：' + $run4b.Stderr)
        Assert-Equal 0 @($run4.Document.attempt.permission_denied_targets).Count
        Assert-Equal 0 @((Get-Record -Path $run4.Document.attempt.record_path).permission_denied_targets).Count
    }
    $e5 = New-EntryEnvironment -Name 'empty'
    Set-Scenario -Environment $e5 -Scenario @{ response = '' }
    $run5 = Invoke-Entry -Environment $e5 -OrderPath (New-OrderFile -Environment $e5)
    Test-Case 'AE12 response 空白：failed、response-empty，沒有報告檔' {
        Assert-Equal 1 $run5.ExitCode
        Assert-Equal 'response-empty' $run5.Document.attempt.failure_reason
        Assert-True (-not (Test-Path -LiteralPath $run5.Document.attempt.report_path)) '失敗時不寫報告'
    }
    $e6 = New-EntryEnvironment -Name 'nonzero'
    Set-Scenario -Environment $e6 -Scenario @{ response = (New-ReviewReportText); exit_code = 7 }
    $run6 = Invoke-Entry -Environment $e6 -OrderPath (New-OrderFile -Environment $e6)
    Test-Case 'AE13 結束碼非零：failed、nonzero-exit' {
        Assert-Equal 1 $run6.ExitCode
        Assert-Equal 'nonzero-exit' $run6.Document.attempt.failure_reason
        Assert-Equal 7 ([int](Get-Record -Path $run6.Document.attempt.record_path).exit_code)
    }
    # 連結 worktree：審查者依 Config Hierarchy 讀主工作樹根目錄的本機設定檔，注入的設定檔放行這兩個檔案的單檔 read_file。
    $e6b = New-EntryEnvironment -Name 'linked-worktree'
    $gitRoot = New-TestDirectory -Name 'agy-entry-linked-git'
    $repo = New-TestGitRepository -Directory $gitRoot -WithWorktree
    $mainAgentsLocal = Join-Path $repo.Root 'AGENTS.local.md'
    $mainStyle = Join-Path $repo.Root '.local\ai-context\csharp-style-project.md'
    Write-TestUtf8 -Path $mainAgentsLocal -Text '# local'
    Write-TestUtf8 -Path $mainStyle -Text '# style'
    Write-TestUtf8 -Path (Join-Path $repo.Worktree 'src\a.txt') -Text "alpha`n"
    Write-TestUtf8 -Path (Join-Path $repo.Worktree 'role.md') -Text '# role'
    Write-TestUtf8 -Path (Join-Path $repo.Worktree 'design.md') -Text '# design'
    $e6b.Exec = $repo.Worktree
    $e6b.ReportRoot = Join-Path $repo.Worktree '.local\ai-sessions\report\line-a'
    $null = [IO.Directory]::CreateDirectory($e6b.ReportRoot)
    Set-Scenario -Environment $e6b -Scenario @{ response = (New-ReviewReportText) }
    $run6b = Invoke-Entry -Environment $e6b -OrderPath (New-OrderFile -Environment $e6b)
    Test-Case 'AE13b 在連結 worktree 執行：注入的設定檔 allow 只含主工作樹根目錄兩個本機設定檔的單檔 read_file，deny 不變，紀錄 read_allow_rules 與之相同' {
        Assert-Json $run6b
        Assert-Equal 'success' $run6b.Document.status
        $expectedRules = @(('read_file(' + $mainAgentsLocal + ')'), ('read_file(' + $mainStyle + ')'))
        $call = @(Get-AgyCall -Directory $e6b.Scenarios)[0]
        $settings = ConvertFrom-Json -InputObject ([string]$call.settings_content)
        Assert-Equal @('write_file(*)', 'command(*)') @($settings.permissions.deny)
        Assert-Equal $expectedRules @($settings.permissions.allow)
        Assert-Equal $expectedRules @((Get-Record -Path $run6b.Document.attempt.record_path).read_allow_rules)
        $argument = @($call.args)
        Assert-True (-not (@($argument | Where-Object { $_ -ceq $repo.Root }).Count -gt 0)) '不得把主工作樹根目錄加入 --add-dir'
    }
    $e7 = New-EntryEnvironment -Name 'srcchange'
    Set-Scenario -Environment $e7 -Scenario @{ response = (New-ReviewReportText); modify_target = (Join-Path $e7.Exec 'src\a.txt') }
    $run7 = Invoke-Entry -Environment $e7 -OrderPath (New-OrderFile -Environment $e7)
    Test-Case 'AE14 審查期間來源被改：failed、source-changed，紀錄 source_changed 為 true' {
        Assert-Equal 1 $run7.ExitCode
        Assert-Equal 'source-changed' $run7.Document.attempt.failure_reason
        Assert-Equal $true (Get-Record -Path $run7.Document.attempt.record_path).source_changed
    }
    $e7b = New-EntryEnvironment -Name 'dispatchchanged'
    $order7b = New-OrderFile -Environment $e7b
    $healthText = ConvertTo-Json -InputObject ([ordered]@{ schema = 'ai-agents.agy-health.v1'; entries = @([ordered]@{ reason_code = 'usage-limit'; executor_id = 'agy-review'; model = 'gemini-fake-model'; recorded_at_utc = '2026-01-01T00:00:00Z'; expires_at_utc = '2099-01-01T00:00:00Z'; expires_basis = 'default' }) }) -Depth 6
    Write-TestUtf8 -Path $e7b.Health -Text $healthText
    Set-Scenario -Environment $e7b -Scenario @{ response = (New-ReviewReportText); modify_target = $order7b }
    $run7b = Invoke-Entry -Environment $e7b -OrderPath $order7b
    Test-Case 'AE14b 派遣檔在執行中被改寫：failed、dispatch-changed，報告保留，健康記錄仍依服務端的成功清除' {
        Assert-Json $run7b
        Assert-Equal 1 $run7b.ExitCode
        Assert-Equal 'failed' $run7b.Document.status
        Assert-Equal 'dispatch-changed' $run7b.Document.attempt.failure_reason
        Assert-Equal $true $run7b.Document.attempt.dispatch_changed
        Assert-True ($null -eq $run7b.Document.attempt.review_report_check) '改判後不做審查報告檢查'
        Assert-True (Test-Path -LiteralPath $run7b.Document.attempt.report_path) '報告應保留'
        $record = Get-Record -Path $run7b.Document.attempt.record_path
        Assert-Equal 'dispatch-changed' $record.failure_reason
        Assert-True ($record.dispatch_file.sha256_end -cne $record.dispatch_file.sha256) 'sha256_end 應不同'
        Assert-Equal (Get-RunSha256File -Path $order7b) $record.dispatch_file.sha256_end
        Assert-True $run7b.Stderr.Contains('派遣檔在執行中被修改') ('stderr 應有診斷行：' + $run7b.Stderr)
        Assert-Equal 0 @((Get-Content -LiteralPath $e7b.Health -Raw | ConvertFrom-Json).entries).Count '健康記錄應清除'
    }
    $e7c = New-EntryEnvironment -Name 'dispatchdeleted'
    $order7c = New-OrderFile -Environment $e7c
    Set-Scenario -Environment $e7c -Scenario @{ response = (New-ReviewReportText); delete_target = $order7c }
    $run7c = Invoke-Entry -Environment $e7c -OrderPath $order7c
    Test-Case 'AE14c 派遣檔在執行中被刪除：入口照常寫完紀錄，sha256_end 為 null、dispatch-changed' {
        Assert-Json $run7c
        Assert-Equal 1 $run7c.ExitCode
        Assert-True (-not (Test-Path -LiteralPath $order7c)) '前提：派遣檔已刪除'
        Assert-Equal $true $run7c.Document.attempt.dispatch_changed
        $record = Get-Record -Path $run7c.Document.attempt.record_path
        Assert-True ($null -ne $record.ended_utc) 'ended_utc'
        Assert-True ($null -eq $record.dispatch_file.sha256_end) 'sha256_end 應為 null'
        Assert-Equal 'dispatch-changed' $record.failure_reason
        Assert-True (Test-Path -LiteralPath $run7c.Document.attempt.report_path) '報告應保留'
    }
    $e7d = New-EntryEnvironment -Name 'dispatch-and-source'
    $order7d = New-OrderFile -Environment $e7d
    Set-Scenario -Environment $e7d -Scenario @{ response = (New-ReviewReportText); modify_target = (Join-Path $e7d.Exec 'src\a.txt'); delete_target = $order7d }
    $run7d = Invoke-Entry -Environment $e7d -OrderPath $order7d
    Test-Case 'AE14d 來源與派遣檔同時被改：source-changed 優先，dispatch_changed 仍為 true' {
        Assert-Equal 'source-changed' $run7d.Document.attempt.failure_reason
        Assert-Equal $true $run7d.Document.attempt.dispatch_changed
    }
    $e8 = New-EntryEnvironment -Name 'timeout'
    Set-Scenario -Environment $e8 -Scenario @{ response = (New-ReviewReportText); hang_seconds = 60 }
    $run8 = Invoke-Entry -Environment $e8 -OrderPath (New-OrderFile -Environment $e8) -TimeoutSeconds 4
    Test-Case 'AE15 逾時：failed、timeout，行程被終止，紀錄 terminated_by_entry 為 timeout' {
        Assert-Equal 1 $run8.ExitCode
        Assert-Equal 'timeout' $run8.Document.attempt.failure_reason
        Assert-Equal 'timeout' (Get-Record -Path $run8.Document.attempt.record_path).terminated_by_entry
        $fakePid = [int](Get-Content -LiteralPath (Join-Path $e8.Scenarios 'pid.txt') -Raw)
        $gone = Wait-TestCondition -Condition { $null -eq (Get-Process -Id $fakePid -ErrorAction SilentlyContinue) } -TimeoutSeconds 30 -IntervalMilliseconds 100
        Assert-True $gone '假 agy 應已被終止'
    }
    $e9 = New-EntryEnvironment -Name 'unauth'
    Set-Scenario -Environment $e9 -Scenario @{ status = 'ERROR'; response = ''; error = 'UNAUTHENTICATED: login required'; exit_code = 1 }
    $run9 = Invoke-Entry -Environment $e9 -OrderPath (New-OrderFile -Environment $e9)
    Test-Case 'AE16 登入失效：結束碼 1、failed、unauthorized、附重新登入提示，不寫健康記錄' {
        Assert-Equal 1 $run9.ExitCode
        Assert-Equal 'unauthorized' $run9.Document.attempt.failure_reason
        Assert-True ($null -ne $run9.Document.attempt.relogin_hint) '應附重新登入提示'
        Assert-True ($run9.Stderr.Contains('agy') -and $run9.Stderr.Contains('登入')) 'stderr 應提示重新登入'
        Assert-True (-not (Test-Path -LiteralPath $e9.Health)) '登入失效不寫健康記錄'
    }
    $e10 = New-EntryEnvironment -Name 'launchfail'
    $brokenAgy = Join-Path $e10.Base 'broken\agy.exe'
    Write-TestUtf8 -Path $brokenAgy -Text 'not an executable'
    Set-Scenario -Environment $e10 -Scenario @{ response = 'x' }
    $run10 = Invoke-Entry -Environment $e10 -OrderPath (New-OrderFile -Environment $e10) -AgyPath $brokenAgy
    Test-Case 'AE17 agy 行程無法啟動：failed、launch-failed，仍寫紀錄與成本列' {
        Assert-Json $run10
        Assert-Equal 1 $run10.ExitCode
        Assert-Equal 'launch-failed' $run10.Document.attempt.failure_reason
        Assert-True ($null -eq (Get-Record -Path $run10.Document.attempt.record_path).exit_code) '沒有結束碼'
        Assert-Equal 1 @(Get-LedgerRow -Path $e10.Ledger).Count
    }

    # ---------- 服務端拒絕 ----------
    $e11 = New-EntryEnvironment -Name 'usagelimit'
    Set-Scenario -Environment $e11 -Scenario @{ status = 'ERROR'; response = ''; error = 'RESOURCE_EXHAUSTED: quota exceeded, resets at 2099-01-01T00:00:00Z'; exit_code = 1 }
    $run11 = Invoke-Entry -Environment $e11 -OrderPath (New-OrderFile -Environment $e11) -NowUtc '2026-12-01T00:00:00Z'
    Test-Case 'AE18 額度用完：結束碼 4、rejected、健康記錄寫入 usage-limit 與服務端重設時間，fallback.selection 附選派結果' {
        Assert-Json $run11
        Assert-Equal 4 $run11.ExitCode
        Assert-Equal 'rejected' $run11.Document.status
        Assert-Equal 'AgyRejectedByService' $run11.Document.error.code
        Assert-Equal 'usage-limit' $run11.Document.attempt.rejection_kind
        Assert-True (Test-Path -LiteralPath $e11.Health) '應寫入健康記錄'
        $health = Get-Content -LiteralPath $e11.Health -Raw | ConvertFrom-Json
        Assert-Equal 'ai-agents.agy-health.v1' $health.schema
        $entry = @($health.entries)[0]
        Assert-Equal 'usage-limit' $entry.reason_code
        Assert-Equal 'agy-review' $entry.executor_id
        Assert-Equal 'reset-time' $entry.expires_basis
        Assert-True ([DateTimeOffset]$entry.expires_at_utc -eq [DateTimeOffset]::Parse('2099-01-01T00:00:00Z')) '到期時間應取服務端重設時間'
        Assert-True ($null -ne $run11.Document.fallback) 'fallback 應附選派結果'
        Assert-Equal 'ai-agents.executor-selection.v1' ([string]$run11.Document.fallback.selection.schema)
        Assert-Equal 'agy-review' $run11.Document.fallback.unavailable_executor
        $selection11 = $run11.Document.fallback.selection
        Assert-Equal 'selected' $selection11.status
        Assert-Equal 'codex-review' $selection11.executor.id
        Assert-Equal @('external-review') @($selection11.labels.tags) 'review 以 external-review 標籤重新選派'
        Assert-Equal 0 @($selection11.unmetPreferences).Count
    }
    $e11b = New-EntryEnvironment -Name 'usagelimit-omitted'
    $registry11b = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($e11b.Registry)) -AsHashTable -Depth 20
    $registry11b['executors'] = @($registry11b['executors'] | Where-Object { $_['id'] -cne 'codex-review' })
    Write-TestUtf8 -Path $e11b.Registry -Text (ConvertTo-Json -InputObject $registry11b -Depth 20)
    Set-Scenario -Environment $e11b -Scenario @{ status = 'ERROR'; response = ''; error = 'RESOURCE_EXHAUSTED: quota exceeded, resets at 2099-01-01T00:00:00Z'; exit_code = 1 }
    $run11b = Invoke-Entry -Environment $e11b -OrderPath (New-OrderFile -Environment $e11b) -NowUtc '2026-12-01T00:00:00Z'
    Test-Case 'AE18b 額度用完且登錄表沒有其他外部審查者：fallback.selection 為 omitted，不選 Claude 執行者補審' {
        Assert-Json $run11b
        Assert-Equal 4 $run11b.ExitCode
        Assert-Equal 'agy-review' $run11b.Document.fallback.unavailable_executor
        $selection11b = $run11b.Document.fallback.selection
        Assert-Equal 'omitted' $selection11b.status
        Assert-True ($null -eq $selection11b.executor) 'omitted 時不應選出任何執行者'
        Assert-Equal @('external-review') @($selection11b.labels.tags)
    }
    $e12 = New-EntryEnvironment -Name 'usagelimit-default'
    Set-Scenario -Environment $e12 -Scenario @{ status = 'ERROR'; response = ''; error = 'QUOTA_EXHAUSTED'; exit_code = 1 }
    $run12 = Invoke-Entry -Environment $e12 -OrderPath (New-OrderFile -Environment $e12) -NowUtc '2026-12-01T00:00:00Z'
    Test-Case 'AE19 額度用完沒有重設時間：到期為記錄時間加 1 小時' {
        Assert-Equal 4 $run12.ExitCode
        $entry = @((Get-Content -LiteralPath $e12.Health -Raw | ConvertFrom-Json).entries)[0]
        Assert-Equal 'default' $entry.expires_basis
        Assert-True ([DateTimeOffset]$entry.expires_at_utc -eq [DateTimeOffset]::Parse('2026-12-01T01:00:00Z')) '到期時間應為 +1 小時'
    }
    $e13 = New-EntryEnvironment -Name 'modelreject'
    Set-Scenario -Environment $e13 -Scenario @{ status = 'ERROR'; response = ''; error = 'invalid model selection (--model "x"): model x is not recognized as a known model or custom model in settings'; exit_code = 1 }
    $run13 = Invoke-Entry -Environment $e13 -OrderPath (New-OrderFile -Environment $e13) -NowUtc '2026-12-01T00:00:00Z'
    Test-Case 'AE20 model 不支援：結束碼 4、健康記錄為 model-not-supported 並記錄 model，到期為 +24 小時' {
        Assert-Equal 4 $run13.ExitCode
        Assert-Equal 'model-not-supported' $run13.Document.attempt.rejection_kind
        $entry = @((Get-Content -LiteralPath $e13.Health -Raw | ConvertFrom-Json).entries)[0]
        Assert-Equal 'model-not-supported' $entry.reason_code
        Assert-Equal 'gemini-fake-model' $entry.model
        Assert-True ([DateTimeOffset]$entry.expires_at_utc -eq [DateTimeOffset]::Parse('2026-12-02T00:00:00Z')) '到期時間應為 +24 小時'
    }
    Test-Case 'AE21 同一 model 之後成功：清除該 model 的 model-not-supported 記錄' {
        Set-Scenario -Environment $e13 -Scenario @{ response = (New-ReviewReportText) }
        $retry = Invoke-Entry -Environment $e13 -OrderPath (New-OrderFile -Environment $e13 -Slug 'review-p2') -NowUtc '2026-12-01T00:10:00Z'
        Assert-Equal 0 $retry.ExitCode
        $health = Get-Content -LiteralPath $e13.Health -Raw | ConvertFrom-Json
        Assert-Equal 0 @($health.entries).Count
    }

    # ---------- 已移除的 advise ----------
    $e14 = New-EntryEnvironment -Name 'type-removed'
    Set-Scenario -Environment $e14 -Scenario @{ response = 'x' }
    $run14 = Invoke-Entry -Environment $e14 -OrderPath (New-OrderFile -Environment $e14 -TaskType 'advise' -Profile 'agy-factcheck' -Slug 'removed-p1')
    Test-Case 'AE22 task_type advise 已移除：結束碼 2、RunTaskTypeUnsupported，沒有啟動 agy、沒有輸出目錄' {
        Assert-Json $run14
        Assert-Equal 2 $run14.ExitCode
        Assert-Equal 'RunTaskTypeUnsupported' $run14.Document.error.code
        Assert-Equal 0 @(Get-AgyCall -Directory $e14.Scenarios).Count
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $e14.ReportRoot 'runs'))) '不得建立 runs 目錄'
    }

    # ---------- 啟動前停止 ----------
    $e18 = New-EntryEnvironment -Name 'unsafe-settings'
    Write-TestUtf8 -Path $e18.SettingsPath -Text '{"permissions":{"allow":["write_file(*)","read_file(*)"]}}'
    Set-Scenario -Environment $e18 -Scenario @{ response = (New-ReviewReportText) }
    $run18 = Invoke-Entry -Environment $e18 -OrderPath (New-OrderFile -Environment $e18)
    Test-Case 'AE26 全域設定含寫入類 allow 規則：結束碼 3、AgyPermissionRulesUnsafe，沒有啟動 agy、沒有輸出目錄' {
        Assert-Json $run18
        Assert-Equal 3 $run18.ExitCode
        Assert-Equal 'stopped' $run18.Document.status
        Assert-Equal 'AgyPermissionRulesUnsafe' $run18.Document.error.code
        Assert-True ([string]$run18.Document.error.message).Contains('write_file(*)') '訊息應列出規則'
        Assert-Equal 0 @(Get-AgyCall -Directory $e18.Scenarios).Count
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $e18.ReportRoot 'runs\review-p1*'))) '不得建立輸出目錄'
    }
    $e19 = New-EntryEnvironment -Name 'unparseable-settings'
    Write-TestUtf8 -Path $e19.SettingsPath -Text '{ broken'
    Set-Scenario -Environment $e19 -Scenario @{ response = (New-ReviewReportText) }
    $run19 = Invoke-Entry -Environment $e19 -OrderPath (New-OrderFile -Environment $e19)
    Test-Case 'AE27 全域設定無法解析：警告後仍執行，紀錄 permission_preflight 為 unknown' {
        Assert-Equal 0 $run19.ExitCode
        Assert-Equal 'unknown' (Get-Record -Path $run19.Document.attempt.record_path).permission_preflight
        Assert-True $run19.Stderr.Contains('無法解析') 'stderr 應警告'
    }
    $e20 = New-EntryEnvironment -Name 'noagy'
    Set-Scenario -Environment $e20 -Scenario @{ response = 'x' }
    $run20 = Invoke-Entry -Environment $e20 -OrderPath (New-OrderFile -Environment $e20) -AgyPath (Join-Path $e20.Base 'nowhere\agy.exe')
    Test-Case 'AE28 找不到 agy：結束碼 3、AgyNotInstalled' {
        Assert-Equal 3 $run20.ExitCode
        Assert-Equal 'AgyNotInstalled' $run20.Document.error.code
    }
    $e21 = New-EntryEnvironment -Name 'badorder'
    Set-Scenario -Environment $e21 -Scenario @{ response = 'x' }
    $run21 = Invoke-Entry -Environment $e21 -OrderPath (New-OrderFile -Environment $e21 -Override @{ targets = @((Join-Path $e21.Exec 'src\missing.txt')) })
    Test-Case 'AE29 派遣檔路徑不合格：結束碼 2、RunPathsInvalid，沒有啟動 agy' {
        Assert-Equal 2 $run21.ExitCode
        Assert-Equal 'RunPathsInvalid' $run21.Document.error.code
        Assert-Equal 0 @(Get-AgyCall -Directory $e21.Scenarios).Count
    }
    $run22 = Invoke-Entry -Environment $e21 -OrderPath (New-OrderFile -Environment $e21) -NowUtc 'not-a-time'
    Test-Case 'AE30 -NowUtc 無法解析：結束碼 2、RunNowUtcInvalid' {
        Assert-Equal 2 $run22.ExitCode
        Assert-Equal 'RunNowUtcInvalid' $run22.Document.error.code
    }
    $run23 = Invoke-Entry -Environment $e21 -OrderPath (New-OrderFile -Environment $e21 -Profile 'codex-review')
    Test-Case 'AE31 profile 不是 antigravity 執行者：結束碼 2、RunDispatchFileInvalid，沒有啟動 agy' {
        Assert-Equal 2 $run23.ExitCode
        Assert-Equal 'RunDispatchFileInvalid' $run23.Document.error.code
        Assert-Equal 0 @(Get-AgyCall -Directory $e21.Scenarios).Count
    }
    Test-Case 'AE-PROCESSES 一般成功執行：最終紀錄記有入口 owner（entry、pwsh、啟動時間不晚於 started_utc）與子行程 child（假 agy 的 cmd 殼）' {
        $record = Get-Record -Path $run1.Document.attempt.record_path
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
        $draft = Get-Record -Path (Join-Path $e1.Scenarios 'record-draft.json')
        Assert-Equal 'entry' $draft.processes.owner.role '初稿就記有入口 owner'
        Assert-Equal $record.processes.owner.pid $draft.processes.owner.pid
    }
    Test-Case 'AE-KILL-ENTRY 入口被強制終止：result 仍為 null，子行程仍存活時為待判定（owner gone、child alive），子行程也結束後仍為待判定（child gone）' {
        $eKill = New-EntryEnvironment -Name 'kill-entry'
        Set-Scenario -Environment $eKill -Scenario @{ response = (New-ReviewReportText); hang_seconds = 120 }
        $orderKill = New-OrderFile -Environment $eKill
        [Environment]::SetEnvironmentVariable('FAKE_AGY_SCENARIO', (Join-Path $eKill.Scenarios 'scenario.json'))
        $outPath = Join-Path $eKill.Base 'entry-out.txt'
        $entryArguments = @('-NoProfile', '-File', $entryPath, '-DispatchFile', $orderKill, '-AgyPath', $eKill.Agy, '-MachineConfigPath', $eKill.Machine, '-RegistryPath', $eKill.Registry, '-AiAgentsRoot', $eKill.AiRoot, '-SettingsPath', $eKill.SettingsPath, '-PromptArgumentLimit', '0')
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
            $pidFile = Join-Path $eKill.Scenarios 'pid.txt'
            $pidDeadline = [DateTime]::UtcNow.AddSeconds(30)
            while ([DateTime]::UtcNow -lt $pidDeadline -and -not [IO.File]::Exists($pidFile)) { Start-Sleep -Milliseconds 200 }
            Assert-True ([IO.File]::Exists($pidFile)) '假 agy 沒有寫出 PID 檔'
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
}
finally {
    [Environment]::SetEnvironmentVariable('FAKE_API_TOKEN', $savedFakeToken)
    [Environment]::SetEnvironmentVariable('FAKE_AGY_SCENARIO', $null)
}

exit (Complete-TestRun)
