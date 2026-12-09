#Requires -Version 7.0
[CmdletBinding()]
param()

# install.ps1（新機器的一行安裝）的檢查：靜態（5.1 可解析、BOM、不使用 exit 與 7 以上語法、一行命令的 BOM 處理）與行為（以 powershell.exe 5.1 子行程搭配假的 winget、git、pwsh 與 claude 執行）。
# 子行程的 PATH 只含假命令目錄與 Windows PowerShell 所在目錄，USERPROFILE 指向暫存目錄，不碰真實環境；不執行真實的 winget 與 git。

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$installPath = Join-Path $repoRoot 'install.ps1'
$windowsPowerShellDirectory = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0'
$windowsPowerShellPath = Join-Path $windowsPowerShellDirectory 'powershell.exe'
$tempBase = Join-Path (Join-Path $env:LOCALAPPDATA 'Temp') ('quick-install-' + [guid]::NewGuid().ToString('N'))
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

function Get-InstallAst {
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($installPath, [ref]$tokens, [ref]$errors)
    return [pscustomobject]@{ Ast = $ast; Errors = @($errors); Tokens = $tokens }
}

function New-InstallEnvironment {
    # 假命令：winget（記錄引數）、git（clone 會建立含 bin\wing-ai.ps1 的目錄；remote get-url 回傳 FAKE_ORIGIN）、pwsh（記錄引數，結束碼 FAKE_PWSH_EXIT）、claude。
    param([string[]]$Without = @())
    $root = Join-Path $tempBase ('env-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $environment = [pscustomobject]@{
        Root = $root
        Bin = (Join-Path $root 'bin')
        UserProfile = (Join-Path $root 'user')
        Log = (Join-Path $root 'calls.log')
    }
    $null = New-Item -ItemType Directory -Path $environment.Bin -Force
    $null = New-Item -ItemType Directory -Path $environment.UserProfile -Force
    $commands = @{
        'winget' = "@echo off`r`necho winget %* >> `"%FAKE_LOG%`"`r`necho winget-stdout-line`r`nexit /b %FAKE_WINGET_EXIT%`r`n"
        'git' = "@echo off`r`necho git %* >> `"%FAKE_LOG%`"`r`nif `"%1`"==`"clone`" (`r`n  echo git-stdout-line`r`n  mkdir `"%3\bin`"`r`n  echo x> `"%3\bin\wing-ai.ps1`"`r`n  exit /b 0`r`n)`r`nif `"%1`"==`"-C`" (`r`n  echo %FAKE_ORIGIN%`r`n  exit /b 0`r`n)`r`nexit /b 0`r`n"
        'pwsh' = "@echo off`r`necho pwsh %* >> `"%FAKE_LOG%`"`r`necho pwsh-stdout-line`r`nexit /b %FAKE_PWSH_EXIT%`r`n"
        'claude' = "@echo off`r`nexit /b 0`r`n"
    }
    foreach ($name in $commands.Keys) {
        if ($Without -contains $name) { continue }
        [IO.File]::WriteAllText((Join-Path $environment.Bin ($name + '.cmd')), $commands[$name], $utf8)
    }
    return $environment
}

function Invoke-InstallChild {
    # Mode：File（以 powershell.exe 直接執行 install.ps1）或 Expression（讀入內容、去除 BOM 後以 Invoke-Expression 執行，同一行安裝命令）。
    param([object]$Environment, [string]$Mode = 'File', [string]$Origin = 'https://github.com/CloudyWing/ai-dotfiles.git', [int]$PwshExit = 0, [int]$WingetExit = 0)
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $windowsPowerShellPath
    $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass')
    # 子行程的主控台編碼取決於父行程有無主控台，先固定為 UTF-8，輸出才能穩定解碼。
    $encodingPrefix = '[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false; '
    if ($Mode -ceq 'File') { $arguments += @('-Command', ($encodingPrefix + '& ''' + $installPath + '''')) }
    else { $arguments += @('-Command', ($encodingPrefix + 'Get-Content -LiteralPath ''' + $installPath + ''' -Raw -Encoding UTF8 | ForEach-Object { $_.TrimStart([char]0xFEFF) } | Invoke-Expression')) }
    foreach ($argument in $arguments) { $startInfo.ArgumentList.Add($argument) }
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.StandardOutputEncoding = [Text.Encoding]::UTF8
    $startInfo.StandardErrorEncoding = [Text.Encoding]::UTF8
    $startInfo.EnvironmentVariables['USERPROFILE'] = $Environment.UserProfile
    $startInfo.EnvironmentVariables['PATH'] = (@($Environment.Bin, $windowsPowerShellDirectory, (Join-Path $env:WINDIR 'System32')) -join ';')
    $startInfo.EnvironmentVariables['FAKE_LOG'] = $Environment.Log
    $startInfo.EnvironmentVariables['FAKE_ORIGIN'] = $Origin
    $startInfo.EnvironmentVariables['FAKE_PWSH_EXIT'] = [string]$PwshExit
    $startInfo.EnvironmentVariables['FAKE_WINGET_EXIT'] = [string]$WingetExit
    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(120000)) { try { $process.Kill($true) } catch { }; throw '子行程逾時' }
        $process.WaitForExit()
        return [pscustomobject]@{ ExitCode = $process.ExitCode; StdOut = $stdoutTask.GetAwaiter().GetResult(); StdErr = $stderrTask.GetAwaiter().GetResult() }
    }
    finally { $process.Dispose() }
}

function Get-CallLog {
    param([object]$Environment)
    if (-not (Test-Path -LiteralPath $Environment.Log)) { return ,@() }
    return ,@([IO.File]::ReadAllLines($Environment.Log) | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

try {
    $null = New-Item -ItemType Directory -Path $tempBase -Force

    # ---- 靜態檢查 ----
    Test-Case 'S01 以 powershell.exe（5.1）的 Parser 解析 install.ps1，錯誤數為 0' {
        $child = '$e = $null; $t = $null; [void][System.Management.Automation.Language.Parser]::ParseFile(''' + $installPath + ''', [ref]$t, [ref]$e); [Console]::Out.Write($e.Count)'
        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = $windowsPowerShellPath
        foreach ($argument in @('-NoProfile', '-NonInteractive', '-Command', $child)) { $startInfo.ArgumentList.Add($argument) }
        $startInfo.UseShellExecute = $false
        $startInfo.RedirectStandardOutput = $true
        $process = [System.Diagnostics.Process]::Start($startInfo)
        $text = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        $process.Dispose()
        Assert-True ($text.Trim() -ceq '0') ('5.1 剖析錯誤數：' + $text)
        $true
    }
    Test-Case 'S02 pwsh 7 的 Parser 解析 install.ps1 無錯誤' {
        Assert-True ((Get-InstallAst).Errors.Count -eq 0) '剖析錯誤'
        $true
    }
    Test-Case 'S03 install.ps1 前 3 個位元組為 EF BB BF；含 U+FEFF 的字串經 TrimStart 後第一個字元不是 U+FEFF，且 [scriptblock]::Create 無例外' {
        $bytes = [IO.File]::ReadAllBytes($installPath)
        Assert-True ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) '缺少 BOM'
        $withBom = [Text.Encoding]::UTF8.GetString($bytes)
        Assert-True ($withBom[0] -eq [char]0xFEFF) '解碼後第一個字元應為 U+FEFF'
        $trimmed = @($withBom | ForEach-Object { $_.TrimStart([char]0xFEFF) })[0]
        Assert-True ($trimmed[0] -ne [char]0xFEFF) 'TrimStart 後仍以 U+FEFF 開頭'
        $null = [scriptblock]::Create($trimmed)
        $true
    }
    Test-Case 'N01 install.ps1 的 AST 沒有 exit 陳述式' {
        $exits = @((Get-InstallAst).Ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.ExitStatementAst] }, $true))
        Assert-True ($exits.Count -eq 0) ('exit 出現 ' + $exits.Count + ' 次')
        $true
    }
    Test-Case 'N02 install.ps1 不含 &&、||、??、?.、$IsWindows、-Parallel（以 token 判定，不含註解與字串）' {
        $parsed = Get-InstallAst
        $forbiddenKinds = @('AndAnd', 'OrOr', 'QuestionQuestion', 'QuestionDot', 'QuestionQuestionEquals', 'QuestionMark')
        $hitTokens = @($parsed.Tokens | Where-Object { $forbiddenKinds -contains $_.Kind.ToString() })
        Assert-True ($hitTokens.Count -eq 0) (($hitTokens | ForEach-Object { $_.Kind.ToString() + '@' + $_.Extent.StartLineNumber }) -join ';')
        $variables = @($parsed.Ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.VariableExpressionAst] -and $node.VariablePath.UserPath -ieq 'IsWindows' }, $true))
        Assert-True ($variables.Count -eq 0) '使用了 $IsWindows'
        $parallel = @($parsed.Tokens | Where-Object { $_.Kind.ToString() -eq 'Parameter' -and $_.Text -ieq '-Parallel' })
        Assert-True ($parallel.Count -eq 0) '使用了 -Parallel'
        $true
    }
    Test-Case 'N03 整份內容包在最上層的一個 & { } 區塊內：#Requires -Version 5.1 之外，最上層只有這個呼叫' {
        $parsed = Get-InstallAst
        $statements = @($parsed.Ast.EndBlock.Statements)
        Assert-True ($statements.Count -eq 1) ('最上層陳述式數 ' + $statements.Count)
        $text = $statements[0].Extent.Text
        Assert-True ($text.StartsWith('& {')) '最上層不是 & { } 呼叫'
        Assert-True ((Get-Content -LiteralPath $installPath -TotalCount 1) -match '#Requires -Version 5\.1') '檔首缺少 #Requires -Version 5.1'
        $true
    }

    # ---- 行為（5.1 子行程搭配假命令）----
    Test-Case 'B01 PATH 上沒有 winget：印出安裝 App Installer 的提示後停止，行程結束碼 0（沒有 exit），沒有任何命令呼叫' {
        $environment = New-InstallEnvironment -Without @('winget')
        $run = Invoke-InstallChild -Environment $environment
        Assert-True ($run.ExitCode -eq 0) ('結束碼 ' + $run.ExitCode + $run.StdErr)
        Assert-True ($run.StdOut.Contains('應用程式安裝程式')) $run.StdOut
        Assert-True ((Get-CallLog -Environment $environment).Count -eq 0) '不應有命令呼叫'
        $true
    }
    Test-Case 'B02 全部前置已存在、目標不存在：clone 後以 pwsh -NoProfile -ExecutionPolicy Bypass -File <目標>\bin\wing-ai.ps1 install 呼叫；pwsh 的結束碼印在輸出（-File 與 Invoke-Expression 兩種執行方式都成立）' {
        foreach ($mode in @('File', 'Expression')) {
            $environment = New-InstallEnvironment
            $run = Invoke-InstallChild -Environment $environment -Mode $mode -PwshExit 3
            $calls = Get-CallLog -Environment $environment
            $target = Join-Path $environment.UserProfile '.ai-agents'
            Assert-True ($run.ExitCode -eq 0) ($mode + ' 行程結束碼 ' + $run.ExitCode + $run.StdErr)
            Assert-True ($calls.Count -eq 2) ($mode + ' 呼叫：' + ($calls -join ' | '))
            Assert-True ($calls[0] -ceq ('git clone https://github.com/CloudyWing/ai-dotfiles.git ' + $target)) ($mode + '：' + $calls[0])
            Assert-True ($calls[1] -ceq ('pwsh -NoProfile -ExecutionPolicy Bypass -File ' + (Join-Path $target 'bin\wing-ai.ps1') + ' install')) ($mode + '：' + $calls[1])
            Assert-True ($run.StdOut.Contains('wing-ai install 結束碼：3')) ($mode + '：' + $run.StdOut)
            Assert-True ($run.StdOut.Contains('pwsh-stdout-line') -and $run.StdOut.Contains('git-stdout-line')) ($mode + '：原生命令的 stdout 應顯示在輸出：' + $run.StdOut)
        }
        $true
    }
    Test-Case 'B03 目標已存在且 origin 相同（大小寫與結尾 .git 不同仍視為相同）：略過 clone，直接呼叫 wing-ai install' {
        $environment = New-InstallEnvironment
        $target = Join-Path $environment.UserProfile '.ai-agents'
        $null = New-Item -ItemType Directory -Path (Join-Path $target 'bin') -Force
        [IO.File]::WriteAllText((Join-Path $target 'bin\wing-ai.ps1'), 'x', $utf8)
        $run = Invoke-InstallChild -Environment $environment -Origin 'https://GitHub.com/cloudywing/AI-Dotfiles'
        $calls = Get-CallLog -Environment $environment
        Assert-True ($run.StdOut.Contains('已存在，略過 clone')) $run.StdOut
        Assert-True (@($calls | Where-Object { $_ -match '^git clone' }).Count -eq 0) ($calls -join ' | ')
        Assert-True ($calls[-1] -match '^pwsh .* install$') ($calls -join ' | ')
        $true
    }
    Test-Case 'B04 目標已存在但 origin 不同：停止，原因含「目標已存在且不是本 repo 的 clone」，不呼叫 pwsh' {
        $environment = New-InstallEnvironment
        $null = New-Item -ItemType Directory -Path (Join-Path $environment.UserProfile '.ai-agents') -Force
        $run = Invoke-InstallChild -Environment $environment -Origin 'https://example.com/other/repo.git'
        $calls = Get-CallLog -Environment $environment
        Assert-True ($run.ExitCode -eq 0 -and $run.StdOut.Contains('目標已存在且不是本 repo 的 clone')) $run.StdOut
        Assert-True (@($calls | Where-Object { $_ -match '^pwsh' }).Count -eq 0) ($calls -join ' | ')
        $true
    }
    Test-Case 'B05 git 不存在且 winget 安裝失敗（結束碼 5）：印出套件 ID Git.Git 與結束碼後停止，不 clone、不呼叫 pwsh，行程結束碼 0' {
        $environment = New-InstallEnvironment -Without @('git')
        $run = Invoke-InstallChild -Environment $environment -WingetExit 5
        $calls = Get-CallLog -Environment $environment
        Assert-True ($calls.Count -eq 1 -and $calls[0] -ceq 'winget install --id Git.Git -e --source winget') ($calls -join ' | ')
        Assert-True ($run.ExitCode -eq 0 -and $run.StdOut.Contains('安裝失敗：Git.Git，結束碼 5')) $run.StdOut
        $true
    }
    Test-Case 'B06 pwsh 不存在且 winget 安裝失敗：安裝 Microsoft.PowerShell，印出失敗後停止，不 clone' {
        $environment = New-InstallEnvironment -Without @('pwsh')
        $run = Invoke-InstallChild -Environment $environment -WingetExit 7
        $calls = Get-CallLog -Environment $environment
        Assert-True ($calls.Count -eq 1 -and $calls[0] -ceq 'winget install --id Microsoft.PowerShell -e --source winget') ($calls -join ' | ')
        Assert-True ($run.StdOut.Contains('安裝失敗：Microsoft.PowerShell，結束碼 7')) $run.StdOut
        $true
    }}
catch {
    $failed++
    Write-Output "FAIL test-quick-install $($_.Exception.Message)"
}
finally {
    if (Test-Path -LiteralPath $tempBase) { Remove-Item -LiteralPath $tempBase -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Output "PASSED: $passed"
Write-Output "FAILED: $failed"
if ($failed -gt 0) { exit 1 }
exit 0
