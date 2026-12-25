#Requires -Version 7.0
<#
.SYNOPSIS
檢查、描述並執行推送。推送的內容固定為檢查時的 SHA 與物件 ID。

.DESCRIPTION
分三步使用。
1. -Check 核對待推送的分支、標籤與未解事項清單，通過時寫下通過紀錄並印出 planId。
2. -ConfirmPlan <planId> 由授權攔截先以 -Describe 取得確認框內容，使用者同意後才推送。
3. 推送前重新取得現況，內容與檢查時不同即停止。

結束碼 0 為通過或推送成功，1 為有缺項或內容變動，2 為執行失敗。

.PARAMETER Ref
要推送的分支或 refs/tags/<標籤>，以逗號分隔。

.PARAMETER DeleteBranch
要刪除的遠端分支，以逗號分隔，不與 -Ref 併用。

.PARAMETER Line
本次涵蓋的線，以逗號分隔。

.PARAMETER ExcludeLine
與本次無關、不檢查未解事項的線，以逗號分隔。

.PARAMETER Describe
只供授權攔截呼叫，輸出單一 ASCII JSON。
#>
[CmdletBinding()]
param(
    [switch]$Check,
    [string]$Ref = '',
    [string]$Remote = 'origin',
    [string]$Line = '',
    [string]$ExcludeLine = '',
    [string]$WorkRoot = '',
    [switch]$AllowRewrite,
    [string]$Backup = '',
    [string]$Reason = '',
    [string]$DeleteBranch = '',
    [string]$ConfirmPlan = '',
    [switch]$Describe
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$script:StandardEntry = '~/.ai-agents/scripts/Invoke-GatedPush.ps1'
$script:OpenItemsGuide = '~/.ai-agents/skills/git-workflow/references/open-items-before-push.md'
$script:RemoteTimeoutMs = 40000
$script:CommitDisplayLimit = 30
$script:DescribedLifetimeHours = 2

function Split-List {
    param([string]$Value)
    return @($Value -split ',' | ForEach-Object { $_.Trim().Trim([char[]]@("'", '"')) } | Where-Object { $_ -ne '' })
}

function Hide-UrlCredential {
    param([string]$Text)
    # 密碼可能含引號與未編碼的 @，遮到下一個 /、? 或 # 之前的最後一個 @。
    $hidden = [regex]::Replace($Text, '(?<=[A-Za-z][A-Za-z0-9+.-]*://)[^/\s?#]*@', '')
    return [regex]::Replace($hidden, '(?<=[A-Za-z][A-Za-z0-9+.-]*://[^\s?#]*)\?[^\s#、，]*', '?…')
}

function Invoke-Git {
    param(
        [Parameter(Mandatory)][string]$Repository,
        [Parameter(Mandatory)][string[]]$Arguments,
        [int]$TimeoutMs = 0,
        [string]$InputText = ''
    )

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = 'git'
    $startInfo.WorkingDirectory = $Repository
    foreach ($item in @('-c', 'core.quotepath=off', '-c', 'i18n.logOutputEncoding=utf-8') + $Arguments) {
        [void]$startInfo.ArgumentList.Add($item)
    }
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardInputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
    $startInfo.StandardOutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
    $startInfo.StandardErrorEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
    $startInfo.Environment['GIT_TERMINAL_PROMPT'] = '0'
    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        $errorTask = $process.StandardError.ReadToEndAsync()
        if ($InputText -ne '') { $process.StandardInput.Write($InputText) }
        $process.StandardInput.Close()
        if ($TimeoutMs -gt 0 -and -not $process.WaitForExit($TimeoutMs)) {
            try { $process.Kill($true) } catch { $null = $_ }
            return [pscustomobject]@{ ExitCode = -1; Lines = @(); Error = "git $($Arguments[0]) 超過 $([int]($TimeoutMs / 1000)) 秒沒有回應" }
        }
        $process.WaitForExit()
        $output = $outputTask.GetAwaiter().GetResult()
        $errorText = Hide-UrlCredential $errorTask.GetAwaiter().GetResult().Trim()
        $lines = @($output -split '\r?\n' | Where-Object { $_ -ne '' })
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Lines = $lines; Error = $errorText }
    }
    finally { $process.Dispose() }
}

function Get-GitLine {
    param([string]$Repository, [string[]]$Arguments)
    $result = Invoke-Git -Repository $Repository -Arguments $Arguments
    if ($result.ExitCode -ne 0 -or $result.Lines.Count -eq 0) { return '' }
    return $result.Lines[0]
}

function Assert-GitLines {
    param([string]$Repository, [string[]]$Arguments)
    $result = Invoke-Git -Repository $Repository -Arguments $Arguments
    if ($result.ExitCode -ne 0) { throw "git $($Arguments -join ' ') 失敗：$($result.Error)" }
    return , @($result.Lines)
}

function Test-GitAncestor {
    param([string]$Repository, [string]$Ancestor, [string]$Descendant)
    return (Invoke-Git -Repository $Repository -Arguments @('merge-base', '--is-ancestor', $Ancestor, $Descendant)).ExitCode -eq 0
}

