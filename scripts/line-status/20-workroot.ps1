#Requires -Version 7.0
# 線狀態彙整的work-root 清單解析與 Git 狀態函式。只定義函式，不單獨執行；由 Get-LineStatus.ps1 依檔名排序 dot-source，
# 使用同一次載入的其他 line-status 函式，以及 Get-LineStatus.ps1 設定的 $script: 狀態。

function Get-DefaultWorkRootList {
    $mainRoot = Join-Path -Path $env:USERPROFILE -ChildPath '.ai-agents'
    if (-not (Test-Path -LiteralPath $mainRoot -PathType Container)) {
        $script:Warnings.Add(('預設 work-root 主 checkout 不存在：{0}' -f $mainRoot))
        return @()
    }

    $list = New-Object -TypeName System.Collections.Generic.List[string]
    $list.Add($mainRoot)
    try {
        $result = Invoke-Git -Root $mainRoot -Arguments @('worktree', 'list', '--porcelain')
        if ($result.ExitCode -ne 0) {
            throw ('git worktree list 失敗：{0}' -f $result.StdErr.Trim())
        }
        $currentPath = $null
        $isBare = $false
        $paths = New-Object -TypeName System.Collections.Generic.List[string]
        foreach ($line in ($result.StdOut -split '\r?\n')) {
            if ($line.StartsWith('worktree ')) {
                if ($null -ne $currentPath -and -not $isBare) { $paths.Add($currentPath) }
                $currentPath = $line.Substring(9).Replace('/', '\')
                $isBare = $false
            }
            elseif ($line -eq 'bare') {
                $isBare = $true
            }
        }
        if ($null -ne $currentPath -and -not $isBare) { $paths.Add($currentPath) }
        foreach ($path in $paths) {
            if ($list -notcontains $path) { $list.Add($path) }
        }
    }
    catch {
        $script:Warnings.Add(('無法取得預設 work-root 的 worktree 清單：{0}' -f $_.Exception.Message))
    }

    return $list.ToArray()
}

function Resolve-WorkRootList {
    param(
        [AllowEmptyCollection()]
        [string[]]$Patterns = @(),

        [AllowEmptyCollection()]
        [string[]]$LiteralPaths = @()
    )

    $resolved = New-Object -TypeName System.Collections.Generic.List[string]
    $add = {
        param($item)
        $fullName = $item.FullName.TrimEnd('\')
        if ($resolved -notcontains $fullName) {
            $resolved.Add($fullName)
        }
    }
    foreach ($literal in $LiteralPaths) {
        $items = @(Get-Item -LiteralPath $literal -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer })
        foreach ($item in $items) { & $add $item }
    }
    foreach ($pattern in $Patterns) {
        $items = @(Get-Item -Path $pattern -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer })
        foreach ($item in $items) { & $add $item }
    }

    return , $resolved.ToArray()
}

