#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$repositoryRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$pluginRoot = Join-Path $repositoryRoot 'claude-plugins\authorization-gate'
$runHook = Join-Path $pluginRoot 'tests\run-hook.ts'
$gate = Join-Path $repositoryRoot 'scripts\Invoke-GatedPush.ps1'
$register = Join-Path $repositoryRoot 'scripts\Register-InstallApproval.ps1'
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

function New-HookInput {
    param([string]$Command, [string]$Tool = 'Bash', [string]$Cwd = $script:work)
    return [ordered]@{ tool_name = $Tool; tool_input = [ordered]@{ command = $Command }; cwd = $Cwd; root = $Cwd }
}

function Invoke-HookRaw {
    param([string]$Json)
    $output = $Json | node --no-warnings $runHook
    Assert-True ($LASTEXITCODE -eq 0) "run-hook 結束碼 $LASTEXITCODE"
    return (@($output) -join "`n")
}

function Get-Decision {
    param($HookResult)
    if ($null -eq $HookResult) { return 'pass' }
    return [string]$HookResult.hookSpecificOutput.permissionDecision
}

function Invoke-Hook {
    param([string]$Command, [string]$Tool = 'Bash', [string]$Cwd = $script:work)
    $text = Invoke-HookRaw (New-HookInput -Command $Command -Tool $Tool -Cwd $Cwd | ConvertTo-Json -Compress -Depth 5)
    if ($text -eq '') { return [pscustomobject]@{ Decision = 'pass'; Reason = '' } }
    $parsed = $text | ConvertFrom-Json
    return [pscustomobject]@{ Decision = [string]$parsed.hookSpecificOutput.permissionDecision; Reason = [string]$parsed.hookSpecificOutput.permissionDecisionReason }
}

# 一次啟動 node 判定多個命令。每個案例為 @(命令, 預期結果) 或 @(命令, 預期結果, 工具)。
function Assert-Decisions {
    param([object[]]$Cases, [string]$Cwd = $script:work)
    $inputs = @(foreach ($case in $Cases) {
            $tool = if ($case.Count -gt 2) { $case[2] } else { 'Bash' }
            New-HookInput -Command $case[0] -Tool $tool -Cwd $Cwd
        })
    $results = @(Invoke-HookRaw (ConvertTo-Json -InputObject $inputs -Compress -Depth 5) | ConvertFrom-Json -NoEnumerate)[0]
    $wrong = @(for ($index = 0; $index -lt $Cases.Count; $index++) {
            $actual = Get-Decision $results[$index]
            if ($actual -cne $Cases[$index][1]) { "[$($Cases[$index][0])] 預期 $($Cases[$index][1])，實際 $actual" }
        })
    Assert-True ($wrong.Count -eq 0) ($wrong -join '；')
}

function Invoke-TestGit {
    param([string]$Directory, [string[]]$Arguments)
    $output = & git -C $Directory @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ')：$output" }
    return (@($output | ForEach-Object { "$_" }) -join "`n")
}

function Get-CheckedPlan {
    param([string[]]$Arguments)
    Push-Location -LiteralPath $script:work
    try {
        $output = (& pwsh -NoProfile -File $gate @Arguments 2>&1 | ForEach-Object { "$_" }) -join "`n"
        $match = [regex]::Match($output, '-ConfirmPlan ([0-9a-f]{12})')
        Assert-True $match.Success "檢查沒有通過：$output"
        return $match.Groups[1].Value
    }
    finally { Pop-Location }
}

function Get-ConfirmCommand {
    param([string]$PlanId)
    return "pwsh -NoProfile -File $gate -ConfirmPlan $PlanId"
}

function Write-TestFile {
    param([string]$Path, [string]$Content)
    [void](New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force)
    [IO.File]::WriteAllText($Path, $Content, (New-Object Text.UTF8Encoding($false)))
}

