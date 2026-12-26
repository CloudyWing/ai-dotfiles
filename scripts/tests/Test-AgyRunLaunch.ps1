#Requires -Version 7.0
[CmdletBinding()]
param()

# agy 入口的啟動層（agy-run\20-launch.ps1）：命令列組合、prompt 組成、行程啟動與逾時。以假 agy 執行，不呼叫服務端。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $PSScriptRoot 'agy-run-fixtures\AgyTestHelpers.ps1')
foreach ($name in @('00-common.ps1', '20-process.ps1', '56-test-login-rule.ps1', '57-test-target-rule.ps1')) { . (Join-Path $scriptsRoot ('run-common\' + $name)) }
. (Join-Path $scriptsRoot 'agy-run\10-order.ps1')
. (Join-Path $scriptsRoot 'agy-run\20-launch.ps1')
. (Join-Path $scriptsRoot 'agy-run\50-materialize.ps1')
. (Join-Path $scriptsRoot 'agy-run\60-mcp.ps1')

$work = New-TestDirectory -Name 'agy-launch'
$settingsFile = 'C:\work\run\agy-settings.json'

Test-Case 'L01 命令列固定組合與順序，prompt 以 -p=<prompt> 傳遞' {
    $launch = Get-AgyArgument -Model 'gemini-4-neon' -Effort 'high' -SettingsFile $settingsFile -TimeoutSeconds 1800 -Prompt 'hello'
    Assert-Equal @('--model', 'gemini-4-neon', '--effort', 'high', '--mode', 'plan', '--settings', $settingsFile, '--output-format', 'stream-json', '--print-timeout', '1740s', '-p=hello') @($launch.Argument)
    Assert-Equal 'argument' $launch.PromptMode
    Assert-True ($null -eq $launch.StdinText) '走參數時沒有 stdin'
}
Test-Case 'L02 不含 --sandbox，也不含任何略過權限的旗標' {
    $launch = Get-AgyArgument -Model 'gemini-4-neon' -Effort 'low' -SettingsFile $settingsFile -AddDir @('C:\a') -Prompt 'x'
    $joined = $launch.Argument -join ' '
    Assert-True (-not $joined.Contains('--sandbox')) '不得有 --sandbox'
    Assert-True (-not $joined.Contains('dangerously')) '不得有略過權限的旗標'
    Assert-True ($launch.Argument -contains 'plan') '必須是 plan 模式'
}
Test-Case 'L03 --print-timeout 為總時限減 60 秒，下限 60 秒' {
    Assert-True ((Get-AgyArgument -Model 'gemini-m' -Effort 'low' -SettingsFile $settingsFile -TimeoutSeconds 100 -Prompt 'x').Argument -contains '60s') '100 秒時限應為 60s'
    Assert-True ((Get-AgyArgument -Model 'gemini-m' -Effort 'low' -SettingsFile $settingsFile -TimeoutSeconds 5 -Prompt 'x').Argument -contains '60s') '下限 60s'
    Assert-True ((Get-AgyArgument -Model 'gemini-m' -Effort 'low' -SettingsFile $settingsFile -TimeoutSeconds 600 -Prompt 'x').Argument -contains '540s') '600 秒時限應為 540s'
}
Test-Case 'L04 --add-dir 逐一附加在 --print-timeout 之後、prompt 之前；--json-schema 緊接其後' {
    $launch = Get-AgyArgument -Model 'gemini-m' -Effort 'low' -SettingsFile $settingsFile -AddDir @('C:\a', 'C:\b') -JsonSchemaPath 'C:\s.json' -Prompt 'x'
    $argument = @($launch.Argument)
    $timeoutIndex = [array]::IndexOf($argument, '--print-timeout')
    Assert-Equal @('--add-dir', 'C:\a', '--add-dir', 'C:\b', '--json-schema', 'C:\s.json', '-p=x') @($argument[($timeoutIndex + 2)..($argument.Count - 1)])
}
Test-Case 'L05 prompt 超過上限時改走標準輸入：-p= 加 --input-format stream-json，stdin 為單行 JSON' {
    $prompt = "第一行`n第二行 `"引號`" \ 反斜線"
    $launch = Get-AgyArgument -Model 'gemini-m' -Effort 'low' -SettingsFile $settingsFile -Prompt $prompt -PromptArgumentLimit 5
    Assert-Equal 'stdin' $launch.PromptMode
    $tail = @($launch.Argument)[-3..-1]
    Assert-Equal @('--input-format', 'stream-json', '-p=') @($tail)
    Assert-True ($launch.StdinText.EndsWith("`n") -and ($launch.StdinText.TrimEnd("`n").Split("`n").Count -eq 1)) 'stdin 應為單行加換行'
    $parsed = ConvertFrom-Json -InputObject $launch.StdinText
    Assert-Equal 'user' $parsed.event
    Assert-Equal $prompt $parsed.message.content
}
Test-Case 'L06 prompt 恰等於上限時仍走參數' {
    Assert-Equal 'argument' (Get-AgyArgument -Model 'gemini-m' -Effort 'low' -SettingsFile $settingsFile -Prompt 'abcde' -PromptArgumentLimit 5).PromptMode
}
Test-Case 'L07 agy 找不到時 AgyNotInstalled、結束碼 3' {
    $caught = Assert-Throws -Script { Get-AgyPath -ConfiguredPath (Join-Path $work 'missing\agy.exe') } -Code 'AgyNotInstalled'
    Assert-Equal 3 ([int]$caught.Data['ExitCode'])
}
Test-Case 'L08 指定存在的 agy 路徑時回傳完整路徑' {
    $cmd = New-FakeAgyCmd -Directory (Join-Path $work 'fake08')
    Assert-Equal $cmd (Get-AgyPath -ConfiguredPath $cmd)
}

# 行程層：以假 agy 實際啟動
function Invoke-FakeAgy {
    param([string]$Name, [hashtable]$Scenario, [string]$StdinText = $null, [int]$TimeoutSeconds = 60, [string[]]$Argument = @('--model', 'gemini-m', '-p=hi'), [scriptblock]$OnStarted = $null)
    $directory = Join-Path $work $Name
    $cmd = New-FakeAgyCmd -Directory (Join-Path $directory 'fake')
    $scenarioPath = Set-AgyScenario -Directory (Join-Path $directory 'scn') -Scenario $Scenario
    $startedArgument = @{}
    if ($null -ne $OnStarted) { $startedArgument['OnStarted'] = $OnStarted }
    $process = Invoke-AgyProcess -AgyPath $cmd -Argument $Argument -StdinText $StdinText -StdoutPath (Join-Path $directory 'out\o.txt') -StderrPath (Join-Path $directory 'out\e.txt') -WorkingDirectory $directory -TimeoutSeconds $TimeoutSeconds -ExtraEnvironment @{ FAKE_AGY_SCENARIO = $scenarioPath } @startedArgument
    return [pscustomobject]@{ Process = $process; Directory = $directory; Calls = @(Get-AgyCall -Directory (Join-Path $directory 'scn')); Stdout = (Join-Path $directory 'out\o.txt'); Stderr = (Join-Path $directory 'out\e.txt'); ScenarioDir = (Join-Path $directory 'scn') }
}

Test-Case 'L09 行程啟動：stdout 與 stderr 位元組複製、結束碼回傳、引數原樣到達' {
    $run = Invoke-FakeAgy -Name 'p09' -Scenario @{ response = '你好 world'; stderr = '診斷文字'; exit_code = 3 } -Argument @('--model', 'gemini-m', '--settings', 'C:\a b\s.json', '-p=hi')
    Assert-Equal 3 ([int]$run.Process.ExitCode)
    Assert-True ($null -eq $run.Process.TerminatedBy) 'TerminatedBy 應為 null'
    $result = (Get-Content -LiteralPath $run.Stdout -Encoding UTF8 | Where-Object { $_ -like '*"event":"result"*' } | ForEach-Object { ConvertFrom-Json -InputObject $_ })[0]
    Assert-Equal '你好 world' $result.result.response
    Assert-Equal '診斷文字' ([IO.File]::ReadAllText($run.Stderr, (New-Object System.Text.UTF8Encoding -ArgumentList @($false))))
    Assert-Equal @('--model', 'gemini-m', '--settings', 'C:\a b\s.json', '-p=hi') @($run.Calls[0].args)
}
Test-Case 'L10 stdin 內容（含中文與換行）以 UTF-8 到達子行程' {
    $stdin = (ConvertTo-Json -Compress -InputObject ([ordered]@{ event = 'user'; message = [ordered]@{ content = "提示`n第二行" } })) + "`n"
    $run = Invoke-FakeAgy -Name 'p10' -Scenario @{ response = 'x' } -StdinText $stdin
    Assert-Equal $stdin $run.Calls[0].stdin_text
}
Test-Case 'L11 機密環境變數在啟動前移除，額外環境變數設到子行程' {
    $saved = [Environment]::GetEnvironmentVariable('FAKE_API_TOKEN')
    [Environment]::SetEnvironmentVariable('FAKE_API_TOKEN', 'fixture-secret')
    try {
        $run = Invoke-FakeAgy -Name 'p11' -Scenario @{ response = 'x' }
        $names = @($run.Calls[0].env_names)
        Assert-True ($names -contains 'FAKE_AGY_SCENARIO') '額外環境變數應存在'
        Assert-True ($names -notcontains 'FAKE_API_TOKEN') '機密環境變數不得到達 agy'
        Assert-True ($run.Process.RemovedEnvironmentVariable -contains 'FAKE_API_TOKEN') '應記錄被移除的名稱'
    }
    finally { [Environment]::SetEnvironmentVariable('FAKE_API_TOKEN', $saved) }
}
Test-Case 'L11b 名單新增的 8 個樣式各一個名稱在啟動前移除，PATHEXT、PSModulePath、GIT_CONFIG_COUNT 保留' {
    $denyNames = @('FIXA_MY_API_KEY', 'FIXA_APIKEY', 'FIXA_PRIVATE_KEY', 'FIXA_GH_PAT', 'FIXA_CONNECTION_STRING', 'FIXA_CONNSTR', 'DATABASE_URL', 'AWS_ACCESS_KEY_ID')
    $keepNames = @('GIT_CONFIG_COUNT')
    $saved = @{}
    foreach ($name in @($denyNames + $keepNames)) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
    foreach ($name in $denyNames) { [Environment]::SetEnvironmentVariable($name, 'fixture-value') }
    [Environment]::SetEnvironmentVariable('GIT_CONFIG_COUNT', '1')
    try {
        $run = Invoke-FakeAgy -Name 'p11b' -Scenario @{ response = 'x' }
        $names = @($run.Calls[0].env_names)
        foreach ($name in $denyNames) {
            Assert-True ($names -notcontains $name) ($name + ' 不得到達 agy')
            Assert-True ($run.Process.RemovedEnvironmentVariable -contains $name) ($name + ' 應記錄為被移除')
        }
        foreach ($kept in @('PATHEXT', 'PSModulePath', 'GIT_CONFIG_COUNT')) { Assert-True ($names -contains $kept) ($kept + ' 不應被移除') }
    }
    finally { foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) } }
}
Test-Case 'L12 逾時：終止整棵行程樹，TerminatedBy 為 timeout' {
    $started = [DateTime]::UtcNow
    $run = Invoke-FakeAgy -Name 'p12' -Scenario @{ response = 'x'; hang_seconds = 300 } -TimeoutSeconds 3
    Assert-Equal 'timeout' $run.Process.TerminatedBy
    Assert-True (([DateTime]::UtcNow - $started).TotalSeconds -lt 40) '應在時限後很快結束'
    $fakePid = [int](Get-Content -LiteralPath (Join-Path $run.ScenarioDir 'pid.txt') -Raw)
    $gone = Wait-TestCondition -Condition { $null -eq (Get-Process -Id $fakePid -ErrorAction SilentlyContinue) } -TimeoutSeconds 30 -IntervalMilliseconds 100
    Assert-True $gone '假 agy 行程應已被終止'
}
Test-Case 'L12-ONSTARTED -OnStarted 在子行程啟動後被呼叫一次，收到已啟動的 Process，輸出與結束碼不受影響' {
    $script:onStartedCalls = New-Object 'System.Collections.Generic.List[object]'
    $callback = { param($Started) $script:onStartedCalls.Add([pscustomobject]@{ IsProcess = ($Started -is [System.Diagnostics.Process]); Id = $Started.Id }) }
    $run = Invoke-FakeAgy -Name 'p12a' -Scenario @{ response = '回呼測試'; exit_code = 3 } -OnStarted $callback
    Assert-Equal 1 $script:onStartedCalls.Count '回呼只呼叫一次'
    Assert-True $script:onStartedCalls[0].IsProcess '回呼參數是 Process'
    Assert-True ($script:onStartedCalls[0].Id -gt 0) 'Process.Id'
    Assert-Equal 3 ([int]$run.Process.ExitCode)
    $result = (Get-Content -LiteralPath $run.Stdout -Encoding UTF8 | Where-Object { $_ -like '*"event":"result"*' } | ForEach-Object { ConvertFrom-Json -InputObject $_ })[0]
    Assert-Equal '回呼測試' $result.result.response
}
Test-Case 'L12-ONSTARTED-THROW NEGATIVE 回呼拋出例外時派工仍完成，結果不受影響' {
    $callback = { param($Started) throw '回呼例外測試' }
    $run = Invoke-FakeAgy -Name 'p12b' -Scenario @{ response = '例外後仍完成'; exit_code = 0 } -OnStarted $callback
    Assert-Equal 0 ([int]$run.Process.ExitCode)
    Assert-True ($null -eq $run.Process.TerminatedBy) 'TerminatedBy 應為 null'
    $result = (Get-Content -LiteralPath $run.Stdout -Encoding UTF8 | Where-Object { $_ -like '*"event":"result"*' } | ForEach-Object { ConvertFrom-Json -InputObject $_ })[0]
    Assert-Equal '例外後仍完成' $result.result.response
}

# prompt
function New-PromptOrder {
    param([string]$TaskType)
    return [pscustomobject]@{
        line_slug = 'line-a'; dispatch_file_path = 'C:\h\line-a\order.md'; report_line_root = 'C:\r\line-a'; execution_root = 'C:\x'; role_file = 'C:\x\role.toml'
        task_setting = (Get-AgyTaskTypeSetting -TaskType $TaskType)
    }
}
Test-Case 'L13B test prompt 帶 ExternalUrl 時含受測網站規定行，未帶時不含' {
    $with = New-AgyPrompt -Order (New-PromptOrder -TaskType 'test') -OutputDirectory 'C:\o' -ReportPath 'C:\o\r.md' -ExecutorLine 'x' -ExternalUrl @('https://example.com')
    Assert-True $with.Contains('本機以外的受測網站：https://example.com。') '應含受測網站規定行'
    $without = New-AgyPrompt -Order (New-PromptOrder -TaskType 'test') -OutputDirectory 'C:\o' -ReportPath 'C:\o\r.md' -ExecutorLine 'x'
    Assert-True (-not $without.Contains('本機以外的受測網站')) '未帶時不應含'
}
Test-Case 'L13 審查 prompt：LineContext、輸出目錄、報告檔、盤點檔、審查者行、讀取 instructions、角色檔與派遣檔、照抄總覽第一行' {
    $prompt = New-AgyPrompt -Order (New-PromptOrder -TaskType 'review') -OutputDirectory 'C:\r\line-a\runs\k' -ReportPath 'C:\r\line-a\runs\k\review.md' -ExecutorLine 'Agy review；model: gemini-m，effort: high' -WorktreeInventoryPath 'C:\r\line-a\runs\k\worktree-inventory.md' -AiAgentsRoot 'C:\ai'
    foreach ($fragment in @('LineContext', '- lineSlug: line-a', '- executionRoot: C:\x', '輸出目錄: C:\r\line-a\runs\k', '報告檔: C:\r\line-a\runs\k\review.md', '工作樹盤點檔: C:\r\line-a\runs\k\worktree-inventory.md',
            '審查者: Agy review；model: gemini-m，effort: high', 'C:\ai\instructions.md', 'C:\x\role.toml', 'C:\h\line-a\order.md', '不寫任何檔案、不執行任何命令')) {
        Assert-True $prompt.Contains($fragment) ('prompt 缺少：' + $fragment)
    }
    Assert-True $prompt.Contains('`審查者: Agy review；model: gemini-m，effort: high`') '應要求逐字照抄總覽第一行'
}
Test-Case 'L14 事實校閱 prompt 使用「執行者」標籤，不要求照抄總覽第一行；沒有盤點檔時不列該行' {
    $prompt = New-AgyPrompt -Order (New-PromptOrder -TaskType 'factcheck') -OutputDirectory 'C:\o' -ReportPath 'C:\o\r.md' -ExecutorLine 'Agy factcheck；model: m，effort: low' -AiAgentsRoot 'C:\ai'
    Assert-True $prompt.Contains('執行者: Agy factcheck') '應使用執行者標籤'
    Assert-True (-not $prompt.Contains('工作樹盤點檔')) '不應列盤點檔'
    Assert-True (-not $prompt.Contains('逐字照抄')) '不應要求照抄'
}
Test-Case 'L14a 只有事實校閱 prompt 限用內建搜尋、不呼叫 MCP 工具' {
    foreach ($taskType in @('factcheck', 'review', 'design', 'generate', 'test')) {
        $prompt = New-AgyPrompt -Order (New-PromptOrder -TaskType $taskType) -OutputDirectory 'C:\o' -ReportPath 'C:\o\r.md' -ExecutorLine ('Agy ' + $taskType) -AiAgentsRoot 'C:\ai'
        Assert-Equal ($taskType -ceq 'factcheck') $prompt.Contains('不呼叫任何 MCP 工具') $taskType
    }
}
Test-Case 'L14b design 與 test prompt 要求先讀完 instructions.md 全文；generate 不要求' {
    foreach ($taskType in @('design', 'test')) {
        $prompt = New-AgyPrompt -Order (New-PromptOrder -TaskType $taskType) -OutputDirectory 'C:\o' -ReportPath 'C:\o\r.md' -ExecutorLine ('Agy ' + $taskType) -AiAgentsRoot 'C:\ai'
        Assert-True $prompt.Contains('讀完 `C:\ai\instructions.md` 的全文') ($taskType + ' prompt 缺少 instructions.md 全文指示')
    }
    $generate = New-AgyPrompt -Order (New-PromptOrder -TaskType 'generate') -OutputDirectory 'C:\o' -ReportPath 'C:\o\r.md' -ExecutorLine 'Agy generate' -AiAgentsRoot 'C:\ai'
    Assert-True (-not $generate.Contains('instructions.md')) 'generate 不應要求讀 instructions.md'
}

exit (Complete-TestRun)
