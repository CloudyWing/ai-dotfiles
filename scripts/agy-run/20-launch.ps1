#Requires -Version 7.0
# agy 入口的啟動：找執行檔、組命令列與 prompt、啟動並等待子行程。
# 依賴 codex-run\00-common.ps1 與 20-process.ps1（只用 New-RunProcessStartInfo、Remove-RunSecretEnvironmentVariable、Invoke-RunWithoutStdHandleInheritance）。

# prompt 超過此字元數時不以命令列傳遞，改走 --input-format stream-json 的標準輸入（Windows 命令列上限 32767 字元）。
$script:AgyPromptArgumentLimit = 24000

# design 的結構化輸出 schema（--json-schema）。files 為 Demo 檔清單，summary 為說明。入口每次執行時寫入該次輸出目錄的 demo-schema.json。
$script:AgyDemoSchemaJson = '{"type":"object","properties":{"files":{"type":"array","items":{"type":"object","properties":{"path":{"type":"string"},"content":{"type":"string"}},"required":["path","content"]}},"summary":{"type":"string"}},"required":["files","summary"]}'

function Get-AgyPath {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ConfiguredPath
    )

    # 依序：-AgyPath 參數、PATH 上的 agy、%LOCALAPPDATA%\agy\bin\agy.exe。找不到為 AgyNotInstalled 結束碼 3。
    if (-not [string]::IsNullOrWhiteSpace($ConfiguredPath)) {
        if ([IO.File]::Exists($ConfiguredPath)) { return [IO.Path]::GetFullPath($ConfiguredPath) }
        throw (New-RunError -Code 'AgyNotInstalled' -Message ('指定的 agy 執行檔不存在：' + $ConfiguredPath) -ExitCode 3)
    }
    $command = Get-Command -Name 'agy' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $command -and -not [string]::IsNullOrWhiteSpace([string]$command.Source)) { return [string]$command.Source }
    $default = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'agy\bin\agy.exe'
    if ([IO.File]::Exists($default)) { return $default }
    throw (New-RunError -Code 'AgyNotInstalled' -Message ('找不到 agy。請依 https://antigravity.google/docs/install/ 安裝，並在互動終端機執行 agy 完成登入。預設位置：' + $default) -ExitCode 3)
}

function Get-AgyArgument {
    [CmdletBinding()]
    param(
        # 登錄表 antigravity 執行者的 model（基底名稱，不含層級後綴）與 effort。
        [Parameter(Mandatory)]
        [string]$Model,

        [Parameter(Mandatory)]
        [string]$Effort,

        # 該次執行的 deny 設定檔路徑（--settings）。
        [Parameter(Mandatory)]
        [string]$SettingsFile,

        [ValidateRange(1, 86400)]
        [int]$TimeoutSeconds = 1800,

        [AllowEmptyCollection()]
        [string[]]$AddDir = @(),

        # 結構化輸出的 JSON schema 檔（只有 design 使用）。
        [string]$JsonSchemaPath,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Prompt,

        [ValidateRange(0, 32000)]
        [int]$PromptArgumentLimit = $script:AgyPromptArgumentLimit
    )

    # 命令列固定組合：--model、--effort、--mode plan、--settings、--output-format stream-json、--print-timeout、--add-dir...、（--json-schema）、prompt。
    # 不傳 --sandbox（G4 無可觀察效果）與任何略過權限的旗標。--print-timeout 為 Go duration 字串，值為 TimeoutSeconds - 60（下限 60）加 s。
    # prompt 以 -p=<prompt>（等號附加）傳遞；超過 PromptArgumentLimit 字元時改為 -p= 加 --input-format stream-json，經標準輸入送一行
    # {"event":"user","message":{"content":"<prompt>"}}。回傳 Argument、StdinText（走參數時為 $null）與 PromptMode。
    $printTimeout = [Math]::Max(60, $TimeoutSeconds - 60)
    $arguments = New-Object 'System.Collections.Generic.List[string]'
    foreach ($item in @('--model', $Model, '--effort', $Effort, '--mode', 'plan', '--settings', $SettingsFile, '--output-format', 'stream-json', '--print-timeout', ([string]$printTimeout + 's'))) { $arguments.Add($item) }
    foreach ($directory in @($AddDir)) {
        $arguments.Add('--add-dir')
        $arguments.Add($directory)
    }
    if (-not [string]::IsNullOrWhiteSpace($JsonSchemaPath)) {
        $arguments.Add('--json-schema')
        $arguments.Add($JsonSchemaPath)
    }
    if ($Prompt.Length -gt $PromptArgumentLimit) {
        $arguments.Add('--input-format')
        $arguments.Add('stream-json')
        $arguments.Add('-p=')
        $stdin = (ConvertTo-Json -InputObject ([ordered]@{ event = 'user'; message = [ordered]@{ content = $Prompt } }) -Compress -Depth 5) + "`n"
        return [pscustomobject]@{ Argument = [string[]]$arguments.ToArray(); StdinText = $stdin; PromptMode = 'stdin' }
    }
    $arguments.Add('-p=' + $Prompt)
    return [pscustomobject]@{ Argument = [string[]]$arguments.ToArray(); StdinText = $null; PromptMode = 'argument' }
}

