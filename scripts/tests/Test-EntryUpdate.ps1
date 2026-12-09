#Requires -Version 7.0
[CmdletBinding()]
param()

# wing-ai update（Invoke-EntryUpdate）與 install（Invoke-EntryInstall）的測試。
# 每個案例建立暫存 USERPROFILE、bare remote、<USERPROFILE>\.ai-agents 的 clone 與另一個用來推送的 clone，
# -SetupCheck 與 -SetupRunner 以記錄呼叫次數的 scriptblock 注入，不執行真實 Setup、不提權、不連網。
# git 的使用者與全域設定以環境變數指向暫存檔，不讀寫真實的 git 設定。暫存根目錄使用 $env:LOCALAPPDATA\Temp。

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
foreach ($name in @('00-common.ps1', '10-path.ps1', '20-setup-run.ps1', '25-elevate.ps1', '30-update.ps1')) {
    . (Join-Path $repoRoot ('scripts\entry\' + $name))
}
$realGit = Get-EntryApplicationPath -Name 'git'
if ([string]::IsNullOrWhiteSpace($realGit)) { throw '找不到 git' }
$tempBase = Join-Path (Join-Path $env:LOCALAPPDATA 'Temp') ('entry-update-' + [guid]::NewGuid().ToString('N'))
$failed = 0
$passed = 0

function Test-Case {
    param([string]$Id, [scriptblock]$Check)
    $savedPath = $env:Path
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
    finally { $env:Path = $savedPath }
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message = '')
    if ($Expected -cne $Actual) { throw ("預期 [$Expected]，實際 [$Actual] $Message") }
}

function Invoke-TestGit {
    param([string]$Directory, [string[]]$GitArgument)
    $text = (& $realGit -C $Directory @GitArgument 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { throw ('git ' + ($GitArgument -join ' ') + ' 失敗：' + $text) }
    return $text
}

function New-Fixture {
    $root = Join-Path $tempBase ('case-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $userProfile = Join-Path $root 'user'
    $remote = Join-Path $root 'remote.git'
    $other = Join-Path $root 'other'
    $repo = Join-Path $userProfile '.ai-agents'
    $null = New-Item -ItemType Directory -Path $userProfile -Force
    $null = & $realGit init --bare -b main $remote 2>&1
    $null = & $realGit clone $remote $other 2>&1
    [IO.File]::WriteAllText((Join-Path $other 'a.txt'), "line1`nline2`nline3`n")
    $null = Invoke-TestGit $other @('add', '.')
    $null = Invoke-TestGit $other @('commit', '-m', 'init')
    $null = Invoke-TestGit $other @('branch', '-M', 'main')
    $null = Invoke-TestGit $other @('push', '-u', 'origin', 'main')
    $null = & $realGit clone $remote $repo 2>&1
    return [pscustomobject]@{ Root = $root; UserProfile = $userProfile; Remote = $remote; Other = $other; Repo = $repo }
}

function Push-RemoteCommit {
    param([object]$Fixture, [string]$FileName, [string]$Content, [string]$Message = 'remote change')
    [IO.File]::WriteAllText((Join-Path $Fixture.Other $FileName), $Content)
    $null = Invoke-TestGit $Fixture.Other @('add', '.')
    $null = Invoke-TestGit $Fixture.Other @('commit', '-m', $Message)
    $null = Invoke-TestGit $Fixture.Other @('push', 'origin', 'main')
    return (Invoke-TestGit $Fixture.Other @('rev-parse', 'HEAD'))
}

function New-LocalCommit {
    param([object]$Fixture, [string]$FileName, [string]$Content, [string]$Message = 'local change')
    [IO.File]::WriteAllText((Join-Path $Fixture.Repo $FileName), $Content)
    $null = Invoke-TestGit $Fixture.Repo @('add', '.')
    $null = Invoke-TestGit $Fixture.Repo @('commit', '-m', $Message)
}

function New-CheckResult {
    param([string[]]$Category = @(), [string]$Status = 'missing')
    $items = @($Category | ForEach-Object { [pscustomobject]@{ category = $_; label = '缺少'; status = $Status; path = ('C:\fake\' + $_); expected = 'x'; actual = $null; detail = '' } })
    return [pscustomobject]@{ ExitCode = $(if ($items.Count -eq 0) { 0 } else { 1 }); Result = [pscustomobject]@{ allOk = ($items.Count -eq 0); items = $items }; Error = ''; RawOutput = '' }
}

function Invoke-UpdateCase {
    # 依序回傳 CheckSequence 的結果給 -SetupCheck（超出時重複最後一筆）；-SetupRunner 回傳 RunnerStatus。回傳結束碼、輸出文字與兩個呼叫次數。
    param([object]$Fixture, [object[]]$CheckSequence, [string]$RunnerStatus = 'completed', [string]$RepoRoot = $null, [string]$UserProfile = $null, [switch]$Install)
    $state = @{ Check = 0; Runner = 0; Elevate = $null }
    $sequence = $CheckSequence
    $check = {
        param($root)
        $index = [Math]::Min($state.Check, $sequence.Count - 1)
        $state.Check++
        return $sequence[$index]
    }.GetNewClosure()
    $status = $RunnerStatus
    $runner = {
        param($root, $elevate)
        $state.Runner++
        $state.Elevate = $elevate
        return [pscustomobject]@{ Status = $status; ExitCode = 0; LogPath = '' }
    }.GetNewClosure()
    $effectiveRoot = if ($RepoRoot) { $RepoRoot } else { $Fixture.Repo }
    $effectiveProfile = if ($UserProfile) { $UserProfile } else { $Fixture.UserProfile }
    $records = if ($Install) {
        @(& { Invoke-EntryInstall -RepoRoot $effectiveRoot -UserProfile $effectiveProfile -SetupCheck $check -SetupRunner $runner } 6>&1)
    }
    else {
        @(& { Invoke-EntryUpdate -RepoRoot $effectiveRoot -UserProfile $effectiveProfile -SetupCheck $check -SetupRunner $runner } 6>&1)
    }
    $codes = @($records | Where-Object { $_ -is [int] })
    $text = (@($records | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData }) -join "`n")
    return [pscustomobject]@{ ExitCode = $codes[-1]; Text = $text; CheckCount = $state.Check; RunnerCount = $state.Runner; Elevate = $state.Elevate }
}

$savedEnv = @{}
foreach ($name in @('GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM', 'GIT_TERMINAL_PROMPT', 'AI_AGENTS_SKIP_SETUP_REMINDER')) { $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name) }
try {
    $null = New-Item -ItemType Directory -Path $tempBase -Force
    $gitConfig = Join-Path $tempBase 'gitconfig'
    [IO.File]::WriteAllText($gitConfig, "[user]`n    name = Test`n    email = test@example.invalid`n[core]`n    autocrlf = false`n[init]`n    defaultBranch = main`n")
    $env:GIT_CONFIG_GLOBAL = $gitConfig
    $env:GIT_CONFIG_NOSYSTEM = '1'
    $env:GIT_TERMINAL_PROMPT = '0'
    $env:AI_AGENTS_SKIP_SETUP_REMINDER = $null

    $allOk = New-CheckResult
    $linkMissing = New-CheckResult -Category @('link')

    Test-Case 'U01 remote 有新 commit：pull 後檢查、提權執行 Setup 一次、再檢查全部符合，結束碼 0' {
        $fixture = New-Fixture
        $remoteHead = Push-RemoteCommit $fixture 'b.txt' "new`n"
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($linkMissing, $allOk)
        Assert-Equal 0 $run.ExitCode $run.Text
        Assert-Equal $remoteHead (Invoke-TestGit $fixture.Repo @('rev-parse', 'HEAD'))
        Assert-Equal 1 $run.RunnerCount
        Assert-Equal 2 $run.CheckCount
        Assert-True ($run.Text.Contains('Setup -Check 全部符合')) $run.Text
        $true
    }
    Test-Case 'U02 remote 沒有新 commit：仍檢查一次，全部符合時不執行 Setup，結束碼 0' {
        $fixture = New-Fixture
        $head = Invoke-TestGit $fixture.Repo @('rev-parse', 'HEAD')
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk)
        Assert-Equal 0 $run.ExitCode $run.Text
        Assert-Equal 1 $run.CheckCount
        Assert-Equal 0 $run.RunnerCount
        Assert-Equal $head (Invoke-TestGit $fixture.Repo @('rev-parse', 'HEAD'))
        $true
    }
    Test-Case 'U03 本機有未推送 commit 且 remote 有新 commit：rebase 後 HEAD 含 remote commit，結束碼依檢查結果' {
        $fixture = New-Fixture
        New-LocalCommit $fixture 'local.txt' "local`n"
        $remoteHead = Push-RemoteCommit $fixture 'b.txt' "new`n"
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk)
        Assert-Equal 0 $run.ExitCode $run.Text
        $null = Invoke-TestGit $fixture.Repo @('merge-base', '--is-ancestor', $remoteHead, 'HEAD')
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Repo 'local.txt')) '本機 commit 的檔案應保留'
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Repo 'b.txt')) 'remote commit 的檔案應存在'
        $true
    }
    Test-Case 'U04 檢查仍不符且 Setup 後再檢查仍不符：列出不符項目，結束碼 1' {
        $fixture = New-Fixture
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($linkMissing)
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-Equal 1 $run.RunnerCount
        Assert-Equal 2 $run.CheckCount
        Assert-True ($run.Text.Contains('仍有 1 項不符')) $run.Text
        $true
    }
    Test-Case 'U05 未提權的行程以 Elevate=true 呼叫 -SetupRunner' {
        $fixture = New-Fixture
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($linkMissing, $allOk)
        $expected = -not (Test-EntryProcessElevated)
        Assert-Equal ([string]$expected) ([string]$run.Elevate)
        $true
    }

    Test-Case 'N01 工作樹有未 commit 修改：結束碼 1，輸出含檔案，HEAD 不變，不檢查不 pull' {
        $fixture = New-Fixture
        $null = Push-RemoteCommit $fixture 'b.txt' "new`n"
        [IO.File]::WriteAllText((Join-Path $fixture.Repo 'a.txt'), "changed`n")
        $head = Invoke-TestGit $fixture.Repo @('rev-parse', 'HEAD')
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk)
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.Text.Contains('a.txt')) $run.Text
        Assert-Equal $head (Invoke-TestGit $fixture.Repo @('rev-parse', 'HEAD'))
        Assert-Equal 0 $run.CheckCount
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Repo 'b.txt'))) '不應 pull'
        $true
    }
    Test-Case 'N02 有未追蹤檔：結束碼 1，輸出含檔案，不檢查不 pull' {
        $fixture = New-Fixture
        $null = Push-RemoteCommit $fixture 'b.txt' "new`n"
        [IO.File]::WriteAllText((Join-Path $fixture.Repo 'untracked.txt'), "x`n")
        $head = Invoke-TestGit $fixture.Repo @('rev-parse', 'HEAD')
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk)
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.Text.Contains('untracked.txt')) $run.Text
        Assert-Equal $head (Invoke-TestGit $fixture.Repo @('rev-parse', 'HEAD'))
        Assert-Equal 0 $run.CheckCount
        $true
    }
    Test-Case 'N03 分支為 feature/x：結束碼 1，輸出含分支名，不 pull' {
        $fixture = New-Fixture
        $null = Push-RemoteCommit $fixture 'b.txt' "new`n"
        $null = Invoke-TestGit $fixture.Repo @('checkout', '-b', 'feature/x')
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk)
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.Text.Contains('feature/x')) $run.Text
        Assert-Equal 0 $run.CheckCount
        $true
    }
    Test-Case 'N04 detached HEAD：結束碼 1，輸出含 detached HEAD' {
        $fixture = New-Fixture
        $null = Invoke-TestGit $fixture.Repo @('checkout', '--detach')
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk)
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.Text.Contains('detached HEAD')) $run.Text
        Assert-Equal 0 $run.CheckCount
        $true
    }
    Test-Case 'N05 連結 worktree 內執行：結束碼 1，輸出含「不是主 checkout」' {
        $fixture = New-Fixture
        $profile2 = Join-Path $fixture.Root 'user2'
        $null = New-Item -ItemType Directory -Path $profile2 -Force
        $worktree = Join-Path $profile2 '.ai-agents'
        $null = Invoke-TestGit $fixture.Repo @('worktree', 'add', $worktree, '-b', 'wt')
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk) -RepoRoot $worktree -UserProfile $profile2
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.Text.Contains('不是主 checkout')) $run.Text
        Assert-Equal 0 $run.CheckCount
        $true
    }
    Test-Case 'N06 RepoRoot 不是 <USERPROFILE>\.ai-agents：結束碼 1，輸出含「入口不在」' {
        $fixture = New-Fixture
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk) -UserProfile (Join-Path $fixture.Root 'elsewhere')
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.Text.Contains('入口不在')) $run.Text
        Assert-Equal 0 $run.CheckCount
        $true
    }
    Test-Case 'N07 本機與 remote 修改同一行：rebase 衝突後自動中止，回到 pull 前狀態，不執行 Setup' {
        $fixture = New-Fixture
        New-LocalCommit $fixture 'a.txt' "local-line1`nline2`nline3`n"
        $null = Push-RemoteCommit $fixture 'a.txt' "remote-line1`nline2`nline3`n"
        $head = Invoke-TestGit $fixture.Repo @('rev-parse', 'HEAD')
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($linkMissing)
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-True ($run.Text.Contains('a.txt')) ('輸出應含衝突檔名：' + $run.Text)
        foreach ($name in @('rebase-merge', 'rebase-apply')) {
            $path = Invoke-TestGit $fixture.Repo @('rev-parse', '--path-format=absolute', '--git-path', $name)
            Assert-True (-not (Test-Path -LiteralPath $path)) ($name + ' 仍存在')
        }
        Assert-Equal $head (Invoke-TestGit $fixture.Repo @('rev-parse', 'HEAD'))
        Assert-Equal '' (Invoke-TestGit $fixture.Repo @('status', '--porcelain'))
        Assert-Equal 0 $run.RunnerCount
        Assert-Equal 0 $run.CheckCount
        $true
    }
    Test-Case 'N08 -SetupCheck 只有 long-paths 不符：不執行 Setup，結束碼 1，輸出含「Setup 無法修正」' {
        $fixture = New-Fixture
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @((New-CheckResult -Category @('long-paths')))
        Assert-Equal 1 $run.ExitCode
        Assert-Equal 0 $run.RunnerCount
        Assert-True ($run.Text.Contains('Setup 無法修正')) $run.Text
        Assert-True ($run.Text.Contains('未執行 Setup')) $run.Text
        $true
    }
    Test-Case 'N09 -SetupRunner 回傳 declined：結束碼 1，輸出含「未取得系統管理員權限」，只檢查一次' {
        $fixture = New-Fixture
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($linkMissing, $allOk) -RunnerStatus 'declined'
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.Text.Contains('未取得系統管理員權限')) $run.Text
        Assert-Equal 1 $run.CheckCount
        Assert-Equal 1 $run.RunnerCount
        $true
    }
    Test-Case 'N10 -SetupCheck 回傳 Error：停止並印出 Error 與原始輸出，結束碼 1，不執行 Setup' {
        $fixture = New-Fixture
        $broken = [pscustomobject]@{ ExitCode = 0; Result = $null; Error = 'parse'; RawOutput = 'not json at all' }
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($broken)
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.Text.Contains('parse') -and $run.Text.Contains('not json at all')) $run.Text
        Assert-Equal 0 $run.RunnerCount
        $true
    }
    Test-Case 'N11 沒有 upstream：結束碼 1，輸出含「沒有設定 upstream」' {
        $fixture = New-Fixture
        $null = Invoke-TestGit $fixture.Repo @('branch', '--unset-upstream')
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk)
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.Text.Contains('沒有設定 upstream')) $run.Text
        $true
    }
    Test-Case 'N12 進行中的 merge（HEAD 仍在 main）：結束碼 1，輸出含「進行中」' {
        $fixture = New-Fixture
        New-LocalCommit $fixture 'a.txt' "local-line1`nline2`nline3`n"
        $null = Push-RemoteCommit $fixture 'a.txt' "remote-line1`nline2`nline3`n"
        $null = & $realGit -C $fixture.Repo fetch 2>&1
        $null = & $realGit -C $fixture.Repo merge origin/main 2>&1
        $inProgress = Invoke-TestGit $fixture.Repo @('rev-parse', '--path-format=absolute', '--git-path', 'MERGE_HEAD')
        Assert-True (Test-Path -LiteralPath $inProgress) '前置：應有進行中的 merge'
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk)
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.Text.Contains('進行中')) $run.Text
        Assert-Equal 0 $run.CheckCount
        $true
    }
    Test-Case 'N13 pull 期間 AI_AGENTS_SKIP_SETUP_REMINDER 為 1，結束後還原原值（原值為 orig 與未設定兩種）' {
        $fixture = New-Fixture
        $null = Push-RemoteCommit $fixture 'b.txt' "new`n"
        $wrapperDirectory = Join-Path $fixture.Root 'gitwrap'
        $null = New-Item -ItemType Directory -Path $wrapperDirectory -Force
        $logPath = Join-Path $fixture.Root 'env.log'
        $wrapper = "@echo off`r`nif ""%3""==""pull"" echo SKIP=%AI_AGENTS_SKIP_SETUP_REMINDER% >>""$logPath""`r`n""$realGit"" %*`r`nexit /b %ERRORLEVEL%`r`n"
        [IO.File]::WriteAllText((Join-Path $wrapperDirectory 'git.cmd'), $wrapper, [Text.Encoding]::ASCII)
        $env:Path = $wrapperDirectory + ';' + $env:Path
        Assert-Equal (Join-Path $wrapperDirectory 'git.cmd') (Get-EntryApplicationPath -Name 'git') '前置：應解析到包裝腳本'
        $env:AI_AGENTS_SKIP_SETUP_REMINDER = 'orig'
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk)
        Assert-Equal 0 $run.ExitCode $run.Text
        Assert-Equal 'orig' $env:AI_AGENTS_SKIP_SETUP_REMINDER
        Assert-True ([IO.File]::ReadAllText($logPath).Contains('SKIP=1')) ('pull 期間應為 1：' + [IO.File]::ReadAllText($logPath))
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Repo 'b.txt')) '前置：pull 應已執行'
        $env:AI_AGENTS_SKIP_SETUP_REMINDER = $null
        $null = Push-RemoteCommit $fixture 'c.txt' "new2`n"
        Remove-Item -LiteralPath $logPath -Force
        $run2 = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk)
        Assert-Equal 0 $run2.ExitCode $run2.Text
        Assert-True ($null -eq $env:AI_AGENTS_SKIP_SETUP_REMINDER) '原值未設定時應還原為未設定'
        Assert-True ([IO.File]::ReadAllText($logPath).Contains('SKIP=1')) 'pull 期間應為 1'
        $true
    }
    Test-Case 'N14 更新程式不呼叫 MCP 檢查' {
        $text = [IO.File]::ReadAllText((Join-Path $repoRoot 'scripts\entry\30-update.ps1'))
        Assert-True ($text -cnotmatch 'Register-McpServer|claude mcp') '30-update.ps1 不得呼叫 MCP 登記或檢查'
        $true
    }

    Test-Case 'I01 install：不 pull，Check 全部符合時仍執行 Setup 一次並印出手動完成清單，結束碼 0' {
        $fixture = New-Fixture
        $null = Push-RemoteCommit $fixture 'b.txt' "new`n"
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk) -Install
        Assert-Equal 0 $run.ExitCode $run.Text
        Assert-Equal 1 $run.RunnerCount
        Assert-Equal 1 $run.CheckCount
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.Repo 'b.txt'))) 'install 不得 pull'
        Assert-True ($run.Text.Contains('claude') -and $run.Text.Contains('dispatch-setup.md') -and $run.Text.Contains('wing-ai')) $run.Text
        $true
    }
    Test-Case 'I02 install：入口不在 ~\.ai-agents 時停止，不執行 Setup' {
        $fixture = New-Fixture
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk) -Install -UserProfile (Join-Path $fixture.Root 'elsewhere')
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.Text.Contains('入口不在')) $run.Text
        Assert-Equal 0 $run.RunnerCount
        $true
    }
    Test-Case 'I03 install：使用者拒絕提權時結束碼 1' {
        $fixture = New-Fixture
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk) -Install -RunnerStatus 'declined'
        Assert-Equal 1 $run.ExitCode
        Assert-True ($run.Text.Contains('未取得系統管理員權限')) $run.Text
        $true
    }
    Test-Case 'I04 install：連結 worktree 內執行時結束碼 1，輸出含「不是主 checkout」，Setup 執行 0 次' {
        $fixture = New-Fixture
        $profile2 = Join-Path $fixture.Root 'user2'
        $null = New-Item -ItemType Directory -Path $profile2 -Force
        $worktree = Join-Path $profile2 '.ai-agents'
        $null = Invoke-TestGit $fixture.Repo @('worktree', 'add', $worktree, '-b', 'wt-install')
        $run = Invoke-UpdateCase -Fixture $fixture -CheckSequence @($allOk) -Install -RepoRoot $worktree -UserProfile $profile2
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-True ($run.Text.Contains('不是主 checkout')) $run.Text
        Assert-Equal 0 $run.RunnerCount
        $true
    }}
catch {
    $failed++
    Write-Output "FAIL test-entry-update $($_.Exception.Message)"
}
finally {
    foreach ($name in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnv[$name]) }
    if (Test-Path -LiteralPath $tempBase) { Remove-Item -LiteralPath $tempBase -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Output "PASSED: $passed"
Write-Output "FAILED: $failed"
if ($failed -gt 0) { exit 1 }
exit 0
