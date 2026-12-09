#Requires -Version 7.0
[CmdletBinding()]
param()

# pull 後提醒 hook（.githooks\post-merge、post-rewrite、Show-SetupReminder.ps1）的測試。
# 每個案例建立暫存 USERPROFILE、bare remote 與主 clone（<USERPROFILE>\.ai-agents，core.hooksPath=.githooks，
# 內含本 repo 的真實 hook、Show-SetupReminder.ps1、scripts\entry\ 複本與輸出固定 JSON 的假 Setup），
# 以真實 git pull 觸發 hook。假 Setup 由環境變數 AI_FAKE_SETUP_MODE 決定回報不符（預設）或全部符合（ok）。
# git 的使用者與全域設定以環境變數指向暫存檔，不讀寫真實的 git 設定。暫存根目錄使用 $env:LOCALAPPDATA\Temp。

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$realGit = (Get-Command -Name 'git' -CommandType Application | Select-Object -First 1).Source
$tempBase = Join-Path (Join-Path $env:LOCALAPPDATA 'Temp') ('pull-hook-' + [guid]::NewGuid().ToString('N'))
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

function Invoke-TestGit {
    param([string]$Directory, [string[]]$GitArgument)
    $text = (& $realGit -C $Directory @GitArgument 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { throw ('git ' + ($GitArgument -join ' ') + ' 失敗：' + $text) }
    return $text
}

function Invoke-GitCapture {
    # 執行 git 並回傳結束碼與合併後的輸出（hook 的輸出在 stderr）。
    param([string]$Directory, [string[]]$GitArgument)
    $text = (& $realGit -C $Directory @GitArgument 2>&1 | Out-String)
    return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Text = $text }
}

$fakeSetup = @'
param([switch]$Check, [switch]$AsJson)
if ($env:AI_FAKE_SETUP_MODE -ceq 'ok') {
    '{"allOk":true,"items":[]}'
    exit 0
}
'{"allOk":false,"items":[{"category":"link","label":"缺少","status":"missing","path":"C:\\fake\\link","expected":"x","actual":null,"detail":""}]}'
exit 1
'@