function New-AgyPrompt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Order,

        [Parameter(Mandatory)]
        [string]$OutputDirectory,

        [Parameter(Mandatory)]
        [string]$ReportPath,

        # 「審查者: ...」（審查以外為「執行者: ...」）那一行的內容，由 agy 照抄到報告「## 總覽」第一行。
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ExecutorLine,

        [AllowNull()]
        [object]$Evidence,

        # 審查在沙盒外產生的工作樹盤點檔路徑；空值時 prompt 不列該行。
        [AllowNull()]
        [AllowEmptyString()]
        [string]$WorktreeInventoryPath,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$AiAgentsRoot,

        # test：New-AgyMcpWorkspace 回傳的 servers（別名與工具清單）與測試環境資料檔。
        [AllowEmptyCollection()]
        [object[]]$McpServer = @(),

        # test：New-AgyMcpWorkspace 回傳的 unavailable（{ server; reason }），取不到指令而沒有啟用的伺服器。
        [AllowEmptyCollection()]
        [object[]]$McpUnavailable = @(),

        [AllowNull()]
        [AllowEmptyString()]
        [string]$TestContextFile
    )

    $executorLabel = [string]$Order.task_setting.executor_label
    $outputRule = '輸出方式：不寫任何檔案、不執行任何命令。最終回答即完整報告，入口會把最終回答存成報告檔。'
    if ($Order.task_setting.images) {
        # generate：影像由 agy 的影像子代理產生並存在 agy 對話目錄，入口成功後複製到輸出目錄的 images；最終回答是報告。
        $outputRule = '輸出方式：不寫任何檔案、不執行任何命令。以影像產生能力（image-generator 子代理）產生派遣檔要求的影像；入口會從 agy 對話目錄取得影像檔並複製到輸出目錄。最終回答即報告，逐一列出每張影像的檔名與用途；影像產生失敗時如實寫出失敗原因，不得宣稱已產生。'
    }
    if ($Order.task_setting.structured) {
        # design：Demo 檔以結構化輸出回傳，由入口驗證後寫入目的地；summary 由入口存成報告檔。
        $outputRule = '輸出方式：不寫任何檔案、不執行任何命令。所有 Demo 檔以結構化輸出回傳，格式為 files（每筆含相對 Demo 根目錄的 path 與完整 content）加 summary；path 的副檔名限 .html、.css、.js、.json、.svg、.md，最多 20 檔、內容合計不超過 2 MiB。summary 寫成一段說明（做了什麼、沿用的範本與基準、尚未確認的事項），入口把它存成報告檔。'
    }
    if ($Order.task_setting.evidence_only) {
        # evidence-only：不讀任何檔，evidence 全文內嵌，最終回答由入口存成報告檔。
        $adviseLines = @(
            'LineContext'
            ('- lineSlug: ' + $Order.line_slug)
            ('輸出目錄: ' + $OutputDirectory)
            ('報告檔: ' + $ReportPath)
            if (-not [string]::IsNullOrWhiteSpace($ExecutorLine)) { $executorLabel + ': ' + $ExecutorLine }
            ''
            '你只依下列 evidence 內容回答，不讀取任何檔案，不執行命令。'
            $outputRule
            '請在最終回答中，對題號清單的每一個題號各用一個標題（例如 `## <題號>`）回答；入口把最終回答存成報告檔，並檢查報告含每一個題號。'
            ('題號: ' + (@($Order.question_ids) -join ', '))
            ($script:AgyEvidenceBeginPrefix + ' sha256=' + $Evidence.sha256 + ' bytes=' + $Evidence.bytes + '>>>')
        )
        return (($adviseLines -join "`n") + "`n" + $Evidence.text + "`n" + $script:AgyEvidenceEndMarker + "`n")
    }
    $lines = @(
        'LineContext'
        ('- lineSlug: ' + $Order.line_slug)
        ('- dispatchLineRoot: ' + (Split-Path -Parent $Order.dispatch_file_path))
        ('- reportLineRoot: ' + $Order.report_line_root)
        ('- executionRoot: ' + $Order.execution_root)
        ('輸出目錄: ' + $OutputDirectory)
        ('報告檔: ' + $ReportPath)
        if (-not [string]::IsNullOrWhiteSpace($WorktreeInventoryPath)) { '工作樹盤點檔: ' + $WorktreeInventoryPath }
        if (-not [string]::IsNullOrWhiteSpace($ExecutorLine)) { $executorLabel + ': ' + $ExecutorLine }
        ''
        $outputRule
    )
    if ($Order.task_setting.structured) {
        $lines += '只讀取 --add-dir 加入的目錄內的檔案與派遣檔、角色規則檔、派遣檔 required_reads 列出的檔案，不要讀取其他位置，也不要嘗試呼叫其他工具。Demo 為純 HTML、CSS 與原生 JS，須可在 file:// 直接開啟，不得使用 fetch、CDN 或框架。'
    }
    if ($Order.task_setting.read_instructions -and -not [string]::IsNullOrWhiteSpace($AiAgentsRoot)) {
        # 全域規則載入時 instructions.md 被截斷到約 24 KB（design 7 B12），改以讀檔工具讀完全文。
        $lines += ('全域規則：請先以讀檔工具讀完 `' + (Join-Path $AiAgentsRoot 'instructions.md') + '` 的全文（系統載入的全域規則被截斷，不完整）。')
    }
    $lines += @(
        ('請依角色規則檔 `' + $Order.role_file + '` 定義的角色，先完整讀取該檔，再讀取派遣檔 `' + $Order.dispatch_file_path + '` 依其內容執行。')
    )
    if ($Order.task_setting.mcp) {
        $lines += @(Get-AgyTestPromptLine -Server @($McpServer) -Unavailable @($McpUnavailable) -OutputDirectory $OutputDirectory -TestContextFile $TestContextFile)
    }
    if (-not [string]::IsNullOrWhiteSpace($ExecutorLine) -and $executorLabel -ceq '審查者') {
        $lines += ('報告「## 總覽」第一行須逐字照抄：`' + $executorLabel + ': ' + $ExecutorLine + '`。')
    }
    return (($lines -join "`n") + "`n")
}