function Get-RemoteState {
    param([string]$Repository, [string]$RemoteName)

    # -Remote 可能直接給含憑證的網址，訊息只印遮蔽後的值。
    $shownName = Hide-UrlCredential $RemoteName
    if ($RemoteName.StartsWith('-')) { return [pscustomobject]@{ Error = "遠端名稱不合法：$shownName"; Url = ''; Refs = @{} } }
    $pushUrls = Invoke-Git -Repository $Repository -Arguments @('remote', 'get-url', '--push', '--all', $RemoteName)
    if ($pushUrls.ExitCode -ne 0 -or $pushUrls.Lines.Count -eq 0) {
        return [pscustomobject]@{ Error = "沒有遠端 $shownName"; Url = ''; Refs = @{} }
    }
    if ($pushUrls.Lines.Count -gt 1) {
        return [pscustomobject]@{ Error = "遠端 $shownName 設定了多個推送位址，無法核對"; Url = ''; Refs = @{} }
    }
    $pushUrl = $pushUrls.Lines[0]
    $target = $RemoteName
    # 推送位址與讀取位址不同時，核對必須讀推送的那一邊。
    $isPushSeparate = (Get-GitLine -Repository $Repository -Arguments @('remote', 'get-url', $RemoteName)) -cne $pushUrl
    if ($isPushSeparate) { $target = $pushUrl }
    $listed = Invoke-Git -Repository $Repository -Arguments @('ls-remote', '--refs', $target) -TimeoutMs $script:RemoteTimeoutMs
    if ($listed.ExitCode -ne 0) {
        return [pscustomobject]@{ Error = "讀不到遠端 $shownName 的現況：$($listed.Error)"; Url = (Hide-UrlCredential $pushUrl); Refs = @{} }
    }
    $refs = New-Object System.Collections.Hashtable ([StringComparer]::Ordinal)
    foreach ($item in $listed.Lines) {
        $parts = $item -split '\t', 2
        if ($parts.Count -eq 2) { $refs[$parts[1]] = $parts[0] }
    }
    return [pscustomobject]@{ Error = ''; Url = (Hide-UrlCredential $pushUrl); Refs = $refs; IsPushSeparate = $isPushSeparate }
}

