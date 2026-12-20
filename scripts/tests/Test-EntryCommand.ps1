#Requires -Version 7.0
[CmdletBinding()]
param()

# 入口命令（bin\wing-ai.ps1 與 scripts\entry\Invoke-EntryCommand.ps1）的分派與引數轉送測試。
# 以子行程在暫存目錄為 cwd、PATH 前置 <repo>\bin 的條件下，經 wing-ai 呼叫測試用目標腳本（環境變數 AI_AGENTS_ENTRY_SCRIPT_ROOT 指向暫存目錄），
# 並與直接執行同一支目標腳本的輸出與結束碼逐字比對。不執行 install、update、mcp，也不執行真實 Setup。
# 暫存根目錄使用 $env:LOCALAPPDATA\Temp。

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$binDirectory = Join-Path $repoRoot 'bin'
$pwshCommand = Get-Command -Name 'pwsh' -ErrorAction Stop
$pwshPath = if ([string]::IsNullOrWhiteSpace($pwshCommand.Source)) { $pwshCommand.Path } else { $pwshCommand.Source }
$tempBase = Join-Path (Join-Path $env:LOCALAPPDATA 'Temp') ('entry-command-' + [guid]::NewGuid().ToString('N'))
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

function Invoke-TestChild {
    param([string]$ScriptText, [int]$TimeoutSeconds = 90)
    $scriptPath = Join-Path $tempBase ('child-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.ps1')
    [IO.File]::WriteAllText($scriptPath, ('[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)' + "`r`n" + $ScriptText), (New-Object Text.UTF8Encoding($true)))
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
        $process.StandardInput.Close()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) { try { $process.Kill($true) } catch { }; throw '子行程逾時' }
        $process.WaitForExit()
        return [pscustomobject]@{ ExitCode = $process.ExitCode; StdOut = $stdoutTask.GetAwaiter().GetResult(); StdErr = $stderrTask.GetAwaiter().GetResult() }
    }
    finally { $process.Dispose() }
}

