#Requires -Version 7.0
# 入口命令（wing-ai）的 update 與 install 子命令。
# 兩個函式都以 Write-Host 輸出給使用者看的訊息，並以最後一個管線輸出（[int]）回傳結束碼；不使用 exit，由分派器決定結束碼。
# -SetupCheck 與 -SetupRunner 是測試接縫（scriptblock），正式呼叫不帶：
#   -SetupCheck 以 repo 根目錄為引數，回傳 Invoke-EntrySetupCheck 形狀的物件（ExitCode、Result、Error、RawOutput）。
#   -SetupRunner 以 repo 根目錄與是否需要提權（bool）為引數，回傳 Invoke-EntryElevatedSetup 形狀的物件（Status、ExitCode、LogPath）。
# pull 會改寫 repo 內的檔案；pull 之後的 -Check 與 Setup 一律以子行程執行，讀取 pull 後的新版本，
# 目前行程已載入的 scripts\entry\*.ps1 函式維持 pull 前的版本。

function Get-EntryGitOutput {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$GitPath,
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string[]]$GitArgument
    )

    # 回傳 ExitCode 與去頭尾空白的 stdout；不顯示 stderr。
    $text = (& $GitPath -C $RepoRoot @GitArgument 2>$null | Out-String).Trim()
    return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $text }
}

function Test-EntryGitOperationInProgress {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$GitPath,
        [Parameter(Mandatory)][string]$RepoRoot
    )

    # 進行中的 rebase、merge 或 cherry-pick 留下的狀態路徑存在時回傳 true。
    foreach ($name in @('rebase-merge', 'rebase-apply', 'MERGE_HEAD', 'CHERRY_PICK_HEAD')) {
        $probe = Get-EntryGitOutput -GitPath $GitPath -RepoRoot $RepoRoot -GitArgument @('rev-parse', '--path-format=absolute', '--git-path', $name)
        if ($probe.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($probe.Output) -and (Test-Path -LiteralPath $probe.Output)) { return $true }
    }
    return $false
}

function Write-EntrySetupResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Check)

    # 印出 -Check 的結果並回傳結束碼：全部符合為 0，其餘為 1。
    if (-not [string]::IsNullOrEmpty([string]$Check.Error)) {
        Write-Host ('Setup -Check 無法完成：' + $Check.Error)
        if (-not [string]::IsNullOrWhiteSpace([string]$Check.RawOutput)) { Write-Host ([string]$Check.RawOutput) }
        return 1
    }
    if ($Check.Result.allOk -eq $true) {
        Write-Host 'Setup -Check 全部符合。'
        return 0
    }
    $issues = @(Get-EntrySetupIssue -Result $Check.Result)
    Write-Host ('Setup -Check 仍有 ' + $issues.Count + ' 項不符：')
    Format-EntrySetupIssue -Issue $issues
    return 1
}

function Invoke-EntrySetupAndRecheck {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][scriptblock]$SetupCheck,
        [Parameter(Mandatory)][scriptblock]$SetupRunner
    )

    # 執行 Setup（目前行程未提權時以 UAC 提權），更新目前行程的 PATH 後再檢查一次。回傳結束碼。
    $elevated = Test-EntryProcessElevated
    $run = & $SetupRunner $RepoRoot (-not $elevated)
    if ($run.Status -ceq 'declined') {
        Write-Host '未取得系統管理員權限，Setup 未執行。'
        return 1
    }
    if ($run.Status -ceq 'failed') {
        Write-Host 'Setup 未能執行，請確認系統管理員 pwsh 可以啟動後重試。'
        return 1
    }
    if ($run.ExitCode -ne 0) { Write-Warning ('Setup 結束碼為 ' + $run.ExitCode + '，仍會再執行一次 -Check 確認結果。') }
    Update-EntryProcessPath
    $after = & $SetupCheck $RepoRoot
    return (Write-EntrySetupResult -Check $after)
}

function Resolve-EntrySetupSeam {
    [CmdletBinding()]
    param(
        [AllowNull()][scriptblock]$SetupCheck,
        [AllowNull()][scriptblock]$SetupRunner
    )

    if ($null -eq $SetupCheck) {
        $SetupCheck = { param($root) Invoke-EntrySetupCheck -RepoRoot $root -PwshPath ([System.Environment]::ProcessPath) }
    }
    if ($null -eq $SetupRunner) {
        $SetupRunner = { param($root, $elevate) Invoke-EntryElevatedSetup -RepoRoot $root -PwshPath ([System.Environment]::ProcessPath) -Elevate:$elevate }
    }
    return [pscustomobject]@{ SetupCheck = $SetupCheck; SetupRunner = $SetupRunner }
}