function Invoke-AgyProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$AgyPath,

        [Parameter(Mandatory)]
        [string[]]$Argument,

        # 經標準輸入送出的內容；$null 時不送，仍關閉 stdin。
        [AllowNull()]
        [AllowEmptyString()]
        [string]$StdinText,

        [Parameter(Mandatory)]
        [string]$StdoutPath,

        [Parameter(Mandatory)]
        [string]$StderrPath,

        [string]$WorkingDirectory,

        [ValidateRange(1, 86400)]
        [int]$TimeoutSeconds = 1800,

        # 額外設定給 agy 行程的環境變數（測試的假 agy 以此選擇情境）。
        [hashtable]$ExtraEnvironment = @{},

        # 子行程啟動後、複製輸出之前呼叫一次，參數為已啟動的 Process（呼叫端借此記下子行程識別）。回呼的例外在這裡吞掉，不得中止派工。
        [scriptblock]$OnStarted
    )

    # 同步執行：啟動、寫 stdin、位元組原樣複製 stdout 與 stderr、等待結束。總時限 TimeoutSeconds 到達時終止整棵行程樹，TerminatedBy 為 timeout。
    foreach ($path in @($StdoutPath, $StderrPath)) {
        $directory = Split-Path -Parent $path
        if (-not [IO.Directory]::Exists($directory)) { $null = [IO.Directory]::CreateDirectory($directory) }
    }
    $startInfo = New-RunProcessStartInfo -FileName $AgyPath -Argument $Argument -WorkingDirectory $WorkingDirectory
    $removed = @(Remove-RunSecretEnvironmentVariable -StartInfo $startInfo)
    foreach ($name in @($ExtraEnvironment.Keys)) { $startInfo.EnvironmentVariables[[string]$name] = [string]$ExtraEnvironment[$name] }

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    $stdoutStream = $null
    $stderrStream = $null
    $terminatedBy = $null
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    try {
        $stdoutStream = New-Object System.IO.FileStream -ArgumentList @($StdoutPath, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::Read, 0)
        $stderrStream = New-Object System.IO.FileStream -ArgumentList @($StderrPath, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::Read, 0)
        $null = Invoke-RunWithoutStdHandleInheritance -ScriptBlock { $process.Start() }
        if ($null -ne $OnStarted) {
            try { $null = & $OnStarted $process }
            catch { $null = $_ }
        }
        $stdoutTask = $process.StandardOutput.BaseStream.CopyToAsync($stdoutStream)
        $stderrTask = $process.StandardError.BaseStream.CopyToAsync($stderrStream)
        try {
            if (-not [string]::IsNullOrEmpty($StdinText)) { $process.StandardInput.Write($StdinText) }
            $process.StandardInput.Close()
        }
        catch [System.IO.IOException] {
            # 子行程未讀完 stdin 就結束（管線已關閉）。結果由結束碼與輸出判定。
        }
        while (-not $process.WaitForExit(500)) {
            if ($stopwatch.Elapsed.TotalSeconds -ge $TimeoutSeconds) { $terminatedBy = 'timeout'; break }
        }
        if ($null -ne $terminatedBy) {
            try { $process.Kill($true) } catch { $null = $_ }
            $null = $process.WaitForExit(10000)
        }
        else {
            $process.WaitForExit()
        }
        # 子行程已結束。孫行程若仍握著管線，最多再等 10 秒讓兩個複製工作收尾。
        $null = [System.Threading.Tasks.Task]::WaitAll(@($stdoutTask, $stderrTask), 10000)
        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            DurationSeconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 1)
            TerminatedBy = $terminatedBy
            RemovedEnvironmentVariable = $removed
        }
    }
    finally {
        if ($null -ne $stdoutStream) { $stdoutStream.Dispose() }
        if ($null -ne $stderrStream) { $stderrStream.Dispose() }
        $process.Dispose()
    }
}