function New-FakeScriptRoot {
    $root = Join-Path $tempBase ('scripts-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path $root -Force
    $target = @'
[CmdletBinding(SupportsShouldProcess)]
param([string]$Name, [switch]$Check, [string[]]$List, [int]$N, [Parameter(Position = 0)][string]$Pos)
Write-Output ('Name=[' + $Name + '] Check=' + $Check.IsPresent + ' List=[' + ($List -join ',') + '] N=' + $N + ' Pos=[' + $Pos + '] WhatIf=' + $WhatIfPreference + ' PWD=' + $PWD.Path)
exit 3
'@
    [IO.File]::WriteAllText((Join-Path $root 'Get-MemoryInventory.ps1'), $target, (New-Object Text.UTF8Encoding($true)))
    return $root
}

function Get-ForwardComparison {
    # 以子行程在暫存目錄為 cwd，經 wing-ai 與直接執行呼叫同一支目標腳本，回傳兩者的輸出與結束碼。
    param([string]$ArgumentText, [string]$ScriptRoot, [string]$Workdir)
    $targetPath = Join-Path $ScriptRoot 'Get-MemoryInventory.ps1'
    $child = @"
Set-Location -LiteralPath '$Workdir'
`$env:PATH = '$binDirectory;' + `$env:PATH
`$env:AI_AGENTS_ENTRY_SCRIPT_ROOT = '$ScriptRoot'
`$viaEntry = (wing-ai Get-MemoryInventory $ArgumentText | Out-String)
`$entryCode = `$LASTEXITCODE
`$direct = (& '$targetPath' $ArgumentText | Out-String)
`$directCode = `$LASTEXITCODE
[pscustomobject]@{ viaEntry = `$viaEntry; entryCode = `$entryCode; direct = `$direct; directCode = `$directCode } | ConvertTo-Json -Compress
"@
    $run = Invoke-TestChild -ScriptText $child
    Assert-Equal 0 $run.ExitCode ('子行程失敗：' + $run.StdErr + $run.StdOut)
    return ($run.StdOut.Trim() | ConvertFrom-Json)
}

try {
    $null = New-Item -ItemType Directory -Path $tempBase -Force
    $scriptRoot = New-FakeScriptRoot
    $workdir = Join-Path $tempBase 'work dir'
    $null = New-Item -ItemType Directory -Path $workdir -Force

    $forms = [ordered]@{
        'F1 switch -Check'              = '-Check'
        'F2 位置引數'                   = 'positional'
        'F3 -Name:''x y'' -WhatIf'      = "-Name:'x y' -WhatIf"
        'F4 無引數'                     = ''
        'F5 -List a,b -N 2'             = '-List a,b -N 2'
    }
    foreach ($formName in $forms.Keys) {
        $argumentText = $forms[$formName]
        Test-Case ('T-forward ' + $formName + ' 的輸出與結束碼和直接執行相同') {
            $compare = Get-ForwardComparison -ArgumentText $argumentText -ScriptRoot $scriptRoot -Workdir $workdir
            Assert-True ($compare.viaEntry.Contains('PWD=' + $workdir)) ('應在呼叫端的目前位置執行：' + $compare.viaEntry)
            Assert-Equal $compare.direct $compare.viaEntry
            Assert-Equal 3 ([int]$compare.entryCode)
            Assert-Equal 3 ([int]$compare.directCode)
            $true
        }
    }
    Test-Case 'T-forward 具名參數與 switch 以名稱轉送（不是位置字串）' {
        $compare = Get-ForwardComparison -ArgumentText "-Name:'x y' -WhatIf" -ScriptRoot $scriptRoot -Workdir $workdir
        Assert-True ($compare.viaEntry.Contains('Name=[x y]') -and $compare.viaEntry.Contains('WhatIf=True')) $compare.viaEntry
        $compare2 = Get-ForwardComparison -ArgumentText '-Check' -ScriptRoot $scriptRoot -Workdir $workdir
        Assert-True ($compare2.viaEntry.Contains('Check=True') -and $compare2.viaEntry.Contains('Pos=[]')) $compare2.viaEntry
        $true
    }
    Test-Case 'T-forward 子命令名稱不分大小寫' {
        $child = @"
`$env:PATH = '$binDirectory;' + `$env:PATH
`$env:AI_AGENTS_ENTRY_SCRIPT_ROOT = '$scriptRoot'
(wing-ai get-memoryinventory -Check | Out-String).Trim()
exit `$LASTEXITCODE
"@
        $run = Invoke-TestChild -ScriptText $child
        Assert-Equal 3 $run.ExitCode
        Assert-True ($run.StdOut.Contains('Check=True')) $run.StdOut
        $true
    }
    Test-Case 'T-real 經 wing-ai Get-MemoryInventory 與直接執行真實腳本的輸出與結束碼相同' {
        $emptyProjects = Join-Path $tempBase 'projects-empty'
        $null = New-Item -ItemType Directory -Path $emptyProjects -Force
        $directScript = Join-Path $repoRoot 'scripts\Get-MemoryInventory.ps1'
        $viaEntry = Invoke-TestChild -ScriptText "Set-Location -LiteralPath '$tempBase'`r`n`$env:PATH = '$binDirectory;' + `$env:PATH`r`nwing-ai Get-MemoryInventory -ProjectsRoot '$emptyProjects'`r`nexit `$LASTEXITCODE"
        $direct = Invoke-TestChild -ScriptText "Set-Location -LiteralPath '$tempBase'`r`n& '$directScript' -ProjectsRoot '$emptyProjects'`r`nexit `$LASTEXITCODE"
        Assert-Equal $direct.StdOut $viaEntry.StdOut
        Assert-Equal $direct.ExitCode $viaEntry.ExitCode
        Assert-True ($viaEntry.StdOut.Contains('"entries"')) $viaEntry.StdOut
        $true
    }
    Test-Case 'T-command (Get-Command wing-ai).CommandType 為 ExternalScript' {
        $child = "`$env:PATH = '$binDirectory;' + `$env:PATH`n(Get-Command wing-ai).CommandType.ToString()"
        $run = Invoke-TestChild -ScriptText $child
        Assert-Equal 'ExternalScript' $run.StdOut.Trim()
        $true
    }
    Test-Case 'T-help wing-ai help 結束碼 0，列出 12 個子命令名稱' {
        $child = "`$env:PATH = '$binDirectory;' + `$env:PATH`nwing-ai help`nexit `$LASTEXITCODE"
        $run = Invoke-TestChild -ScriptText $child
        Assert-Equal 0 $run.ExitCode $run.StdErr
        foreach ($name in @('install', 'update', 'mcp', 'login-state', 'Register-McpServer', 'New-CodexDispatchAccount', 'Clear-CodexAccountHealth', 'Clear-AgyHealth', 'Get-LineCost', 'Get-ClaudeSessionUsage', 'Invoke-WorkOverviewCleanup', 'Get-MemoryInventory')) {
            Assert-True ($run.StdOut -match ('(?m)^\s+' + [regex]::Escape($name) + '(\s|$)')) ('說明缺少 ' + $name + '：' + $run.StdOut)
        }
        $true
    }
    Test-Case 'T-neg 無引數、未知子命令結束碼為 1' {
        foreach ($argumentText in @('', 'no-such')) {
            $child = "`$env:PATH = '$binDirectory;' + `$env:PATH`nwing-ai $argumentText`nexit `$LASTEXITCODE"
            $run = Invoke-TestChild -ScriptText $child
            Assert-Equal 1 $run.ExitCode ('引數 [' + $argumentText + ']')
            if ($argumentText -eq 'no-such') { Assert-True ($run.StdOut.Contains('未知的子命令 no-such')) $run.StdOut }
        }
        $true
    }
    Test-Case 'T-internal 內建子命令的函式由分派器載入：mcp 搭配 -Replace 與未知項目回報未知項目並結束碼 1；mcp 無輸入（EOF）結束碼 0' {
        $child = "`$env:PATH = '$binDirectory;' + `$env:PATH`nwing-ai mcp -Replace no-such-item`nexit `$LASTEXITCODE"
        $run = Invoke-TestChild -ScriptText $child
        Assert-Equal 1 $run.ExitCode $run.StdOut
        Assert-True ($run.StdOut.Contains('未知的項目 no-such-item')) $run.StdOut
        $eofChild = "`$env:PATH = '$binDirectory;' + `$env:PATH`nwing-ai mcp`nexit `$LASTEXITCODE"
        $eof = Invoke-TestChild -ScriptText $eofChild
        Assert-Equal 0 $eof.ExitCode $eof.StdOut
        Assert-True ($eof.StdOut.Contains('沒有選擇任何項目')) $eof.StdOut
        $true
    }
    Test-Case 'T-internal login-state 經分派器到達函式：work-root 在 Git 工作樹內但 .local 未被忽略時印出 work-root 並停止，結束碼 1，不執行 npx' {
        $repoDirectory = Join-Path $tempBase 'login-state-repo'
        $null = New-Item -ItemType Directory -Path $repoDirectory -Force
        & git -C $repoDirectory init --quiet
        Assert-Equal 0 $LASTEXITCODE 'git init 失敗'
        $emptyConfig = Join-Path $tempBase 'empty-gitconfig'
        [IO.File]::WriteAllText($emptyConfig, '')
        # 使用者的全域 excludes 可能已忽略 .local，測試改用空的全域設定。
        $child = "`$env:PATH = '$binDirectory;' + `$env:PATH`n`$env:GIT_CONFIG_GLOBAL = '$emptyConfig'`n`$env:GIT_CONFIG_NOSYSTEM = '1'`n`$env:XDG_CONFIG_HOME = '$tempBase'`nwing-ai login-state -WorkRoot '$repoDirectory'`nexit `$LASTEXITCODE"
        $run = Invoke-TestChild -ScriptText $child
        Assert-Equal 1 $run.ExitCode $run.StdOut
        Assert-True ($run.StdOut.Contains('work-root: ' + $repoDirectory)) $run.StdOut
        Assert-True ($run.StdOut.Contains('.local 未被 Git 忽略')) $run.StdOut
        $true
    }
    Test-Case 'T-internal install 與 update 經分派器到達函式：入口不在 <USERPROFILE>\.ai-agents 時印出「入口不在」並結束碼 1，不執行 git 與 Setup' {
        foreach ($subcommand in @('install', 'update')) {
            $fakeProfile = Join-Path $tempBase ('profile-' + $subcommand)
            $null = New-Item -ItemType Directory -Path $fakeProfile -Force
            $child = "`$env:PATH = '$binDirectory;' + `$env:PATH`n`$env:USERPROFILE = '$fakeProfile'`nwing-ai $subcommand`nexit `$LASTEXITCODE"
            $run = Invoke-TestChild -ScriptText $child
            Assert-Equal 1 $run.ExitCode ($subcommand + '：' + $run.StdOut)
            Assert-True ($run.StdOut.Contains('入口不在')) ($subcommand + '：' + $run.StdOut)
        }
        $true
    }
    Test-Case 'T-neg 目標腳本不存在時印出路徑並結束碼 1' {
        $emptyRoot = Join-Path $tempBase 'empty-root'
        $null = New-Item -ItemType Directory -Path $emptyRoot -Force
        $child = "`$env:PATH = '$binDirectory;' + `$env:PATH`n`$env:AI_AGENTS_ENTRY_SCRIPT_ROOT = '$emptyRoot'`nwing-ai Get-LineCost`nexit `$LASTEXITCODE"
        $run = Invoke-TestChild -ScriptText $child
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.StdOut.Contains((Join-Path $emptyRoot 'Get-LineCost.ps1'))) $run.StdOut
        $true
    }
    Test-Case 'T-ast shim 與分派器沒有 param 區塊，也沒有 CmdletBinding' {
        foreach ($path in @((Join-Path $repoRoot 'bin\wing-ai.ps1'), (Join-Path $repoRoot 'scripts\entry\Invoke-EntryCommand.ps1'))) {
            $tokens = $null
            $parseErrors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$parseErrors)
            Assert-Equal 0 $parseErrors.Count ($path + ' 解析錯誤')
            Assert-True ($null -eq $ast.ParamBlock) ($path + ' 不得有 param 區塊')
            $attributes = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.AttributeAst] -and $node.TypeName.Name -ceq 'CmdletBinding' }, $true))
            Assert-Equal 0 $attributes.Count ($path + ' 不得有 CmdletBinding')
        }
        $true
    }
    Test-Case 'T-neg Setup 與 setup-check 不含互動讀取' {
        $hits = @(Select-String -LiteralPath (Join-Path $repoRoot 'scripts\Setup-AIGlobalConfig.ps1'), (Join-Path $repoRoot 'scripts\lib\setup-check.ps1') -Pattern 'Read-Host|ReadLine')
        Assert-Equal 0 $hits.Count
        $true
    }
}
catch {
    $failed++
    Write-Output "FAIL test-entry-command $($_.Exception.Message)"
}
finally {
    if (Test-Path -LiteralPath $tempBase) { Remove-Item -LiteralPath $tempBase -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Output "PASSED: $passed"
Write-Output "FAILED: $failed"
if ($failed -gt 0) { exit 1 }
exit 0
