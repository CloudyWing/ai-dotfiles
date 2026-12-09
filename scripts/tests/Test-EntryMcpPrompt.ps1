#Requires -Version 7.0
[CmdletBinding()]
param()

# wing-ai mcp（scripts\entry\40-mcp-prompt.ps1）與 Playwright 前置（scripts\entry\50-playwright.ps1）的問答測試。
# 每個案例以子行程執行 Invoke-EntryMcpPrompt，stdin 由測試餵入；子行程的 USERPROFILE、LOCALAPPDATA、ProgramFiles 與 PATH 都指向暫存目錄，
# PATH 只含假的 claude、winget、wsl、node 與 npx，不碰真實的使用者設定、Claude CLI 與 winget。
# 多數案例以暫存的假 Register-McpServer.ps1（記錄引數、結束碼由環境變數決定）當作 -RepoRoot，驗證問答與呼叫形式；
# 一個案例使用真實的 Register-McpServer.ps1 搭配假 claude，驗證 mcp-lab 的登記網址。暫存根目錄使用 $env:LOCALAPPDATA\Temp。

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$pwshCommand = Get-Command -Name 'pwsh' -ErrorAction Stop
$pwshPath = if ([string]::IsNullOrWhiteSpace($pwshCommand.Source)) { $pwshCommand.Path } else { $pwshCommand.Source }
$tempBase = Join-Path (Join-Path $env:LOCALAPPDATA 'Temp') ('entry-mcp-prompt-' + [guid]::NewGuid().ToString('N'))
$utf8Bom = New-Object System.Text.UTF8Encoding($true)
$utf8 = New-Object System.Text.UTF8Encoding($false)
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

