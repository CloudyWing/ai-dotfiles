#Requires -Version 7.0
# 假 agy。由 New-FakeAgyCmd 包成 agy.cmd，經真實的 cmd.exe 與參數轉手路徑被呼叫。
# 協定：環境變數 FAKE_AGY_SCENARIO 指向場景 JSON 檔，呼叫紀錄追加到同目錄的 calls.jsonl。
# 場景欄位：
#   events        事件物件陣列，逐行輸出到 stdout（NDJSON）；省略時依下列簡寫欄位組出 init 與 result 兩個事件
#   response      簡寫：result.response（預設 "ok"）
#   status        簡寫：result.status（預設 SUCCESS）
#   error         簡寫：result.error
#   denied_actions 簡寫：result.denied_actions（物件陣列）
#   tool_errors   簡寫：在 result 之前輸出的工具步驟 ERROR（{ tool_name; message } 陣列）
#   usage         簡寫：result.usage（物件，預設含 input_tokens、output_tokens、cache_read_tokens、thinking_tokens、total_tokens）
#   raw_stdout    原樣輸出到 stdout 的文字（與 events 並存時接在其後）
#   stderr        原樣輸出到 stderr 的文字
#   exit_code     結束碼（預設 0）
#   modify_target 執行中追加內容的檔案路徑
#   delete_target 執行中刪除的檔案路徑
#   hang_seconds  輸出都寫完後不結束，睡這麼多秒再結束（本行程的 PID 寫到場景目錄 pid.txt）
#   write_files   執行中寫入的檔案（{ path; text } 陣列，path 內的 {output} 換成該次輸出目錄，即 --settings 檔所在目錄），模擬 MCP 工具把截圖與快照存進輸出目錄
#   write_report  true 時把 response 以外的字串寫到 stdin prompt 的「報告檔:」路徑（模擬 agy 直接寫檔，入口不應依賴）
# 每次呼叫把引數、環境變數名稱、工作目錄、--settings 檔內容、工作目錄的 .agents\mcp_config.json 內容（mcp_config）、stdin 原文追加到 calls.jsonl，並把 stdin 原文另存為 stdin-last.txt。
$utf8NoBom = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scenarioPath = $env:FAKE_AGY_SCENARIO
$scenarioDir = Split-Path -Parent $scenarioPath

$buffer = New-Object System.IO.MemoryStream
[Console]::OpenStandardInput().CopyTo($buffer)
$stdinText = $utf8NoBom.GetString($buffer.ToArray())
[IO.File]::WriteAllText((Join-Path $scenarioDir 'stdin-last.txt'), $stdinText, $utf8NoBom)

$argList = @($args)
$settingsIndex = [array]::IndexOf($argList, '--settings')
$settingsContent = $null
$settingsPath = $null
if ($settingsIndex -ge 0 -and $settingsIndex + 1 -lt $argList.Count) {
    $settingsPath = [string]$argList[$settingsIndex + 1]
    if ([IO.File]::Exists($settingsPath)) { $settingsContent = [IO.File]::ReadAllText($settingsPath, $utf8NoBom) }
}
$mcpConfigPath = Join-Path (Join-Path (Get-Location).Path '.agents') 'mcp_config.json'
$mcpConfigContent = if ([IO.File]::Exists($mcpConfigPath)) { [IO.File]::ReadAllText($mcpConfigPath, $utf8NoBom) } else { $null }
$call = [ordered]@{
    args = $argList
    cwd = (Get-Location).Path
    env_names = @(Get-ChildItem Env: | ForEach-Object { $_.Name })
    settings_path = $settingsPath
    settings_content = $settingsContent
    mcp_config = $mcpConfigContent
    stdin_text = $stdinText
}
[IO.File]::AppendAllText((Join-Path $scenarioDir 'calls.jsonl'), (ConvertTo-Json -InputObject $call -Compress -Depth 6) + "`n", $utf8NoBom)

# 執行紀錄初稿：--settings 檔所在的目錄是該次的輸出目錄，紀錄為 <輸出目錄>.record.json。入口須在 agy 結束前寫出。
if ($null -ne $settingsPath) {
    $draftPath = (Split-Path -Parent $settingsPath).TrimEnd([char]92, [char]47) + '.record.json'
    if ([IO.File]::Exists($draftPath)) { [IO.File]::Copy($draftPath, (Join-Path $scenarioDir 'record-draft.json'), $true) }
}
$scenario = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($scenarioPath, $utf8NoBom))
function Get-ScenarioValue([string]$Name, $Default) {
    $property = $scenario.PSObject.Properties[$Name]
    if ($null -eq $property) { return $Default }
    return , $property.Value
}