function Test-EntryInstallLocation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$UserProfile,
        [Parameter(Mandatory)][string]$GitPath
    )

    # 第 1、2 步：入口必須在 <使用者目錄>\.ai-agents 的主 checkout。符合回傳空字串，否則回傳停止原因。
    if (-not (Test-EntryExpectedRoot -RepoRoot $RepoRoot -UserProfile $UserProfile)) { return '入口不在 ~\.ai-agents，請在 ~\.ai-agents 的主 checkout 執行。' }
    if (-not (Test-EntryMainCheckout -RepoRoot $RepoRoot -GitPath $GitPath)) { return '不是主 checkout（可能位於 git worktree），請在 ~\.ai-agents 的主 checkout 執行。' }
    return ''
}

function Invoke-EntryUpdate {
    [CmdletBinding()]
    param(
        [string]$RepoRoot = (Get-EntryRepoRoot),
        [string]$UserProfile = $env:USERPROFILE,
        [scriptblock]$SetupCheck,
        [scriptblock]$SetupRunner
    )

    $seam = Resolve-EntrySetupSeam -SetupCheck $SetupCheck -SetupRunner $SetupRunner
    $git = Get-EntryApplicationPath -Name 'git'
    if ([string]::IsNullOrWhiteSpace($git)) {
        Write-Host '找不到 git，無法更新。'
        return 1
    }

    # 1、2. 位置與主 checkout
    $locationProblem = Test-EntryInstallLocation -RepoRoot $RepoRoot -UserProfile $UserProfile -GitPath $git
    if ($locationProblem.Length -gt 0) {
        Write-Host $locationProblem
        return 1
    }

    # 3. 必須在 main
    $branch = Get-EntryGitOutput -GitPath $git -RepoRoot $RepoRoot -GitArgument @('symbolic-ref', '--quiet', '--short', 'HEAD')
    if ($branch.ExitCode -ne 0) {
        Write-Host '目前是 detached HEAD，更新只在 main 執行。請先切回 main。'
        return 1
    }
    if ($branch.Output -cne 'main') {
        Write-Host ('目前分支是 ' + $branch.Output + '，更新只在 main 執行。請先切回 main。')
        return 1
    }

    # 4. 進行中的 rebase、merge、cherry-pick
    if (Test-EntryGitOperationInProgress -GitPath $git -RepoRoot $RepoRoot) {
        Write-Host '已有進行中的 rebase、merge 或 cherry-pick，請先完成或中止後再更新。'
        return 1
    }

    # 5. 未 commit 的改動（含未追蹤檔；被 .gitignore 排除的 .local\ 不列入）
    $status = Get-EntryGitOutput -GitPath $git -RepoRoot $RepoRoot -GitArgument @('status', '--porcelain=v1', '--untracked-files=normal')
    if ($status.ExitCode -ne 0) {
        Write-Host '無法讀取 git status。'
        return 1
    }
    if (-not [string]::IsNullOrWhiteSpace($status.Output)) {
        $lines = @($status.Output -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        Write-Host ('有 ' + $lines.Count + ' 項未 commit 的改動，更新不會 pull。請先 commit 或還原：')
        foreach ($line in @($lines | Select-Object -First 20)) { Write-Host ('  ' + $line) }
        if ($lines.Count -gt 20) { Write-Host ('  …另有 ' + ($lines.Count - 20) + ' 項') }
        return 1
    }

    # 6. upstream
    $upstream = Get-EntryGitOutput -GitPath $git -RepoRoot $RepoRoot -GitArgument @('rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{u}')
    if ($upstream.ExitCode -ne 0) {
        Write-Host 'main 沒有設定 upstream，無法 pull。'
        return 1
    }

    # 7. pull --rebase。自身的 pull 不觸發 pull 後提醒。
    $savedSkip = $env:AI_AGENTS_SKIP_SETUP_REMINDER
    try {
        $env:AI_AGENTS_SKIP_SETUP_REMINDER = '1'
        & $git -C $RepoRoot pull --rebase | Out-Host
        $pullExit = $LASTEXITCODE
    }
    finally { $env:AI_AGENTS_SKIP_SETUP_REMINDER = $savedSkip }
    if ($pullExit -ne 0) {
        if (Test-EntryGitOperationInProgress -GitPath $git -RepoRoot $RepoRoot) {
            $conflict = Get-EntryGitOutput -GitPath $git -RepoRoot $RepoRoot -GitArgument @('diff', '--name-only', '--diff-filter=U')
            $conflictFiles = @($conflict.Output -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            $abort = Get-EntryGitOutput -GitPath $git -RepoRoot $RepoRoot -GitArgument @('rebase', '--abort')
            if ($abort.ExitCode -eq 0 -and -not (Test-EntryGitOperationInProgress -GitPath $git -RepoRoot $RepoRoot)) {
                Write-Host 'rebase 發生衝突，已自動中止並回到 pull 前的狀態。衝突檔案：'
                foreach ($file in $conflictFiles) { Write-Host ('  ' + $file) }
                Write-Host '請手動處理衝突後再執行更新。'
                return 1
            }
            Write-Host 'rebase 發生衝突，但自動中止失敗，目前的 git 狀態如下：'
            Get-EntryGitOutput -GitPath $git -RepoRoot $RepoRoot -GitArgument @('status') | ForEach-Object { Write-Host $_.Output }
            Write-Host ('請手動執行：git -C "' + $RepoRoot + '" rebase --abort')
            return 1
        }
        Write-Host 'git pull 失敗，原因見上方 git 輸出。'
        return 1
    }

    # 8 至 10. 檢查
    $check = & $seam.SetupCheck $RepoRoot
    if (-not [string]::IsNullOrEmpty([string]$check.Error)) { return (Write-EntrySetupResult -Check $check) }
    if ($check.Result.allOk -eq $true) {
        Write-Host 'Setup -Check 全部符合。'
        return 0
    }
    $issues = @(Get-EntrySetupIssue -Result $check.Result)
    if (@($issues | Where-Object { $_.Fixable }).Count -eq 0) {
        Write-Host ('Setup -Check 有 ' + $issues.Count + ' 項不符：')
        Format-EntrySetupIssue -Issue $issues
        Write-Host '沒有 Setup 可修正的項目，未執行 Setup。'
        return 1
    }

    # 11、12. 列出不符項目，執行 Setup 後再檢查一次
    Write-Host ('Setup -Check 有 ' + $issues.Count + ' 項不符：')
    Format-EntrySetupIssue -Issue $issues
    return (Invoke-EntrySetupAndRecheck -RepoRoot $RepoRoot -SetupCheck $seam.SetupCheck -SetupRunner $seam.SetupRunner)
}

function Invoke-EntryInstall {
    [CmdletBinding()]
    param(
        [string]$RepoRoot = (Get-EntryRepoRoot),
        [string]$UserProfile = $env:USERPROFILE,
        [scriptblock]$SetupCheck,
        [scriptblock]$SetupRunner
    )

    # 新機器的安裝：不 pull，不論 -Check 結果一律執行 Setup，最後印出需要手動完成的項目。
    $seam = Resolve-EntrySetupSeam -SetupCheck $SetupCheck -SetupRunner $SetupRunner
    $git = Get-EntryApplicationPath -Name 'git'
    if ([string]::IsNullOrWhiteSpace($git)) {
        Write-Host '找不到 git，無法安裝。'
        return 1
    }
    $locationProblem = Test-EntryInstallLocation -RepoRoot $RepoRoot -UserProfile $UserProfile -GitPath $git
    if ($locationProblem.Length -gt 0) {
        Write-Host $locationProblem
        return 1
    }

    $exitCode = Invoke-EntrySetupAndRecheck -RepoRoot $RepoRoot -SetupCheck $seam.SetupCheck -SetupRunner $seam.SetupRunner
    Write-Host ''
    Write-Host '以下項目需要手動完成：'
    Write-Host '  1. 執行 claude 並登入帳號。'
    Write-Host '  2. 需要 Codex 派工帳號與 Antigravity（agy）時，依 docs/dispatch-setup.md 設定。'
    Write-Host '  3. 開新的 pwsh 視窗後，即可在任意目錄使用 wing-ai。'
    return $exitCode
}