function Resolve-ForceRootList {
    param([string[]]$Paths)

    $list = New-Object -TypeName System.Collections.Generic.List[string]
    foreach ($path in $Paths) {
        $item = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
        if ($null -eq $item -or -not $item.PSIsContainer) { continue }
        $fullName = $item.FullName.TrimEnd('\')
        if ($list -notcontains $fullName) { $list.Add($fullName) }
    }
    return , $list.ToArray()
}

function Get-MainBranchName {
    param(
        [Parameter(Mandatory)]
        [string]$Root
    )

    $originHead = Invoke-Git -Root $Root -Arguments @('symbolic-ref', '--short', 'refs/remotes/origin/HEAD')
    if ($originHead.ExitCode -eq 0) {
        $name = $originHead.StdOut.Trim() -replace '^origin/', ''
        $local = Invoke-Git -Root $Root -Arguments @('rev-parse', '--verify', '-q', ('refs/heads/' + $name))
        if ($local.ExitCode -eq 0) {
            return $name
        }

        throw ('origin/HEAD 指向 {0}，但本機沒有該分支' -f $name)
    }

    foreach ($candidate in @('main', 'master')) {
        $local = Invoke-Git -Root $Root -Arguments @('rev-parse', '--verify', '-q', ('refs/heads/' + $candidate))
        if ($local.ExitCode -eq 0) {
            return $candidate
        }
    }

    throw '無法判定主分支（origin/HEAD、main、master 皆不存在）'
}

function Get-AheadBehind {
    param(
        [Parameter(Mandatory)]
        [string]$Root,

        [Parameter(Mandatory)]
        [string]$BaseRef
    )

    $counts = Invoke-Git -Root $Root -Arguments @('rev-list', '--left-right', '--count', ($BaseRef + '...HEAD'))
    if ($counts.ExitCode -ne 0) {
        throw ('rev-list {0}...HEAD 失敗：{1}' -f $BaseRef, $counts.StdErr.Trim())
    }
    $parts = $counts.StdOut.Trim() -split '\s+'

    return [pscustomobject]@{
        Behind = [int]$parts[0]
        Ahead  = [int]$parts[1]
    }
}

function Get-WorkRootGitStatus {
    param(
        [Parameter(Mandatory)]
        [string]$Root
    )

    $status = [ordered]@{
        Path             = $Root
        IsLinkedWorktree = $null
        Branch           = $null
        MainBranch       = $null
        DirtyCount       = $null
        MainAhead        = $null
        MainBehind       = $null
        Upstream         = $null
        UpstreamAhead    = $null
        UpstreamBehind   = $null
        Error            = $null
    }

    try {
        $inside = Invoke-Git -Root $Root -Arguments @('rev-parse', '--is-inside-work-tree')
        if ($inside.ExitCode -ne 0 -or $inside.StdOut.Trim() -ne 'true') {
            throw '不是 Git 工作樹'
        }

        $gitDir = Invoke-Git -Root $Root -Arguments @('rev-parse', '--git-dir')
        $commonDir = Invoke-Git -Root $Root -Arguments @('rev-parse', '--git-common-dir')
        if ($gitDir.ExitCode -ne 0 -or $commonDir.ExitCode -ne 0) { throw '無法取得 Git 目錄' }
        $gitPath = [IO.Path]::GetFullPath([IO.Path]::Combine($Root, $gitDir.StdOut.Trim()))
        $commonPath = [IO.Path]::GetFullPath([IO.Path]::Combine($Root, $commonDir.StdOut.Trim()))
        $status.IsLinkedWorktree = -not [string]::Equals($gitPath, $commonPath, [StringComparison]::OrdinalIgnoreCase)

        $branch = Invoke-Git -Root $Root -Arguments @('branch', '--show-current')
        $status.Branch = $branch.StdOut.Trim()
        if ([string]::IsNullOrEmpty($status.Branch)) {
            $status.Branch = '(detached)'
        }

        $porcelain = Invoke-Git -Root $Root -Arguments @('status', '--porcelain')
        if ($porcelain.ExitCode -ne 0) {
            throw ('git status 失敗：{0}' -f $porcelain.StdErr.Trim())
        }
        $status.DirtyCount = @($porcelain.StdOut -split "`n" | Where-Object { $_.Trim().Length -gt 0 }).Count

        $status.MainBranch = Get-MainBranchName -Root $Root
        $mainCounts = Get-AheadBehind -Root $Root -BaseRef ('refs/heads/' + $status.MainBranch)
        $status.MainAhead = $mainCounts.Ahead
        $status.MainBehind = $mainCounts.Behind

        $upstream = Invoke-Git -Root $Root -Arguments @('rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{upstream}')
        if ($upstream.ExitCode -eq 0) {
            $status.Upstream = $upstream.StdOut.Trim()
            $upstreamCounts = Get-AheadBehind -Root $Root -BaseRef '@{upstream}'
            $status.UpstreamAhead = $upstreamCounts.Ahead
            $status.UpstreamBehind = $upstreamCounts.Behind
        }
    }
    catch {
        $status.Error = $_.Exception.Message
    }

    return [pscustomobject]$status
}