function Get-SessionRoot {
    param([string]$Repository, [string]$ExtraRoot)

    $roots = New-Object System.Collections.Generic.List[string]
    $roots.Add($Repository)
    foreach ($item in (Invoke-Git -Repository $Repository -Arguments @('worktree', 'list', '--porcelain')).Lines) {
        if ($item.StartsWith('worktree ')) { $roots.Add($item.Substring(9)) }
    }
    $superProject = Get-GitLine -Repository $Repository -Arguments @('rev-parse', '--show-superproject-working-tree')
    if ($superProject -ne '') { $roots.Add($superProject) }
    if ($ExtraRoot -ne '') { $roots.Add($ExtraRoot) }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $result = New-Object System.Collections.Generic.List[string]
    foreach ($item in $roots) {
        $full = [IO.Path]::GetFullPath($item).TrimEnd('\', '/')
        if ($seen.Add($full)) { $result.Add($full) }
    }
    return , $result.ToArray()
}

function Find-OpenItemFile {
    param([string[]]$Roots)

    $found = New-Object System.Collections.Hashtable ([StringComparer]::OrdinalIgnoreCase)
    foreach ($root in $Roots) {
        $reportRoot = Join-Path $root '.local/ai-sessions/report'
        if (-not (Test-Path -LiteralPath $reportRoot -PathType Container)) { continue }
        foreach ($directory in Get-ChildItem -LiteralPath $reportRoot -Directory -Force) {
            $path = Join-Path $directory.FullName 'open-items.md'
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
            $file = Get-Item -LiteralPath $path -Force
            if (-not $found.ContainsKey($directory.Name) -or $file.LastWriteTimeUtc -gt $found[$directory.Name].LastWriteTimeUtc) {
                $found[$directory.Name] = $file
            }
        }
    }
    return $found
}

function Test-LineExists {
    param([string[]]$Roots, [string]$Slug)
    foreach ($root in $Roots) {
        foreach ($area in @('handoff', 'report')) {
            if (Test-Path -LiteralPath (Join-Path $root ".local/ai-sessions/$area/$Slug") -PathType Container) { return $true }
        }
    }
    return $false
}

function Read-OpenItems {
    param([string]$Path)

    $text = [IO.File]::ReadAllText($Path)
    $entries = New-Object System.Collections.Generic.List[object]
    $current = $null
    $number = 0
    foreach ($row in ($text -split '\r?\n')) {
        $number++
        if ($row -match '^#{1,3}\s') {
            $current = $null
            if ($row -match '^###\s+(O-\d+)\s*(.*)$') {
                $current = [pscustomobject]@{
                    Id = $Matches[1]; Title = $Matches[2].Trim(); LineNumber = $number
                    Statuses = (New-Object System.Collections.Generic.List[string]); Source = ''; Disposition = ''
                }
                $entries.Add($current)
            }
            continue
        }
        if ($null -eq $current) { continue }
        if ($row -match '^-\s*狀態[：:]\s*(.*)$') { $current.Statuses.Add($Matches[1].Trim()) }
        elseif ($row -match '^-\s*來源[：:]\s*(.*)$') { $current.Source = $Matches[1].Trim() }
        elseif ($row -match '^-\s*處置[：:]\s*(.*)$') { $current.Disposition = $Matches[1].Trim() }
    }
    return [pscustomobject]@{ IsBlank = [string]::IsNullOrWhiteSpace($text); Entries = $entries.ToArray() }
}

function Get-OpenItemReport {
    param([string]$Repository, [string[]]$Lines, [string[]]$Excluded, [string]$ExtraRoot)

    $gaps = New-Object System.Collections.Generic.List[string]
    $files = New-Object System.Collections.Generic.List[object]
    $listed = New-Object System.Collections.Generic.List[string]
    $coordination = New-Object System.Collections.Generic.List[string]
    $roots = Get-SessionRoot -Repository $Repository -ExtraRoot $ExtraRoot
    $found = Find-OpenItemFile -Roots $roots

    foreach ($slug in $Lines) {
        if ($Excluded -contains $slug) { $gaps.Add("$slug 同時列在 -Line 與 -ExcludeLine，只能擇一") }
        if (-not $found.ContainsKey($slug) -and -not (Test-LineExists -Roots $roots -Slug $slug)) {
            $gaps.Add("-Line 指定的線找不到：$slug")
        }
    }

    foreach ($slug in @($found.Keys | Sort-Object)) {
        if ($Excluded -contains $slug) { continue }
        $path = $found[$slug].FullName
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        $files.Add([pscustomobject]@{ slug = $slug; path = $path; hash = $hash })
        $parsed = Read-OpenItems -Path $path
        if (-not $parsed.IsBlank -and $parsed.Entries.Count -eq 0) {
            $gaps.Add("$slug 的未解事項清單有內容但讀不出任何條目：${path}:1")
        }
        $isCovered = $Lines -contains $slug
        foreach ($entry in $parsed.Entries) {
            $place = "${path}:$($entry.LineNumber)"
            $name = "$slug $($entry.Id) $($entry.Title)"
            if ($entry.Statuses.Count -ne 1) {
                $gaps.Add("$name 的狀態行有 $($entry.Statuses.Count) 行，應恰好一行：$place")
                continue
            }
            $status = $entry.Statuses[0]
            if ($status -notmatch '^(未處理|已處理|使用者已接受|協調者判定)\s*(（.*）)?$') {
                $gaps.Add("$name 的狀態無法辨認（$status）：$place")
                continue
            }
            $value = $Matches[1]
            if ($value -ceq '未處理') {
                $gaps.Add("$name 尚未處理：$place")
                continue
            }
            $isFromCoordinator = $entry.Source.StartsWith('協調 Session 指示')
            if ($isFromCoordinator -and ($isCovered -or $Lines.Count -eq 0)) {
                $note = if ($entry.Disposition -match '「[^」]+」') { '' } else { '（沒有使用者原話）' }
                $coordination.Add("$name：$($entry.Disposition)$note")
            }
            elseif ($isCovered -and $value -cin @('使用者已接受', '協調者判定')) {
                $listed.Add("$name（$value）：$($entry.Disposition)")
            }
        }
    }

    return [pscustomobject]@{
        Gaps = $gaps.ToArray()
        Files = $files.ToArray()
        Listed = $listed.ToArray()
        Coordination = $coordination.ToArray()
        HasAnyList = $found.Count -gt 0
    }
}

function Resolve-LocalRef {
    param([string]$Repository, [string]$Name)

    $candidates = if ($Name.StartsWith('refs/')) { @($Name) } else { @("refs/heads/$Name", "refs/tags/$Name") }
    $matched = @()
    foreach ($candidate in $candidates) {
        if ($candidate -notmatch '^refs/(heads|tags)/') { continue }
        if ((Invoke-Git -Repository $Repository -Arguments @('check-ref-format', $candidate)).ExitCode -ne 0) { continue }
        $objectId = Get-GitLine -Repository $Repository -Arguments @('rev-parse', '--verify', '--quiet', $candidate)
        if ($objectId -ne '') { $matched += [pscustomobject]@{ Name = $candidate; Sha = $objectId } }
    }
    return , $matched
}

function Get-ShortName {
    param([string]$FullName)
    return $FullName -replace '^refs/(heads|tags)/', ''
}

function Get-CommitList {
    param([string]$Repository, [string[]]$Range)
    return , (Assert-GitLines -Repository $Repository -Arguments (@('log', '--format=%h %s') + $Range + @('--')))
}

# 遠端沒有的 commit。排除的是遠端這次回傳的物件，本機的遠端追蹤分支可能已經過期。
function Get-NewCommitList {
    param([string]$Repository, [string]$Sha, $RemoteRefs)
    # 遠端的參照可能很多，經標準輸入傳入；本機沒有的物件略過。
    $excluded = (@($RemoteRefs.Values) | Sort-Object -Unique | ForEach-Object { "^$_" }) -join "`n"
    $listed = Invoke-Git -Repository $Repository -Arguments @('log', '--format=%h %s', '--ignore-missing', $Sha, '--stdin', '--') -InputText "$excluded`n"
    if ($listed.ExitCode -ne 0) { throw "git log 失敗：$($listed.Error)" }
    return , @($listed.Lines)
}

function Get-PushSnapshot {
    param([string]$Repository, $Parameters)

    $gaps = New-Object System.Collections.Generic.List[string]
    $refs = New-Object System.Collections.Generic.List[object]
    $names = @($Parameters.refs)
    if ($names.Count -eq 0) { $gaps.Add('沒有指定要推送的分支或標籤（-Ref 為空）') }

    $resolved = New-Object System.Collections.Generic.List[object]
    foreach ($name in $names) {
        $matched = Resolve-LocalRef -Repository $Repository -Name $name
        if ($matched.Count -eq 0) { $gaps.Add("找不到分支或標籤：$name") }
        elseif ($matched.Count -gt 1) { $gaps.Add("$name 同時是分支與標籤，請寫完整名稱（refs/heads/$name 或 refs/tags/$name）") }
        elseif (@($resolved | Where-Object { $_.Name -ceq $matched[0].Name }).Count -eq 0) { $resolved.Add($matched[0]) }
    }

    $backupSha = ''
    if ($Parameters.allowRewrite) {
        if ($Parameters.backup -eq '') { $gaps.Add('-AllowRewrite 需要 -Backup <分支或 SHA>') }
        else {
            if (-not $Parameters.backup.StartsWith('-')) {
                $backupSha = Get-GitLine -Repository $Repository -Arguments @('rev-parse', '--verify', '--quiet', "$($Parameters.backup)^{object}")
            }
            if ($backupSha -eq '') { $gaps.Add("-Backup 找不到對應的物件：$($Parameters.backup)") }
        }
        if ($Parameters.reason -eq '') { $gaps.Add('-AllowRewrite 需要 -Reason <一句話>') }
    }

    $state = Get-RemoteState -Repository $Repository -RemoteName $Parameters.remote
    if ($state.Error -ne '') { $gaps.Add($state.Error) }

    $changes = 0
    $rewrites = 0
    $tags = New-Object System.Collections.Generic.List[object]
    if ($state.Error -eq '') {
        foreach ($item in $resolved) {
            $isTag = $item.Name.StartsWith('refs/tags/')
            $remoteSha = if ($state.Refs.ContainsKey($item.Name)) { [string]$state.Refs[$item.Name] } else { '' }
            $action = '新增'
            $commits = @()
            $removed = @()
            $shortName = Get-ShortName $item.Name
            if ($remoteSha -ne '') {
                if ($remoteSha -ceq $item.Sha) { $action = '不變' }
                elseif ((Invoke-Git -Repository $Repository -Arguments @('cat-file', '-e', $remoteSha)).ExitCode -ne 0) {
                    $gaps.Add("遠端的 $shortName 在本機沒有對應物件（$remoteSha），請先 git fetch $(Hide-UrlCredential $Parameters.remote)")
                    continue
                }
                elseif (-not $isTag -and (Test-GitAncestor -Repository $Repository -Ancestor $remoteSha -Descendant $item.Sha)) { $action = '更新' }
                else {
                    $action = '改寫'
                    $rewrites++
                    if (-not $Parameters.allowRewrite) {
                        $what = if ($isTag) { "遠端已有不同內容的標籤 $shortName" } else { "$shortName 不是 fast-forward，會覆蓋遠端的 commit" }
                        $gaps.Add("$what；確定要改寫時加上 -AllowRewrite -Backup <分支或 SHA> -Reason <一句話>")
                    }
                }
            }
            if ($action -ne '不變') {
                $changes++
                if (-not $isTag) {
                    $commits = switch ($action) {
                        '新增' { Get-NewCommitList -Repository $Repository -Sha $item.Sha -RemoteRefs $state.Refs }
                        default { Get-CommitList -Repository $Repository -Range @("$remoteSha..$($item.Sha)") }
                    }
                    if ($action -ceq '改寫') { $removed = Get-CommitList -Repository $Repository -Range @("$($item.Sha)..$remoteSha") }
                }
            }
            $record = [pscustomobject]@{ name = $item.Name; localSha = $item.Sha; remoteSha = $remoteSha; action = $action; commits = @($commits); removed = @($removed); target = '' }
            $refs.Add($record)
            if ($isTag -and $action -ne '不變') { $tags.Add($record) }
        }
        # 標籤指向的 commit，以及只會隨標籤發佈的 commit；分支已列出的不重複。
        foreach ($record in $tags) {
            $pointed = Get-GitLine -Repository $Repository -Arguments @('rev-parse', '--verify', '--quiet', "$($record.localSha)^{commit}")
            if ($pointed -eq '') { continue }
            $record.target = (Get-CommitList -Repository $Repository -Range @('-1', $pointed))[0]
            $listed = @($refs | ForEach-Object { $_.commits })
            $record.commits = @((Get-NewCommitList -Repository $Repository -Sha $pointed -RemoteRefs $state.Refs) | Where-Object { $listed -cnotcontains $_ })
        }
        if ($resolved.Count -gt 0 -and $gaps.Count -eq 0) {
            if ($changes -eq 0) { $gaps.Add('沒有東西要推') }
            elseif ($Parameters.allowRewrite -and $rewrites -eq 0) { $gaps.Add('沒有需要改寫的分支或標籤，請拿掉 -AllowRewrite') }
        }
    }

    $items = Get-OpenItemReport -Repository $Repository -Lines @($Parameters.lines) -Excluded @($Parameters.excluded) -ExtraRoot $Parameters.workRoot
    foreach ($gap in $items.Gaps) { $gaps.Add($gap) }

    return [pscustomobject]@{
        Gaps = $gaps.ToArray()
        Url = $state.Url
        Refs = $refs.ToArray()
        BackupSha = $backupSha
        Items = $items
        Conditions = @()
        IsFree = $false
    }
}

function Get-MainBranch {
    param([string]$Repository, [string]$RemoteName)
    $head = Get-GitLine -Repository $Repository -Arguments @('symbolic-ref', '--quiet', '--short', "refs/remotes/$RemoteName/HEAD")
    if ($head -ne '') { return $head.Substring($RemoteName.Length + 1) }
    foreach ($name in @('main', 'master')) {
        if ((Get-GitLine -Repository $Repository -Arguments @('rev-parse', '--verify', '--quiet', "refs/heads/$name")) -ne '') { return $name }
    }
    return ''
}

function Get-WorkflowMode {
    param([string]$Repository)

    # AI-PROFILE 只讀主工作樹根目錄那一份。
    $listed = (Invoke-Git -Repository $Repository -Arguments @('worktree', 'list', '--porcelain')).Lines
    $root = $Repository
    if ($listed.Count -gt 0 -and $listed[0].StartsWith('worktree ')) {
        $candidate = $listed[0].Substring(9)
        if (-not ($listed.Count -gt 1 -and $listed[1] -ceq 'bare') -and (Test-Path -LiteralPath (Join-Path $candidate '.git'))) { $root = $candidate }
    }
    $path = Join-Path $root 'AGENTS.local.md'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return '' }
    $block = [regex]::Match([IO.File]::ReadAllText($path), '(?ms)^<!-- AI-PROFILE:BEGIN -->\s*$(.*?)^<!-- AI-PROFILE:END -->\s*$')
    if (-not $block.Success) { return '' }
    $mode = [regex]::Match($block.Groups[1].Value, '(?m)^git-workflow:\s*(\S+)\s*$')
    if (-not $mode.Success) { return '' }
    return $mode.Groups[1].Value
}