[IO.File]::WriteAllText((Join-Path $scenarioDir 'pid.txt'), [string]$PID, $utf8NoBom)
$modifyTarget = Get-ScenarioValue 'modify_target' $null
if ($null -ne $modifyTarget) { [IO.File]::AppendAllText($modifyTarget, "`nmodified-by-fake-agy", $utf8NoBom) }
$writeFiles = Get-ScenarioValue 'write_files' $null
if ($null -ne $writeFiles -and $null -ne $settingsPath) {
    $outputDirectory = (Split-Path -Parent $settingsPath).TrimEnd([char]92, [char]47)
    foreach ($fileItem in @($writeFiles)) {
        $targetPath = ([string]$fileItem.path).Replace('{output}', $outputDirectory)
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $targetPath))
        [IO.File]::WriteAllText($targetPath, [string]$fileItem.text, $utf8NoBom)
    }
}
$deleteTarget = Get-ScenarioValue 'delete_target' $null
if ($null -ne $deleteTarget) { Remove-Item -LiteralPath $deleteTarget -Force }

$stdout = [Console]::OpenStandardOutput()
$writeLine = {
    param([string]$Text)
    $bytes = $utf8NoBom.GetBytes($Text + "`n")
    $stdout.Write($bytes, 0, $bytes.Length)
}
$events = Get-ScenarioValue 'events' $null
if ($null -ne $events) {
    foreach ($eventObject in @($events)) { & $writeLine (ConvertTo-Json -InputObject $eventObject -Compress -Depth 10) }
}
elseif ($null -eq (Get-ScenarioValue 'raw_stdout' $null)) {
    & $writeLine (ConvertTo-Json -InputObject ([ordered]@{ event = 'init'; conversation_id = 'fake-conv'; init = [ordered]@{ model = 'fake'; cwd = (Get-Location).Path } }) -Compress)
    foreach ($toolError in @(Get-ScenarioValue 'tool_errors' @())) {
        & $writeLine (ConvertTo-Json -InputObject ([ordered]@{ event = 'step_update'; step_update = [ordered]@{
                    conversation_id = 'fake-conv'; step_index = 2; state = 'ERROR'; step_type = 'tool'; tool_name = [string]$toolError.tool_name
                    tool_info = [ordered]@{ name = [string]$toolError.tool_name; error = [ordered]@{ type = 'TOOL_ERROR'; message = [string]$toolError.message } } } }) -Compress -Depth 10)
    }
    $defaultUsage = [ordered]@{ input_tokens = 1200; output_tokens = 55; thinking_tokens = 7; cache_read_tokens = 800; total_tokens = 1255 }
    $result = [ordered]@{ conversation_id = 'fake-conv'; status = [string](Get-ScenarioValue 'status' 'SUCCESS'); response = [string](Get-ScenarioValue 'response' 'ok'); duration_seconds = 1.5; num_turns = 1; usage = (Get-ScenarioValue 'usage' $defaultUsage) }
    $errorText = Get-ScenarioValue 'error' $null
    if ($null -ne $errorText) { $result['error'] = [string]$errorText }
    $structuredOutput = Get-ScenarioValue 'structured_output' $null
    if ($null -ne $structuredOutput) { $result['structured_output'] = $structuredOutput }
    $denied = Get-ScenarioValue 'denied_actions' $null
    if ($null -ne $denied) { $result['denied_actions'] = @($denied) }
    & $writeLine (ConvertTo-Json -InputObject ([ordered]@{ event = 'result'; result = $result }) -Compress -Depth 10)
}
$rawStdout = Get-ScenarioValue 'raw_stdout' $null
if ($null -ne $rawStdout) { & $writeLine ([string]$rawStdout) }
$stdout.Flush()
$stderrText = Get-ScenarioValue 'stderr' $null
if ($null -ne $stderrText) {
    $stderrBytes = $utf8NoBom.GetBytes([string]$stderrText)
    $stderrStream = [Console]::OpenStandardError()
    $stderrStream.Write($stderrBytes, 0, $stderrBytes.Length)
    $stderrStream.Flush()
}

$writeReport = Get-ScenarioValue 'write_report' $null
$reportMatch = [regex]::Match($stdinText, '報告檔: (?<path>[^\r\n\\"]+(?:\\\\[^\r\n\\"]+)*)')
if ($null -ne $writeReport -and $reportMatch.Success) { [IO.File]::WriteAllText($reportMatch.Groups['path'].Value.Replace('\\', '\'), [string]$writeReport, $utf8NoBom) }

$hangSeconds = [int](Get-ScenarioValue 'hang_seconds' 0)
if ($hangSeconds -gt 0) { Start-Sleep -Seconds $hangSeconds }
exit ([int](Get-ScenarioValue 'exit_code' 0))
