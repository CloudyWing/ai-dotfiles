#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$repositoryRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$gate = Join-Path $repositoryRoot 'scripts\Invoke-GatedPush.ps1'
$passed = 0
$failed = 0

function Test-Case {
    param([string]$Id, [scriptblock]$Check)
    try {
        & $Check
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

function Invoke-TestGit {
    param([string]$Directory, [string[]]$Arguments)
    $output = & git -C $Directory @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ')：$output" }
    return (@($output | ForEach-Object { "$_" }) -join "`n")
}

function Invoke-Gate {
    param([string]$Directory, [string[]]$Arguments)
    Push-Location -LiteralPath $Directory
    try {
        $output = & pwsh -NoProfile -File $gate @Arguments 2>&1
        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Text = (@($output | ForEach-Object { "$_" }) -join "`n") }
    }
    finally { Pop-Location }
}

function Write-TestFile {
    param([string]$Path, [string]$Content)
    [void](New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force)
    [IO.File]::WriteAllText($Path, $Content, (New-Object Text.UTF8Encoding($false)))
}

function New-Fixture {
    param([string]$Name, [switch]$NoRemote)
    $root = Join-Path $tempRoot $Name
    $work = Join-Path $root 'work'
    $remote = Join-Path $root 'remote.git'
    [void](New-Item -ItemType Directory -Path $root -Force)
    & git init -q --bare -b main $remote
    & git init -q -b main $work
    Invoke-TestGit $work @('commit', '-q', '--allow-empty', '-m', 'feat: 第一筆中文標題') | Out-Null
    if (-not $NoRemote) { Invoke-TestGit $work @('remote', 'add', 'origin', $remote) | Out-Null }
    return [pscustomobject]@{ Work = $work; Remote = $remote }
}

function Add-Commit {
    param([string]$Directory, [string]$Subject)
    Invoke-TestGit $Directory @('commit', '-q', '--allow-empty', '-m', $Subject) | Out-Null
    return Get-Sha $Directory 'HEAD'
}

function Get-Sha {
    param([string]$Directory, [string]$Name)
    return (Invoke-TestGit $Directory @('rev-parse', $Name)).Trim()
}

function Get-RemoteRef {
    param($Fixture)
    return (Invoke-TestGit $Fixture.Work @('ls-remote', '--refs', $Fixture.Remote))
}

function Get-PlanId {
    param([string]$Text)
    $match = [regex]::Match($Text, '-ConfirmPlan ([0-9a-f]{12})')
    Assert-True $match.Success "輸出沒有 planId：$Text"
    return $match.Groups[1].Value
}

function Get-Description {
    param($Fixture, [string]$PlanId)
    $result = Invoke-Gate $Fixture.Work @('-ConfirmPlan', $PlanId, '-Describe')
    Assert-True ($result.ExitCode -eq 0) "Describe 結束碼 $($result.ExitCode)：$($result.Text)"
    Assert-True ($result.Text -cmatch '^[\u0000-\u007F]+$') 'Describe 輸出不是純 ASCII'
    return $result.Text | ConvertFrom-Json
}

function Get-PlanFile {
    param([string]$PlanId)
    return Join-Path $env:LOCALAPPDATA "ai-agents\push-plans\$PlanId.json"
}

function Set-OpenItem {
    param([string]$Directory, [string]$Slug, [string]$Content)
    Write-TestFile (Join-Path $Directory ".local\ai-sessions\report\$Slug\open-items.md") $Content
}

function New-Entry {
    param([string]$Id, [string]$Status, [string]$Source = '審查候選', [string]$Disposition = '無', [string]$Title = '測試項目')
    return "### $Id $Title`r`n`r`n- 狀態：$Status`r`n- 來源：$Source`r`n- 位置：a.ps1:1`r`n- 處置：$Disposition`r`n`r`n"
}

$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('gp-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$savedEnvironment = @{}
foreach ($name in @('LOCALAPPDATA', 'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM')) { $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name) }
try {
    [void](New-Item -ItemType Directory -Path (Join-Path $tempRoot 'local') -Force)
    Write-TestFile (Join-Path $tempRoot 'gitconfig') "[user]`n`tname = test`n`temail = test@example.invalid`n[core]`n`tautocrlf = false`n"
    $env:LOCALAPPDATA = Join-Path $tempRoot 'local'
    $env:GIT_CONFIG_GLOBAL = Join-Path $tempRoot 'gitconfig'
    $env:GIT_CONFIG_NOSYSTEM = '1'

    $basic = New-Fixture 'basic'
    $state = @{ Plan = '' }

    Test-Case 'P01 新分支檢查通過，列出 commit 與 planId 並寫入通過紀錄' {
        $result = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main')
        Assert-True ($result.ExitCode -eq 0 -and $result.Text.StartsWith('結果：通過')) $result.Text
        Assert-True ($result.Text.Contains('第一筆中文標題') -and $result.Text.Contains('（1 筆）') -and $result.Text.Contains('沒有找到未解事項清單')) $result.Text
        $state.Plan = Get-PlanId $result.Text
        Assert-True (Test-Path -LiteralPath (Get-PlanFile $state.Plan)) '沒有通過紀錄'
    }

    Test-Case 'P31 檢查通過與有缺項時都印出未解事項的判定依據，且檔案存在' {
        $guide = 'skills/git-workflow/references/open-items-before-push.md'
        Assert-True (Test-Path -LiteralPath (Join-Path $repositoryRoot $guide)) "檔案不存在：$guide"
        $fixture = New-Fixture 'guide'
        $passed = Invoke-Gate $fixture.Work @('-Check', '-Ref', 'main')
        Assert-True ($passed.ExitCode -eq 0 -and $passed.Text.Contains("~/.ai-agents/$guide")) $passed.Text
        Set-OpenItem $fixture.Work 'demo' (New-Entry 'O-001' '未處理')
        $blocked = Invoke-Gate $fixture.Work @('-Check', '-Ref', 'main')
        Assert-True ($blocked.ExitCode -eq 1 -and $blocked.Text.Contains("~/.ai-agents/$guide")) $blocked.Text
    }

    Test-Case 'P02 沒有經過確認框時不推送' {
        $result = Invoke-Gate $basic.Work @('-ConfirmPlan', $state.Plan)
        Assert-True ($result.ExitCode -eq 1 -and $result.Text.Contains('沒有經過確認框')) "$($result.ExitCode) $($result.Text)"
        Assert-True ((Get-RemoteRef $basic) -eq '') '遠端被更新'
    }

    Test-Case 'P03 Describe 回傳 ask 後推送到遠端，內容相同並刪除通過紀錄' {
        $sha = Get-Sha $basic.Work 'HEAD'
        $description = Get-Description $basic $state.Plan
        Assert-True ($description.decision -ceq 'ask') $description.decision
        Assert-True ($description.text.StartsWith('推送') -and $description.text.Contains($sha) -and $description.text.Contains('第一筆中文標題') -and $description.text.Contains('remote.git')) $description.text
        $result = Invoke-Gate $basic.Work @('-ConfirmPlan', $state.Plan)
        Assert-True ($result.ExitCode -eq 0) "$($result.ExitCode) $($result.Text)"
        Assert-True ((Get-RemoteRef $basic).Contains($sha)) '遠端沒有更新'
        Assert-True (-not (Test-Path -LiteralPath (Get-PlanFile $state.Plan))) '通過紀錄沒有刪除'
    }

    Test-Case 'P04 沒有東西要推時列缺項' {
        $result = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main')
        Assert-True ($result.ExitCode -eq 1 -and $result.Text.StartsWith('結果：缺 1 項') -and $result.Text.Contains('沒有東西要推')) $result.Text
    }

    Test-Case 'P05 未處理的項目列缺項且不寫通過紀錄，排除該線後通過' {
        $null = Add-Commit $basic.Work 'fix: 第二筆'
        Set-OpenItem $basic.Work 'demo' (New-Entry 'O-001' '未處理' -Title '尚未修好的問題')
        $before = @(Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'ai-agents\push-plans') -File).Count
        $result = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main')
        Assert-True ($result.ExitCode -eq 1 -and $result.Text.StartsWith('結果：缺 1 項') -and $result.Text.Contains('demo O-001 尚未修好的問題')) $result.Text
        Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'ai-agents\push-plans') -File).Count -eq $before) '寫了通過紀錄'
        $excluded = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main', '-ExcludeLine', 'demo')
        Assert-True ($excluded.ExitCode -eq 0 -and $excluded.Text.Contains('沒有檢查未解事項的線：demo')) $excluded.Text
    }

    Test-Case 'P06 清單格式異常列缺項，全形括號附註的狀態可辨認' {
        Set-OpenItem $basic.Work 'demo' "| 編號 | 狀態 |`r`n| --- | --- |`r`n| O-001 | 已處理 |`r`n"
        $table = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main')
        Assert-True ($table.ExitCode -eq 1 -and $table.Text.Contains('讀不出任何條目')) $table.Text
        Set-OpenItem $basic.Work 'demo' ((New-Entry 'O-001' "已處理`r`n- 狀態：已處理") + (New-Entry 'O-002' '已決') + "### O-003 沒有狀態`r`n`r`n- 來源：審查候選`r`n")
        $bad = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main')
        Assert-True ($bad.ExitCode -eq 1 -and $bad.Text.StartsWith('結果：缺 3 項') -and $bad.Text.Contains('狀態行有 2 行') -and $bad.Text.Contains('狀態無法辨認（已決）') -and $bad.Text.Contains('狀態行有 0 行') -and $bad.Text.Contains('open-items.md:1')) $bad.Text
        Set-OpenItem $basic.Work 'demo' (New-Entry 'O-001' '已處理（3899237，輕審 pass）')
        $good = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main', '-Line', 'demo,nope')
        Assert-True ($good.ExitCode -eq 1 -and $good.Text.StartsWith('結果：缺 1 項') -and $good.Text.Contains('指定的線找不到：nope')) $good.Text
    }

    Test-Case 'P07 協調 Session 指示與使用者已接受的條目列出，沒有原話時標記' {
        Set-OpenItem $basic.Work 'demo' (
            (New-Entry 'O-001' '已處理' '協調 Session 指示' '「改用新做法」，協調 Session local_1') +
            (New-Entry 'O-002' '已處理' '協調 Session 指示' '協調 Session local_1') +
            (New-Entry 'O-003' '使用者已接受' '審查候選' '「接受」'))
        $covered = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main', '-Line', 'demo')
        Assert-True ($covered.ExitCode -eq 0 -and $covered.Text.Contains('改用新做法') -and $covered.Text.Contains('（沒有使用者原話）') -and $covered.Text.Contains('O-003')) $covered.Text
        $description = Get-Description $basic (Get-PlanId $covered.Text)
        Assert-True ($description.text.Contains('協調 Session 指示的決定') -and $description.text.Contains('改用新做法')) $description.text
        $uncovered = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main')
        Assert-True ($uncovered.Text.Contains('沒有指定本次涵蓋的線') -and $uncovered.Text.Contains('改用新做法') -and -not $uncovered.Text.Contains('O-003')) $uncovered.Text
        Set-OpenItem $basic.Work 'demo' (New-Entry 'O-001' '已處理')
        $none = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main', '-Line', 'demo')
        Assert-True ($none.Text.Contains('協調 Session 指示：無')) $none.Text
    }

    Test-Case 'P08 檢查後清單或 commit 變動時拒絕，列出舊 SHA 與新 SHA' {
        $old = Get-Sha $basic.Work 'HEAD'
        $plan = Get-PlanId (Invoke-Gate $basic.Work @('-Check', '-Ref', 'main')).Text
        $null = Get-Description $basic $plan
        Set-OpenItem $basic.Work 'demo' (New-Entry 'O-001' '已處理（改過）')
        Assert-True ((Get-Description $basic $plan).decision -ceq 'deny') '清單變動沒有拒絕'
        Set-OpenItem $basic.Work 'demo' (New-Entry 'O-001' '已處理')
        $new = Add-Commit $basic.Work 'feat: 檢查後新增'
        $description = Get-Description $basic $plan
        Assert-True ($description.decision -ceq 'deny' -and $description.text.Contains($old) -and $description.text.Contains($new)) $description.text
        $result = Invoke-Gate $basic.Work @('-ConfirmPlan', $plan)
        Assert-True ($result.ExitCode -eq 1 -and $result.Text.Contains('內容已變動') -and -not (Get-RemoteRef $basic).Contains($new)) $result.Text
    }

    Test-Case 'P09 通過紀錄不存在或損壞時拒絕' {
        Assert-True ((Get-Description $basic '000000000000').decision -ceq 'deny') '不存在的紀錄沒有拒絕'
        Write-TestFile (Get-PlanFile '111111111111') '{ broken'
        Assert-True ((Get-Description $basic '111111111111').decision -ceq 'deny') '損壞的紀錄沒有拒絕'
        Assert-True ((Invoke-Gate $basic.Work @('-ConfirmPlan', '111111111111')).ExitCode -eq 1) '損壞的紀錄可推送'
    }

    Test-Case 'P10 版號標籤與分支一次推送，確認框標題為發佈' {
        Invoke-TestGit $basic.Work @('tag', '-a', 'v1.0.0', '-m', 'v1.0.0') | Out-Null
        $plan = Get-PlanId (Invoke-Gate $basic.Work @('-Check', '-Ref', 'main,refs/tags/v1.0.0')).Text
        $description = Get-Description $basic $plan
        Assert-True ($description.text.StartsWith('發佈 v1.0.0')) $description.text
        $result = Invoke-Gate $basic.Work @('-ConfirmPlan', $plan)
        Assert-True ($result.ExitCode -eq 0) $result.Text
        $refs = Get-RemoteRef $basic
        Assert-True ($refs.Contains((Get-Sha $basic.Work 'refs/tags/v1.0.0')) -and $refs.Contains((Get-Sha $basic.Work 'main'))) $refs
    }

    Test-Case 'P11 分支與標籤同名、找不到的名稱與空白 -Ref 列缺項' {
        Invoke-TestGit $basic.Work @('branch', 'twin') | Out-Null
        Invoke-TestGit $basic.Work @('tag', 'twin') | Out-Null
        $result = Invoke-Gate $basic.Work @('-Check', '-Ref', 'twin,missing')
        Assert-True ($result.ExitCode -eq 1 -and $result.Text.Contains('同時是分支與標籤') -and $result.Text.Contains('找不到分支或標籤：missing')) $result.Text
        $empty = Invoke-Gate $basic.Work @('-Check')
        Assert-True ($empty.ExitCode -eq 1 -and $empty.Text.Contains('-Ref 為空')) $empty.Text
    }

    Test-Case 'P12 改寫需要三個參數，通過後以 lease 推送' {
        $plain = Invoke-Gate $basic.Work @('-Check', '-Ref', 'refs/tags/v1.0.0', '-AllowRewrite', '-Backup', 'HEAD', '-Reason', 'test')
        Assert-True ($plain.ExitCode -eq 1) $plain.Text
        $backup = Get-Sha $basic.Work 'main'
        Invoke-TestGit $basic.Work @('commit', '-q', '--amend', '--allow-empty', '-m', 'feat: 改過的末筆') | Out-Null
        $blocked = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main')
        Assert-True ($blocked.ExitCode -eq 1 -and $blocked.Text.StartsWith('結果：缺 1 項') -and $blocked.Text.Contains('不是 fast-forward')) $blocked.Text
        $partial = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main', '-AllowRewrite')
        Assert-True ($partial.ExitCode -eq 1 -and $partial.Text.Contains('需要 -Backup') -and $partial.Text.Contains('需要 -Reason')) $partial.Text
        $missing = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main', '-AllowRewrite', '-Backup', 'nothing', '-Reason', 'test')
        Assert-True ($missing.ExitCode -eq 1 -and $missing.Text.Contains('-Backup 找不到')) $missing.Text
        $passedCheck = Invoke-Gate $basic.Work @('-Check', '-Ref', 'main', '-AllowRewrite', '-Backup', $backup, '-Reason', '改標題')
        Assert-True ($passedCheck.ExitCode -eq 0) $passedCheck.Text
        $plan = Get-PlanId $passedCheck.Text
        $description = Get-Description $basic $plan
        Assert-True ($description.text.StartsWith('改寫遠端歷史（force push）') -and $description.text.Contains('會被移除的 commit') -and $description.text.Contains('改標題') -and $description.text.Contains($backup)) $description.text
        $result = Invoke-Gate $basic.Work @('-ConfirmPlan', $plan)
        Assert-True ($result.ExitCode -eq 0 -and (Get-RemoteRef $basic).Contains((Get-Sha $basic.Work 'main'))) $result.Text
    }

    Test-Case 'P13 遠端在檢查後前進時拒絕推送' {
        $null = Add-Commit $basic.Work 'feat: 本機的下一筆'
        $plan = Get-PlanId (Invoke-Gate $basic.Work @('-Check', '-Ref', 'main')).Text
        $null = Get-Description $basic $plan
        $other = Join-Path $tempRoot 'basic\other'
        & git clone -q $basic.Remote $other
        $advanced = Add-Commit $other 'feat: 別人先推'
        Invoke-TestGit $other @('push', '-q', 'origin', 'main') | Out-Null
        $result = Invoke-Gate $basic.Work @('-ConfirmPlan', $plan)
        Assert-True ($result.ExitCode -eq 1 -and (Get-RemoteRef $basic).Contains($advanced)) "$($result.ExitCode) $($result.Text)"
    }

    Test-Case 'P14 超過 30 筆 commit 時確認框只列 30 筆' {
        $many = New-Fixture 'many'
        for ($index = 1; $index -le 32; $index++) { $null = Add-Commit $many.Work "chore: 第 $index 筆" }
        $plan = Get-PlanId (Invoke-Gate $many.Work @('-Check', '-Ref', 'main')).Text
        Assert-True ((Get-Description $many $plan).text.Contains('另有 3 筆')) '沒有省略'
    }

    Test-Case 'P15 遠端分支刪除只有已合併與臨時分支免確認' {
        $delete = New-Fixture 'delete'
        Invoke-TestGit $delete.Work @('branch', 'feature/done') | Out-Null
        foreach ($name in @('feature/open', 'temp/check', 'release/v9.0.0')) {
            Invoke-TestGit $delete.Work @('switch', '-q', '-c', $name, 'main') | Out-Null
            $null = Add-Commit $delete.Work "feat: $name"
        }
        Invoke-TestGit $delete.Work @('switch', '-q', 'main') | Out-Null
        Invoke-TestGit $delete.Work @('push', '-q', 'origin', 'main', 'feature/done', 'feature/open', 'temp/check', 'release/v9.0.0') | Out-Null

        $undeclared = Invoke-Gate $delete.Work @('-Check', '-DeleteBranch', 'feature/done')
        Assert-True ($undeclared.ExitCode -eq 0 -and (Get-Description $delete (Get-PlanId $undeclared.Text)).decision -ceq 'ask') $undeclared.Text

        Write-TestFile (Join-Path $delete.Work 'AGENTS.local.md') "<!-- AI-PROFILE:BEGIN -->`r`ngit-workflow: trunk`r`n<!-- AI-PROFILE:END -->`r`n"
        foreach ($case in @(@('feature/open', 'ask'), @('main', 'ask'), @('release/v9.0.0', 'ask'), @('temp/check', 'ask'))) {
            $check = Invoke-Gate $delete.Work @('-Check', '-DeleteBranch', $case[0])
            $description = Get-Description $delete (Get-PlanId $check.Text)
            Assert-True ($description.decision -ceq $case[1]) "$($case[0])：$($description.decision) $($description.text)"
        }
        $tempSha = Get-Sha $delete.Work 'temp/check'
        Write-TestFile (Join-Path $delete.Work '.local\ai-sessions\handoff\demo\note.md') "臨時分支 temp/check，用途為驗證，SHA $tempSha。"

        $check = Invoke-Gate $delete.Work @('-Check', '-DeleteBranch', 'feature/done,temp/check')
        $plan = Get-PlanId $check.Text
        $description = Get-Description $delete $plan
        Assert-True ($description.decision -ceq 'allow' -and $description.text.StartsWith('刪除遠端分支')) "$($description.decision) $($description.text)"
        $result = Invoke-Gate $delete.Work @('-ConfirmPlan', $plan)
        Assert-True ($result.ExitCode -eq 0 -and $result.Text.Contains($tempSha) -and $result.Text.Contains('還原方式')) $result.Text
        $refs = Get-RemoteRef $delete
        Assert-True (-not $refs.Contains('refs/heads/feature/done') -and -not $refs.Contains('refs/heads/temp/check') -and $refs.Contains('refs/heads/feature/open')) $refs

        $absent = Invoke-Gate $delete.Work @('-Check', '-DeleteBranch', 'feature/done')
        Assert-True ($absent.ExitCode -eq 1 -and $absent.Text.Contains('遠端沒有分支')) $absent.Text
        $mixed = Invoke-Gate $delete.Work @('-Check', '-DeleteBranch', 'feature/open', '-Ref', 'main')
        Assert-True ($mixed.ExitCode -eq 1) $mixed.Text
    }

    Test-Case 'P16 連結工作樹與 submodule 讀得到主工作樹與上層 repo 的清單' {
        $host_ = New-Fixture 'host'
        $linked = Join-Path $tempRoot 'host\linked'
        Invoke-TestGit $host_.Work @('worktree', 'add', '-q', '-b', 'feature/linked', $linked) | Out-Null
        Set-OpenItem $host_.Work 'mainline' (New-Entry 'O-001' '未處理')
        $fromLinked = Invoke-Gate $linked @('-Check', '-Ref', 'feature/linked')
        Assert-True ($fromLinked.ExitCode -eq 1 -and $fromLinked.Text.Contains('mainline O-001')) $fromLinked.Text

        $child = New-Fixture 'child'
        Invoke-TestGit $child.Work @('push', '-q', 'origin', 'main') | Out-Null
        Invoke-TestGit $host_.Work @('-c', 'protocol.file.allow=always', 'submodule', '--quiet', 'add', $child.Remote, 'sub') | Out-Null
        $sub = Join-Path $host_.Work 'sub'
        $null = Add-Commit $sub 'feat: submodule 的改動'
        $fromSub = Invoke-Gate $sub @('-Check', '-Ref', 'main')
        Assert-True ($fromSub.ExitCode -eq 1 -and $fromSub.Text.Contains('mainline O-001') -and $fromSub.Text.Contains('submodule 的改動')) $fromSub.Text
    }

    Test-Case 'P17 沒有遠端列缺項，非 Git 目錄結束碼 2' {
        $alone = New-Fixture 'alone' -NoRemote
        $result = Invoke-Gate $alone.Work @('-Check', '-Ref', 'main')
        Assert-True ($result.ExitCode -eq 1 -and $result.Text.Contains('沒有遠端 origin')) $result.Text
        $plain = Join-Path $tempRoot 'plain'
        [void](New-Item -ItemType Directory -Path $plain)
        Assert-True ((Invoke-Gate $plain @('-Check', '-Ref', 'main')).ExitCode -eq 2) '非 Git 目錄的結束碼不是 2'
    }

    Test-Case 'P19 確認框的標記只能用一次，過期或重新檢查後失效' {
        $fixture = New-Fixture 'mark'
        $first = Get-Sha $fixture.Work 'HEAD'
        $id = Get-PlanId (Invoke-Gate $fixture.Work @('-Check', '-Ref', 'main')).Text
        $null = Get-Description $fixture $id
        $plan = [IO.File]::ReadAllText((Get-PlanFile $id)) | ConvertFrom-Json
        $plan.describedAt = [DateTimeOffset]::Now.AddHours(-3).ToString('o')
        [IO.File]::WriteAllText((Get-PlanFile $id), ($plan | ConvertTo-Json -Depth 8))
        $expired = Invoke-Gate $fixture.Work @('-ConfirmPlan', $id)
        Assert-True ($expired.ExitCode -eq 1 -and $expired.Text.Contains('2 小時') -and $expired.Text.Contains('-Check')) $expired.Text

        $null = Get-Description $fixture $id
        $null = Add-Commit $fixture.Work 'feat: 檢查後的改動'
        $changed = Invoke-Gate $fixture.Work @('-ConfirmPlan', $id)
        Assert-True ($changed.ExitCode -eq 1 -and $changed.Text.Contains('內容已變動')) $changed.Text
        Invoke-TestGit $fixture.Work @('reset', '-q', '--hard', $first) | Out-Null
        $reused = Invoke-Gate $fixture.Work @('-ConfirmPlan', $id)
        Assert-True ($reused.ExitCode -eq 1 -and $reused.Text.Contains('沒有經過確認框')) "標記被重複使用：$($reused.Text)"

        $null = Get-Description $fixture $id
        $null = Invoke-Gate $fixture.Work @('-Check', '-Ref', 'main')
        $rechecked = Invoke-Gate $fixture.Work @('-ConfirmPlan', $id)
        Assert-True ($rechecked.ExitCode -eq 1 -and $rechecked.Text.Contains('沒有經過確認框')) "重新檢查後標記仍有效：$($rechecked.Text)"
        Assert-True ((Get-RemoteRef $fixture) -eq '') '遠端被更新'
    }

    Test-Case 'P20 遠端分支已刪除而追蹤分支過期時，列出實際會推送的 commit' {
        $fixture = New-Fixture 'stale'
        Invoke-TestGit $fixture.Work @('push', '-q', 'origin', 'main') | Out-Null
        Invoke-TestGit $fixture.Work @('checkout', '-q', '-b', 'feature/x') | Out-Null
        $sha = Add-Commit $fixture.Work 'feat: 過期追蹤分支的改動'
        Invoke-TestGit $fixture.Work @('push', '-q', 'origin', 'feature/x') | Out-Null
        Invoke-TestGit $fixture.Remote @('branch', '-q', '-D', 'feature/x') | Out-Null
        Assert-True ((Get-Sha $fixture.Work 'refs/remotes/origin/feature/x') -ceq $sha) '追蹤分支應仍存在'
        $result = Invoke-Gate $fixture.Work @('-Check', '-Ref', 'feature/x')
        Assert-True ($result.ExitCode -eq 0 -and $result.Text.Contains('要推送的 commit（1 筆）') -and $result.Text.Contains('過期追蹤分支的改動')) $result.Text
        Assert-True (-not $result.Text.Contains('第一筆中文標題')) "遠端已有的 commit 不應列出：$($result.Text)"
    }

    Test-Case 'P23 遠端有本機沒抓過的分支時，仍只列本機要推送的 commit' {
        $fixture = New-Fixture 'unfetched'
        Invoke-TestGit $fixture.Work @('push', '-q', 'origin', 'main') | Out-Null
        $other = Join-Path $tempRoot 'unfetched\other'
        & git clone -q $fixture.Remote $other 2>&1 | Out-Null
        Invoke-TestGit $other @('checkout', '-q', '-b', 'theirs') | Out-Null
        $foreign = Add-Commit $other 'feat: 別人的改動'
        Invoke-TestGit $other @('push', '-q', 'origin', 'theirs') | Out-Null
        Invoke-TestGit $fixture.Work @('checkout', '-q', '-b', 'mine') | Out-Null
        $null = Add-Commit $fixture.Work 'feat: 我的改動'
        Invoke-TestGit $fixture.Work @('tag', 'v0.1.0') | Out-Null
        Assert-True ((Get-RemoteRef $fixture).Contains($foreign)) '遠端應有本機沒抓過的分支'
        foreach ($ref in @('mine', 'v0.1.0')) {
            $result = Invoke-Gate $fixture.Work @('-Check', '-Ref', $ref)
            Assert-True ($result.ExitCode -eq 0 -and $result.Text.Contains('要推送的 commit（1 筆）') -and $result.Text.Contains('我的改動') -and -not $result.Text.Contains('第一筆中文標題')) "$($result.ExitCode) $($result.Text)"
        }
    }

    Test-Case 'P21 只推標籤時列出指向的 commit 與一併發佈的 commit' {
        $fixture = New-Fixture 'tagonly'
        Invoke-TestGit $fixture.Work @('push', '-q', 'origin', 'main') | Out-Null
        $null = Add-Commit $fixture.Work 'feat: 尚未推送的改動'
        $sha = Add-Commit $fixture.Work 'chore: 版本號'
        Invoke-TestGit $fixture.Work @('tag', '-a', 'v1.2.0', '-m', 'v1.2.0') | Out-Null
        $alone = Invoke-Gate $fixture.Work @('-Check', '-Ref', 'v1.2.0')
        Assert-True ($alone.ExitCode -eq 0 -and $alone.Text.Contains('指向 commit') -and $alone.Text.Contains('v1.2.0 要推送的 commit（2 筆）') -and $alone.Text.Contains('尚未推送的改動')) $alone.Text
        $description = Get-Description $fixture (Get-PlanId $alone.Text)
        Assert-True ($description.text.Contains('尚未推送的改動') -and $description.text.Contains('版本號')) $description.text
        $both = Invoke-Gate $fixture.Work @('-Check', '-Ref', 'main,v1.2.0')
        Assert-True ($both.ExitCode -eq 0 -and $both.Text.Contains('main 要推送的 commit（2 筆）') -and -not $both.Text.Contains('v1.2.0 要推送的 commit')) $both.Text
        Invoke-TestGit $fixture.Work @('push', '-q', 'origin', 'main') | Out-Null
        $pushed = Invoke-Gate $fixture.Work @('-Check', '-Ref', 'v1.2.0')
        Assert-True ($pushed.ExitCode -eq 0 -and $pushed.Text.Contains('版本號') -and -not $pushed.Text.Contains('v1.2.0 要推送的 commit')) $pushed.Text
    }

    Test-Case 'P22 網址中的憑證不出現在輸出' {
        $fixture = New-Fixture 'secret' -NoRemote
        $url = "http://user:p'a@sswd@127.0.0.1:1/x.git?token=a's3cret"
        $direct = Invoke-Gate $fixture.Work @('-Check', '-Ref', 'main', '-Remote', $url)
        Assert-True ($direct.ExitCode -eq 1 -and $direct.Text.Contains('http://127.0.0.1:1/x.git') -and -not $direct.Text.Contains('sswd') -and -not $direct.Text.Contains('s3cret')) $direct.Text
        $plain = Invoke-Gate $fixture.Work @('-Check', '-Ref', 'main', '-Remote', 'http://127.0.0.1:1/@scope/x.git')
        Assert-True $plain.Text.Contains('http://127.0.0.1:1/@scope/x.git') $plain.Text
        Invoke-TestGit $fixture.Work @('remote', 'add', 'origin', $url) | Out-Null
        $named = Invoke-Gate $fixture.Work @('-Check', '-Ref', 'main')
        Assert-True ($named.ExitCode -eq 1 -and $named.Text.Contains('讀不到遠端') -and -not $named.Text.Contains('sswd') -and -not $named.Text.Contains('s3cret')) $named.Text
    }

    Test-Case 'P24 -Line 與 -ExcludeLine 有交集時列缺項（F-015）' {
        $fixture = New-Fixture 'overlap'
        Set-OpenItem $fixture.Work 'demo' (New-Entry 'O-001' '未處理')
        $result = Invoke-Gate $fixture.Work @('-Check', '-Ref', 'main', '-Line', 'demo', '-ExcludeLine', 'demo')
        Assert-True ($result.ExitCode -eq 1 -and $result.Text.Contains('同時列在 -Line 與 -ExcludeLine')) $result.Text
    }

    Test-Case 'P25 推送位址與讀取位址不同時，刪除遠端分支不免確認（F-008）' {
        $fixture = New-Fixture 'split'
        $second = Join-Path $tempRoot 'split\second.git'
        & git init -q --bare -b main $second
        Invoke-TestGit $fixture.Work @('push', '-q', 'origin', 'main') | Out-Null
        Invoke-TestGit $fixture.Work @('push', '-q', $second, 'main') | Out-Null
        Invoke-TestGit $fixture.Work @('switch', '-q', '-c', 'feature/done') | Out-Null
        $null = Add-Commit $fixture.Work 'feat: 只併進讀取端'
        Invoke-TestGit $fixture.Work @('push', '-q', $second, 'feature/done') | Out-Null
        Invoke-TestGit $fixture.Work @('switch', '-q', 'main') | Out-Null
        Invoke-TestGit $fixture.Work @('merge', '-q', '--ff-only', 'feature/done') | Out-Null
        Invoke-TestGit $fixture.Work @('push', '-q', 'origin', 'main') | Out-Null
        Invoke-TestGit $fixture.Work @('config', 'remote.origin.pushurl', $second) | Out-Null
        Write-TestFile (Join-Path $fixture.Work 'AGENTS.local.md') "<!-- AI-PROFILE:BEGIN -->`r`ngit-workflow: trunk`r`n<!-- AI-PROFILE:END -->`r`n"
        $check = Invoke-Gate $fixture.Work @('-Check', '-DeleteBranch', 'feature/done')
        $description = Get-Description $fixture (Get-PlanId $check.Text)
        Assert-True ($description.decision -ceq 'ask' -and $description.text.Contains('推送位址與讀取位址不同')) "$($description.decision) $($description.text)"
    }

    Test-Case 'P26 最後一次核對之後遠端分支被刪除或被建立時，推送失敗（F-009）' {
        foreach ($mode in @('deleted', 'created')) {
            $fixture = New-Fixture "lease-$mode"
            $first = Get-Sha $fixture.Work 'HEAD'
            Invoke-TestGit $fixture.Work @('push', '-q', 'origin', 'main') | Out-Null
            $null = Add-Commit $fixture.Work 'feat: 下一筆'
            $branch = 'main'
            if ($mode -ceq 'created') {
                $branch = 'fresh'
                Invoke-TestGit $fixture.Work @('branch', $branch) | Out-Null
            }
            $plan = Get-PlanId (Invoke-Gate $fixture.Work @('-Check', '-Ref', $branch)).Text
            $null = Get-Description $fixture $plan
            # receive-pack 在用戶端完成核對、開始推送時才執行，藉此在兩者之間變動遠端。
            $change = if ($mode -ceq 'deleted') { 'update-ref -d refs/heads/main' } else { "update-ref refs/heads/fresh $first" }
            $script = (Join-Path $tempRoot "lease-$mode\receive.sh").Replace('\', '/')
            Write-TestFile $script "git --git-dir=`"`$1`" $change`nexec git receive-pack `"`$1`"`n"
            Invoke-TestGit $fixture.Work @('config', 'remote.origin.receivepack', "sh '$script'") | Out-Null
            $result = Invoke-Gate $fixture.Work @('-ConfirmPlan', $plan)
            $refs = Get-RemoteRef $fixture
            $expected = if ($mode -ceq 'deleted') { $refs -eq '' } else { $refs.Contains("$first`trefs/heads/fresh") }
            Assert-True ($result.ExitCode -eq 2 -and $expected) "${mode}：$($result.ExitCode) $($result.Text) 遠端：$refs"
        }
    }

    Test-Case 'P27 一次推送新增、更新與標籤仍可運作（F-009）' {
        $fixture = New-Fixture 'mixed'
        Invoke-TestGit $fixture.Work @('push', '-q', 'origin', 'main') | Out-Null
        $sha = Add-Commit $fixture.Work 'feat: 更新'
        Invoke-TestGit $fixture.Work @('branch', 'feature/new') | Out-Null
        Invoke-TestGit $fixture.Work @('tag', '-a', 'v2.0.0', '-m', 'v2.0.0') | Out-Null
        $plan = Get-PlanId (Invoke-Gate $fixture.Work @('-Check', '-Ref', 'main,feature/new,v2.0.0')).Text
        $null = Get-Description $fixture $plan
        $result = Invoke-Gate $fixture.Work @('-ConfirmPlan', $plan)
        $refs = Get-RemoteRef $fixture
        Assert-True ($result.ExitCode -eq 0 -and $refs.Contains("$sha`trefs/heads/main") -and $refs.Contains("$sha`trefs/heads/feature/new") -and $refs.Contains('refs/tags/v2.0.0')) "$($result.Text) $refs"
    }

    Test-Case 'P28 本機同名分支指向另一版時，還原命令不推回那一版（F-016）' {
        $fixture = New-Fixture 'restore'
        Write-TestFile (Join-Path $fixture.Work 'AGENTS.local.md') "<!-- AI-PROFILE:BEGIN -->`r`ngit-workflow: trunk`r`n<!-- AI-PROFILE:END -->`r`n"
        $old = Get-Sha $fixture.Work 'HEAD'
        Invoke-TestGit $fixture.Work @('branch', 'feature/done') | Out-Null
        Invoke-TestGit $fixture.Work @('push', '-q', 'origin', 'main', 'feature/done') | Out-Null
        Invoke-TestGit $fixture.Work @('switch', '-q', 'feature/done') | Out-Null
        $local = Add-Commit $fixture.Work 'feat: 本機重整後的版本'
        Invoke-TestGit $fixture.Work @('switch', '-q', 'main') | Out-Null
        $plan = Get-PlanId (Invoke-Gate $fixture.Work @('-Check', '-DeleteBranch', 'feature/done')).Text
        $null = Get-Description $fixture $plan
        $result = Invoke-Gate $fixture.Work @('-ConfirmPlan', $plan)
        Assert-True ($result.ExitCode -eq 0 -and $result.Text.Contains($local)) $result.Text
        $match = [regex]::Match($result.Text, '還原方式：git (branch -m feature/done backup/\S+) && git (branch feature/done [0-9a-f]+) && ')
        Assert-True $match.Success $result.Text
        foreach ($index in 1, 2) { Invoke-TestGit $fixture.Work ($match.Groups[$index].Value -split ' ') | Out-Null }
        Assert-True ((Get-Sha $fixture.Work 'feature/done') -ceq $old) '同名分支不是刪除前的版本'
        Assert-True ($result.Text.Contains("改用：git branch feature/done $old && ")) $result.Text
        Assert-True ((Get-Sha $fixture.Work "backup/feature/done-$($local.Substring(0, 7))") -ceq $local) '本機版本沒有保留'
    }

    Test-Case 'P29 本機沒有同名分支時建立後檢查，相同時直接檢查（F-016）' {
        $fixture = New-Fixture 'restore-plain'
        $sha = Get-Sha $fixture.Work 'HEAD'
        Invoke-TestGit $fixture.Work @('branch', 'same') | Out-Null
        Invoke-TestGit $fixture.Work @('push', '-q', 'origin', 'main', 'same', 'main:refs/heads/gone') | Out-Null
        $plan = Get-PlanId (Invoke-Gate $fixture.Work @('-Check', '-DeleteBranch', 'same,gone')).Text
        $null = Get-Description $fixture $plan
        $result = Invoke-Gate $fixture.Work @('-ConfirmPlan', $plan)
        Assert-True ($result.ExitCode -eq 0 -and $result.Text.Contains("還原方式：git branch gone $sha && pwsh") -and $result.Text.Contains('還原方式：pwsh') -and $result.Text.Contains("改用：git branch same $sha && pwsh")) $result.Text
    }

    Test-Case 'P30 還原說明不印出遠端名稱中的帳號密碼' {
        $fixture = New-Fixture 'restore-secret'
        $bare = Invoke-TestGit $fixture.Work @('remote', 'get-url', 'origin')
        $secret = 'https://user:sswd@example.test/x.git'
        Invoke-TestGit $fixture.Work @('config', "remote.$secret.url", "$bare") | Out-Null
        Invoke-TestGit $fixture.Work @('push', '-q', 'origin', 'main', 'main:refs/heads/gone') | Out-Null
        $plan = Get-PlanId (Invoke-Gate $fixture.Work @('-Check', '-DeleteBranch', 'gone', '-Remote', $secret)).Text
        $null = Get-Description $fixture $plan
        $result = Invoke-Gate $fixture.Work @('-ConfirmPlan', $plan)
        Assert-True ($result.ExitCode -eq 0 -and $result.Text.Contains('-Remote https://example.test/x.git -Ref gone') -and -not $result.Text.Contains('sswd')) $result.Text
    }

    Test-Case 'P18 舊寫法不存在：入口沒有不帶 lease 的 --force' {
        $source = [IO.File]::ReadAllText($gate)
        Assert-True (-not [regex]::IsMatch($source, "--force(?!-with-lease)(?=['""\s=])|'-f'")) '出現 --force'
    }
}
finally {
    foreach ($name in $savedEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name]) }
    if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Output ('TOTAL passed={0} failed={1}' -f $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