function Test-VersionTag {
    param([string]$Repository, [string]$BranchName)
    $version = $BranchName -replace '^(release|hotfix)/', ''
    foreach ($candidate in @($version, "v$version")) {
        if ((Get-GitLine -Repository $Repository -Arguments @('rev-parse', '--verify', '--quiet', "refs/tags/$candidate")) -ne '') { return $true }
    }
    return $false
}

function Test-TemporaryNote {
    param([string[]]$Roots, [string]$BranchName, [string]$Sha)

    $pattern = '(?<![A-Za-z0-9._/-])' + [regex]::Escape($BranchName) + '(?![A-Za-z0-9_/-]|\.[A-Za-z0-9])'
    foreach ($root in $Roots) {
        foreach ($area in @('handoff', 'report')) {
            $directory = Join-Path $root ".local/ai-sessions/$area"
            if (-not (Test-Path -LiteralPath $directory -PathType Container)) { continue }
            foreach ($file in Get-ChildItem -LiteralPath $directory -Recurse -File -Force -Filter '*.md') {
                $text = [IO.File]::ReadAllText($file.FullName)
                if ($text.Contains($Sha) -and [regex]::IsMatch($text, $pattern)) { return $true }
            }
        }
    }
    return $false
}

function Get-DeleteSnapshot {
    param([string]$Repository, $Parameters)

    $gaps = New-Object System.Collections.Generic.List[string]
    $refs = New-Object System.Collections.Generic.List[object]
    $conditions = New-Object System.Collections.Generic.List[string]
    $isFree = $true
    $remoteName = [string]$Parameters.remote
    $url = ''

    if (@($Parameters.deleteBranches).Count -eq 0) { $gaps.Add('沒有指定要刪除的分支') }

    $state = Get-RemoteState -Repository $Repository -RemoteName $remoteName
    if ($state.Error -ne '') { $gaps.Add($state.Error) }
    else {
        $url = $state.Url
        $fetched = Invoke-Git -Repository $Repository -Arguments @('fetch', '--prune', '--no-prune-tags', $remoteName) -TimeoutMs $script:RemoteTimeoutMs
        if ($fetched.ExitCode -ne 0) { $gaps.Add("git fetch $remoteName 失敗：$($fetched.Error)") }
    }

    if ($gaps.Count -eq 0) {
        $mode = Get-WorkflowMode -Repository $Repository
        $main = Get-MainBranch -Repository $Repository -RemoteName $remoteName
        $default = Get-GitLine -Repository $Repository -Arguments @('symbolic-ref', '--quiet', '--short', "refs/remotes/$remoteName/HEAD")
        $default = if ($default -ne '') { $default.Substring($remoteName.Length + 1) } else { $main }
        $roots = Get-SessionRoot -Repository $Repository -ExtraRoot $Parameters.workRoot

        foreach ($entry in @($Parameters.deleteBranches)) {
            $name = $entry -replace '^refs/heads/', ''
            $full = "refs/heads/$name"
            if (-not $state.Refs.ContainsKey($full)) {
                $gaps.Add("遠端沒有分支 $name")
                continue
            }
            $sha = [string]$state.Refs[$full]
            $refs.Add([pscustomobject]@{ name = $full; localSha = ''; remoteSha = $sha; action = '刪除'; commits = @(); removed = @() })

            $blockers = New-Object System.Collections.Generic.List[string]
            if ($mode -cnotin @('trunk', 'release-flow')) { $blockers.Add('專案沒有宣告 git-workflow 為 trunk 或 release-flow') }
            if ($main -eq '') { $blockers.Add('無法判定主分支') }
            # 主分支與合併狀態取自讀取端，推送端是另一處時不能據以免確認。
            if ($state.IsPushSeparate) { $blockers.Add('推送位址與讀取位址不同，無法判定推送端的分支是否已合併') }
            if ($name -ceq $main -or $name -ceq $default) { $blockers.Add('這是主分支或遠端預設分支') }
            if ($name -cmatch '^(release|hotfix)/' -and -not (Test-VersionTag -Repository $Repository -BranchName $name)) {
                $blockers.Add('找不到對應的版號標籤')
            }

            if ($blockers.Count -eq 0) {
                $mergedRef = "refs/remotes/$remoteName/$main"
                $isMerged = $name -cmatch '^(feature|fix|refactor|hotfix|release)/' -and
                    (Get-GitLine -Repository $Repository -Arguments @('rev-parse', '--verify', '--quiet', $mergedRef)) -ne '' -and
                    (Test-GitAncestor -Repository $Repository -Ancestor $sha -Descendant $mergedRef)
                $isTemporary = $false
                if (-not $isMerged -and (Test-TemporaryNote -Roots $roots -BranchName $name -Sha $sha)) {
                    $contained = Invoke-Git -Repository $Repository -Arguments @('for-each-ref', "--contains=$sha", 'refs/heads', 'refs/tags')
                    $isTemporary = $contained.ExitCode -eq 0 -and $contained.Lines.Count -gt 0
                }
                if (-not $isMerged -and -not $isTemporary) {
                    $blockers.Add("沒有合併到 $remoteName/$main 的工作分支，也沒有記下名稱與 SHA 的臨時分支紀錄（或本機沒有分支、標籤保有這個版本）")
                }
            }

            if ($blockers.Count -gt 0) {
                $isFree = $false
                $conditions.Add("${name}：$($blockers -join '；')")
            }
        }
    }

    return [pscustomobject]@{
        Gaps = $gaps.ToArray()
        Url = $url
        Refs = $refs.ToArray()
        BackupSha = ''
        Items = $null
        Conditions = $conditions.ToArray()
        IsFree = $isFree
    }
}

