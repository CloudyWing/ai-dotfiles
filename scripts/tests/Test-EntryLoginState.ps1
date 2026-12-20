#Requires -Version 7.0
[CmdletBinding()]
param()

# scripts/entry/60-login-state.ps1（wing-ai login-state）的測試。
# 以子行程執行 Invoke-EntryLoginState：PATH 前置假的 node.cmd 與 npx.cmd（npx 依環境變數 FAKE_NPX_MODE 模擬 playwright --version 與 codegen，
# 並把收到的引數寫入 FAKE_NPX_LOG），Chrome 位置以 AI_AGENTS_CHROME_BASE_DIRS 指向暫存目錄，網址可達檢查以 -ReachabilityCheck 注入，
# stdin 由測試提供（空字串代表 EOF）。測試不啟動真的瀏覽器、不連網、不執行安裝，也不讀寫真實的登入狀態檔。

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$pwshCommand = Get-Command -Name 'pwsh' -ErrorAction Stop
$pwshPath = if ([string]::IsNullOrWhiteSpace($pwshCommand.Source)) { $pwshCommand.Path } else { $pwshCommand.Source }
$tempBase = Join-Path ([IO.Path]::GetTempPath()) ('entry-login-state-' + [guid]::NewGuid().ToString('N'))
$utf8 = New-Object System.Text.UTF8Encoding($false)
$utf8Bom = New-Object System.Text.UTF8Encoding($true)
$secretCookieValue = 'SECRET-COOKIE-VALUE-67890'
$failed = 0
$passed = 0

function Test-Case {
    param([string]$Id, [scriptblock]$Check)
    try {
        $output = @(& $Check)
        $result = if ($output.Count -gt 0) { $output[-1] } else { $false }
        if (-not $result) { throw '條件不成立' }
        $script:passed++
        Write-Output "PASS $Id"
    }
    catch {
        $script:failed++
        Write-Output "FAIL $Id $($_.Exception.Message)"
    }
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message = '')
    if ($Expected -cne $Actual) { throw ("預期 [$Expected]，實際 [$Actual] $Message") }
}

