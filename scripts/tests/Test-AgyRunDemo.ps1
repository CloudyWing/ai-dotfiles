#Requires -Version 7.0
[CmdletBinding()]
param()

# agy design 的 Demo 檔寫入：目的地解析、檔案驗證、覆寫前備份、鎖，以及入口以假 agy 端對端的成功與拒絕案例。不呼叫服務端。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$entryPath = Join-Path $scriptsRoot 'Invoke-AgyRun.ps1'
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $PSScriptRoot 'agy-run-fixtures\AgyTestHelpers.ps1')
. (Join-Path $scriptsRoot 'run-common\00-common.ps1')
. (Join-Path $scriptsRoot 'lib\executor-registry.ps1')
. (Join-Path $scriptsRoot 'agy-run\10-order.ps1')
. (Join-Path $scriptsRoot 'agy-run\50-materialize.ps1')
$hostPath = [Environment]::ProcessPath
$fence = '```'
$utf8 = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

function New-DemoFile {
    param([string]$Path, [string]$Content = 'x')
    return [pscustomobject]@{ path = $Path; content = $Content }
}
function New-DemoRoot {
    param([string]$Name, [string]$Line = 'line-a')
    # <base>\.local\ai-sessions\report\<line> 與對應的 Resolve-AgyDemoDestination 結果。
    $base = New-TestDirectory -Name $Name
    $reportRoot = Join-Path $base ('.local\ai-sessions\report\' + $Line)
    $null = [IO.Directory]::CreateDirectory($reportRoot)
    $destination = Resolve-AgyDemoDestination -ReportLineRoot $reportRoot -DispatchSlug 'demo-p1'
    return [pscustomobject]@{ Base = $base; ReportRoot = $reportRoot; Destination = $destination }
}

# ---------- 目的地解析 ----------
$d1 = New-DemoRoot -Name 'demo-resolve'
Test-Case 'DM01 目的地為 <report_line_root>\..\..\ui-demo\<dispatch_slug>，鎖檔與備份根目錄同層' {
    $sessions = Join-Path $d1.Base '.local\ai-sessions'
    Assert-Equal (Join-Path $sessions 'ui-demo\demo-p1') $d1.Destination.destination
    Assert-Equal (Join-Path $sessions 'ui-demo') $d1.Destination.ui_demo_root
    Assert-Equal (Join-Path $sessions 'ui-demo\demo-p1.lock') $d1.Destination.lock_path
    Assert-Equal (Join-Path $sessions 'backups') $d1.Destination.backups_root
    $withSeparator = Resolve-AgyDemoDestination -ReportLineRoot ($d1.ReportRoot + '\') -DispatchSlug 'demo-p1'
    Assert-Equal $d1.Destination.destination $withSeparator.destination
}
Test-Case 'DM02 report_line_root 結尾不符或 dispatch_slug 格式錯誤：RunDemoDestinationInvalid 結束碼 2' {
    foreach ($case in @(
            @{ Root = (Join-Path $d1.Base '.local\ai-sessions\report'); Slug = 'demo-p1' }
            @{ Root = (Join-Path $d1.Base '.local\ai-sessions\handoff\line-a'); Slug = 'demo-p1' }
            @{ Root = (Join-Path $d1.Base 'report\line-a'); Slug = 'demo-p1' }
            @{ Root = (Join-Path $d1.ReportRoot 'runs'); Slug = 'demo-p1' }
            @{ Root = 'relative\.local\ai-sessions\report\line-a'; Slug = 'demo-p1' }
            @{ Root = $d1.ReportRoot; Slug = '..\evil' }
            @{ Root = $d1.ReportRoot; Slug = 'Demo' }
        )) {
        $caught = $null
        try { $null = Resolve-AgyDemoDestination -ReportLineRoot $case.Root -DispatchSlug $case.Slug }
        catch { $caught = $_.Exception }
        Assert-True ($null -ne $caught -and [string]$caught.Data['Code'] -ceq 'RunDemoDestinationInvalid' -and [int]$caught.Data['ExitCode'] -eq 2) ('應拒絕：' + $case.Root + ' / ' + $case.Slug)
    }
}

# ---------- 檔案驗證 ----------
Test-Case 'DM03 合格清單：六種白名單副檔名、巢狀路徑（反斜線與斜線）通過' {
    $files = @(
        (New-DemoFile 'index.html'), (New-DemoFile 'shell.css'), (New-DemoFile 'shell.js'), (New-DemoFile 'data.json'), (New-DemoFile 'icon.svg'), (New-DemoFile 'README.md'),
        (New-DemoFile 'screens\leave-list.html'), (New-DemoFile 'screens/screen.css'), (New-DemoFile 'INDEX2.HTML')
    )
    $check = Test-AgyDemoFile -File $files
    Assert-True $check.valid ('不應有問題：' + ($check.problems -join '；'))
    Assert-Equal 9 $check.file_count
}
Test-Case 'DM04 路徑逃逸與不合格路徑整批拒絕' {
    foreach ($bad in @('..\x.html', 'C:\x.html', 'a/../../x.html', '\x.html', '/x.html', 'a\..\x.html', 'a//b.html', './x.html', 'con.html', 'aux.css', 'a:b.html', 'a<b.html', 'x.html ', 'dir.\x.html', "x`t.html", '\\server\share\x.html')) {
        $check = Test-AgyDemoFile -File @((New-DemoFile 'ok.html'), (New-DemoFile $bad))
        Assert-True (-not $check.valid) ('應拒絕：' + $bad)
    }
}
Test-Case 'DM05 副檔名不在白名單、沒有副檔名、重複路徑（不分大小寫）整批拒絕' {
    foreach ($bad in @('x.png', 'x.exe', 'x.ps1', 'x.html.exe', 'x', 'x.htm')) {
        Assert-True (-not (Test-AgyDemoFile -File @((New-DemoFile $bad))).valid) ('應拒絕：' + $bad)
    }
    Assert-True (-not (Test-AgyDemoFile -File @((New-DemoFile 'a.html'), (New-DemoFile 'A.HTML'))).valid) '大小寫不同的重複路徑應拒絕'
    Assert-True (-not (Test-AgyDemoFile -File @((New-DemoFile 'a\b.html'), (New-DemoFile 'a/b.html'))).valid) '分隔字元不同的重複路徑應拒絕'
}
Test-Case 'DM06 元素形狀不合格：缺 path、缺 content、content 非字串、元素不是物件' {
    Assert-True (-not (Test-AgyDemoFile -File @([pscustomobject]@{ content = 'x' })).valid) '缺 path'
    Assert-True (-not (Test-AgyDemoFile -File @([pscustomobject]@{ path = 'a.html' })).valid) '缺 content'
    Assert-True (-not (Test-AgyDemoFile -File @([pscustomobject]@{ path = 'a.html'; content = 5 })).valid) 'content 非字串'
    Assert-True (-not (Test-AgyDemoFile -File @([pscustomobject]@{ path = ''; content = 'x' })).valid) 'path 為空'
    Assert-True (-not (Test-AgyDemoFile -File @('a.html')).valid) '元素不是物件'
}
Test-Case 'DM07 檔數與大小上限：20 檔通過、21 檔拒絕；內容合計恰 2 MiB 通過、多 1 位元組拒絕（以 UTF-8 位元組計）' {
    $twenty = @(1..20 | ForEach-Object { New-DemoFile ('f' + $_ + '.html') })
    Assert-True (Test-AgyDemoFile -File $twenty).valid '20 檔應通過'
    Assert-True (-not (Test-AgyDemoFile -File ($twenty + @(New-DemoFile 'f21.html'))).valid) '21 檔應拒絕'
    $limit = 2MB
    Assert-True (Test-AgyDemoFile -File @((New-DemoFile 'big.html' ('a' * $limit)))).valid '恰 2 MiB 應通過'
    Assert-True (-not (Test-AgyDemoFile -File @((New-DemoFile 'big.html' ('a' * ($limit + 1))))).valid) '2 MiB 加 1 位元組應拒絕'
    # 每個中文字 3 位元組：字元數未超過但位元組數超過。
    $multibyte = [string]::new([char]0x4E2D, [int](($limit / 3) + 1))
    Assert-True ($multibyte.Length -lt $limit) '前提：字元數小於 2 MiB'
    Assert-True (-not (Test-AgyDemoFile -File @((New-DemoFile 'cjk.html' $multibyte))).valid) '多位元組內容以位元組計應拒絕'
}

# ---------- 寫入與備份 ----------
$d2 = New-DemoRoot -Name 'demo-write'
Test-Case 'DM08 合格寫入：檔案內容逐位元組相符、UTF-8 無 BOM、巢狀目錄建立、暫存目錄不殘留、回傳 sha256' {
    $files = @((New-DemoFile 'index.html' "<!DOCTYPE html>`n<title>請假</title>`n"), (New-DemoFile 'screens/leave.html' '<p>中文</p>'), (New-DemoFile 'empty.css' ''))
    $result = Write-AgyDemoFile -Destination $d2.Destination -File $files
    Assert-True $result.written ('應寫入：' + ($result.problems -join '；'))
    Assert-True ($null -eq $result.reason -and $null -eq $result.backup_path) '首次寫入沒有備份'
    $destination = $d2.Destination.destination
    $bytes = [IO.File]::ReadAllBytes((Join-Path $destination 'index.html'))
    Assert-Equal "<!DOCTYPE html>`n<title>請假</title>`n" ($utf8.GetString($bytes))
    Assert-True ($bytes[0] -ne 0xEF) '不得有 BOM'
    Assert-Equal '<p>中文</p>' ([IO.File]::ReadAllText((Join-Path $destination 'screens\leave.html')))
    Assert-Equal 0 (New-Object System.IO.FileInfo -ArgumentList @((Join-Path $destination 'empty.css'))).Length
    $leftover = @(Get-ChildItem -LiteralPath $d2.Destination.ui_demo_root -Force | Where-Object { $_.Name -match 'staging' })
    Assert-Equal 0 $leftover.Count '暫存目錄不得殘留'
    Assert-Equal 3 @($result.files).Count
    $sha = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    Assert-Equal $sha (@($result.files | Where-Object { $_.path -ceq 'index.html' })[0].sha256)
    Assert-True (-not [IO.Directory]::Exists($d2.Destination.backups_root)) '首次寫入不建立備份目錄'
}
Test-Case 'DM09 覆寫前備份既有目錄：備份含原檔與 manifest.txt，目的地改為只含新檔' {
    $now = [DateTimeOffset]::Parse('2026-12-06T08:30:15Z')
    $result = Write-AgyDemoFile -Destination $d2.Destination -File @((New-DemoFile 'index.html' 'NEW')) -NowUtc $now
    Assert-True $result.written ('應寫入：' + ($result.problems -join '；'))
    Assert-True ($null -ne $result.backup_path) '應有備份路徑'
    Assert-True ($result.backup_path.StartsWith($d2.Destination.backups_root, [StringComparison]::OrdinalIgnoreCase)) '備份在 backups 之下'
    Assert-True ($result.backup_path.EndsWith('ui-demo\demo-p1', [StringComparison]::OrdinalIgnoreCase)) '備份保留 ui-demo\<dispatch_slug> 相對路徑'
    Assert-Equal "<!DOCTYPE html>`n<title>請假</title>`n" ([IO.File]::ReadAllText((Join-Path $result.backup_path 'index.html')))
    Assert-Equal '<p>中文</p>' ([IO.File]::ReadAllText((Join-Path $result.backup_path 'screens\leave.html')))
    $manifest = [IO.File]::ReadAllText((Join-Path (Split-Path -Parent (Split-Path -Parent $result.backup_path)) 'manifest.txt'))
    Assert-True ($manifest.Contains($d2.Destination.destination) -and $manifest.Contains($result.backup_path)) ('manifest 應記錄來源與備份：' + $manifest)
    Assert-Equal 'NEW' ([IO.File]::ReadAllText((Join-Path $d2.Destination.destination 'index.html')))
    Assert-True (-not [IO.File]::Exists((Join-Path $d2.Destination.destination 'screens\leave.html'))) '舊檔不得殘留在目的地'
    # 同一秒再次覆寫：備份目錄不衝突。
    $again = Write-AgyDemoFile -Destination $d2.Destination -File @((New-DemoFile 'index.html' 'NEWER')) -NowUtc $now
    Assert-True ($again.written -and $again.backup_path -cne $result.backup_path) '同一秒的第二次備份應使用不同目錄'
    Assert-Equal 'NEW' ([IO.File]::ReadAllText((Join-Path $again.backup_path 'index.html')))
}

# ---------- 拒絕與鎖 ----------
Test-Case 'DM10 驗證不過整批拒絕：目的地、備份與暫存目錄都不變（新目的地不建立 ui-demo 目錄）' {
    $fresh = New-DemoRoot -Name 'demo-reject-new'
    $result = Write-AgyDemoFile -Destination $fresh.Destination -File @((New-DemoFile 'ok.html'), (New-DemoFile '..\evil.html'))
    Assert-True (-not $result.written) '不應寫入'
    Assert-Equal 'demo-path-invalid' $result.reason
    Assert-True (@($result.problems).Count -gt 0) '應列出問題'
    Assert-True (-not [IO.Directory]::Exists($fresh.Destination.ui_demo_root)) '不得建立 ui-demo 目錄'
    Assert-True (-not [IO.File]::Exists((Join-Path $fresh.Base '.local\ai-sessions\evil.html'))) '逃逸的檔案不得出現'
    # 既有目的地：保持原樣。
    $before = [IO.File]::ReadAllText((Join-Path $d2.Destination.destination 'index.html'))
    $backupCount = @(Get-ChildItem -LiteralPath $d2.Destination.backups_root -Directory).Count
    $second = Write-AgyDemoFile -Destination $d2.Destination -File @((New-DemoFile 'x.png'))
    Assert-Equal 'demo-path-invalid' $second.reason
    Assert-Equal $before ([IO.File]::ReadAllText((Join-Path $d2.Destination.destination 'index.html')))
    Assert-Equal $backupCount @(Get-ChildItem -LiteralPath $d2.Destination.backups_root -Directory).Count '拒絕時不建立新備份'
}
Test-Case 'DM11 files 為空：demo-empty，不建立任何目錄' {
    $fresh = New-DemoRoot -Name 'demo-empty'
    $result = Write-AgyDemoFile -Destination $fresh.Destination -File @()
    Assert-Equal 'demo-empty' $result.reason
    Assert-True (-not $result.written) '不應寫入'
    Assert-True (-not [IO.Directory]::Exists($fresh.Destination.ui_demo_root)) '不得建立 ui-demo 目錄'
    $none = ConvertTo-AgyDemoFileList -StructuredOutput $null
    $missing = ConvertTo-AgyDemoFileList -StructuredOutput ([pscustomobject]@{ summary = 'x' })
    $two = ConvertTo-AgyDemoFileList -StructuredOutput ([pscustomobject]@{ files = @((New-DemoFile 'a.html'), (New-DemoFile 'b.html')) })
    $one = ConvertTo-AgyDemoFileList -StructuredOutput ([pscustomobject]@{ files = @((New-DemoFile 'a.html')) })
    Assert-Equal 0 @($none).Count
    Assert-Equal 0 @($missing).Count
    Assert-Equal 2 @($two).Count
    Assert-Equal 1 @($one).Count
}
Test-Case 'DM12 同一目的地被鎖：demo-locked，既有目的地不變；鎖釋放後可寫入' {
    $locked = New-DemoRoot -Name 'demo-locked'
    $first = Write-AgyDemoFile -Destination $locked.Destination -File @((New-DemoFile 'index.html' 'OLD'))
    Assert-True $first.written '前置寫入'
    $holder = New-Object System.IO.FileStream -ArgumentList @($locked.Destination.lock_path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try {
        $blocked = Write-AgyDemoFile -Destination $locked.Destination -File @((New-DemoFile 'index.html' 'NEW'))
        Assert-True (-not $blocked.written) '被鎖時不應寫入'
        Assert-Equal 'demo-locked' $blocked.reason
        Assert-Equal 'OLD' ([IO.File]::ReadAllText((Join-Path $locked.Destination.destination 'index.html')))
        Assert-True (-not [IO.Directory]::Exists($locked.Destination.backups_root)) '被鎖時不建立備份'
    }
    finally { $holder.Dispose() }
    $after = Write-AgyDemoFile -Destination $locked.Destination -File @((New-DemoFile 'index.html' 'NEW'))
    Assert-True $after.written '鎖釋放後應可寫入'
    Assert-Equal 'NEW' ([IO.File]::ReadAllText((Join-Path $locked.Destination.destination 'index.html')))
}

# ---------- 入口端對端（假 agy） ----------
function New-DesignEnvironment {
    param([string]$Name)
    $base = New-TestDirectory -Name $Name
    $exec = Join-Path $base 'exec'
    $aiRoot = Join-Path $base 'ai'
    $machineDirectory = Join-Path $base 'machine'
    Write-TestUtf8 -Path (Join-Path $exec 'src\a.txt') -Text "alpha`n"
    Write-TestUtf8 -Path (Join-Path $exec 'role.md') -Text '# role'
    Write-TestUtf8 -Path (Join-Path $exec 'brief.md') -Text '# brief'
    Write-TestUtf8 -Path (Join-Path $aiRoot 'instructions.md') -Text '# rules'
    $reportRoot = Join-Path $exec '.local\ai-sessions\report\line-a'
    $null = [IO.Directory]::CreateDirectory($reportRoot)
    $registry = New-AgyTestRegistry -Directory (Join-Path $base 'registry') -Executor @(@{ id = 'agy-design'; accepts = @('design'); order = 45; model = 'gemini-fake-model'; effort = 'high'; tags = @('uiux') })
    return [pscustomobject]@{
        Base = $base; Exec = $exec; AiRoot = $aiRoot; ReportRoot = $reportRoot; Machine = (New-TestMachineConfig -Directory $machineDirectory); Registry = $registry
        Scenarios = (Join-Path $base 'scenarios'); Agy = (New-FakeAgyCmd -Directory (Join-Path $base 'fake')); SettingsPath = (Join-Path $base 'gemini\antigravity-cli\settings.json')
        Demo = (Join-Path $exec '.local\ai-sessions\ui-demo\demo-p1')
    }
}
function New-DesignOrder {
    param($Environment, [hashtable]$Override = @{})
    $setting = [ordered]@{
        schema = 'ai-agents.codex-run-order.v1'; line_slug = 'line-a'; dispatch_slug = 'demo-p1'; task_type = 'design'; profile = 'agy-design'
        role_file = (Join-Path $Environment.Exec 'role.md'); execution_root = $Environment.Exec; report_line_root = $Environment.ReportRoot
        report_name = 'demo-report.md'; targets = @(($Environment.Exec + '\src\')); required_reads = @((Join-Path $Environment.Exec 'brief.md'))
    }
    foreach ($key in $Override.Keys) { $setting[$key] = $Override[$key] }
    $path = Join-Path $Environment.Exec '.local\ai-sessions\handoff\line-a\demo-p1.md'
    Write-TestUtf8 -Path $path -Text ("# 派遣檔`n`n## 派遣設定`n`n${fence}json`n" + (ConvertTo-Json -InputObject $setting -Depth 6) + "`n${fence}`n`n## 任務`n`n產出 Demo。`n")
    return $path
}
function Invoke-DesignEntry {
    param($Environment, [string]$OrderPath)
    [Environment]::SetEnvironmentVariable('FAKE_AGY_SCENARIO', (Join-Path $Environment.Scenarios 'scenario.json'))
    $errPath = Join-Path $Environment.Base ('stderr-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
    $arguments = @('-NoProfile', '-File', $entryPath, '-DispatchFile', $OrderPath, '-AgyPath', $Environment.Agy, '-MachineConfigPath', $Environment.Machine, '-RegistryPath', $Environment.Registry,
        '-AiAgentsRoot', $Environment.AiRoot, '-SettingsPath', $Environment.SettingsPath, '-PromptArgumentLimit', '0')
    $output = & $hostPath @arguments 2> $errPath
    $exitCode = $LASTEXITCODE
    $stdoutText = (@($output | ForEach-Object { [string]$_ }) -join "`n")
    $document = $null
    try { $document = ConvertFrom-Json -InputObject $stdoutText } catch { $document = $null }
    return [pscustomobject]@{ ExitCode = $exitCode; Stdout = $stdoutText; Document = $document; Stderr = (Get-Content -LiteralPath $errPath -Raw -ErrorAction SilentlyContinue) }
}
function Get-DemoScenario {
    param([object[]]$File, [string]$Summary = '完成 Demo。沿用範本預設 token。', [string]$Status = 'SUCCESS')
    $structured = [ordered]@{ files = @($File | ForEach-Object { [ordered]@{ path = $_.path; content = $_.content } }); summary = $Summary }
    return @{ status = $Status; response = (ConvertTo-Json -InputObject $structured -Compress -Depth 6); structured_output = $structured }
}

$savedScenario = [Environment]::GetEnvironmentVariable('FAKE_AGY_SCENARIO')
try {
    $e1 = New-DesignEnvironment -Name 'demo-entry-ok'
    $null = Set-AgyScenario -Directory $e1.Scenarios -Scenario (Get-DemoScenario -File @((New-DemoFile 'index.html' "<html>`n</html>`n"), (New-DemoFile 'screens/leave-list.html' '<p>列表</p>')))
    $run1 = Invoke-DesignEntry -Environment $e1 -OrderPath (New-DesignOrder -Environment $e1)
    Test-Case 'DE01 design 成功：結束碼 0、Demo 檔寫入 ui-demo\<dispatch_slug>、報告為 summary、紀錄含 demo 區塊' {
        Assert-True ($null -ne $run1.Document) ('stdout 不是 JSON：' + $run1.Stdout + ' / stderr：' + $run1.Stderr)
        Assert-Equal 0 $run1.ExitCode
        Assert-Equal 'success' $run1.Document.status
        $attempt = $run1.Document.attempt
        Assert-Equal "<html>`n</html>`n" ([IO.File]::ReadAllText((Join-Path $e1.Demo 'index.html')))
        Assert-Equal '<p>列表</p>' ([IO.File]::ReadAllText((Join-Path $e1.Demo 'screens\leave-list.html')))
        Assert-True ([IO.File]::ReadAllText($attempt.report_path).Contains('完成 Demo。沿用範本預設 token。')) '報告應為 summary'
        Assert-Equal $true $attempt.demo.written
        Assert-Equal $e1.Demo $attempt.demo.destination
        Assert-Equal 2 @($attempt.demo.files).Count
        $record = Get-Content -LiteralPath $attempt.record_path -Raw | ConvertFrom-Json
        Assert-Equal $true $record.demo.written
        Assert-Equal 'design' $record.task_type
    }
    Test-Case 'DE02 啟動命令列：--json-schema 指向該次輸出目錄的 demo-schema.json，prompt 要求結構化輸出且只讀 add-dir 範圍' {
        $call = @(Get-AgyCall -Directory $e1.Scenarios)[0]
        $argument = @($call.args)
        $schemaPath = $argument[([array]::IndexOf($argument, '--json-schema') + 1)]
        Assert-Equal (Join-Path $e1.ReportRoot ('runs\' + $run1.Document.attempt.run_key + '\demo-schema.json')) $schemaPath
        $schema = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($schemaPath))
        Assert-Equal @('files', 'summary') @($schema.required)
        Assert-Equal @('path', 'content') @($schema.properties.files.items.required)
        Assert-Equal 'plan' $argument[([array]::IndexOf($argument, '--mode') + 1)]
        Assert-True (($argument -join ' ') -notmatch 'sandbox|dangerously') '不得有 --sandbox 與略過權限旗標'
        $prompt = [string](ConvertFrom-Json -InputObject $call.stdin_text).message.content
        foreach ($fragment in @('結構化輸出', '.html、.css、.js、.json、.svg、.md', '最多 20 檔', '只讀取 --add-dir 加入的目錄內的檔案', 'file://')) { Assert-True $prompt.Contains($fragment) ('prompt 缺少：' + $fragment) }
        Assert-True ($prompt.Contains('讀完 `' + (Join-Path $e1.AiRoot 'instructions.md') + '` 的全文')) 'design 要求先讀完 instructions.md 全文'
    }
    $e2 = New-DesignEnvironment -Name 'demo-entry-overwrite'
    $null = Set-AgyScenario -Directory $e2.Scenarios -Scenario (Get-DemoScenario -File @((New-DemoFile 'index.html' 'V1'), (New-DemoFile 'old.css' 'o')))
    $first = Invoke-DesignEntry -Environment $e2 -OrderPath (New-DesignOrder -Environment $e2)
    $null = Set-AgyScenario -Directory $e2.Scenarios -Scenario (Get-DemoScenario -File @((New-DemoFile 'index.html' 'V2')))
    $second = Invoke-DesignEntry -Environment $e2 -OrderPath (New-DesignOrder -Environment $e2)
    Test-Case 'DE03 同一 dispatch_slug 重跑：覆寫前備份前一版，目的地只含新版檔案' {
        Assert-Equal 0 $first.ExitCode
        Assert-Equal 0 $second.ExitCode ('stderr：' + $second.Stderr)
        Assert-Equal 'V2' ([IO.File]::ReadAllText((Join-Path $e2.Demo 'index.html')))
        Assert-True (-not [IO.File]::Exists((Join-Path $e2.Demo 'old.css'))) '舊檔不得殘留'
        $backup = [string]$second.Document.attempt.demo.backup_path
        Assert-True ($backup.Length -gt 0) '應有備份路徑'
        Assert-Equal 'V1' ([IO.File]::ReadAllText((Join-Path $backup 'index.html')))
        Assert-Equal 'o' ([IO.File]::ReadAllText((Join-Path $backup 'old.css')))
        Assert-True ([IO.File]::Exists((Join-Path (Split-Path -Parent (Split-Path -Parent $backup)) 'manifest.txt'))) '應有 manifest.txt'
    }
    $e3 = New-DesignEnvironment -Name 'demo-entry-escape'
    $null = Set-AgyScenario -Directory $e3.Scenarios -Scenario (Get-DemoScenario -File @((New-DemoFile 'index.html' 'ok'), (New-DemoFile '..\evil.html' 'x')))
    $run3 = Invoke-DesignEntry -Environment $e3 -OrderPath (New-DesignOrder -Environment $e3)
    Test-Case 'DE04 路徑逃逸：failed demo-path-invalid、結束碼 1，目的地與逃逸位置都沒有任何新檔' {
        Assert-True ($null -ne $run3.Document) ('stdout 不是 JSON：' + $run3.Stdout)
        Assert-Equal 1 $run3.ExitCode
        Assert-Equal 'failed' $run3.Document.attempt.result
        Assert-Equal 'demo-path-invalid' $run3.Document.attempt.failure_reason
        Assert-True (-not [IO.Directory]::Exists($e3.Demo)) '目的地不得建立'
        Assert-True (-not [IO.File]::Exists((Join-Path $e3.Exec '.local\ai-sessions\evil.html'))) '逃逸檔不得出現'
        Assert-Equal $false $run3.Document.attempt.demo.written
        Assert-True ($run3.Stderr.Contains('demo-path-invalid')) 'stderr 應說明原因'
    }
    $e4 = New-DesignEnvironment -Name 'demo-entry-empty'
    $null = Set-AgyScenario -Directory $e4.Scenarios -Scenario (Get-DemoScenario -File @())
    $run4 = Invoke-DesignEntry -Environment $e4 -OrderPath (New-DesignOrder -Environment $e4)
    Test-Case 'DE05 files 為空：failed demo-empty，不建立目的地' {
        Assert-Equal 1 $run4.ExitCode
        Assert-Equal 'demo-empty' $run4.Document.attempt.failure_reason
        Assert-True (-not [IO.Directory]::Exists($e4.Demo)) '目的地不得建立'
    }
    $e5 = New-DesignEnvironment -Name 'demo-entry-nostructured'
    $null = Set-AgyScenario -Directory $e5.Scenarios -Scenario @{ response = 'plain text only' }
    $run5 = Invoke-DesignEntry -Environment $e5 -OrderPath (New-DesignOrder -Environment $e5)
    Test-Case 'DE06 回應沒有 structured_output：視為 files 為空，failed demo-empty' {
        Assert-Equal 1 $run5.ExitCode
        Assert-Equal 'demo-empty' $run5.Document.attempt.failure_reason
        Assert-True (-not [IO.Directory]::Exists($e5.Demo)) '目的地不得建立'
    }
    $e6 = New-DesignEnvironment -Name 'demo-entry-locked'
    $null = Set-AgyScenario -Directory $e6.Scenarios -Scenario (Get-DemoScenario -File @((New-DemoFile 'index.html' 'NEW')))
    $null = [IO.Directory]::CreateDirectory((Join-Path $e6.Exec '.local\ai-sessions\ui-demo'))
    Write-TestUtf8 -Path (Join-Path $e6.Demo 'index.html') -Text 'OLD'
    $holder = New-Object System.IO.FileStream -ArgumentList @((Join-Path $e6.Exec '.local\ai-sessions\ui-demo\demo-p1.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try { $run6 = Invoke-DesignEntry -Environment $e6 -OrderPath (New-DesignOrder -Environment $e6) }
    finally { $holder.Dispose() }
    Test-Case 'DE07 目的地被鎖：failed demo-locked，既有 Demo 不變' {
        Assert-Equal 1 $run6.ExitCode
        Assert-Equal 'demo-locked' $run6.Document.attempt.failure_reason
        Assert-Equal 'OLD' ([IO.File]::ReadAllText((Join-Path $e6.Demo 'index.html')))
    }
    $e7 = New-DesignEnvironment -Name 'demo-entry-agent-error'
    Write-TestUtf8 -Path (Join-Path $e7.Demo 'index.html') -Text 'OLD'
    $scenario7 = Get-DemoScenario -File @((New-DemoFile 'index.html' 'NEW')) -Status 'ERROR'
    $scenario7['error'] = 'boom'
    $null = Set-AgyScenario -Directory $e7.Scenarios -Scenario $scenario7
    $run7 = Invoke-DesignEntry -Environment $e7 -OrderPath (New-DesignOrder -Environment $e7)
    Test-Case 'DE08 agy 失敗：不寫任何檔，既有目的地保持原樣' {
        Assert-Equal 1 $run7.ExitCode
        Assert-Equal 'agent-error' $run7.Document.attempt.failure_reason
        Assert-Equal 'OLD' ([IO.File]::ReadAllText((Join-Path $e7.Demo 'index.html')))
        Assert-True (-not [IO.Directory]::Exists((Join-Path $e7.Exec '.local\ai-sessions\backups'))) '不得建立備份'
    }
    $e7b = New-DesignEnvironment -Name 'demo-entry-dispatch-changed'
    Write-TestUtf8 -Path (Join-Path $e7b.Demo 'index.html') -Text 'OLD'
    $order7b = New-DesignOrder -Environment $e7b
    $scenario7b = Get-DemoScenario -File @((New-DemoFile 'index.html' 'NEW'))
    $scenario7b['modify_target'] = $order7b
    $null = Set-AgyScenario -Directory $e7b.Scenarios -Scenario $scenario7b
    $run7b = Invoke-DesignEntry -Environment $e7b -OrderPath $order7b
    Test-Case 'DE08b 派遣檔在執行中被改寫：failed dispatch-changed，Demo 檔不寫入、既有目的地保持原樣，報告保留' {
        Assert-True ($null -ne $run7b.Document) ('stdout 不是 JSON：' + $run7b.Stdout + ' / stderr：' + $run7b.Stderr)
        Assert-Equal 1 $run7b.ExitCode
        Assert-Equal 'dispatch-changed' $run7b.Document.attempt.failure_reason
        Assert-Equal $true $run7b.Document.attempt.dispatch_changed
        Assert-True ($null -eq $run7b.Document.attempt.demo) 'demo 應為 null'
        Assert-Equal 'OLD' ([IO.File]::ReadAllText((Join-Path $e7b.Demo 'index.html')))
        Assert-True (-not [IO.Directory]::Exists((Join-Path $e7b.Exec '.local\ai-sessions\backups'))) '不得建立備份'
        Assert-True (Test-Path -LiteralPath $run7b.Document.attempt.report_path) '報告應保留'
    }
    $e8 = New-DesignEnvironment -Name 'demo-entry-bad-root'
    $null = Set-AgyScenario -Directory $e8.Scenarios -Scenario (Get-DemoScenario -File @((New-DemoFile 'index.html' 'x')))
    $oddRoot = Join-Path $e8.Exec 'odd-report'
    $null = [IO.Directory]::CreateDirectory($oddRoot)
    $run8 = Invoke-DesignEntry -Environment $e8 -OrderPath (New-DesignOrder -Environment $e8 -Override @{ report_line_root = $oddRoot })
    Test-Case 'DE09 report_line_root 結尾不是 .local\ai-sessions\report\<line_slug>：啟動前拒絕，結束碼 2，沒有啟動 agy' {
        Assert-Equal 2 $run8.ExitCode
        Assert-Equal 'RunPathsInvalid' $run8.Document.error.code
        Assert-True ($run8.Stderr.Contains('demo-destination-invalid')) 'stderr 應列出原因'
        Assert-Equal 0 @(Get-AgyCall -Directory $e8.Scenarios).Count
    }
    Test-Case 'DE10 只有 design 啟用結構化輸出與 Demo 寫入，review、factcheck 不受影響' {
        $e9 = New-DesignEnvironment -Name 'demo-entry-review-unaffected'
        $order = Resolve-AgyDemoDestination -ReportLineRoot $e9.ReportRoot -DispatchSlug 'demo-p1'
        Assert-True (-not [IO.Directory]::Exists($order.ui_demo_root)) '只有 design 才會建立 ui-demo'
        Assert-True (-not (Get-AgyTaskTypeSetting -TaskType 'review').structured) 'review 不是 structured'
        Assert-True (-not (Get-AgyTaskTypeSetting -TaskType 'factcheck').structured) 'factcheck 不是 structured'
        Assert-True (Get-AgyTaskTypeSetting -TaskType 'design').structured 'design 是 structured'
    }
}
finally {
    [Environment]::SetEnvironmentVariable('FAKE_AGY_SCENARIO', $savedScenario)
}

exit (Complete-TestRun)