function Get-Snapshot {
    param([string]$Repository, $Parameters)
    if ($Parameters.mode -ceq 'delete') { return Get-DeleteSnapshot -Repository $Repository -Parameters $Parameters }
    return Get-PushSnapshot -Repository $Repository -Parameters $Parameters
}

function Get-PlanId {
    param([string]$Repository, $Parameters, $Snapshot)

    $rows = New-Object System.Collections.Generic.List[string]
    $rows.Add("repo=$Repository")
    $rows.Add("mode=$($Parameters.mode)")
    $rows.Add("remote=$($Parameters.remote)")
    $rows.Add("url=$($Snapshot.Url)")
    foreach ($item in $Snapshot.Refs) {
        $rows.Add("ref=$($item.name)|$($item.localSha)|$($item.remoteSha)|$($item.action)")
        foreach ($commit in @($item.commits)) { $rows.Add("commit=$commit") }
        foreach ($commit in @($item.removed)) { $rows.Add("removed=$commit") }
    }
    if ($null -ne $Snapshot.Items) {
        foreach ($file in $Snapshot.Items.Files) { $rows.Add("items=$($file.path)|$($file.hash)") }
    }
    foreach ($slug in @($Parameters.lines)) { $rows.Add("line=$slug") }
    foreach ($slug in @($Parameters.excluded)) { $rows.Add("excluded=$slug") }
    if ($Parameters.allowRewrite) { $rows.Add("rewrite=$($Snapshot.BackupSha)|$($Parameters.backup)|$($Parameters.reason)") }
    foreach ($condition in $Snapshot.Conditions) { $rows.Add("condition=$condition") }
    $rows.Add("free=$($Snapshot.IsFree)")
    $bytes = [Text.Encoding]::UTF8.GetBytes(($rows -join "`n"))
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant().Substring(0, 12)
}