function New-Fixture {
    $root = Join-Path $tempBase ('case-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $userProfile = Join-Path $root 'user'
    $remote = Join-Path $root 'remote.git'
    $other = Join-Path $root 'other'
    $repo = Join-Path $userProfile '.ai-agents'
    $null = New-Item -ItemType Directory -Path $userProfile -Force
    $null = & $realGit init --bare -b main $remote 2>&1
    $null = & $realGit clone $remote $other 2>&1
    $null = New-Item -ItemType Directory -Path (Join-Path $other '.githooks'), (Join-Path $other 'scripts\entry') -Force
    foreach ($name in @('post-merge', 'post-rewrite', 'Show-SetupReminder.ps1')) { Copy-Item -LiteralPath (Join-Path $repoRoot ('.githooks\' + $name)) -Destination (Join-Path $other ('.githooks\' + $name)) }
    foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $repoRoot 'scripts\entry') -Filter '*.ps1' -File)) { Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $other ('scripts\entry\' + $file.Name)) }
    [IO.File]::WriteAllText((Join-Path $other 'scripts\Setup-AIGlobalConfig.ps1'), $fakeSetup, (New-Object Text.UTF8Encoding($true)))
    [IO.File]::WriteAllText((Join-Path $other '.gitattributes'), ".githooks/post-merge text eol=lf`n.githooks/post-rewrite text eol=lf`n")
    [IO.File]::WriteAllText((Join-Path $other 'a.txt'), "line1`n")
    $null = Invoke-TestGit $other @('add', '.')
    $null = Invoke-TestGit $other @('commit', '-m', 'init')
    $null = Invoke-TestGit $other @('branch', '-M', 'main')
    $null = Invoke-TestGit $other @('push', '-u', 'origin', 'main')
    $null = & $realGit clone $remote $repo 2>&1
    $null = Invoke-TestGit $repo @('config', 'core.hooksPath', '.githooks')
    return [pscustomobject]@{ Root = $root; UserProfile = $userProfile; Remote = $remote; Other = $other; Repo = $repo }
}

function Push-RemoteCommit {
    param([object]$Fixture, [string]$FileName, [string]$Content)
    [IO.File]::WriteAllText((Join-Path $Fixture.Other $FileName), $Content)
    $null = Invoke-TestGit $Fixture.Other @('add', '.')
    $null = Invoke-TestGit $Fixture.Other @('commit', '-m', ('remote ' + $FileName))
    $null = Invoke-TestGit $Fixture.Other @('push', 'origin', 'main')
}

function New-LocalCommit {
    param([string]$Directory, [string]$FileName, [string]$Content)
    [IO.File]::WriteAllText((Join-Path $Directory $FileName), $Content)
    $null = Invoke-TestGit $Directory @('add', '.')
    $null = Invoke-TestGit $Directory @('commit', '-m', ('local ' + $FileName))
}

function Get-TreeHash {
    param([string]$Directory)
    $lines = foreach ($sub in @('.githooks', 'scripts')) {
        foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $Directory $sub) -Recurse -File | Sort-Object FullName)) {
            $file.FullName.Substring($Directory.Length) + ':' + (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        }
    }
    return ($lines -join "`n")
}

$savedEnv = @{}
foreach ($name in @('GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM', 'GIT_TERMINAL_PROMPT', 'AI_AGENTS_SKIP_SETUP_REMINDER', 'AI_FAKE_SETUP_MODE', 'USERPROFILE')) { $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name) }
try {
    $null = New-Item -ItemType Directory -Path $tempBase -Force
    $gitConfig = Join-Path $tempBase 'gitconfig'
    [IO.File]::WriteAllText($gitConfig, "[user]`n    name = Test`n    email = test@example.invalid`n[core]`n    autocrlf = false`n[init]`n    defaultBranch = main`n")
    $env:GIT_CONFIG_GLOBAL = $gitConfig
    $env:GIT_CONFIG_NOSYSTEM = '1'
    $env:GIT_TERMINAL_PROMPT = '0'
    $env:AI_AGENTS_SKIP_SETUP_REMINDER = $null
    $env:AI_FAKE_SETUP_MODE = $null
    $marker = '[ai-agents]'

    Test-Case 'P01 快轉 git pull --rebase：輸出含不符提醒與 wing-ai update，git 結束碼 0' {
        $fixture = New-Fixture
        Push-RemoteCommit $fixture 'b.txt' "new`n"
        $env:USERPROFILE = $fixture.UserProfile
        $pull = Invoke-GitCapture $fixture.Repo @('pull', '--rebase')
        Assert-Equal 0 $pull.ExitCode $pull.Text
        Assert-True ($pull.Text.Contains('[ai-agents] Setup -Check 有 1 項不符')) $pull.Text
        Assert-True ($pull.Text.Contains('wing-ai update')) $pull.Text
        $true
    }
    Test-Case 'P02 本機有 commit 時的 git pull --rebase：輸出含同一行，git 結束碼 0' {
        $fixture = New-Fixture
        New-LocalCommit $fixture.Repo 'local.txt' "local`n"
        Push-RemoteCommit $fixture 'b.txt' "new`n"
        $env:USERPROFILE = $fixture.UserProfile
        $pull = Invoke-GitCapture $fixture.Repo @('pull', '--rebase')
        Assert-Equal 0 $pull.ExitCode $pull.Text
        Assert-True ($pull.Text.Contains('[ai-agents] Setup -Check 有 1 項不符')) $pull.Text
        $true
    }
    Test-Case 'N01 連結 worktree 內 rebase：輸出不含 [ai-agents]' {
        $fixture = New-Fixture
        $profile2 = Join-Path $fixture.Root 'user2'
        $null = New-Item -ItemType Directory -Path $profile2 -Force
        $worktree = Join-Path $profile2 '.ai-agents'
        $null = Invoke-TestGit $fixture.Repo @('worktree', 'add', $worktree, '-b', 'wt')
        New-LocalCommit $worktree 'wt.txt' "wt`n"
        $env:USERPROFILE = $fixture.UserProfile
        New-LocalCommit $fixture.Repo 'main2.txt' "main2`n"
        $env:USERPROFILE = $profile2
        $rebase = Invoke-GitCapture $worktree @('rebase', 'main')
        Assert-Equal 0 $rebase.ExitCode $rebase.Text
        Assert-True (-not $rebase.Text.Contains($marker)) $rebase.Text
        $true
    }
    Test-Case 'N02 git commit --amend：輸出不含 [ai-agents]' {
        $fixture = New-Fixture
        $env:USERPROFILE = $fixture.UserProfile
        New-LocalCommit $fixture.Repo 'local.txt' "local`n"
        $amend = Invoke-GitCapture $fixture.Repo @('commit', '--amend', '-m', 'amended')
        Assert-Equal 0 $amend.ExitCode $amend.Text
        Assert-True (-not $amend.Text.Contains($marker)) $amend.Text
        $true
    }
    Test-Case 'N03 AI_AGENTS_SKIP_SETUP_REMINDER=1：pull 輸出不含 [ai-agents]' {
        $fixture = New-Fixture
        Push-RemoteCommit $fixture 'b.txt' "new`n"
        $env:USERPROFILE = $fixture.UserProfile
        $env:AI_AGENTS_SKIP_SETUP_REMINDER = '1'
        try { $pull = Invoke-GitCapture $fixture.Repo @('pull', '--rebase') }
        finally { $env:AI_AGENTS_SKIP_SETUP_REMINDER = $null }
        Assert-Equal 0 $pull.ExitCode $pull.Text
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture.Repo 'b.txt')) '前置：pull 應已執行'
        Assert-True (-not $pull.Text.Contains($marker)) $pull.Text
        $true
    }
    Test-Case 'N04 假 Setup 回報全部符合：pull 輸出不含 [ai-agents]' {
        $fixture = New-Fixture
        Push-RemoteCommit $fixture 'b.txt' "new`n"
        $env:USERPROFILE = $fixture.UserProfile
        $env:AI_FAKE_SETUP_MODE = 'ok'
        try { $pull = Invoke-GitCapture $fixture.Repo @('pull', '--rebase') }
        finally { $env:AI_FAKE_SETUP_MODE = $null }
        Assert-Equal 0 $pull.ExitCode $pull.Text
        Assert-True (-not $pull.Text.Contains($marker)) $pull.Text
        $true
    }
    Test-Case 'N05 hook 執行前後 status 乾淨，.githooks 與 scripts 檔案雜湊不變' {
        $fixture = New-Fixture
        Push-RemoteCommit $fixture 'b.txt' "new`n"
        $env:USERPROFILE = $fixture.UserProfile
        $before = Get-TreeHash $fixture.Repo
        $pull = Invoke-GitCapture $fixture.Repo @('pull', '--rebase')
        Assert-True ($pull.Text.Contains($marker)) ('前置：hook 應已執行：' + $pull.Text)
        Assert-Equal '' (Invoke-TestGit $fixture.Repo @('status', '--porcelain'))
        Assert-Equal $before (Get-TreeHash $fixture.Repo)
        $true
    }
    Test-Case 'N06 hook 檔案為 LF：index 為 i/lf、check-attr eol 為 lf，真實 repo 的 hook 檔不含 CR' {
        $fixture = New-Fixture
        $eol = Invoke-TestGit $fixture.Repo @('ls-files', '--eol', '.githooks/post-merge', '.githooks/post-rewrite')
        $lines = @($eol -split "`r?`n" | Where-Object { $_ })
        Assert-Equal 2 $lines.Count $eol
        foreach ($line in $lines) { Assert-True ($line.StartsWith('i/lf')) $line }
        $attr = Invoke-TestGit $fixture.Repo @('check-attr', 'eol', '.githooks/post-merge', '.githooks/post-rewrite')
        foreach ($line in @($attr -split "`r?`n" | Where-Object { $_ })) { Assert-True ($line.EndsWith(': lf')) $line }
        foreach ($name in @('post-merge', 'post-rewrite')) {
            $bytes = [IO.File]::ReadAllBytes((Join-Path $repoRoot ('.githooks\' + $name)))
            Assert-True ($bytes -notcontains [byte]13) ($name + ' 含 CR')
            Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB)) ($name + ' 含 BOM')
        }
        $attributes = [IO.File]::ReadAllText((Join-Path $repoRoot '.gitattributes'))
        Assert-True ($attributes.Contains('.githooks/post-merge text eol=lf') -and $attributes.Contains('.githooks/post-rewrite text eol=lf')) '.gitattributes 缺少 eol=lf 設定'
        $true
    }
    Test-Case 'N07 hook 與它載入的檔案不含提權、刪除與寫檔命令' {
        $paths = @('.githooks\Show-SetupReminder.ps1', 'scripts\entry\00-common.ps1', 'scripts\entry\20-setup-run.ps1') | ForEach-Object { Join-Path $repoRoot $_ }
        $hits = @(Select-String -LiteralPath $paths -Pattern 'RunAs|Start-Process|Remove-Item|Set-Content|Out-File')
        Assert-Equal 0 $hits.Count (($hits | ForEach-Object { $_.Path + ':' + $_.LineNumber }) -join ';')
        $true
    }
    Test-Case 'N08 Show-SetupReminder.ps1 只 dot-source 00-common 與 20-setup-run' {
        $text = [IO.File]::ReadAllText((Join-Path $repoRoot '.githooks\Show-SetupReminder.ps1'))
        $loaded = @([regex]::Matches($text, "(?m)^\s*\.\s+\(Join-Path .*?'(scripts\\entry\\[^']+)'\)") | ForEach-Object { $_.Groups[1].Value })
        Assert-Equal 'scripts\entry\00-common.ps1,scripts\entry\20-setup-run.ps1' ($loaded -join ',')
        $true
    }
    Test-Case 'N09 post-rewrite 的 stdin 被讀完且只處理 rebase' {
        $text = [IO.File]::ReadAllText((Join-Path $repoRoot '.githooks\post-rewrite'))
        Assert-True ($text.Contains('cat >/dev/null') -and $text.Contains('[ "$1" = "rebase" ] || exit 0')) 'post-rewrite 缺少 stdin 讀取或 rebase 判斷'
        $true
    }
}
catch {
    $failed++
    Write-Output "FAIL test-pull-reminder-hook $($_.Exception.Message)"
}
finally {
    foreach ($name in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnv[$name]) }
    if (Test-Path -LiteralPath $tempBase) { Remove-Item -LiteralPath $tempBase -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Output "PASSED: $passed"
Write-Output "FAILED: $failed"
if ($failed -gt 0) { exit 1 }
exit 0