function New-PromptEnvironment {
    # 暫存的假環境：bin（假命令）、user、localappdata、pf（ProgramFiles）、pf86，以及假的 repo 根目錄（含複製的 claude-user-config.ps1 與假 Register-McpServer.ps1）。
    param([switch]$WithWinget, [switch]$WithWsl, [string]$WslOutput = "Ubuntu-24.04`r`nDebian`r`n")
    $root = Join-Path $tempBase ('env-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $environment = [pscustomobject]@{
        Root = $root
        Bin = (Join-Path $root 'bin')
        UserProfile = (Join-Path $root 'user')
        LocalAppData = (Join-Path $root 'user\AppData\Local')
        ProgramFiles = (Join-Path $root 'pf')
        ProgramFiles86 = (Join-Path $root 'pf86')
        FakeRepo = (Join-Path $root 'repo')
        RegisterLog = (Join-Path $root 'register.log')
        WingetLog = (Join-Path $root 'winget.log')
        ClaudeLog = (Join-Path $root 'claude.log')
    }
    foreach ($directory in @($environment.Bin, $environment.UserProfile, $environment.LocalAppData, $environment.ProgramFiles, $environment.ProgramFiles86, (Join-Path $environment.FakeRepo 'scripts\lib'))) {
        $null = New-Item -ItemType Directory -Path $directory -Force
    }
    Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\lib\claude-user-config.ps1') -Destination (Join-Path $environment.FakeRepo 'scripts\lib\claude-user-config.ps1')
    $fakeRegister = @'
param([switch]$McpLab, [string]$McpLabHost, [switch]$InfraLab, [string]$InfraLabDistro, [string]$InfraLabWslRepo, [switch]$FlaUI, [string]$FlaUIPath, [switch]$Playwright, [switch]$Replace, [switch]$Check)
$parts = foreach ($key in $PSBoundParameters.Keys) { if ($PSBoundParameters[$key] -is [switch]) { '-' + $key } else { '-' + $key + ' ' + $PSBoundParameters[$key] } }
[IO.File]::AppendAllText($env:REGISTER_LOG, (($parts -join ' ') + "`n"))
if (-not [string]::IsNullOrEmpty($env:REGISTER_EXIT)) { exit ([int]$env:REGISTER_EXIT) }
exit 0
'@
    [IO.File]::WriteAllText((Join-Path $environment.FakeRepo 'scripts\Register-McpServer.ps1'), $fakeRegister, $utf8Bom)
    [IO.File]::WriteAllText((Join-Path $environment.Bin 'claude.cmd'), "@echo off`r`necho %* >> `"%CLAUDE_CALL_LOG%`"`r`nexit /b 0`r`n", $utf8)
    if ($WithWinget) {
        $winget = @'
@echo off
echo %* >> "%WINGET_LOG%"
if "%3"=="OpenJS.NodeJS.LTS" (
  (echo @echo off& echo echo v22.1.0)> "%FAKE_BIN%\node.cmd"
  (echo @echo off& echo exit /b 0)> "%FAKE_BIN%\npx.cmd"
)
if "%3"=="Google.Chrome" (
  mkdir "%FAKE_PF%\Google\Chrome\Application" 2>nul
  echo x> "%FAKE_PF%\Google\Chrome\Application\chrome.exe"
)
exit /b 0
'@
        [IO.File]::WriteAllText((Join-Path $environment.Bin 'winget.cmd'), $winget.Replace("`r`n", "`n").Replace("`n", "`r`n"), $utf8)
    }
    if ($WithWsl) {
        $lines = @($WslOutput -split "`r?`n" | Where-Object { $_ })
        $wsl = "@echo off`r`n" + ((@($lines | ForEach-Object { 'echo ' + $_ }) -join "`r`n")) + "`r`nexit /b 0`r`n"
        [IO.File]::WriteAllText((Join-Path $environment.Bin 'wsl.cmd'), $wsl, $utf8)
    }
    return $environment
}

function Set-FakeNode {
    param([object]$Environment, [string]$Version = 'v22.1.0', [switch]$WithNpx)
    [IO.File]::WriteAllText((Join-Path $Environment.Bin 'node.cmd'), "@echo off`r`necho $Version`r`n", $utf8)
    if ($WithNpx) { [IO.File]::WriteAllText((Join-Path $Environment.Bin 'npx.cmd'), "@echo off`r`nexit /b 0`r`n", $utf8) }
}

function Set-FakeChrome {
    param([object]$Environment)
    $directory = Join-Path $Environment.ProgramFiles 'Google\Chrome\Application'
    $null = New-Item -ItemType Directory -Path $directory -Force
    [IO.File]::WriteAllText((Join-Path $directory 'chrome.exe'), 'x')
}

function Invoke-PromptChild {
    # 以子行程執行 Invoke-EntryMcpPrompt。ArgumentText 是附在命令後的引數（項目與 -Replace）；UseRealRepo 時 -RepoRoot 為真實的 repo 根目錄。
    param([object]$Environment, [string]$ArgumentText = '', [string]$Stdin = '', [switch]$UseRealRepo, [hashtable]$ExtraEnvironment = @{}, [int]$TimeoutSeconds = 120)
    $repoArgument = if ($UseRealRepo) { $repoRoot } else { $Environment.FakeRepo }
    $scriptText = @"
[Console]::OutputEncoding = [Text.UTF8Encoding]::new(`$false)
. '$repoRoot\scripts\entry\00-common.ps1'
. '$repoRoot\scripts\entry\40-mcp-prompt.ps1'
. '$repoRoot\scripts\entry\50-playwright.ps1'
`$result = @(Invoke-EntryMcpPrompt $ArgumentText -RepoRoot '$repoArgument' -PathRefresh {})
exit ([int]`$result[-1])
"@
    $scriptPath = Join-Path $Environment.Root ('child-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.ps1')
    [IO.File]::WriteAllText($scriptPath, $scriptText, $utf8Bom)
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
    $startInfo.EnvironmentVariables['USERPROFILE'] = $Environment.UserProfile
    $startInfo.EnvironmentVariables['HOME'] = $Environment.UserProfile
    $startInfo.EnvironmentVariables['LOCALAPPDATA'] = $Environment.LocalAppData
    $startInfo.EnvironmentVariables['ProgramFiles'] = $Environment.ProgramFiles
    $startInfo.EnvironmentVariables['ProgramFiles(x86)'] = $Environment.ProgramFiles86
    $startInfo.EnvironmentVariables['PATH'] = (@($Environment.Bin, (Split-Path -Parent $pwshPath), (Join-Path $env:WINDIR 'System32')) -join ';')
    $startInfo.EnvironmentVariables['REGISTER_LOG'] = $Environment.RegisterLog
    $startInfo.EnvironmentVariables['WINGET_LOG'] = $Environment.WingetLog
    $startInfo.EnvironmentVariables['CLAUDE_CALL_LOG'] = $Environment.ClaudeLog
    $startInfo.EnvironmentVariables['FAKE_BIN'] = $Environment.Bin
    $startInfo.EnvironmentVariables['FAKE_PF'] = $Environment.ProgramFiles
    $startInfo.EnvironmentVariables['AI_AGENTS_CHROME_BASE_DIRS'] = (@($Environment.ProgramFiles, $Environment.ProgramFiles86, $Environment.LocalAppData) -join ';')
    foreach ($name in @('CODEX_HOME', 'CLAUDE_CONFIG_DIR', 'REGISTER_EXIT')) { [void]$startInfo.EnvironmentVariables.Remove($name) }
    foreach ($name in $ExtraEnvironment.Keys) { $startInfo.EnvironmentVariables[$name] = [string]$ExtraEnvironment[$name] }
    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if ($Stdin.Length -gt 0) { $process.StandardInput.Write($Stdin) }
        $process.StandardInput.Close()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) { try { $process.Kill($true) } catch { }; throw '子行程逾時' }
        $process.WaitForExit()
        return [pscustomobject]@{ ExitCode = $process.ExitCode; StdOut = $stdoutTask.GetAwaiter().GetResult(); StdErr = $stderrTask.GetAwaiter().GetResult() }
    }
    finally { $process.Dispose() }
}