function Get-PlanDirectory {
    if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) { throw '沒有設定 LOCALAPPDATA，無法存放通過紀錄。' }
    return Join-Path $env:LOCALAPPDATA 'ai-agents/push-plans'
}

function Save-Plan {
    param($Plan)
    $directory = Get-PlanDirectory
    [void](New-Item -ItemType Directory -Path $directory -Force)
    $path = Join-Path $directory "$($Plan.planId).json"
    $temporary = "$path.$PID.tmp"
    [IO.File]::WriteAllText($temporary, ($Plan | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
    [IO.File]::Move($temporary, $path, $true)
}

function Read-Plan {
    param([string]$PlanId)
    if ($PlanId -cnotmatch '^[0-9a-f]{12}$') { return $null }
    $path = Join-Path (Get-PlanDirectory) "$PlanId.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        $plan = [IO.File]::ReadAllText($path) | ConvertFrom-Json
        if ($plan.planId -cne $PlanId -or -not (Test-Path -LiteralPath $plan.repo -PathType Container)) { return $null }
        $null = $plan.parameters.mode, $plan.parameters.remote, $plan.refs, $plan.describedAt
        return $plan
    }
    catch { return $null }
}

function Remove-StalePlan {
    $directory = Get-PlanDirectory
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { return }
    $limit = [DateTime]::UtcNow.AddDays(-7)
    Get-ChildItem -LiteralPath $directory -File | Where-Object { $_.LastWriteTimeUtc -lt $limit } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
}

function Get-RefLabel {
    param($Item)
    $kind = if ($Item.name.StartsWith('refs/tags/')) { '標籤' } else { '分支' }
    $name = Get-ShortName $Item.name
    switch ($Item.action) {
        '新增' { return "$kind $name：新增於 $($Item.localSha)" }
        '更新' { return "$kind $name：$($Item.remoteSha) 更新為 $($Item.localSha)" }
        '改寫' { return "$kind $name：改寫，$($Item.remoteSha) 換成 $($Item.localSha)" }
        '刪除' { return "$kind $name：刪除（目前在 $($Item.remoteSha)）" }
        default { return "$kind $name：沒有變動（$($Item.localSha)）" }
    }
}

function Add-CommitRows {
    param([System.Collections.Generic.List[string]]$Rows, [string]$Heading, [string[]]$Commits, [int]$Limit)
    if ($Commits.Count -eq 0) { return }
    $Rows.Add("$Heading（$($Commits.Count) 筆）：")
    $shown = @(if ($Limit -gt 0) { $Commits | Select-Object -First $Limit } else { $Commits })
    foreach ($commit in $shown) { $Rows.Add("  $commit") }
    if ($Commits.Count -gt $shown.Count) { $Rows.Add("  另有 $($Commits.Count - $shown.Count) 筆") }
}

function Get-ContentRows {
    param([string]$Repository, $Parameters, $Snapshot, [int]$CommitLimit)

    $rows = New-Object System.Collections.Generic.List[string]
    $rows.Add("repo：$Repository")
    $rows.Add("遠端：$(Hide-UrlCredential $Parameters.remote) $($Snapshot.Url)")
    foreach ($item in $Snapshot.Refs) {
        $rows.Add((Get-RefLabel -Item $item))
        if ($item.PSObject.Properties.Name -contains 'target' -and $item.target -ne '') { $rows.Add("  指向 commit $($item.target)") }
    }
    foreach ($item in $Snapshot.Refs) {
        Add-CommitRows -Rows $rows -Heading "$(Get-ShortName $item.name) 要推送的 commit" -Commits @($item.commits) -Limit $CommitLimit
        Add-CommitRows -Rows $rows -Heading "$(Get-ShortName $item.name) 在遠端會被移除的 commit" -Commits @($item.removed) -Limit $CommitLimit
    }
    if ($Parameters.allowRewrite) {
        $rows.Add("備份位置：$($Parameters.backup)（$($Snapshot.BackupSha)）")
        $rows.Add("改寫理由：$($Parameters.reason)")
    }
    if (@($Parameters.excluded).Count -gt 0) { $rows.Add("沒有檢查未解事項的線：$(@($Parameters.excluded) -join '、')") }
    return , $rows
}

function Get-Title {
    param($Parameters, $Snapshot)
    if ($Parameters.mode -ceq 'delete') { return '刪除遠端分支' }
    $isRewrite = @($Snapshot.Refs | Where-Object { $_.action -ceq '改寫' }).Count -gt 0
    $versions = @($Snapshot.Refs | Where-Object { $_.action -cne '不變' -and $_.name -cmatch '^refs/tags/v\d' } | ForEach-Object { Get-ShortName $_.name })
    if ($versions.Count -gt 0) {
        $title = "發佈 $($versions -join '、')"
        if ($isRewrite) { $title += '（含改寫遠端歷史 force push）' }
        return $title
    }
    if ($isRewrite) { return '改寫遠端歷史（force push）' }
    return '推送'
}

function Get-ChangeRows {
    param($Plan, $Snapshot)

    $rows = New-Object System.Collections.Generic.List[string]
    $before = @{}
    foreach ($item in @($Plan.refs)) { $before[[string]$item.name] = $item }
    foreach ($item in $Snapshot.Refs) {
        $name = Get-ShortName $item.name
        if (-not $before.ContainsKey($item.name)) { continue }
        $old = $before[$item.name]
        if ($old.localSha -cne $item.localSha) { $rows.Add("$name 的本機版本由 $($old.localSha) 變成 $($item.localSha)") }
        if ($old.remoteSha -cne $item.remoteSha) { $rows.Add("$name 的遠端版本由 $($old.remoteSha) 變成 $($item.remoteSha)") }
    }
    foreach ($gap in $Snapshot.Gaps) { $rows.Add($gap) }
    if ($rows.Count -eq 0) { $rows.Add('遠端位址、commit 清單或未解事項清單與檢查時不同') }
    return , $rows
}

function Write-DescribeResult {
    param([string]$Decision, [string]$Text)
    $json = [ordered]@{ decision = $Decision; text = $Text } | ConvertTo-Json -Compress
    $ascii = [regex]::Replace($json, '[^\u0000-\u007F]', [System.Text.RegularExpressions.MatchEvaluator] { param($match) '\u{0:x4}' -f [int][char]$match.Value })
    Write-Output $ascii
}

function Invoke-Check {
    $repository = ''
    $top = Invoke-Git -Repository (Get-Location).ProviderPath -Arguments @('rev-parse', '--show-toplevel')
    if ($top.ExitCode -ne 0 -or $top.Lines.Count -eq 0) { throw "目前目錄不是 Git 工作目錄：$($top.Error)" }
    $repository = [IO.Path]::GetFullPath($top.Lines[0])

    $deletes = @(Split-List $DeleteBranch)
    $isDelete = $DeleteBranch -ne ''
    if ($isDelete -and ($Ref -ne '' -or $AllowRewrite)) {
        Write-Output '結果：缺 1 項'
        Write-Output '- -DeleteBranch 不與 -Ref、-AllowRewrite 併用'
        return 1
    }

    $extraRoot = if ($WorkRoot -ne '') { [IO.Path]::GetFullPath($WorkRoot, (Get-Location).ProviderPath) } else { '' }
    $parameters = [pscustomobject][ordered]@{
        mode = if ($isDelete) { 'delete' } else { 'push' }
        remote = $Remote
        refs = @(Split-List $Ref)
        deleteBranches = @($deletes)
        lines = @(Split-List $Line)
        excluded = @(Split-List $ExcludeLine)
        workRoot = $extraRoot
        allowRewrite = [bool]$AllowRewrite
        backup = $Backup
        reason = $Reason
    }

    Remove-StalePlan
    $snapshot = Get-Snapshot -Repository $repository -Parameters $parameters
    $isPassed = $snapshot.Gaps.Count -eq 0
    if ($isPassed) { Write-Output '結果：通過' }
    else {
        Write-Output "結果：缺 $($snapshot.Gaps.Count) 項"
        foreach ($gap in $snapshot.Gaps) { Write-Output "- $gap" }
    }
    Write-Output ''
    foreach ($row in (Get-ContentRows -Repository $repository -Parameters $parameters -Snapshot $snapshot -CommitLimit 0)) { Write-Output $row }

    if ($null -ne $snapshot.Items) {
        $items = $snapshot.Items
        Write-Output ''
        Write-Output "未解事項的判定依據，推送前先讀：$script:OpenItemsGuide"
        if (-not $items.HasAnyList) { Write-Output '沒有找到未解事項清單' }
        else {
            foreach ($file in $items.Files) { Write-Output "檢查的未解事項清單：$($file.slug) → $($file.path)" }
            if ($parameters.lines.Count -eq 0) { Write-Output '沒有指定本次涵蓋的線' }
        }
        if ($items.Listed.Count -gt 0) {
            Write-Output '本次涵蓋的線中已接受或由協調者判定的項目：'
            foreach ($row in $items.Listed) { Write-Output "- $row" }
        }
        if ($items.Coordination.Count -eq 0) { Write-Output '協調 Session 指示：無' }
        else {
            Write-Output '協調 Session 指示：'
            foreach ($row in $items.Coordination) { Write-Output "- $row" }
        }
    }
    foreach ($condition in $snapshot.Conditions) { Write-Output "需要確認：$condition" }

    if (-not $isPassed) { return 1 }

    $planId = Get-PlanId -Repository $repository -Parameters $parameters -Snapshot $snapshot
    Save-Plan -Plan ([pscustomobject][ordered]@{
            planId = $planId
            repo = $repository
            parameters = $parameters
            url = $snapshot.Url
            refs = @($snapshot.Refs)
            describedAt = ''
        })
    Write-Output ''
    Write-Output "planId：$planId"
    Write-Output "下一步：pwsh -NoProfile -File $script:StandardEntry -ConfirmPlan $planId"
    return 0
}

function Invoke-Describe {
    $plan = Read-Plan -PlanId $ConfirmPlan
    if ($null -eq $plan) {
        Write-DescribeResult -Decision 'deny' -Text "找不到通過紀錄 $ConfirmPlan。請先執行 pwsh -NoProfile -File $script:StandardEntry -Check，通過後使用它印出的 planId。"
        return 0
    }
    $repository = [string]$plan.repo
    $snapshot = Get-Snapshot -Repository $repository -Parameters $plan.parameters
    if ($snapshot.Gaps.Count -gt 0 -or (Get-PlanId -Repository $repository -Parameters $plan.parameters -Snapshot $snapshot) -cne $plan.planId) {
        $rows = Get-ChangeRows -Plan $plan -Snapshot $snapshot
        Write-DescribeResult -Decision 'deny' -Text ("檢查後內容已變動，沒有推送。請重新執行 -Check。`n" + ($rows -join "`n"))
        return 0
    }

    $rows = New-Object System.Collections.Generic.List[string]
    $rows.Add((Get-Title -Parameters $plan.parameters -Snapshot $snapshot))
    foreach ($row in (Get-ContentRows -Repository $repository -Parameters $plan.parameters -Snapshot $snapshot -CommitLimit $script:CommitDisplayLimit)) { $rows.Add($row) }
    if ($null -ne $snapshot.Items -and $snapshot.Items.Coordination.Count -gt 0) {
        $rows.Add('協調 Session 指示的決定：')
        foreach ($row in $snapshot.Items.Coordination) { $rows.Add("  $row") }
    }
    foreach ($condition in $snapshot.Conditions) { $rows.Add("需要確認：$condition") }

    $plan.describedAt = [DateTimeOffset]::Now.ToString('o')
    Save-Plan -Plan $plan
    $decision = if ($plan.parameters.mode -ceq 'delete' -and $snapshot.IsFree) { 'allow' } else { 'ask' }
    Write-DescribeResult -Decision $decision -Text ($rows -join "`n")
    return 0
}

function Test-RecentDescription {
    param($Value)
    # ConvertFrom-Json 會把時間字串轉成 DateTime。
    $described = [DateTimeOffset]::MinValue
    if ($Value -is [DateTime]) { $described = [DateTimeOffset]$Value }
    elseif (-not [DateTimeOffset]::TryParse([string]$Value, [ref]$described)) { return $false }
    return ([DateTimeOffset]::Now - $described).TotalHours -lt $script:DescribedLifetimeHours
}

function Invoke-Push {
    $plan = Read-Plan -PlanId $ConfirmPlan
    if ($null -eq $plan) {
        Write-Output "找不到通過紀錄 $ConfirmPlan，沒有推送。請重新執行 -Check。"
        return 1
    }
    $isDescribed = Test-RecentDescription -Value $plan.describedAt
    # 先清除再推送，同一個確認框的標記不能重複使用。
    $plan.describedAt = ''
    Save-Plan -Plan $plan
    if (-not $isDescribed) {
        Write-Output "沒有推送：這份通過紀錄沒有經過確認框，或確認框的標記已超過 $($script:DescribedLifetimeHours) 小時、已經用過。授權攔截可能沒有載入或已停用。請重新執行 -Check。"
        return 1
    }
    $repository = [string]$plan.repo
    $parameters = $plan.parameters
    $snapshot = Get-Snapshot -Repository $repository -Parameters $parameters
    if ($snapshot.Gaps.Count -gt 0 -or (Get-PlanId -Repository $repository -Parameters $parameters -Snapshot $snapshot) -cne $plan.planId) {
        Write-Output '檢查後內容已變動，沒有推送。請重新執行 -Check。'
        foreach ($row in (Get-ChangeRows -Plan $plan -Snapshot $snapshot)) { Write-Output "- $row" }
        return 1
    }

    $options = New-Object System.Collections.Generic.List[string]
    $refSpecs = New-Object System.Collections.Generic.List[string]
    foreach ($item in $snapshot.Refs) {
        switch ($item.action) {
            '不變' { }
            '刪除' {
                $options.Add("--force-with-lease=$($item.name):$($item.remoteSha)")
                $refSpecs.Add(":$($item.name)")
            }
            default {
                # 每個會變動的 ref 都綁定檢查時的遠端值，新增時為空值，要求遠端不存在。
                # 一般更新是否為 fast-forward 已在取得現況時以同一個值核對。
                $options.Add("--force-with-lease=$($item.name):$($item.remoteSha)")
                $refSpecs.Add("$($item.localSha):$($item.name)")
            }
        }
    }
    $arguments = @('push', '--atomic', '--no-follow-tags', '--recurse-submodules=check') + $options.ToArray() + @([string]$parameters.remote) + $refSpecs.ToArray()
    $pushed = Invoke-Git -Repository $repository -Arguments $arguments
    foreach ($row in $pushed.Lines) { Write-Output (Hide-UrlCredential $row) }
    if ($pushed.Error -ne '') { Write-Output $pushed.Error }
    if ($pushed.ExitCode -ne 0) {
        Write-Output "推送失敗（git 結束碼 $($pushed.ExitCode)），通過紀錄保留。"
        return 2
    }

    $state = Get-RemoteState -Repository $repository -RemoteName $parameters.remote
    if ($state.Error -ne '') {
        Write-Output "推送命令成功，但無法核對遠端：$($state.Error)"
        return 2
    }
    $mismatch = 0
    foreach ($item in $snapshot.Refs) {
        $actual = if ($state.Refs.ContainsKey($item.name)) { [string]$state.Refs[$item.name] } else { '' }
        $expected = if ($item.action -ceq '刪除') { '' } else { $item.localSha }
        if ($actual -cne $expected) {
            $mismatch++
            Write-Output "遠端與預期不符：$($item.name) 預期 '$expected'，實際 '$actual'"
        }
    }
    if ($mismatch -gt 0) { return 2 }

    Remove-Item -LiteralPath (Join-Path (Get-PlanDirectory) "$($plan.planId).json") -Force -ErrorAction SilentlyContinue
    Write-Output '推送完成，遠端已核對。'
    foreach ($item in $snapshot.Refs) {
        $name = Get-ShortName $item.name
        if ($item.action -ceq '刪除') {
            Write-Output "已刪除遠端分支 $name，刪除前為 $($item.remoteSha)。"
            $recheck = "pwsh -NoProfile -File $script:StandardEntry -Check -Remote $(Hide-UrlCredential $parameters.remote) -Ref $name"
            $local = Get-GitLine -Repository $repository -Arguments @('rev-parse', '--verify', '--quiet', "refs/heads/$name")
            if ($local -eq '') { Write-Output "還原方式：git branch $name $($item.remoteSha) && $recheck" }
            elseif ($local -ceq $item.remoteSha) { Write-Output "還原方式：$recheck" }
            else {
                Write-Output "本機的同名分支 $name 指向 $local，不是刪除前的版本，直接推送會推回另一版內容。下列命令先把它改名保留。"
                Write-Output "還原方式：git branch -m $name backup/$name-$($local.Substring(0, 7)) && git branch $name $($item.remoteSha) && $recheck"
            }
            if ($local -ne '') { Write-Output "本機的同名分支之後也刪除時改用：git branch $name $($item.remoteSha) && $recheck" }
        }
        else { Write-Output (Get-RefLabel -Item $item) }
    }
    return 0
}

function Get-ExitCode {
    param([Parameter(Mandatory)][scriptblock]$Action)
    # 各步驟以最後一個輸出值回傳結束碼，其餘輸出照原順序寫出。
    $output = @(& $Action)
    for ($index = 0; $index -lt $output.Count - 1; $index++) { Write-Host $output[$index] }
    return [int]$output[-1]
}

try {
    if ($Check -and $ConfirmPlan -eq '' -and -not $Describe) { exit (Get-ExitCode { Invoke-Check }) }
    if (-not $Check -and $ConfirmPlan -ne '') {
        if ($Describe) {
            $result = @(Invoke-Describe)
            Write-Output $result[0]
            exit ([int]$result[-1])
        }
        exit (Get-ExitCode { Invoke-Push })
    }
    Write-Output '用法：-Check -Ref <分支或標籤> 或 -Check -DeleteBranch <分支>，通過後 -ConfirmPlan <planId>。'
    exit 2
}
catch {
    Write-Output "執行失敗：$(Hide-UrlCredential $_.Exception.Message)"
    exit 2
}