$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('ag-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$savedEnvironment = @{}
foreach ($name in @('LOCALAPPDATA', 'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM')) { $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name) }
try {
    [void](New-Item -ItemType Directory -Path (Join-Path $tempRoot 'local') -Force)
    Write-TestFile (Join-Path $tempRoot 'gitconfig') "[user]`n`tname = test`n`temail = test@example.invalid`n[core]`n`tautocrlf = false`n"
    $env:LOCALAPPDATA = Join-Path $tempRoot 'local'
    $env:GIT_CONFIG_GLOBAL = Join-Path $tempRoot 'gitconfig'
    $env:GIT_CONFIG_NOSYSTEM = '1'
    $remote = Join-Path $tempRoot 'remote.git'
    $script:work = Join-Path $tempRoot 'work'
    & git init -q --bare -b main $remote
    & git init -q -b main $script:work
    Invoke-TestGit $script:work @('remote', 'add', 'origin', $remote) | Out-Null
    Invoke-TestGit $script:work @('commit', '-q', '--allow-empty', '-m', 'feat: first') | Out-Null

    Test-Case 'H01 直接的 git push 一律拒絕' {
        Assert-Decisions @(
            @('git push origin main', 'deny'), @('git push --force', 'deny'), @('git push origin --delete feature/x', 'deny'),
            @('git push --dry-run', 'deny'), @('cd x && git push', 'deny'), @('git push origin "$sha:refs/heads/main"', 'deny'),
            @('git -C "D:/a b" push', 'deny'), @('git -c core.x=1 --no-pager push', 'deny'), @('git subtree push --prefix a origin b', 'deny'),
            @('git fetch && git push 2>&1 | tail -3', 'deny'), @('GIT_TRACE=1 git push', 'deny'), @('env A=1 git push', 'deny'),
            @('timeout 60 git push', 'deny'), @('command git push', 'deny'), @('/usr/bin/git.exe push', 'deny'),
            @('bash -c "git push"', 'deny'), @('sh -c ''cd x; git push''', 'deny'), @('cmd /c git push', 'deny'),
            @('pwsh -NoProfile -Command "git push"', 'deny'), @('echo "$(git push)"', 'deny'), @('x=`git push`', 'deny'),
            @('if git push; then echo ok; fi', 'deny'), @('for r in a b; do git push $r; done', 'deny'), @('(cd x; git push)', 'deny'),
            @("cat <<EOF`n`$(git push)`nEOF", 'deny'), @("git add -A`ngit commit -m x`ngit push", 'deny'), @("git \`npush", 'deny'),
            @('git push origin main', 'deny', 'PowerShell'), @('& git push', 'deny', 'PowerShell'), @('$out = git push 2>&1', 'deny', 'PowerShell'),
            @('if ($ok) { git push }', 'deny', 'PowerShell'), @('git.exe push; Write-Output done', 'deny', 'PowerShell'),
            @('git push "unterminated', 'deny'))
    }

    Test-Case 'H02 只在文字中出現 git push 時放行' {
        Assert-Decisions @(
            @('git stash push', 'pass'), @('git stash push -m "git push"', 'pass'), @('git commit -m "說明 git push"', 'pass'),
            @('echo git push', 'pass'), @('echo "先不要 git push; git push 之後再說"', 'pass'), @('rg -n "git push|git remote" rules', 'pass'),
            @('grep -rn ''git push'' .', 'pass'), @('git log --grep="push" --oneline', 'pass'), @('git remote get-url --push origin', 'pass'),
            @("cat > a.md <<'EOF'`ngit push origin main`n`$(git push)`nEOF", 'pass'), @("cat <<EOF > a.md`ngit push`nEOF`nls", 'pass'),
            @("git commit -m `"`$(cat <<'EOF'`ndocs: push 說明`n`ngit push 改由入口`nEOF`n)`"", 'pass'),
            @('ls # git push', 'pass'), @('Write-Output "git push"', 'pass', 'PowerShell'),
            @("`$body = @'`ngit push`n'@`nSet-Content a.md `$body", 'pass', 'PowerShell'), @('# git push', 'pass', 'PowerShell'),
            @("<# git push #>`nWrite-Output ok", 'pass', 'PowerShell'), @('cat scripts/Invoke-GatedPush.ps1', 'pass'),
            @('rg -n "ConfirmPlan" scripts', 'pass'), @('pwsh -NoProfile -File scripts/tests/Test-GatedPush.ps1', 'pass'),
            @('pwsh -NoProfile -File ~/.ai-agents/scripts/Invoke-GatedPush.ps1 -Check -Ref main && echo ok', 'pass'),
            @('cd x; pwsh -NoProfile -File scripts/Invoke-GatedPush.ps1 -Check -DeleteBranch feature/x', 'pass'))
    }

    Test-Case 'H03 入口的其他寫法一律拒絕' {
        $id = '0123456789ab'
        $standard = "pwsh -NoProfile -File ~/.ai-agents/scripts/Invoke-GatedPush.ps1 -ConfirmPlan $id"
        Assert-Decisions @(
            @("$standard && echo ok", 'deny'), @("cd x; $standard", 'deny'), @("$standard 2>&1", 'deny'), @("$standard | tail -5", 'deny'),
            @('pwsh -NoProfile -File ~/.ai-agents/scripts/Invoke-GatedPush.ps1 -ConfirmPlan $id', 'deny'),
            @("pwsh -NoProfile -File `$gate -ConfirmPlan $id", 'deny'),
            @("pwsh -NoProfile -File /tmp/Invoke-GatedPush.ps1 -ConfirmPlan $id", 'deny'),
            @("pwsh -File ~/.ai-agents/scripts/Invoke-GatedPush.ps1 -ConfirmPlan $id", 'deny'),
            @("pwsh -NoProfile -File ~/.ai-agents/scripts/Invoke-GatedPush.ps1 -Conf $id", 'deny'),
            @("bash -c `"$standard`"", 'deny'), @("$standard -Describe", 'deny'),
            @('pwsh -NoProfile -File ~/.ai-agents/scripts/Invoke-GatedPush.ps1 -ConfirmPlan 000 -Des', 'deny'),
            @("& '$gate' -ConfirmPlan $id", 'deny', 'PowerShell'))
    }

    Test-Case 'H04 沒有通過紀錄時拒絕並要求先檢查' {
        $result = Invoke-Hook (Get-ConfirmCommand '000000000000') 'PowerShell'
        Assert-True ($result.Decision -ceq 'deny' -and $result.Reason.Contains('-Check')) "$($result.Decision) $($result.Reason)"
    }

    Test-Case 'H05 檢查後跳框，內容含遠端、完整 SHA 與標題，同意後推送的內容相同' {
        $id = Get-CheckedPlan @('-Check', '-Ref', 'main')
        $sha = (Invoke-TestGit $script:work @('rev-parse', 'main')).Trim()
        $result = Invoke-Hook (Get-ConfirmCommand $id) 'PowerShell'
        Assert-True ($result.Decision -ceq 'ask' -and $result.Reason.Contains($sha) -and $result.Reason.Contains('feat: first') -and $result.Reason.Contains('remote.git')) "$($result.Decision) $($result.Reason)"
        $posix = '/' + $gate.Substring(0, 1).ToLowerInvariant() + $gate.Substring(2).Replace('\', '/')
        Assert-True ((Invoke-Hook "pwsh -NoProfile -File $posix -ConfirmPlan $id").Decision -ceq 'ask') 'Git Bash 路徑寫法沒有跳框'
        Push-Location -LiteralPath $script:work
        try {
            & pwsh -NoProfile -File $gate -ConfirmPlan $id | Out-Null
            Assert-True ($LASTEXITCODE -eq 0) "推送結束碼 $LASTEXITCODE"
        }
        finally { Pop-Location }
        Assert-True ((Invoke-TestGit $script:work @('ls-remote', '--refs', $remote)).Contains($sha)) '遠端不是確認框中的 SHA'
    }

    Test-Case 'H06 檢查後新增 commit 時拒絕並列出舊 SHA 與新 SHA' {
        Invoke-TestGit $script:work @('commit', '-q', '--allow-empty', '-m', 'feat: second') | Out-Null
        $old = (Invoke-TestGit $script:work @('rev-parse', 'main')).Trim()
        $id = Get-CheckedPlan @('-Check', '-Ref', 'main')
        Invoke-TestGit $script:work @('commit', '-q', '--allow-empty', '-m', 'feat: third') | Out-Null
        $new = (Invoke-TestGit $script:work @('rev-parse', 'main')).Trim()
        $result = Invoke-Hook (Get-ConfirmCommand $id) 'PowerShell'
        Assert-True ($result.Decision -ceq 'deny' -and $result.Reason.Contains($old) -and $result.Reason.Contains($new)) "$($result.Decision) $($result.Reason)"
    }

    Test-Case 'H07 改寫與發佈的確認框標題' {
        Invoke-TestGit $script:work @('commit', '-q', '--amend', '--allow-empty', '-m', 'feat: third') | Out-Null
        $first = (Invoke-TestGit $script:work @('rev-list', '--max-parents=0', 'main')).Trim()
        Invoke-TestGit $script:work @('reset', '-q', '--hard', $first) | Out-Null
        Invoke-TestGit $script:work @('commit', '-q', '--allow-empty', '-m', 'feat: rewritten base') | Out-Null
        Invoke-TestGit $script:work @('push', '-q', 'origin', 'main') | Out-Null
        Invoke-TestGit $script:work @('commit', '-q', '--amend', '--allow-empty', '-m', 'feat: rewritten') | Out-Null
        $id = Get-CheckedPlan @('-Check', '-Ref', 'main', '-AllowRewrite', '-Backup', 'main', '-Reason', 'test')
        $rewrite = Invoke-Hook (Get-ConfirmCommand $id) 'PowerShell'
        Assert-True ($rewrite.Decision -ceq 'ask' -and $rewrite.Reason.StartsWith('改寫遠端歷史') -and $rewrite.Reason.Contains('rewritten base')) "$($rewrite.Decision) $($rewrite.Reason)"
        Invoke-TestGit $script:work @('tag', 'v1.0.0') | Out-Null
        $release = Get-CheckedPlan @('-Check', '-Ref', 'main,refs/tags/v1.0.0', '-AllowRewrite', '-Backup', 'main', '-Reason', 'test')
        $result = Invoke-Hook (Get-ConfirmCommand $release) 'PowerShell'
        Assert-True ($result.Decision -ceq 'ask' -and $result.Reason.StartsWith('發佈 v1.0.0')) "$($result.Decision) $($result.Reason)"
    }

    Test-Case 'H08 入口讀不出通過紀錄的位置時拒絕' {
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = ''
            $result = Invoke-Hook (Get-ConfirmCommand '000000000000') 'PowerShell'
            Assert-True ($result.Decision -ceq 'deny' -and $result.Reason.Contains('攔截程式出錯')) "$($result.Decision) $($result.Reason)"
        }
        finally { $env:LOCALAPPDATA = $saved }
    }

    Test-Case 'H11 沒有清單時，新增、移除與更新套件都跳框' {
        Assert-Decisions @(
            @('dotnet add package Dapper --version 2.1.66', 'ask'), @('dotnet add src/A.csproj package Dapper -v 2.1.66', 'ask'),
            @('dotnet package add Dapper@2.1.66', 'ask'), @('dotnet remove package Dapper', 'ask'), @('dotnet tool install -g dotnet-ef --version 9.0.0', 'ask'),
            @('dotnet new install My.Templates::1.0.0', 'ask'), @('dotnet workload install maui', 'ask'), @('dotnet workload restore', 'ask'),
            @('npm install lodash', 'ask'), @('npm i -D vue@3.5.13', 'ask'), @('npm uninstall vue', 'ask'), @('npm update', 'ask'), @('npm install', 'ask'),
            @('pnpm add zod', 'ask'), @('yarn add zod', 'ask'), @('yarn', 'ask'), @('pnpm dlx cowsay', 'ask'),
            @('pip install requests==2.32.3', 'ask'), @('pip install -r requirements.txt', 'ask'), @('python -m pip install requests', 'ask'), @('uv add requests', 'ask'), @('uv sync', 'ask'),
            @('winget install --id Git.Git', 'ask'), @('winget upgrade --all', 'ask'), @('choco install git', 'ask'), @('scoop install git', 'ask'),
            @('Install-Module Pester -RequiredVersion 5.6.1', 'ask', 'PowerShell'), @('Install-PSResource -Name Pester', 'ask', 'PowerShell'), @('Uninstall-Module Pester', 'ask', 'PowerShell'),
            @('npx playwright install chromium', 'ask'), @('npx cowsay', 'ask'), @('cmd /c npm install lodash', 'ask'), @('cd web && npm install lodash', 'ask'),
            @('pwsh -NoProfile -Command "Install-Module Pester"', 'ask'), @('npm install "unterminated', 'ask'))
    }

    Test-Case 'H12 還原、查詢與只在文字中提到安裝時放行' {
        Assert-Decisions @(
            @('npm ci', 'pass'), @('pnpm install --frozen-lockfile', 'pass'), @('yarn install --immutable', 'pass'), @('yarn --frozen-lockfile', 'pass'), @('uv sync --frozen', 'pass'),
            @('dotnet restore', 'pass'), @('dotnet build -c Release', 'pass'), @('dotnet test --settings a.runsettings --no-restore', 'pass'), @('dotnet test -s a.runsettings', 'pass'), @('dotnet tool restore', 'pass'),
            @('dotnet restore --source D:/feed', 'pass'), @('npm ci --registry ./mirror', 'pass'), @('dotnet new console -o x', 'pass'),
            @('npm run build', 'pass'), @('npm test', 'pass'), @('yarn run lint', 'pass'), @('pip list', 'pass'), @('winget list', 'pass'), @('winget upgrade', 'pass'), @('choco list', 'pass'),
            @('echo "npm install lodash"', 'pass'), @('rg -n "Install-Module" .', 'pass'), @('git commit -m "chore: npm install"', 'pass'),
            @('npx --no-install cowsay', 'pass'), @('cat scripts/Register-InstallApproval.ps1', 'pass'), @('pwsh -NoProfile -File scripts/tests/Test-InstallApproval.ps1', 'pass'))
    }

    Test-Case 'H13 還原另外指定遠端來源時跳框' {
        Assert-Decisions @(
            @('dotnet restore --source https://example.invalid/v3', 'ask'), @('dotnet build -s https://example.invalid/v3', 'ask'),
            @('npm ci --registry=https://example.invalid', 'ask'), @('dotnet restore --source "$feed"', 'ask'))
    }

    Test-Case 'H14 本機有對應執行檔或 package.json 腳本時放行' {
        Write-TestFile (Join-Path $script:work 'node_modules\.bin\vitest.cmd') ''
        Assert-Decisions @(@('npx vitest run', 'pass'), @('pnpm exec vitest', 'pass'), @('yarn vitest', 'pass'), @('cd sub && npx vitest', 'pass'), @('npx cowsay', 'ask'))
        Write-TestFile (Join-Path $script:work 'package.json') '{"scripts":{"build":"vite build"}}'
        try { Assert-Decisions @(@('yarn build', 'pass'), @('cd sub && yarn build', 'pass'), @('yarn cowsay', 'ask'), @('npx build', 'ask')) }
        finally { Remove-Item -LiteralPath (Join-Path $script:work 'package.json') }
    }

    Test-Case 'H15 登記後清單內的安裝放行，連結工作樹共用，版本、來源或名稱不同時跳框，線結案後失效' {
        $lineRoot = Join-Path $script:work '.local\ai-sessions'
        Write-TestFile (Join-Path $lineRoot 'handoff\demo-install\line.json') '{}'
        $command = "pwsh -NoProfile -File $register -Items 'nuget|Dapper|2.1.66|default;npm|vue|3.5.13|default;npm|left-pad|remove|default' -Line demo-install"
        $dialog = Invoke-Hook $command 'PowerShell'
        Assert-True ($dialog.Decision -ceq 'ask' -and $dialog.Reason.Contains('Dapper') -and $dialog.Reason.Contains('2.1.66') -and $dialog.Reason.Contains('demo-install')) "$($dialog.Decision) $($dialog.Reason)"
        Assert-True ($dialog.Reason -match '適用的專案目錄：.+[\\/]work（') "沒有列出適用的目錄：$($dialog.Reason)"
        $sub = Join-Path $script:work 'sub-directory'
        [void](New-Item -ItemType Directory -Path $sub -Force)
        $fromSub = Invoke-Hook $command 'PowerShell' $sub
        Assert-True ($fromSub.Reason -match '適用的專案目錄：.+[\\/]work（') "子目錄應顯示 repo 根目錄：$($fromSub.Reason)"
        Assert-True ((Invoke-Hook 'dotnet add package Dapper --version 2.1.66').Decision -ceq 'ask') '登記前應跳框'
        Push-Location -LiteralPath $script:work
        try {
            & pwsh -NoProfile -File $register -Items 'nuget|Dapper|2.1.66|default;npm|vue|3.5.13|default;npm|left-pad|remove|default' -Line demo-install | Out-Null
            Assert-True ($LASTEXITCODE -eq 0) "登記結束碼 $LASTEXITCODE"
        }
        finally { Pop-Location }
        Assert-Decisions @(
            @('dotnet add package Dapper --version 2.1.66', 'pass'), @('dotnet add package dapper -v 2.1.66', 'pass'), @('npm install vue@3.5.13', 'pass'), @('npm uninstall left-pad', 'pass'),
            @('dotnet add package Dapper --version 2.1.35', 'ask'), @('dotnet add package Dapper --version 2.1.66 --source https://example.invalid', 'ask'),
            @('dotnet add package $name --version 2.1.66', 'ask'), @('dotnet add package Dapper', 'ask'), @('npm install vue@^3.5.13', 'ask'), @('npm install vue@3.5.13 lodash@1.0.0', 'ask'))
        $linked = Join-Path $tempRoot 'linked'
        Invoke-TestGit $script:work @('worktree', 'add', '-q', '--detach', $linked) | Out-Null
        Assert-Decisions @(, @('dotnet add package Dapper --version 2.1.66', 'pass')) -Cwd $linked
        Write-TestFile (Join-Path $lineRoot 'report\demo-install\closure-report.md') 'done'
        Assert-Decisions @(, @('dotnet add package Dapper --version 2.1.66', 'ask'))
    }

    Test-Case 'H16 登記命令只接受單獨執行的標準寫法' {
        $standard = "pwsh -NoProfile -File $register -Items 'npm|vue|3.5.13|default'"
        Assert-Decisions @(
            @($standard, 'ask', 'PowerShell'),
            @("$standard; echo ok", 'deny', 'PowerShell'), @("$standard | tail -1", 'deny'), @("bash -c `"$standard`"", 'deny'),
            @("pwsh -NoProfile -File $register -Items `"`$items`"", 'deny'),
            @("pwsh -NoProfile -File `$script -Items 'npm|vue|3.5.13|default'", 'deny'),
            @("pwsh -NoProfile -File /tmp/Register-InstallApproval.ps1 -Items 'npm|vue|3.5.13|default'", 'deny'),
            @("pwsh -NoProfile -File $register -Items 'unknown|vue|3.5.13|default'", 'deny'),
            @("pwsh -NoProfile -File $register -Items 'npm|vue|^3|default'", 'deny'),
            @("& '$register' -Items 'npm|vue|3.5.13|default'", 'deny', 'PowerShell'))
    }

    Test-Case 'H17 工作區、建立專案與稽核修正的安裝寫法跳框，工作區腳本與隔離執行放行' {
        Assert-Decisions @(
            @('pnpm -w add zod@3.23.8', 'ask'), @('yarn workspace web add lodash', 'ask'), @('yarn workspace web remove lodash', 'ask'), @('npm create vite@latest', 'ask'),
            @('npm init vite', 'ask'), @('pnpm create vite', 'ask'), @('yarn create vite app', 'ask'), @('npm audit fix', 'ask'), @('pnpm audit --fix', 'ask'),
            @('pipx install black', 'ask'), @('pipx uninstall black', 'ask'), @('npm create "unterminated', 'ask'))
        Assert-Decisions @(
            @('npm init -y', 'pass'), @('npm init', 'pass'), @('npm audit', 'pass'), @('yarn workspace web build', 'pass'), @('yarn workspace web run test', 'pass'),
            @('pnpm -r build', 'pass'), @('pnpm -w run lint', 'pass'), @('uvx ruff check', 'pass'), @('uv tool run ruff', 'pass'), @('pipx run black .', 'pass'), @('yarn -h', 'pass'))
    }

    Test-Case 'H18 多個套件來源時跳框，清單以工具各自的選項判定' {
        Push-Location -LiteralPath $script:work
        try {
            & pwsh -NoProfile -File $register -Items 'npm|zod|3.23.8|default;pip|demo|1.0.0|https://a.example.invalid' | Out-Null
            Assert-True ($LASTEXITCODE -eq 0) "登記結束碼 $LASTEXITCODE"
        }
        finally { Pop-Location }
        Assert-Decisions @(
            @('pnpm add -w zod@3.23.8', 'pass'), @('pnpm -w add zod@3.23.8', 'pass'), @('pip install demo==1.0.0 -i https://a.example.invalid', 'pass'),
            @('pip install demo==1.0.0 -i https://a.example.invalid --extra-index-url https://b.example.invalid', 'ask'),
            @('pip install demo==1.0.0 -i https://b.example.invalid -i https://a.example.invalid', 'ask'),
            @('dotnet restore --source https://example.invalid/v3 --source D:/feed', 'ask'), @('dotnet restore --source D:/a --source D:/b', 'pass'))
        Remove-Item -LiteralPath (Join-Path $env:LOCALAPPDATA 'ai-agents\install-approvals.json')
    }

    Test-Case 'H19 本機已安裝的 scoped 套件放行' {
        Assert-Decisions @(, @('npx @biomejs/biome check', 'ask'))
        Write-TestFile (Join-Path $script:work 'node_modules\@biomejs\biome\package.json') '{}'
        Assert-Decisions @(@('npx @biomejs/biome check', 'pass'), @('npx @biomejs/other', 'ask'), @('npx @biomejs/biome@9.0.0 check', 'ask'))
    }

    Test-Case 'H20 登記腳本路徑與縮寫參數的其他寫法' {
        Assert-Decisions @(
            @("pwsh -NoProfile -File `$r -Items 'nuget|Dapper|2.1.66|default'", 'deny'),
            @("pwsh -NoProfile -File `$r -Items 'psgallery|Pester|5.6.1|default'", 'deny', 'PowerShell'),
            @('pwsh -NoProfile -File ~/.ai-agents/scripts/Invoke-GatedPush.ps1 -Co 0123456789ab', 'deny'),
            @('pwsh -NoProfile -File ~/.ai-agents/scripts/Invoke-GatedPush.ps1 -Ch -Ref main', 'pass'))
    }

    Test-Case 'H25 shell 從標準輸入讀取的內容照命令判定' {
        Assert-Decisions @(
            @("bash <<'EOF'`ngit push origin main`nEOF", 'deny'), @("sh -s <<EOF`ncd x`ngit push`nEOF", 'deny'), @("bash -x <<-'EOF'`n`tgit push`n`tEOF", 'deny'),
            @("pwsh -NoProfile -Command - <<'EOF'`ngit push`nEOF", 'deny'), @("bash <<< 'git push'", 'deny'),
            @("bash <<'EOF'`nrm -rf D:/data/x`nEOF", 'ask'), @("bash <<'EOF'`nnpm install lodash`nEOF", 'ask'),
            @("bash -euo pipefail <<'EOF'`ngit push`nEOF", 'deny'), @("sh -eo pipefail <<'EOF'`nrm -rf D:/data/x`nEOF", 'ask'), @("bash +o history <<< 'git push'", 'deny'),
            @("bash -eou pipefail <<'EOF'`ngit push`nEOF", 'deny'), @("bash --rcfile D:/x/rc <<'EOF'`ngit push`nEOF", 'deny'))
        Assert-Decisions @(
            @("bash build.sh <<'EOF'`ngit push`nEOF", 'pass'), @("bash -euo pipefail build.sh <<'EOF'`ngit push`nEOF", 'pass'), @("bash --rcfile D:/x/rc build.sh <<'EOF'`ngit push`nEOF", 'pass'), @("bash -login build.sh <<'EOF'`ngit push`nEOF", 'pass'), @("bash -c 'cat' <<'EOF'`ngit push`nEOF", 'pass'), @("git commit -F - <<'EOF'`ndocs: x`n`ngit push`nEOF", 'pass'),
            @("python - <<'EOF'`n# git push`nEOF", 'pass'), @("pwsh -NoProfile -File a.ps1 <<'EOF'`ngit push`nEOF", 'pass'), @("bash <<'EOF'`necho ok`nEOF`nls", 'pass'))
    }

    Test-Case 'H26 前置詞之後的 git push 拒絕，只輸出或搜尋文字的命令放行' {
        Assert-Decisions @(
            @('$x= git push', 'deny', 'PowerShell'), @('$x =git push', 'deny', 'PowerShell'), @('$a, $b = git push', 'deny', 'PowerShell'), @('[string]$x = git push', 'deny', 'PowerShell'),
            @('return git push', 'deny', 'PowerShell'), @('env -u GIT_DIR git push', 'deny'), @('timeout -k 5 60 git push', 'deny'), @('time -p git push', 'deny'),
            @('nice -n 5 git push', 'deny'), @('sudo -u dev git push', 'deny'), @('stdbuf -oL git push', 'deny'), @('Start-Process git push', 'deny', 'PowerShell'))
        Assert-Decisions @(
            @('git commit -m "git push"', 'pass'), @('git log --grep push', 'pass'), @('echo git push', 'pass'), @('printf %s git push', 'pass'),
            @('rg git push', 'pass'), @('grep -r git push .', 'pass'), @('Write-Output git push', 'pass', 'PowerShell'), @('Write-Host git push', 'pass', 'PowerShell'),
            @('Select-String git push a.md', 'pass', 'PowerShell'), @('gh pr create --title "git push"', 'pass'), @('$x= "git push"', 'pass', 'PowerShell'),
            @('return "git push"', 'pass', 'PowerShell'), @('env -u git ls', 'pass'))
    }

    Test-Case 'H27 管線傳入的刪除目標與日常命令' {
        Assert-Decisions @(
            @('Get-ChildItem C:\data\old -Recurse | Remove-Item -Recurse -Force', 'ask', 'PowerShell'), @('Get-Item C:\data\x | Remove-Item', 'ask', 'PowerShell'),
            @("'C:\data\x' | Remove-Item", 'ask', 'PowerShell'), @("Get-ChildItem C:\data |`n  Where-Object Name -like a* |`n  Remove-Item", 'ask', 'PowerShell'),
            @("Get-ChildItem C:\data\old -Recurse`n  | Remove-Item -Force", 'ask', 'PowerShell'), @('Get-ChildItem -Path:C:\data\old | Remove-Item', 'ask', 'PowerShell'),
            @("Get-ChildItem C:\data\old`n  # 說明`n  <# 說明 #>`n  | Remove-Item -Force", 'ask', 'PowerShell'),
            @('Remove-Item -Pa:C:\data\x', 'ask', 'PowerShell'), @('Remove-Item -Lit:C:\data\x -Recurse', 'ask', 'PowerShell'),
            @('Remove-Item -Path:D:\w\.local\ai-sessions\scratch\a,C:\data\b -Recurse', 'ask', 'PowerShell'),
            @('Get-ChildItem D:\w\.local\ai-sessions\scratch\a,C:\data\b | Remove-Item -Recurse', 'ask', 'PowerShell'))
        Assert-Decisions @(
            @('Get-ChildItem .\build | Remove-Item', 'pass', 'PowerShell'), @('Get-ChildItem $dir | Remove-Item', 'pass', 'PowerShell'),
            @('Get-ChildItem C:\data; Remove-Item -Recurse', 'pass', 'PowerShell'), @("Get-ChildItem C:\data`nRemove-Item -Recurse", 'pass', 'PowerShell'), @("Get-ChildItem C:\data`n# 說明 |`nRemove-Item -Recurse", 'pass', 'PowerShell'),
            @("Get-ChildItem C:\data`n$('<# 說明 #> ' * 60)`nRemove-Item -Recurse", 'pass', 'PowerShell'),
            @('Remove-Item .\build -ErrorAction:SilentlyContinue', 'pass', 'PowerShell'), @('Get-ChildItem D:\w\.local\ai-sessions\scratch\a,.\b | Remove-Item', 'pass', 'PowerShell'), @('Get-ChildItem C:\data || Remove-Item', 'pass', 'PowerShell'),
            @('Get-ChildItem $env:TEMP\x | Remove-Item', 'pass', 'PowerShell'), @('Get-ChildItem C:\data | Select-Object Name', 'pass', 'PowerShell'),
            @('git tag --sort -creatordate', 'pass'), @('git tag --sort=-creatordate -l', 'pass'), @('bash -c "rm -rf /tmp/x"', 'pass', 'PowerShell'))
    }

    Test-Case 'H21 刪除暫存目錄以外的字面絕對路徑、標籤、分支與 stash 時跳框' {
        Assert-Decisions @(
            @('rm -rf D:/data/x', 'ask'), @('rm -r /d/data/x', 'ask'), @('rm ~/notes.txt', 'ask'), @('unlink /etc/x', 'ask'), @('rmdir D:\data', 'ask', 'PowerShell'),
            @('Remove-Item C:\data\x -Recurse', 'ask', 'PowerShell'), @('ri -LiteralPath "C:\data\a b" -Force', 'ask', 'PowerShell'), @('del C:\data\a,C:\data\b', 'ask', 'PowerShell'),
            @('cmd /c rd /s /q D:\data', 'ask', 'PowerShell'), @('rm -rf /tmp/../data', 'ask'), @('Remove-Item $env:TEMP -Recurse; rm C:\x', 'ask', 'PowerShell'),
            @("Remove-Item -Recurse '$($env:TEMP.TrimEnd('\'))'", 'ask', 'PowerShell'),
            @('Remove-Item -Path:C:\data\x -Recurse', 'ask', 'PowerShell'), @('git tag -d v1', 'ask'), @('git tag --delete "$tag"', 'ask'), @('git branch -D feature/x', 'ask'), @('git branch -d --force feature/x', 'ask'),
            @('git branch -D backup/a feature/x', 'ask'), @('git stash drop', 'ask'), @('git stash clear', 'ask'), @('git -C x stash drop stash@{0}', 'ask'), @('rm -rf D:/data "unterminated', 'ask'))
        $reason = (Invoke-Hook 'rm -rf /tmp/a D:/data/b').Reason
        Assert-True ($reason.Contains('D:/data/b') -and -not $reason.Contains('/tmp/a')) $reason
    }

    Test-Case 'H22 暫存目錄、變數、相對路徑與可復原的刪除放行' {
        $temporary = (Join-Path $env:TEMP 'x')
        Assert-Decisions @(
            @('rm -rf /tmp/x', 'pass'), @("rm -rf '$temporary'", 'pass'), @('rm -rf D:/repo/.local/ai-sessions/scratch/x', 'pass'), @('rm -rf "$dir"', 'pass'), @('rm -rf build', 'pass'),
            @('Remove-Item $env:TEMP\x -Recurse', 'pass', 'PowerShell'), @('Remove-Item .\build -Recurse -ErrorAction SilentlyContinue', 'pass', 'PowerShell'),
            @('git branch -d feature/x', 'pass'), @('git branch -D backup/x', 'pass'), @('git branch -D refactor/tidy-x', 'pass'), @('git branch -D "$name"', 'pass'),
            @('git stash pop', 'pass'), @('git tag -l', 'pass'), @('git reset HEAD~1', 'pass'), @('git -C "$dir" reset --hard', 'pass'), @('git worktree remove ../x', 'pass'),
            @('git worktree remove --force "$path"', 'pass'), @('echo "rm -rf D:/data"', 'pass'), @('git commit -m "rm D:/x"', 'pass'), @('npm run rm', 'pass'))
    }

    Test-Case 'H23 reset --hard 只在有未提交的已追蹤改動時跳框' {
        Write-TestFile (Join-Path $script:work 'tracked.txt') "a`n"
        Invoke-TestGit $script:work @('add', 'tracked.txt') | Out-Null
        Invoke-TestGit $script:work @('commit', '-q', '-m', 'chore: tracked') | Out-Null
        Write-TestFile (Join-Path $script:work 'untracked.txt') "u`n"
        Assert-Decisions @(, @('git reset --hard', 'pass'))
        Write-TestFile (Join-Path $script:work 'tracked.txt') "b`n"
        $result = Invoke-Hook 'git reset --hard'
        Assert-True ($result.Decision -ceq 'ask' -and $result.Reason.Contains('tracked.txt') -and -not $result.Reason.Contains('untracked.txt')) "$($result.Decision) $($result.Reason)"
        $outside = Invoke-Hook "git -C '$($script:work)' reset --hard HEAD" 'PowerShell' $tempRoot
        Assert-True ($outside.Decision -ceq 'ask') "-C 指定目錄應跳框：$($outside.Decision)"
        # Git Bash 的 /tmp 是系統暫存目錄。
        $inTemp = '/tmp/' + (Split-Path -Leaf $tempRoot) + '/work'
        Assert-Decisions @(@("cd $inTemp && git reset --hard", 'ask'), @("git -C $inTemp reset --hard", 'ask')) -Cwd $tempRoot
        Invoke-TestGit $script:work @('checkout', '-q', '--', 'tracked.txt') | Out-Null
        Assert-Decisions @(@('git reset --hard', 'pass'), @('git -C missing-dir reset --hard', 'pass'))
    }

    Test-Case 'H24 強制移除工作樹時連未追蹤的檔案一起檢查，狀態讀不出時跳框' {
        $target = Join-Path $tempRoot 'removal'
        Invoke-TestGit $script:work @('worktree', 'add', '-q', '--detach', $target) | Out-Null
        Assert-Decisions @(, @("git worktree remove --force '$target'", 'pass'))
        Write-TestFile (Join-Path $target 'new.txt') 'n'
        $result = Invoke-Hook "git worktree remove -f '$target'"
        Assert-True ($result.Decision -ceq 'ask' -and $result.Reason.Contains('new.txt')) "$($result.Decision) $($result.Reason)"
        $plain = Join-Path $tempRoot 'not-a-repo'
        [void](New-Item -ItemType Directory -Path $plain)
        $unknown = Invoke-Hook 'git reset --hard' 'Bash' $plain
        Assert-True ($unknown.Decision -ceq 'ask' -and $unknown.Reason.Contains('無法確認')) "$($unknown.Decision) $($unknown.Reason)"
    }

    function New-TestRepository {
        param([string]$Name)
        $path = Join-Path $tempRoot $Name
        & git init -q -b main $path
        Invoke-TestGit $path @('commit', '-q', '--allow-empty', '-m', 'chore: first') | Out-Null
        return $path
    }

    function Invoke-TestRegister {
        param([string]$Directory, [string]$Items)
        Push-Location -LiteralPath $Directory
        try {
            & pwsh -NoProfile -File $register -Items $Items | Out-Null
            Assert-True ($LASTEXITCODE -eq 0) "登記結束碼 $LASTEXITCODE"
        }
        finally { Pop-Location }
    }

    function Remove-ApprovalList {
        $path = Join-Path $env:LOCALAPPDATA 'ai-agents\install-approvals.json'
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path }
    }

    Test-Case 'H28 PowerShell 的字面陣列逐一判定（F-004）' {
        Assert-Decisions @(
            @("Remove-Item -Path @('D:/data/a','D:/data/b')", 'ask', 'PowerShell'), @("Remove-Item ('C:\data\a', 'C:\data\b') -Recurse", 'ask', 'PowerShell'),
            @('Remove-Item -Path:@("C:\data\a")', 'ask', 'PowerShell'), @("Remove-Item -LiteralPath @(`n  'C:\data\a'`n  'C:\data\b'`n)", 'ask', 'PowerShell'),
            @("Remove-Item C:\data\a, @('C:\data\b')", 'ask', 'PowerShell'),
            @("Remove-Item @('D:\w\.local\ai-sessions\scratch\a', '.\build') -Recurse", 'pass', 'PowerShell'),
            @("Remove-Item @(`$dir, 'C:\data\a')", 'ask', 'PowerShell'), @("Remove-Item @('C:\data\a' # it's old`n, `"`$dir\b`")", 'ask', 'PowerShell'),
            @("Remove-Item @(`$dir, `"`$dir\b`", '.\c')", 'pass', 'PowerShell'), @("Remove-Item @(`"`$(Get-Date)`", `$x)", 'pass', 'PowerShell'), @('Remove-Item -Path (Join-Path $root build)', 'pass', 'PowerShell'))
        $long = "Remove-Item @(" + (@(1..40 | ForEach-Object { "'.\$_'" }) -join "`n`n# note`n`n") + "`n`n(Get-Date))"
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Assert-Decisions @(, @($long, 'pass', 'PowerShell'))
        Assert-True ($watch.Elapsed.TotalSeconds -lt 10) "陣列解析耗時 $($watch.Elapsed.TotalSeconds) 秒"
        $reason = (Invoke-Hook "Remove-Item -Path @('D:/data/a','D:/data/it''s')" 'PowerShell').Reason
        Assert-True ($reason.Contains('D:/data/a') -and $reason.Contains("D:/data/it's")) $reason
    }

    Test-Case 'H29 含變數的清單中字面路徑照常跳框（F-007）' {
        Assert-Decisions @(
            @('Remove-Item -Path D:/data/a,$env:TEMP/b', 'ask', 'PowerShell'), @('del $x,C:\data\a', 'ask', 'PowerShell'),
            @('Remove-Item -Path:D:/data/a,$other', 'ask', 'PowerShell'), @('Get-ChildItem D:/data/a,$env:TEMP/b | Remove-Item', 'ask', 'PowerShell'),
            @('Remove-Item -Path C:\data\a,(Get-Item x)', 'ask', 'PowerShell'), @('Remove-Item -Path $env:TEMP\a,$other', 'pass', 'PowerShell'),
            @('Remove-Item D:\data\(Get-Date)', 'pass', 'PowerShell'))
        $reason = (Invoke-Hook 'Remove-Item -Path D:/data/a,$env:TEMP/b' 'PowerShell').Reason
        Assert-True ($reason.Contains('D:/data/a') -and -not $reason.Contains('$env')) $reason
    }

    Test-Case 'H30 popd 回到原目錄後照常檢查，沒有對應的 pushd 時跳框（F-005）' {
        $repo = New-TestRepository 'stack'
        [void](New-Item -ItemType Directory -Path (Join-Path $repo 'sub'))
        Assert-Decisions @(
            @('popd; git reset --hard', 'ask'), @('Pop-Location; git reset --hard', 'ask', 'PowerShell'), @('popd && git worktree remove -f ../x', 'ask'),
            @('popd; cd sub && git reset --hard', 'ask'),
            @('pushd sub && popd && git reset --hard', 'pass'), @('popd; cd "$dir" && git reset --hard', 'pass'), @("popd; git -C '$repo' reset --hard", 'pass'),
            @('(popd); git reset --hard', 'pass'), @('cd "$dir" && git reset --hard', 'pass')) -Cwd $repo
        Write-TestFile (Join-Path $repo 'a.txt') 'a'
        Invoke-TestGit $repo @('add', 'a.txt') | Out-Null
        Assert-Decisions @(
            @('pushd sub && popd && git reset --hard', 'ask'), @('Push-Location sub; Pop-Location; git reset --hard', 'ask', 'PowerShell'),
            @('pushd "$dir"; popd; git reset --hard', 'ask'), @('pushd sub; pushd /tmp; popd; popd; git reset --hard', 'ask')) -Cwd $repo
    }

    Test-Case 'H42 cd - 回到前一個目錄後照常檢查，推算不出來時跳框' {
        $repo = New-TestRepository 'previous'
        [void](New-Item -ItemType Directory -Path (Join-Path $repo 'sub'))
        Assert-Decisions @(
            @('cd - && git reset --hard', 'ask'), @('cd "$OLDPWD" && git reset --hard', 'ask'), @('cd sub; cd -; cd -; git reset --hard', 'ask', 'PowerShell'),
            @('cd sub; cd -; cd +; git reset --hard', 'ask', 'PowerShell'), @('Push-Location sub; cd -; git reset --hard', 'ask', 'PowerShell'),
            @('Set-Location -Path +; git reset --hard', 'ask', 'PowerShell'), @('pushd sub; pushd +1; git reset --hard', 'ask'), @('pushd -n sub; git reset --hard', 'ask'), @('pushd -n sub; popd; git reset --hard', 'ask'), @('cd sub; pwsh -Command "cd -; git reset --hard"', 'ask', 'PowerShell'),
            @('pushd sub; bash -c "popd; git reset --hard"', 'ask'), @('$dir | Set-Location; git reset --hard', 'pass', 'PowerShell'), @('cd sub; bash -c "cd - && git reset --hard"', 'pass'),
            @('cd sub && cd - && git reset --hard', 'pass'), @('cd sub; cd -; git reset --hard', 'pass', 'PowerShell'),
            @('cd "$dir" && cd - && git reset --hard', 'pass'), @("cd -; git -C '$repo' reset --hard", 'pass')) -Cwd $repo
        Write-TestFile (Join-Path $repo 'a.txt') 'a'
        Invoke-TestGit $repo @('add', 'a.txt') | Out-Null
        Assert-Decisions @(
            @('cd sub && cd - && git reset --hard', 'ask'), @('cd sub; cd "$OLDPWD"; git reset --hard', 'ask'), @('cd sub; cd ${OLDPWD}; git reset --hard', 'ask'),
            @('cd sub; cd ~-; git reset --hard', 'ask'), @('cd sub; cd -; git reset --hard', 'ask', 'PowerShell'), @('Set-Location sub; Set-Location -; git reset --hard', 'ask', 'PowerShell'),
            @('$dir | Push-Location; git reset --hard', 'pass', 'PowerShell'),
            @('cd /tmp; cd -; cd -; cd -; git reset --hard', 'ask'), @('cd sub; pushd -; git reset --hard', 'ask'), @('pushd sub; popd; cd -; cd ..; git reset --hard', 'ask'),
            @('(cd /tmp); cd sub; cd -; git reset --hard', 'ask'), @("cd; cd '$repo'; git reset --hard", 'ask')) -Cwd $repo
        $savedProfile = $env:USERPROFILE
        try { $env:USERPROFILE = $repo; Assert-Decisions @(@('cd; git reset --hard', 'ask'), @('cd; git reset --hard', 'ask', 'PowerShell')) }
        finally { $env:USERPROFILE = $savedProfile }
    }

    Test-Case 'H31 -- 之後的引數是位置引數（F-006）' {
        $repo = New-TestRepository 'optionend'
        Invoke-TestGit $repo @('worktree', 'add', '-q', '--detach', './-foo') | Out-Null
        Write-TestFile (Join-Path $repo '-foo\new.txt') 'n'
        $result = Invoke-Hook 'git worktree remove -f -- -foo' 'Bash' $repo
        Assert-True ($result.Decision -ceq 'ask' -and $result.Reason.Contains('new.txt')) "$($result.Decision) $($result.Reason)"
        Assert-Decisions @(@('git branch -D -- -x', 'ask'), @('git reset -- --hard', 'pass'), @('git branch -- -D', 'pass'), @('git tag -- -d', 'pass'), @('rm -- -x', 'pass')) -Cwd $repo
    }

    Test-Case 'H32 reset --hard 會覆寫未追蹤檔案時跳框（F-003）' {
        $repo = New-TestRepository 'overwrite'
        Write-TestFile (Join-Path $repo 'gone.txt') "tracked`n"
        Write-TestFile (Join-Path $repo 'folder\inner.txt') "tracked`n"
        Invoke-TestGit $repo @('add', '.') | Out-Null
        Invoke-TestGit $repo @('commit', '-q', '-m', 'chore: add') | Out-Null
        Invoke-TestGit $repo @('rm', '-q', '-r', 'gone.txt', 'folder') | Out-Null
        Invoke-TestGit $repo @('commit', '-q', '-m', 'chore: remove') | Out-Null
        [void](New-Item -ItemType Directory -Path (Join-Path $repo 'sub') -Force)
        Assert-Decisions @(@('git reset --hard', 'pass'), @('git reset --hard HEAD~1', 'pass'), @('git reset --hard "$sha"', 'ask'), @('git reset --hard no-such-ref', 'ask')) -Cwd $repo
        Write-TestFile (Join-Path $repo 'gone.txt') "mine`n"
        Write-TestFile (Join-Path $repo '.git\info\exclude') "gone.txt`n"
        $result = Invoke-Hook 'git reset --hard HEAD~1' 'Bash' $repo
        Assert-True ($result.Decision -ceq 'ask' -and $result.Reason.Contains('gone.txt')) "$($result.Decision) $($result.Reason)"
        Assert-Decisions @(@('cd sub && git reset -q --hard HEAD~1', 'ask'), @('git reset --hard', 'pass')) -Cwd $repo
        Remove-Item -LiteralPath (Join-Path $repo 'gone.txt')
        Write-TestFile (Join-Path $repo 'folder') "a file where the target has a directory`n"
        $blocked = Invoke-Hook 'git reset --hard HEAD~1' 'Bash' $repo
        Assert-True ($blocked.Decision -ceq 'ask' -and $blocked.Reason.Contains('- folder')) "$($blocked.Decision) $($blocked.Reason)"
        Remove-Item -LiteralPath (Join-Path $repo 'folder')
        Write-TestFile (Join-Path $repo 'folder\other.txt') "untracked, not overwritten`n"
        Assert-Decisions @(, @('git reset --hard HEAD~1', 'pass')) -Cwd $repo
        # 未追蹤檔案的清單超過執行環境的輸出上限（1 MiB）時，展開整個目錄會變成無法確認而跳框。
        $crowded = Join-Path $repo "folder\$('d' * 100)"
        [void](New-Item -ItemType Directory -Path $crowded)
        foreach ($index in 1..9000) { [IO.File]::Create((Join-Path $crowded "$index-aaaaaaaaaaaaaaaa")).Dispose() }
        Assert-Decisions @(, @('git reset --hard HEAD~1', 'pass')) -Cwd $repo
        foreach ($index in 1..501) { Write-TestFile (Join-Path $repo "many\$index.txt") 'x' }
        Invoke-TestGit $repo @('add', 'many') | Out-Null
        Invoke-TestGit $repo @('commit', '-q', '-m', 'chore: many') | Out-Null
        Invoke-TestGit $repo @('rm', '-q', '-r', 'many') | Out-Null
        Invoke-TestGit $repo @('commit', '-q', '-m', 'chore: many removed') | Out-Null
        $many = Invoke-Hook 'git reset --hard HEAD~1' 'Bash' $repo
        Assert-True ($many.Decision -ceq 'ask' -and $many.Reason.Contains('無法確認會不會覆寫')) "$($many.Decision) $($many.Reason)"
    }

    Test-Case 'H33 單項登記後由攔截讀取並放行（F-010、T016）' {
        Remove-ApprovalList
        $repo = New-TestRepository 'single'
        Invoke-TestRegister $repo 'nuget|Dapper|2.1.66|default'
        Assert-Decisions @(, @('dotnet add package Dapper --version 2.1.66', 'pass')) -Cwd $repo
        Invoke-TestRegister $repo 'npm|vue|3.5.13|default'
        Assert-Decisions @(@('dotnet add package Dapper --version 2.1.66', 'pass'), @('npm install vue@3.5.13', 'pass')) -Cwd $repo
        Remove-ApprovalList
    }

    Test-Case 'H34 清單只用實際執行目錄的 repo，目錄未知時跳框（F-011）' {
        Remove-ApprovalList
        $mine = New-TestRepository 'approved'
        $other = (New-TestRepository 'unapproved').Replace('\', '/')
        Invoke-TestRegister $mine 'npm|vue|3.5.13|default;nuget|Dapper|2.1.66|default'
        Assert-Decisions @(
            @('dotnet add package Dapper --version 2.1.66', 'pass'), @('npm install vue@3.5.13', 'pass'),
            @("cd '$other' && dotnet add package Dapper --version 2.1.66", 'ask'), @('cd "$dir" && dotnet add package Dapper --version 2.1.66', 'ask'),
            @('popd; npm install vue@3.5.13', 'ask'), @("npm install vue@3.5.13 --prefix '$other'", 'ask'), @("pnpm --dir='$other' add vue@3.5.13", 'ask'),
            @("dotnet add '$other/src/App.csproj' package Dapper --version 2.1.66", 'ask'), @("dotnet package add Dapper --version 2.1.66 --project '$other'", 'ask'),
            @('dotnet add ./App.csproj package Dapper --version 2.1.66', 'pass'), @('dotnet add "$project" package Dapper --version 2.1.66', 'ask'),
            @("yarn --cwd '$other' add vue@3.5.13", 'ask'), @('npm --prefix "$dir" install vue@3.5.13', 'ask')) -Cwd $mine
        Remove-ApprovalList
    }

    Test-Case 'H35 沒有列出個別套件的整批更新或修復跳框（F-012、T017）' {
        Assert-Decisions @(
            @('dotnet workload repair', 'ask'), @('dotnet workload update', 'ask'), @('dotnet tool update --all', 'ask'), @('uv tool upgrade --all', 'ask'),
            @('uv tool uninstall --all', 'ask'), @('uv pip sync requirements.txt', 'ask'), @('uv self update', 'ask'), @('uv lock --upgrade', 'ask'),
            @('pipx upgrade-all', 'ask'), @('pipx upgrade black', 'ask'), @('pipx reinstall-all', 'ask'), @('pip install -U', 'ask'), @('pip-sync', 'ask'),
            @('choco upgrade all', 'ask'), @('choco upgrade', 'ask'), @('choco update all', 'ask'), @('cup all', 'ask'), @('choco uninstall all', 'ask'),
            @('scoop update *', 'ask'), @('scoop update -a', 'ask'), @('scoop import a.json', 'ask'), @('winget upgrade --all', 'ask'), @('winget repair Git.Git', 'ask'),
            @('winget configure -f a.yaml', 'ask'), @('npm dedupe', 'ask'), @('pnpm dedupe --check', 'pass'), @('yarn dedupe --check', 'pass'), @('npm prune --check', 'ask'), @('npm prune --dry-run=false', 'ask'), @('npm prune --dry-run', 'pass'), @('pnpm prune', 'ask'), @('pnpm self-update', 'ask'), @('yarn dedupe', 'ask'), @('npm update -g', 'ask'),
            @('Update-Module', 'ask', 'PowerShell'), @('Update-PSResource', 'ask', 'PowerShell'))
        Assert-Decisions @(
            @('uv lock', 'pass'), @('uv tool list', 'pass'), @('pipx list', 'pass'), @('scoop list', 'pass'), @('scoop update -h', 'pass'),
            @('winget upgrade', 'pass'), @('winget configure list', 'pass'), @('dotnet workload list', 'pass'))
    }

    Test-Case 'H36 套件管理器自身的說明與版本查詢不跳框（F-013）' {
        Assert-Decisions @(
            @('npm install --help', 'pass'), @('npm i -h', 'pass'), @('pnpm add --help', 'pass'), @('yarn add --version', 'pass'), @('npm create --help', 'pass'),
            @('dotnet add package --help', 'pass'), @('dotnet tool install -h', 'pass'), @('dotnet workload update -?', 'pass'), @('dotnet workload repair /?', 'pass'),
            @('pip install --help', 'pass'), @('python -m pip install -h', 'pass'), @('winget install --help', 'pass'), @('winget upgrade --all -?', 'pass'),
            @('choco install -?', 'pass'), @('choco upgrade all --help', 'pass'), @('scoop install /?', 'pass'), @('uv add --help', 'pass'), @('uv tool upgrade --help', 'pass'),
            @('pipx install --help', 'pass'), @('Install-Module -?', 'pass', 'PowerShell'), @('playwright install --help', 'pass'))
        Assert-Decisions @(
            @('winget install -h Git.Git', 'ask'), @('npx cowsay --help', 'ask'), @('pnpm dlx cowsay --version', 'ask'), @('npm exec cowsay --help', 'ask'),
            @('npm create vite --help', 'ask'), @('yarn cowsay --help', 'ask'), @('npm install lodash -- --help', 'ask'), @('pip install requests -- -h', 'ask'),
            @('dotnet tool install dotnet-ef --version 9.0.0', 'ask'), @('winget install --id Git.Git --version 2.0.0', 'ask'), @('choco install git --version 2.0.0', 'ask'))
    }

    Test-Case 'H37 來源網址只有協定與主機不分大小寫（F-014）' {
        Remove-ApprovalList
        $repo = New-TestRepository 'sources'
        Invoke-TestRegister $repo 'pip|demo|1.0.0|https://a.example.invalid/TeamA;nuget|Dapper|2.1.66|MyFeed'
        Assert-Decisions @(
            @('pip install demo==1.0.0 -i https://a.example.invalid/TeamA', 'pass'), @('pip install demo==1.0.0 -i HTTPS://A.Example.invalid/TeamA', 'pass'),
            @('pip install demo==1.0.0 -i https://a.example.invalid/teama', 'ask'), @('dotnet add package Dapper --version 2.1.66 --source myfeed', 'pass')) -Cwd $repo
        Remove-ApprovalList
    }

    Test-Case 'H38 移除 playwright 瀏覽器跳框，本機已安裝時也一樣（F-017）' {
        $repo = New-TestRepository 'playwright'
        Write-TestFile (Join-Path $repo 'node_modules\.bin\playwright.cmd') ''
        Assert-Decisions @(
            @('playwright uninstall', 'ask'), @('npx playwright uninstall', 'ask'), @('npx --no-install playwright uninstall --all', 'ask'),
            @('pnpm exec playwright uninstall', 'ask'), @('pnpm playwright uninstall', 'ask'), @('yarn playwright uninstall', 'ask'),
            @('dotnet playwright uninstall', 'ask'), @('python -m playwright uninstall', 'ask'), @('pwsh bin/Debug/net9.0/playwright.ps1 uninstall', 'ask'),
            @('npx playwright test', 'pass'), @('pnpm playwright test', 'pass'), @('npx playwright --version', 'pass'), @('npx playwright uninstall --help', 'pass')) -Cwd $repo
    }

    Test-Case 'H39 PackageManagement 的套件命令跳框（C-001）' {
        Remove-ApprovalList
        $repo = New-TestRepository 'package'
        Assert-Decisions @(
            @('Install-Package Newtonsoft.Json', 'ask', 'PowerShell'), @('Uninstall-Package Newtonsoft.Json', 'ask', 'PowerShell'),
            @('Update-Package', 'ask', 'PowerShell'), @('Update-Package -Id Newtonsoft.Json', 'ask', 'PowerShell')) -Cwd $repo
        Invoke-TestRegister $repo 'psgallery|Demo|1.0.0|default'
        Assert-Decisions @(
            @('Install-Package Demo -RequiredVersion 1.0.0', 'pass', 'PowerShell'),
            @('Install-Package Demo -RequiredVersion 1.0.0 -Source https://example.invalid', 'ask', 'PowerShell')) -Cwd $repo
        Remove-ApprovalList
    }

    Test-Case 'H40 帶帳號密碼或查詢字串的來源不能登記，確認框遮住（F-002）' {
        foreach ($source in @('https://someone:s3cret@example.invalid/simple', 'https://example.invalid/simple?token=s3cret')) {
            $denied = Invoke-Hook "pwsh -NoProfile -File $register -Items 'pip|demo|1.0.0|$source'" 'PowerShell'
            Assert-True ($denied.Decision -ceq 'deny' -and $denied.Reason.Contains('認證') -and -not $denied.Reason.Contains('s3cret')) "$($denied.Decision) $($denied.Reason)"
        }
        foreach ($command in @(
                'pip install demo==1.0.0 -i https://someone:s3cret@example.invalid/simple?key=s3cret',
                'dotnet restore --source https://someone:s3cret@example.invalid/v3',
                'npm install https://someone:s3cret@example.invalid/demo.tgz',
                'pip install demo==1.0.0 -i https://a.invalid/s -i https://someone:s3cret@example.invalid/s')) {
            $result = Invoke-Hook $command
            Assert-True ($result.Decision -ceq 'ask' -and $result.Reason.Contains('example.invalid') -and -not $result.Reason.Contains('s3cret')) "$($result.Decision) $($result.Reason)"
        }
    }

    Test-Case 'H43 密碼含引號或未編碼字元時同樣遮住並拒絕登記' {
        Remove-ApprovalList
        foreach ($source in @("https://user:a's3cret@example.invalid/simple", "https://a's3cret@example.invalid/simple", 'https://user:p@s3cret@example.invalid/simple', "https://example.invalid/simple?token=a's3cret")) {
            $denied = Invoke-Hook "pwsh -NoProfile -File $register -Items `"pip|demo|1.0.0|$source`"" 'PowerShell'
            Assert-True ($denied.Decision -ceq 'deny' -and $denied.Reason.Contains('認證') -and -not $denied.Reason.Contains('s3cret')) "$source $($denied.Decision) $($denied.Reason)"
            $output = @(& pwsh -NoProfile -File $register -Items "pip|demo|1.0.0|$source") -join "`n"
            Assert-True ($LASTEXITCODE -eq 1 -and $output.Contains('example.invalid') -and -not $output.Contains('s3cret')) "$source $LASTEXITCODE $output"
            $result = Invoke-Hook "pip install demo==1.0.0 -i `"$source`""
            Assert-True ($result.Decision -ceq 'ask' -and $result.Reason.Contains('example.invalid') -and -not $result.Reason.Contains('s3cret')) "$source $($result.Decision) $($result.Reason)"
        }
        $quoted = Invoke-Hook ('pip install demo==1.0.0 -i {0}https://user:a"s3cret@example.invalid/simple{0}' -f [char]39)
        Assert-True ($quoted.Decision -ceq 'ask' -and -not $quoted.Reason.Contains('s3cret')) $quoted.Reason
        $listPath = Join-Path $env:LOCALAPPDATA 'ai-agents\install-approvals.json'
        Assert-True (-not (Test-Path -LiteralPath $listPath)) '清單被寫入'
        foreach ($plain in @('https://example.invalid:4873/@scope/registry', 'https://example.invalid/@scope/registry', 'http://[::1]:4873/@scope/registry')) {
            $output = @(& pwsh -NoProfile -File $register -Items "npm|demo|1.0.0|$plain") -join "`n"
            Assert-True ($LASTEXITCODE -eq 0 -and $output.Contains($plain)) "$plain $LASTEXITCODE $output"
            Assert-Decisions @(, @("pwsh -NoProfile -File $register -Items 'npm|demo|1.0.0|$plain'", 'ask', 'PowerShell'))
            Assert-True (Invoke-Hook "pip install demo==1.0.0 -i $plain").Reason.Contains($plain) $plain
        }
        Remove-ApprovalList
        $query = (Invoke-Hook 'pip install demo==1.0.0 -i "https://example.invalid?x=s3cret@other.invalid"').Reason
        Assert-True ($query.Contains('https://example.invalid?…') -and -not $query.Contains('s3cret')) $query
        $joined = (Invoke-Hook 'pip install demo==1.0.0 -i https://mirror.invalid:8080 --extra-index-url https://user:s3cret@example.invalid/simple').Reason
        Assert-True ($joined.Contains('https://mirror.invalid:8080、https://example.invalid/simple') -and -not $joined.Contains('s3cret')) $joined
    }

    Test-Case 'H41 日常命令不跳框' {
        $repo = New-TestRepository 'daily'
        Assert-Decisions @(
            @('npm ci', 'pass'), @('npm run build', 'pass'), @('dotnet restore', 'pass'), @('dotnet build', 'pass'),
            @('git status', 'pass'), @('git reset --hard', 'pass'), @('rm -rf ./build', 'pass')) -Cwd $repo
    }
}
finally {
    foreach ($name in $savedEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name]) }
    if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Output ('TOTAL passed={0} failed={1}' -f $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