function New-TestDirectory {
    $path = Join-Path $tempBase ([guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path $path -Force
    return $path
}

function New-FakeToolDirectory {
    $directory = New-TestDirectory
    [IO.File]::WriteAllText((Join-Path $directory 'node.cmd'), "@echo off`r`necho v22.1.0`r`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $directory 'npx.cmd'), "@echo off`r`nset `"FAKE_RAW_ARGS=%*`"`r`n`"$pwshPath`" -NoProfile -ExecutionPolicy Bypass -File `"%~dp0fake-npx.ps1`"`r`nexit /b %ERRORLEVEL%`r`n", $utf8)
    $fakeNpx = @'
# 假的 npx：FAKE_NPX_MODE 為 valid、invalid、fail 或 noplaywright。引數經環境變數 FAKE_RAW_ARGS 傳入（PowerShell 的 -File 會把 -name:value 形式的引數拆成兩個）。
$args = @($env:FAKE_RAW_ARGS -split ' ')
$mode = $env:FAKE_NPX_MODE
Add-Content -LiteralPath $env:FAKE_NPX_LOG -Value ($args -join ' ')
if ($args -contains '--version') {
    if ($mode -ceq 'noplaywright') { exit 1 }
    Write-Output 'Version 1.99.0'
    exit 0
}
if ($args -contains 'codegen') {
    $saveArgument = @($args | Where-Object { $_ -like '--save-storage=*' })[0]
    $target = $saveArgument.Substring('--save-storage='.Length)
    if ($mode -ceq 'valid') {
        $json = '{"cookies":[{"name":"s","value":"' + $env:FAKE_COOKIE_VALUE + '","domain":"localhost","path":"/","expires":-1}],"origins":[]}'
        [IO.File]::WriteAllText($target, $json)
        exit 0
    }
    if ($mode -ceq 'invalid') { [IO.File]::WriteAllText($target, '{}'); exit 0 }
    if ($mode -ceq 'fail') { [IO.File]::WriteAllText($target, '{"cookies":[{"name":"s","value":"v","expires":-1}],"origins":[]}'); exit 3 }
}
exit 0
'@
    [IO.File]::WriteAllText((Join-Path $directory 'fake-npx.ps1'), $fakeNpx, $utf8Bom)
    return $directory
}

function New-ChromeBase {
    param([switch]$Absent)
    $base = New-TestDirectory
    if (-not $Absent) {
        $chromeDirectory = Join-Path $base 'Google\Chrome\Application'
        $null = New-Item -ItemType Directory -Path $chromeDirectory -Force
        [IO.File]::WriteAllText((Join-Path $chromeDirectory 'chrome.exe'), 'fake', $utf8)
    }
    return $base
}

function Invoke-LoginStateRun {
    # 以子行程執行 Invoke-EntryLoginState，回傳結束碼、輸出與假 npx 的呼叫紀錄。
    param(
        [Parameter(Mandatory)][string]$WorkRoot,
        [string]$Mode = 'valid',
        [string]$Stdin = '',
        [string]$UrlArgument = '',
        [bool]$Reachable = $true,
        [switch]$NoChrome,
        [switch]$IsolatedGit,
        [int]$TimeoutSeconds = 90
    )
    $toolDirectory = New-FakeToolDirectory
    $logPath = Join-Path $toolDirectory 'npx.log'
    $chromeBase = New-ChromeBase -Absent:$NoChrome
    $emptyConfig = Join-Path $tempBase 'empty-gitconfig'
    if (-not (Test-Path -LiteralPath $emptyConfig)) { [IO.File]::WriteAllText($emptyConfig, '', $utf8) }
    $gitLines = if ($IsolatedGit) { "`$env:GIT_CONFIG_GLOBAL = '$emptyConfig'`r`n`$env:GIT_CONFIG_NOSYSTEM = '1'`r`n`$env:XDG_CONFIG_HOME = '$tempBase'`r`n" } else { '' }
    $urlText = if ([string]::IsNullOrEmpty($UrlArgument)) { '' } else { " -Url '$UrlArgument'" }
    $reachableText = if ($Reachable) { '$true' } else { '$false' }
    $child = @"
[Console]::OutputEncoding = [Text.UTF8Encoding]::new(`$false)
. '$repoRoot\scripts\entry\00-common.ps1'
. '$repoRoot\scripts\entry\50-playwright.ps1'
. '$repoRoot\scripts\entry\60-login-state.ps1'
`$env:PATH = '$toolDirectory;' + `$env:PATH
`$env:AI_AGENTS_CHROME_BASE_DIRS = '$chromeBase'
`$env:FAKE_NPX_MODE = '$Mode'
`$env:FAKE_NPX_LOG = '$logPath'
`$env:FAKE_COOKIE_VALUE = '$secretCookieValue'
$gitLines`$result = @(Invoke-EntryLoginState -WorkRoot '$WorkRoot' -RepoRoot '$repoRoot'$urlText -ReachabilityCheck { param(`$u) $reachableText })
exit `$result[-1]
"@
    $scriptPath = Join-Path $toolDirectory 'child.ps1'
    [IO.File]::WriteAllText($scriptPath, $child, $utf8Bom)
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $pwshPath
    foreach ($argument in @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath)) { $startInfo.ArgumentList.Add($argument) }
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [Text.Encoding]::UTF8
    $startInfo.StandardErrorEncoding = [Text.Encoding]::UTF8
    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if ($Stdin.Length -gt 0) { $process.StandardInput.Write($Stdin) }
        $process.StandardInput.Close()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) { try { $process.Kill($true) } catch { }; throw '子行程逾時' }
        $process.WaitForExit()
        $log = @(if (Test-Path -LiteralPath $logPath) { Get-Content -LiteralPath $logPath })
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Text = ($stdoutTask.GetAwaiter().GetResult() + $stderrTask.GetAwaiter().GetResult()); NpxLog = @($log) }
    }
    finally { $process.Dispose() }
}

try {
    $null = New-Item -ItemType Directory -Path $tempBase -Force
    $stateRelative = '.local\ai-sessions\test-context\auth-state.json'

    Test-Case 'E01 缺 Playwright：列出 npm install -g playwright 並結束碼 1，不執行 codegen' {
        $root = New-TestDirectory
        $run = Invoke-LoginStateRun -WorkRoot $root -Mode 'noplaywright' -UrlArgument 'http://localhost:5000'
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-True ($run.Text.Contains('npm install -g playwright')) $run.Text
        Assert-True (-not ($run.NpxLog -match 'codegen')) 'npx codegen 不應被執行'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $root $stateRelative))) '不應產生狀態檔'
        $true
    }
    Test-Case 'E02 缺 Chrome：列出 winget install Google.Chrome 並結束碼 1' {
        $root = New-TestDirectory
        $run = Invoke-LoginStateRun -WorkRoot $root -NoChrome -UrlArgument 'http://localhost:5000'
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-True ($run.Text.Contains('winget install Google.Chrome')) $run.Text
        Assert-True (-not ($run.NpxLog -match 'codegen')) 'npx codegen 不應被執行'
        $true
    }
    Test-Case 'E03 work-root 在 Git 工作樹內且 .local 未被忽略：停止並結束碼 1，不檢查前置也不執行 codegen' {
        $root = New-TestDirectory
        & git -C $root init --quiet
        Assert-Equal 0 $LASTEXITCODE
        $run = Invoke-LoginStateRun -WorkRoot $root -IsolatedGit -UrlArgument 'http://localhost:5000'
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-True ($run.Text.Contains('work-root: ' + $root)) $run.Text
        Assert-True ($run.Text.Contains('.local 未被 Git 忽略，停止以免狀態檔進版控')) $run.Text
        Assert-Equal 0 $run.NpxLog.Count
        $true
    }
    Test-Case 'E04 網址不可達：輸出「無法連線」並結束碼 1，不執行 codegen' {
        $root = New-TestDirectory
        $run = Invoke-LoginStateRun -WorkRoot $root -UrlArgument 'http://localhost:5000' -Reachable $false
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-True ($run.Text.Contains('無法連線 http://localhost:5000，請先啟動受測程式')) $run.Text
        Assert-True (-not ($run.NpxLog -match 'codegen')) 'npx codegen 不應被執行'
        $true
    }
    Test-Case 'E05 codegen 產出有效檔：取代 auth-state.json，輸出 login-state: saved 與 Cookie 數；以 npx --no-install 與 --channel chrome 呼叫；不輸出狀態檔內容；不留暫存檔' {
        $root = New-TestDirectory
        $statePath = Join-Path $root $stateRelative
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $statePath) -Force
        [IO.File]::WriteAllText($statePath, '{"cookies":[{"name":"old","value":"OLD","expires":-1}],"origins":[]}', $utf8)
        $run = Invoke-LoginStateRun -WorkRoot $root -UrlArgument 'http://localhost:5000'
        Assert-Equal 0 $run.ExitCode $run.Text
        Assert-True ($run.Text.Contains('login-state: saved ' + $statePath)) $run.Text
        Assert-True ($run.Text.Contains('Cookie 數：1')) $run.Text
        Assert-True (-not $run.Text.Contains($secretCookieValue)) '輸出含有 Cookie 的值'
        $saved = Get-Content -LiteralPath $statePath -Raw
        Assert-True ($saved.Contains($secretCookieValue) -and -not $saved.Contains('OLD')) '應取代為新的狀態檔'
        $codegenLine = @($run.NpxLog | Where-Object { $_ -match 'codegen' })[0]
        Assert-True ($codegenLine -match '^--no-install playwright codegen --channel chrome --save-storage=\S+auth-state\.\d+\.tmp\.json http://localhost:5000$') $codegenLine
        Assert-Equal 0 @(Get-ChildItem -LiteralPath (Split-Path -Parent $statePath) -Filter '*.tmp.json').Count
        $true
    }
    Test-Case 'E06 codegen 產出無效檔：保留既有 auth-state.json，結束碼 1，刪除暫存檔' {
        $root = New-TestDirectory
        $statePath = Join-Path $root $stateRelative
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $statePath) -Force
        [IO.File]::WriteAllText($statePath, '{"cookies":[{"name":"old","value":"OLD","expires":-1}],"origins":[]}', $utf8)
        $run = Invoke-LoginStateRun -WorkRoot $root -Mode 'invalid' -UrlArgument 'http://localhost:5000'
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-True ((Get-Content -LiteralPath $statePath -Raw).Contains('OLD')) '應保留既有狀態檔'
        Assert-Equal 0 @(Get-ChildItem -LiteralPath (Split-Path -Parent $statePath) -Filter '*.tmp.json').Count
        $true
    }
    Test-Case 'E07 codegen 結束碼非 0：即使暫存檔有效也不取代，結束碼 1，刪除暫存檔' {
        $root = New-TestDirectory
        $run = Invoke-LoginStateRun -WorkRoot $root -Mode 'fail' -UrlArgument 'http://localhost:5000'
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $root $stateRelative))) '不應產生狀態檔'
        Assert-Equal 0 @(Get-ChildItem -LiteralPath (Join-Path $root '.local\ai-sessions\test-context') -Filter '*.tmp.json').Count
        $true
    }
    Test-Case 'E08 沒有 launchSettings.json 且讀到 EOF：輸出「未取得網址」並結束碼 1' {
        $root = New-TestDirectory
        $run = Invoke-LoginStateRun -WorkRoot $root -Stdin ''
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-True ($run.Text.Contains('未取得網址')) $run.Text
        $true
    }
    Test-Case 'E09 沒有 launchSettings.json 時詢問網址：輸入的網址傳給 codegen' {
        $root = New-TestDirectory
        $run = Invoke-LoginStateRun -WorkRoot $root -Stdin "http://localhost:6000`n"
        Assert-Equal 0 $run.ExitCode $run.Text
        Assert-True (@($run.NpxLog | Where-Object { $_ -match 'codegen .* http://localhost:6000$' }).Count -eq 1) ($run.NpxLog -join '|')
        $true
    }
    Test-Case 'E10 launchSettings.json 只有一個本機網址：不詢問，直接用於 codegen' {
        $root = New-TestDirectory
        $propertyDir = Join-Path $root 'Properties'
        $null = New-Item -ItemType Directory -Path $propertyDir -Force
        [IO.File]::WriteAllText((Join-Path $propertyDir 'launchSettings.json'), '{ "profiles": { "Web": { "applicationUrl": "http://localhost:5123" } } }', $utf8)
        $run = Invoke-LoginStateRun -WorkRoot $root -Stdin ''
        Assert-Equal 0 $run.ExitCode $run.Text
        Assert-True (@($run.NpxLog | Where-Object { $_ -match 'codegen .* http://localhost:5123$' }).Count -eq 1) ($run.NpxLog -join '|')
        $true
    }
    Test-Case 'E11 launchSettings.json 有多個網址：列出編號，輸入 2 取第二筆；直接按 Enter 取第一筆' {
        $root = New-TestDirectory
        $propertyDir = Join-Path $root 'Properties'
        $null = New-Item -ItemType Directory -Path $propertyDir -Force
        [IO.File]::WriteAllText((Join-Path $propertyDir 'launchSettings.json'), '{ "profiles": { "Web": { "applicationUrl": "https://localhost:7001;http://localhost:5001" } } }', $utf8)
        $second = Invoke-LoginStateRun -WorkRoot $root -Stdin "2`n"
        Assert-Equal 0 $second.ExitCode $second.Text
        Assert-True ($second.Text.Contains('1. https://localhost:7001') -and $second.Text.Contains('2. http://localhost:5001')) $second.Text
        Assert-True (@($second.NpxLog | Where-Object { $_ -match 'codegen .* http://localhost:5001$' }).Count -eq 1) ($second.NpxLog -join '|')
        $first = Invoke-LoginStateRun -WorkRoot $root -Stdin "`n"
        Assert-True (@($first.NpxLog | Where-Object { $_ -match 'codegen .* https://localhost:7001$' }).Count -eq 1) ($first.NpxLog -join '|')
        $true
    }
    Test-Case 'E12 -Url 不是絕對的 http 或 https 網址：停止並結束碼 1' {
        $root = New-TestDirectory
        $run = Invoke-LoginStateRun -WorkRoot $root -UrlArgument 'not-a-url'
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-True ($run.Text.Contains('-Url 必須是絕對的 http 或 https 網址')) $run.Text
        Assert-True (-not ($run.NpxLog -match 'codegen')) 'npx codegen 不應被執行'
        $true
    }
    Test-Case 'E13 前置檢查只呼叫 npx --version（--no-install），不呼叫 winget 或 npm install' {
        $root = New-TestDirectory
        $run = Invoke-LoginStateRun -WorkRoot $root -Mode 'noplaywright' -UrlArgument 'http://localhost:5000'
        Assert-True (@($run.NpxLog | Where-Object { $_ -notmatch '^--no-install ' }).Count -eq 0) ($run.NpxLog -join '|')
        $true
    }
}
catch {
    $failed++
    Write-Output "FAIL test-entry-login-state $($_.Exception.Message)"
}
finally {
    if (Test-Path -LiteralPath $tempBase) { Remove-Item -LiteralPath $tempBase -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Output "PASSED: $passed"
Write-Output "FAILED: $failed"
if ($failed -gt 0) { exit 1 }
exit 0