function Get-LogLine {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return ,@() }
    return ,@([IO.File]::ReadAllLines($Path) | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

try {
    $null = New-Item -ItemType Directory -Path $tempBase -Force

    # ---- mcp-lab ----
    Test-Case 'M01 問答 y、主機、n、n、n（真實 Register-McpServer.ps1 搭配假 claude）：11 次 mcp add 的網址主機都是輸入的主機' {
        $environment = New-PromptEnvironment
        $run = Invoke-PromptChild -Environment $environment -Stdin "y`n127.0.0.2`nn`nn`nn`n" -UseRealRepo
        $calls = Get-LogLine -Path $environment.ClaudeLog
        $adds = @($calls | Where-Object { $_ -match '^mcp add --transport http --scope user mcp-' })
        Assert-True ($adds.Count -eq 11) ('應有 11 次 mcp add，實際 ' + $adds.Count + "`n" + $run.StdOut + $run.StdErr)
        Assert-True (@($adds | Where-Object { $_ -match 'http://127\.0\.0\.2:\d+/mcp\s*$' }).Count -eq 11) ($adds -join '; ')
        Assert-True ($run.StdOut.Contains('登記結果檢查') -and $run.StdOut.Contains('統計：')) ('應顯示 -Check 的統計：' + $run.StdOut)
        $true
    }
    Test-Case 'M02 mcp-lab 預設主機：直接按 Enter 為 127.0.0.1；呼叫形式為 -McpLab -McpLabHost <主機>，之後 -Check 帶同一主機' {
        $environment = New-PromptEnvironment
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'mcp-lab' -Stdin "`n"
        $log = Get-LogLine -Path $environment.RegisterLog
        Assert-True ($run.ExitCode -eq 0) ($run.StdOut + $run.StdErr)
        Assert-True ($log.Count -eq 2 -and $log[0] -ceq '-McpLab -McpLabHost 127.0.0.1' -and $log[1] -ceq '-Check -McpLab -McpLabHost 127.0.0.1') ($log -join ' | ')
        $true
    }
    Test-Case 'M03 mcp-lab 連續 3 次主機無效（a b、x;y、::1）：略過並計為失敗，結束碼 1，不呼叫 Register-McpServer.ps1' {
        $environment = New-PromptEnvironment
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'mcp-lab' -Stdin "a b`nx;y`n::1`n"
        Assert-True ($run.ExitCode -eq 1) ('結束碼 ' + $run.ExitCode)
        Assert-True (-not (Test-Path -LiteralPath $environment.RegisterLog)) '不應呼叫 Register-McpServer.ps1'
        Assert-True ($run.StdOut.Contains('連續 3 次輸入無效')) $run.StdOut
        $true
    }
    Test-Case 'M04 第 2 次輸入有效即使用：先 a b 再 10.0.0.5' {
        $environment = New-PromptEnvironment
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'mcp-lab' -Stdin "a b`n10.0.0.5`n"
        $log = Get-LogLine -Path $environment.RegisterLog
        Assert-True ($run.ExitCode -eq 0 -and $log[0] -ceq '-McpLab -McpLabHost 10.0.0.5') ($log -join ' | ')
        $true
    }
    Test-Case 'M05 -Replace 轉給 Register-McpServer.ps1 的登記呼叫（檢查呼叫不帶）' {
        $environment = New-PromptEnvironment
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'mcp-lab -Replace' -Stdin "`n"
        $log = Get-LogLine -Path $environment.RegisterLog
        Assert-True ($run.ExitCode -eq 0 -and $log[0] -ceq '-McpLab -McpLabHost 127.0.0.1 -Replace' -and $log[1] -ceq '-Check -McpLab -McpLabHost 127.0.0.1') ($log -join ' | ')
        $true
    }
    Test-Case 'M06 Register-McpServer.ps1 結束碼非 0（登記或檢查）時整體結束碼為 1' {
        $environment = New-PromptEnvironment
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'mcp-lab' -Stdin "`n" -ExtraEnvironment @{ REGISTER_EXIT = '1' }
        Assert-True ($run.ExitCode -eq 1) ('結束碼 ' + $run.ExitCode)
        $true
    }

    # ---- infra-lab ----
    Test-Case 'I01 infra-lab：假 wsl 輸出 Ubuntu-24.04 與 Debian，發行版空白回答使用 Ubuntu-24.04；路徑依輸入' {
        $environment = New-PromptEnvironment -WithWsl
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'infra-lab' -Stdin "`n/home/me/infra-lab`n"
        $log = Get-LogLine -Path $environment.RegisterLog
        Assert-True ($run.ExitCode -eq 0) ($run.StdOut + $run.StdErr)
        Assert-True ($run.StdOut.Contains('1. Ubuntu-24.04') -and $run.StdOut.Contains('2. Debian')) $run.StdOut
        Assert-True ($log[0] -ceq '-InfraLab -InfraLabDistro Ubuntu-24.04 -InfraLabWslRepo /home/me/infra-lab' -and $log[1] -ceq '-Check -InfraLab -InfraLabDistro Ubuntu-24.04 -InfraLabWslRepo /home/me/infra-lab') ($log -join ' | ')
        $true
    }
    Test-Case 'I02 infra-lab：輸入編號 2 選到 Debian；已登記的值作為預設（發行版在清單中時採用、路徑為 args 去除 /scripts/mcp.sh）' {
        $environment = New-PromptEnvironment -WithWsl
        $byNumber = Invoke-PromptChild -Environment $environment -ArgumentText 'infra-lab' -Stdin "2`n/home/me/infra-lab`n"
        $logByNumber = Get-LogLine -Path $environment.RegisterLog
        Assert-True ($logByNumber[0] -ceq '-InfraLab -InfraLabDistro Debian -InfraLabWslRepo /home/me/infra-lab') ($logByNumber -join ' | ')
        $environment2 = New-PromptEnvironment -WithWsl
        $registered = '{"mcpServers":{"infra-lab":{"type":"stdio","command":"wsl.exe","args":["-d","Debian","-e","bash","/work/infra-lab/scripts/mcp.sh"],"env":{}}}}'
        [IO.File]::WriteAllText((Join-Path $environment2.UserProfile '.claude.json'), $registered, $utf8)
        $byDefault = Invoke-PromptChild -Environment $environment2 -ArgumentText 'infra-lab' -Stdin "`n`n"
        $logByDefault = Get-LogLine -Path $environment2.RegisterLog
        Assert-True ($byDefault.ExitCode -eq 0 -and $logByDefault[0] -ceq '-InfraLab -InfraLabDistro Debian -InfraLabWslRepo /work/infra-lab') ($logByDefault -join ' | ')
        $true
    }
    Test-Case 'I03 infra-lab：沒有 wsl 時清單為空且無預設，空白回答無效；連續 3 次無效後略過，結束碼 1，不呼叫 Register-McpServer.ps1' {
        $environment = New-PromptEnvironment
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'infra-lab' -Stdin "`n`n`n`n`n`n"
        Assert-True ($run.ExitCode -eq 1) ('結束碼 ' + $run.ExitCode)
        Assert-True (-not (Test-Path -LiteralPath $environment.RegisterLog)) '不應呼叫 Register-McpServer.ps1'
        $true
    }
    Test-Case 'I04 Get-EntryWslDistribution：輸出含 NUL 與空行時去除並切行；wsl 結束碼非 0 時回傳空陣列' {
        $environment = New-PromptEnvironment
        $wslScript = "@echo off`r`nif ""%FAKE_WSL_FAIL%""==""1"" exit /b 1`r`npowershell.exe -NoProfile -Command ""[Console]::Out.Write('A' + [char]0 + 'B' + [char]13 + [char]10 + [char]13 + [char]10 + ' Debian ' + [char]13 + [char]10)""`r`nexit /b 0`r`n"
        [IO.File]::WriteAllText((Join-Path $environment.Bin 'wsl.cmd'), $wslScript, $utf8)
        $marker = Join-Path $environment.Root 'distros.txt'
        $childScript = "`$env:FAKE_WSL_FAIL = `$env:CASE_FAIL`n. '$repoRoot\scripts\entry\00-common.ps1'`n. '$repoRoot\scripts\entry\40-mcp-prompt.ps1'`nConvertTo-Json -InputObject @(Get-EntryWslDistribution) -Compress"
        $scriptPath = Join-Path $environment.Root 'dist.ps1'
        [IO.File]::WriteAllText($scriptPath, $childScript, $utf8Bom)
        $results = @{}
        foreach ($mode in @('0', '1')) {
            $startInfo = New-Object System.Diagnostics.ProcessStartInfo
            $startInfo.FileName = $pwshPath
            foreach ($argument in @('-NoProfile', '-NonInteractive', '-File', $scriptPath)) { $startInfo.ArgumentList.Add($argument) }
            $startInfo.UseShellExecute = $false
            $startInfo.RedirectStandardOutput = $true
            $startInfo.RedirectStandardInput = $true
            $startInfo.StandardOutputEncoding = [Text.Encoding]::UTF8
            $startInfo.EnvironmentVariables['PATH'] = (@($environment.Bin, (Split-Path -Parent $pwshPath), (Join-Path $env:WINDIR 'System32'), (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0')) -join ';')
            $startInfo.EnvironmentVariables['CASE_FAIL'] = $mode
            $process = [System.Diagnostics.Process]::Start($startInfo)
            $process.StandardInput.Close()
            $results[$mode] = $process.StandardOutput.ReadToEnd().Trim()
            $process.WaitForExit()
            $process.Dispose()
        }
        Assert-True ($results['0'] -ceq '["AB","Debian"]') ('成功時：' + $results['0'])
        Assert-True ($results['1'] -ceq '[]') ('失敗時：' + $results['1'])
        $true
    }

    # ---- flaui ----
    Test-Case 'F01 FlaUI 預設路徑存在：不讀取 stdin，直接呼叫 -FlaUI（不帶路徑），再 -Check -FlaUI' {
        $environment = New-PromptEnvironment
        $default = Join-Path $environment.LocalAppData 'Programs\FlaUI-MCP'
        $null = New-Item -ItemType Directory -Path $default -Force
        [IO.File]::WriteAllText((Join-Path $default 'FlaUI.Mcp.exe'), 'x')
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'flaui'
        $log = Get-LogLine -Path $environment.RegisterLog
        Assert-True ($run.ExitCode -eq 0 -and $log.Count -eq 2 -and $log[0] -ceq '-FlaUI' -and $log[1] -ceq '-Check -FlaUI') ($run.StdOut + ($log -join ' | '))
        Assert-True (-not $run.StdOut.Contains('完整路徑')) '預設路徑存在時不應詢問'
        $true
    }
    Test-Case 'F02 FlaUI 預設路徑不存在：空白回答略過並計為成功；輸入存在的檔案時以 -FlaUIPath 登記；檔案不存在時重問，連續 3 次後失敗' {
        $skipEnvironment = New-PromptEnvironment
        $skipped = Invoke-PromptChild -Environment $skipEnvironment -ArgumentText 'flaui' -Stdin "`n"
        Assert-True ($skipped.ExitCode -eq 0 -and -not (Test-Path -LiteralPath $skipEnvironment.RegisterLog)) ('略過：' + $skipped.StdOut)
        $pathEnvironment = New-PromptEnvironment
        $exePath = Join-Path $pathEnvironment.Root 'tools dir\FlaUI.Mcp.exe'
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $exePath) -Force
        [IO.File]::WriteAllText($exePath, 'x')
        $withPath = Invoke-PromptChild -Environment $pathEnvironment -ArgumentText 'flaui' -Stdin ($exePath + "`n")
        $log = Get-LogLine -Path $pathEnvironment.RegisterLog
        Assert-True ($withPath.ExitCode -eq 0 -and $log[0] -ceq ('-FlaUI -FlaUIPath ' + $exePath) -and $log[1] -ceq ('-Check -FlaUI -FlaUIPath ' + $exePath)) ($log -join ' | ')
        $badEnvironment = New-PromptEnvironment
        $bad = Invoke-PromptChild -Environment $badEnvironment -ArgumentText 'flaui' -Stdin "C:\no\such1.exe`nC:\no\such2.exe`nC:\no\such3.exe`n"
        Assert-True ($bad.ExitCode -eq 1 -and -not (Test-Path -LiteralPath $badEnvironment.RegisterLog)) ('不存在：' + $bad.StdOut)
        $true
    }

    # ---- 項目選擇與 EOF ----
    Test-Case 'S01 沒有指定項目：依序詢問 mcp-lab、infra-lab、flaui、playwright；全部答 n 時沒有登記，結束碼 0' {
        $environment = New-PromptEnvironment
        $run = Invoke-PromptChild -Environment $environment -Stdin "n`nn`nn`nn`n"
        Assert-True ($run.ExitCode -eq 0) ($run.StdOut + $run.StdErr)
        $order = @('是否登記 mcp-lab？', '是否登記 infra-lab？', '是否登記 flaui？', '是否登記 playwright？')
        $last = -1
        foreach ($question in $order) {
            $index = $run.StdOut.IndexOf($question)
            Assert-True ($index -gt $last) ('詢問順序不符：' + $question + "`n" + $run.StdOut)
            $last = $index
        }
        Assert-True (-not (Test-Path -LiteralPath $environment.RegisterLog)) '全部答 n 不應呼叫 Register-McpServer.ps1'
        $true
    }
    Test-Case 'S02 stdin EOF：確認題視為否；指定項目時必填值取不到輸入，略過並計為失敗（訊息含「未取得輸入」）' {
        $eofEnvironment = New-PromptEnvironment
        $eof = Invoke-PromptChild -Environment $eofEnvironment
        Assert-True ($eof.ExitCode -eq 0 -and -not (Test-Path -LiteralPath $eofEnvironment.RegisterLog)) ('EOF：' + $eof.StdOut)
        foreach ($itemName in @('mcp-lab', 'infra-lab', 'flaui')) {
            $environment = New-PromptEnvironment
            $run = Invoke-PromptChild -Environment $environment -ArgumentText $itemName
            Assert-True ($run.ExitCode -eq 1 -and $run.StdOut.Contains('未取得輸入') -and -not (Test-Path -LiteralPath $environment.RegisterLog)) ($itemName + '：' + $run.StdOut)
        }
        $true
    }
    Test-Case 'S03 未知的項目：結束碼 1，列出可用項目，不呼叫 Register-McpServer.ps1' {
        $environment = New-PromptEnvironment
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'no-such-item'
        Assert-True ($run.ExitCode -eq 1 -and $run.StdOut.Contains('未知的項目 no-such-item') -and $run.StdOut.Contains('mcp-lab') -and -not (Test-Path -LiteralPath $environment.RegisterLog)) $run.StdOut
        $true
    }

    # ---- Playwright 前置 ----
    Test-Case 'W01 沒有 node：問答 y（Node.js）、y（Chrome），winget 依序安裝 OpenJS.NodeJS.LTS 與 Google.Chrome，之後以 -Playwright 登記，結束碼 0' {
        $environment = New-PromptEnvironment -WithWinget
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'playwright' -Stdin "y`ny`n"
        $winget = Get-LogLine -Path $environment.WingetLog
        $log = Get-LogLine -Path $environment.RegisterLog
        Assert-True ($run.ExitCode -eq 0) ($run.StdOut + $run.StdErr)
        Assert-True ($winget.Count -eq 2 -and $winget[0] -ceq 'install --id OpenJS.NodeJS.LTS -e --source winget' -and $winget[1] -ceq 'install --id Google.Chrome -e --source winget') ($winget -join ' | ')
        Assert-True ($log[0] -ceq '-Playwright' -and $log[1] -ceq '-Check -Playwright') ($log -join ' | ')
        $true
    }
    Test-Case 'W02 Node.js v22、npx 與 Chrome 都已存在：不讀 stdin、不呼叫 winget，直接登記' {
        $environment = New-PromptEnvironment -WithWinget
        Set-FakeNode -Environment $environment -Version 'v22.1.0' -WithNpx
        Set-FakeChrome -Environment $environment
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'playwright'
        $log = Get-LogLine -Path $environment.RegisterLog
        Assert-True ($run.ExitCode -eq 0 -and $log[0] -ceq '-Playwright' -and -not (Test-Path -LiteralPath $environment.WingetLog)) ($run.StdOut + ($log -join ' | '))
        $true
    }
    Test-Case 'W03 stdin 答 n（Node.js）：沒有 Node.js 安裝紀錄，沒有登記，結束碼 1' {
        $environment = New-PromptEnvironment -WithWinget
        Set-FakeChrome -Environment $environment
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'playwright' -Stdin "n`n"
        $winget = Get-LogLine -Path $environment.WingetLog
        Assert-True ($run.ExitCode -eq 1 -and @($winget | Where-Object { $_ -match 'NodeJS' }).Count -eq 0 -and -not (Test-Path -LiteralPath $environment.RegisterLog)) ($run.StdOut + ($winget -join ' | '))
        Assert-True ($run.StdOut.Contains('未登記 Playwright MCP')) $run.StdOut
        $true
    }
    Test-Case 'W04 答 y（Node.js）、n（Chrome）：有 Node.js 安裝紀錄、沒有 Chrome 紀錄、沒有登記，結束碼 1' {
        $environment = New-PromptEnvironment -WithWinget
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'playwright' -Stdin "y`nn`n"
        $winget = Get-LogLine -Path $environment.WingetLog
        Assert-True ($run.ExitCode -eq 1 -and $winget.Count -eq 1 -and $winget[0] -ceq 'install --id OpenJS.NodeJS.LTS -e --source winget' -and -not (Test-Path -LiteralPath $environment.RegisterLog)) ($run.StdOut + ($winget -join ' | '))
        $true
    }
    Test-Case 'W05 Node.js v18 視為不足並詢問安裝；同意後由 winget 升級，之後登記' {
        $environment = New-PromptEnvironment -WithWinget
        Set-FakeNode -Environment $environment -Version 'v18.19.0' -WithNpx
        Set-FakeChrome -Environment $environment
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'playwright' -Stdin "y`n"
        $winget = Get-LogLine -Path $environment.WingetLog
        $log = Get-LogLine -Path $environment.RegisterLog
        Assert-True ($run.StdOut.Contains('低於需要的 20')) $run.StdOut
        Assert-True ($winget.Count -eq 1 -and $winget[0] -ceq 'install --id OpenJS.NodeJS.LTS -e --source winget' -and $run.ExitCode -eq 0 -and $log[0] -ceq '-Playwright') ($run.StdOut + ($winget -join ' | '))
        $true
    }
    Test-Case 'W06 PATH 上沒有 winget：沒有任何安裝與登記，結束碼 1' {
        $environment = New-PromptEnvironment
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'playwright' -Stdin "y`ny`n"
        Assert-True ($run.ExitCode -eq 1 -and $run.StdOut.Contains('找不到 winget') -and -not (Test-Path -LiteralPath $environment.RegisterLog) -and -not (Test-Path -LiteralPath $environment.WingetLog)) $run.StdOut
        $true
    }
    Test-Case 'W07 stdin EOF：沒有安裝與登記，結束碼 1' {
        $environment = New-PromptEnvironment -WithWinget
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'playwright'
        Assert-True ($run.ExitCode -eq 1 -and -not (Test-Path -LiteralPath $environment.RegisterLog) -and -not (Test-Path -LiteralPath $environment.WingetLog)) $run.StdOut
        $true
    }
    Test-Case 'W08 winget 安裝失敗（結束碼非 0）：不登記，結束碼 1' {
        $environment = New-PromptEnvironment -WithWinget
        [IO.File]::WriteAllText((Join-Path $environment.Bin 'winget.cmd'), "@echo off`r`necho %* >> `"%WINGET_LOG%`"`r`nexit /b 5`r`n", $utf8)
        Set-FakeChrome -Environment $environment
        $run = Invoke-PromptChild -Environment $environment -ArgumentText 'playwright' -Stdin "y`n"
        Assert-True ($run.ExitCode -eq 1 -and $run.StdOut.Contains('安裝失敗') -and -not (Test-Path -LiteralPath $environment.RegisterLog)) $run.StdOut
        $true
    }
    Test-Case 'W09 前置檔案不含 Read-Host 與 ReadLine 以外的互動讀取（只經 Read-EntryAnswer 與 Read-EntryConfirmation）' {
        $hits = @(Select-String -LiteralPath (Join-Path $repoRoot 'scripts\entry\40-mcp-prompt.ps1'), (Join-Path $repoRoot 'scripts\entry\50-playwright.ps1') -Pattern 'Read-Host|ReadLine|ReadKey')
        Assert-True ($hits.Count -eq 0) (($hits | ForEach-Object { $_.Path + ':' + $_.LineNumber }) -join ';')
        $true
    }
}
catch {
    $failed++
    Write-Output "FAIL test-entry-mcp-prompt $($_.Exception.Message)"
}
finally {
    if (Test-Path -LiteralPath $tempBase) { Remove-Item -LiteralPath $tempBase -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Output "PASSED: $passed"
Write-Output "FAILED: $failed"
if ($failed -gt 0) { exit 1 }
exit 0
