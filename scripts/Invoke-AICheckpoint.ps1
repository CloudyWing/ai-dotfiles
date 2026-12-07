#Requires -Version 7.0
<#
.SYNOPSIS
以隱藏 Git ref 保存與還原改檔前的檔案位元組，不在任何分支新增 commit。

.DESCRIPTION
檢查點存為 refs/ai-checkpoints/<LineSlug>/<n>，指向一個沒有 parent 的 commit，tree 只含建立時指定的檔案。
檔案以 git hash-object -w --no-filters 存成 blob，還原以 git cat-file blob 逐位元組寫回，
不經 core.autocrlf、.gitattributes 與 clean／smudge filter，因此 CRLF 與 LF 混合、BOM 與二進位檔都原樣保存。
追蹤檔、未追蹤檔與被 Git 忽略的檔案都以同一方式處理。建立時不存在的路徑記為 absent，還原時刪除該路徑上的檔案。
ref 位於 repo 共用的 refs 命名空間，在線工作樹建立的檢查點於 git worktree remove 後仍留在 repo。

-Action New：保存 -Path 列出的檔案或目錄（目錄展開為其下全部檔案，略過 .git）。路徑須位於 -RepoRoot 的工作樹內。
-Action Restore：把 -Ref 的檔案寫回工作樹；給 -Path 時只還原其中列出的路徑。寫回前先對將被改動的路徑建立一個新檢查點，使還原本身可以復原；加 -NoSafetyCheckpoint 可略過。
-Action Compare：逐檔比對 -Ref 與目前工作樹，狀態為 same、modified、missing（檢查點有、目前沒有）或 created（檢查點記為 absent、目前存在）。加 -ShowDiff 時每列另有 diff 欄，modified 的檔案為 blob 對 blob 的 git diff 文字，其餘為 null。
-Action List：列出檢查點；給 -LineSlug 時只列該線；給 -OlderThanDays 時只列建立超過該天數者。只讀，不刪除。
-Action Remove：刪除 -Ref 指定的檢查點，或刪除 -LineSlug 的全部檢查點。刪除時以讀到的 SHA 作為預期值，ref 已被改動時拒絕。
加 -RecoverableOnly -IntegrationRef <分支> 時只刪除內容可由該分支歷史取回者：每個檔案在建立時都是追蹤中，且從 HEAD checkout 得到的位元組與當時的檔案相同（或建立時不存在），且建立時的 HEAD 是該分支的祖先。其餘列在 kept 並附原因。

stdout 輸出 JSON。結束碼：0 成功；2 輸入無效（含路徑不在 repo 內、非 Git 專案、ref 不存在）；1 其他錯誤。
非 Git 專案與 repo 以外的路徑不適用本腳本，改依 instructions.md §1.4「腳本改寫安全」以檔案複製備份。

.PARAMETER Action
New、Restore、Compare、List 或 Remove。

.PARAMETER RepoRoot
工作樹根目錄或其中任一目錄，預設為目前目錄。

.PARAMETER LineSlug
線識別，New 必填；List 與 Remove 選填。格式為 ^[a-z0-9]+(?:-[a-z0-9]+)*$。

.PARAMETER Path
New 必填，要保存的檔案或目錄；Restore 選填，只還原這些路徑。相對路徑以 -RepoRoot 解析。

以 pwsh -File 呼叫時陣列參數無法以逗號傳入，可在 -Path 之後直接列出多個路徑（例如 -Path a.txt b.txt dir），多出的位置引數併入 -Path。

.PARAMETER Ref
Restore、Compare 必填；Remove 與 -LineSlug 二擇一。可寫完整 ref 或 <LineSlug>/<n>。

.PARAMETER Message
New 選填，一行說明，寫入 commit 主旨。

.PARAMETER OlderThanDays
List 選填，只列建立時間早於此天數的檢查點。

.PARAMETER ShowDiff
Compare 選填，在輸出 JSON 各列的 diff 欄附上 modified 檔案的差異。

.PARAMETER RecoverableOnly
Remove 選填，只刪除內容可由 -IntegrationRef 歷史取回的檢查點。

.PARAMETER IntegrationRef
-RecoverableOnly 必填，整合分支名稱或 ref。

.PARAMETER NoSafetyCheckpoint
Restore 選填，寫回前不建立安全檢查點。
#>
[CmdletBinding(SupportsShouldProcess, PositionalBinding = $false)]
param(
    [Parameter(Mandatory)]
    [ValidateSet('New', 'Restore', 'Compare', 'List', 'Remove')]
    [string]$Action,

    [string]$RepoRoot = (Get-Location).Path,

    [string]$LineSlug,

    [string[]]$Path,

    [string]$Ref,

    [string]$Message,

    [ValidateRange(0, 36500)]
    [int]$OlderThanDays = -1,

    [switch]$ShowDiff,

    [switch]$NoSafetyCheckpoint,

    [switch]$RecoverableOnly,

    [string]$IntegrationRef,

    [Parameter(ValueFromRemainingArguments)]
    [string[]]$MorePath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$OutputEncoding = [Console]::OutputEncoding

$RefPrefix = 'refs/ai-checkpoints/'
$SlugPattern = '^[a-z0-9]+(?:-[a-z0-9]+)*$'
$Identity = @('-c', 'user.name=ai-checkpoint', '-c', 'user.email=ai-checkpoint@localhost', '-c', 'commit.gpgsign=false')

class CheckpointInputException : System.Exception {
    CheckpointInputException([string]$message) : base($message) {}
}

function Invoke-Git {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string[]]$Argument,
        [switch]$AllowFailure
    )

    $output = & git -C $script:Root @Argument 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0 -and -not $AllowFailure) {
        throw ('git ' + ($Argument -join ' ') + ' 失敗（' + $code + '）：' + (@($output) -join "`n"))
    }
    return [pscustomobject]@{ Code = $code; Lines = @($output | ForEach-Object { [string]$_ }) }
}

function Save-GitBlobToFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Object,
        [Parameter(Mandatory)][string]$Destination,
        # 以 cat-file --filters 輸出 checkout 時會寫入工作樹的內容（$Object 須為 <rev>:<path>）。
        [switch]$Filters
    )

    # 以 Process 直接讀取 stdout 的位元組串流，避免 PowerShell 管線把輸出當成文字解碼。
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = 'git'
    $mode = if ($Filters) { '--filters' } else { 'blob' }
    foreach ($item in @('-C', $script:Root, 'cat-file', $mode, $Object)) { $info.ArgumentList.Add($item) }
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.UseShellExecute = $false
    $parent = Split-Path -Parent $Destination
    if (-not [IO.Directory]::Exists($parent)) { $null = [IO.Directory]::CreateDirectory($parent) }
    $process = [System.Diagnostics.Process]::Start($info)
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $stream = [IO.File]::Open($Destination, [IO.FileMode]::Create, [IO.FileAccess]::Write)
    try { $process.StandardOutput.BaseStream.CopyTo($stream) }
    finally { $stream.Dispose() }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw ('git cat-file ' + $mode + ' ' + $Object + ' 失敗：' + $stderrTask.Result) }
}

function Get-RelativeRepoPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InputPath)

    $full = if ([IO.Path]::IsPathRooted($InputPath)) { [IO.Path]::GetFullPath($InputPath) } else { [IO.Path]::GetFullPath((Join-Path $script:Root $InputPath)) }
    $rootWithSeparator = $script:Root.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($rootWithSeparator, [StringComparison]::OrdinalIgnoreCase)) {
        throw [CheckpointInputException]::new('路徑不在工作樹內：' + $InputPath + '。repo 以外的路徑改以檔案複製備份。')
    }
    $relative = $full.Substring($rootWithSeparator.Length).Replace('\', '/')
    if ($relative -eq '.git' -or $relative.StartsWith('.git/')) { throw [CheckpointInputException]::new('不保存 .git 內的檔案：' + $InputPath) }
    return $relative
}

function Get-ExpandedPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$InputPath)

    $result = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    foreach ($item in $InputPath) {
        $relative = Get-RelativeRepoPath -InputPath $item
        $full = Join-Path $script:Root $relative
        if ([IO.Directory]::Exists($full)) {
            foreach ($file in [IO.Directory]::EnumerateFiles($full, '*', [IO.SearchOption]::AllDirectories)) {
                $fileRelative = Get-RelativeRepoPath -InputPath $file
                if ($fileRelative -notmatch '(^|/)\.git(/|$)') { $null = $result.Add($fileRelative) }
            }
        }
        else { $null = $result.Add($relative) }
    }
    return @($result)
}

function Resolve-CheckpointRef {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    $full = if ($Name.StartsWith($RefPrefix)) { $Name } else { $RefPrefix + $Name }
    if ($full -notmatch ('^' + [regex]::Escape($RefPrefix) + '[a-z0-9]+(?:-[a-z0-9]+)*/[0-9]+$')) {
        throw [CheckpointInputException]::new('檢查點名稱格式不符：' + $Name + '（應為 <LineSlug>/<n>）')
    }
    $sha = Invoke-Git -Argument @('rev-parse', '-q', '--verify', ($full + '^{commit}')) -AllowFailure
    if ($sha.Code -ne 0) { throw [CheckpointInputException]::new('檢查點不存在：' + $full) }
    return [pscustomobject]@{ Ref = $full; Commit = $sha.Lines[0].Trim() }
}

function Get-CheckpointManifest {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Commit)

    $body = Invoke-Git -Argument @('log', '-1', '--format=%b', $Commit)
    $text = ($body.Lines -join "`n").Trim()
    try { $manifest = ConvertFrom-Json -InputObject $text }
    catch { throw ('檢查點 ' + $Commit + ' 的 manifest 無法解析') }
    if ($manifest.schema -ne 'ai-checkpoint.v1') { throw ('檢查點 ' + $Commit + ' 的 manifest schema 不符') }
    return $manifest
}

function New-Checkpoint {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Slug,
        [Parameter(Mandatory)][string[]]$RelativePath,
        [string]$Subject
    )

    $gitDir = (Invoke-Git -Argument @('rev-parse', '--absolute-git-dir')).Lines[0].Trim()
    $head = Invoke-Git -Argument @('rev-parse', '-q', '--verify', 'HEAD') -AllowFailure
    $indexPath = Join-Path $gitDir ('ai-checkpoint-index-' + [guid]::NewGuid().ToString('N'))
    $entries = New-Object System.Collections.Generic.List[object]
    # 追蹤狀態以實際 index 判定，必須在切換到暫存 index 之前取得。
    $tracked = @{}
    foreach ($relative in $RelativePath) {
        $tracked[$relative] = (Invoke-Git -Argument @('ls-files', '--error-unmatch', '--', $relative) -AllowFailure).Code -eq 0
    }
    $previousIndex = $env:GIT_INDEX_FILE
    try {
        $env:GIT_INDEX_FILE = $indexPath
        $null = Invoke-Git -Argument @('read-tree', '--empty')
        foreach ($relative in $RelativePath) {
            $full = Join-Path $script:Root $relative
            if ([IO.File]::Exists($full)) {
                $blob = (Invoke-Git -Argument @('hash-object', '-w', '--no-filters', '--', $full)).Lines[0].Trim()
                $null = Invoke-Git -Argument @('update-index', '--add', '--cacheinfo', '100644', $blob, $relative)
                # recoverable：追蹤中，且從 HEAD checkout 這個檔案（經行尾轉換與 filter）得到的位元組與目前檔案相同，
                # 刪除檢查點後仍可由 HEAD 逐位元組取回。只看 git diff 會把行尾不同的檔案判為相同，因此比對 checkout 結果的 blob。
                $recoverable = $false
                if ($head.Code -eq 0) {
                    if ($tracked[$relative]) {
                        $checkoutFile = Join-Path $gitDir ('ai-checkpoint-checkout-' + [guid]::NewGuid().ToString('N'))
                        try {
                            Save-GitBlobToFile -Object ('HEAD:' + $relative) -Destination $checkoutFile -Filters
                            $checkoutBlob = (Invoke-Git -Argument @('hash-object', '--no-filters', '--', $checkoutFile)).Lines[0].Trim()
                            $recoverable = $checkoutBlob -eq $blob
                        }
                        catch { $recoverable = $false }
                        finally { if ([IO.File]::Exists($checkoutFile)) { [IO.File]::Delete($checkoutFile) } }
                    }
                }
                $entries.Add([ordered]@{ path = $relative; state = 'present'; blob = $blob; recoverable = $recoverable })
            }
            else { $entries.Add([ordered]@{ path = $relative; state = 'absent'; blob = $null; recoverable = $true }) }
        }
        $tree = (Invoke-Git -Argument @('write-tree')).Lines[0].Trim()
    }
    finally {
        $env:GIT_INDEX_FILE = $previousIndex
        if ([IO.File]::Exists($indexPath)) { [IO.File]::Delete($indexPath) }
    }

    $branch = Invoke-Git -Argument @('branch', '--show-current') -AllowFailure
    $manifest = [ordered]@{
        schema = 'ai-checkpoint.v1'
        line_slug = $Slug
        created_at_utc = [DateTime]::UtcNow.ToString('o')
        head = if ($head.Code -eq 0) { $head.Lines[0].Trim() } else { $null }
        branch = if ($branch.Code -eq 0 -and $branch.Lines.Count -gt 0) { $branch.Lines[0].Trim() } else { $null }
        entries = $entries.ToArray()
    }
    $subjectLine = 'ai-checkpoint ' + $Slug + ': ' + $(if ([string]::IsNullOrWhiteSpace($Subject)) { 'before edit' } else { $Subject.Trim() -replace '\s+', ' ' })
    $messageText = $subjectLine + "`n`n" + ($manifest | ConvertTo-Json -Depth 5 -Compress)
    $messageFile = Join-Path $gitDir ('ai-checkpoint-msg-' + [guid]::NewGuid().ToString('N'))
    try {
        [IO.File]::WriteAllText($messageFile, $messageText, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
        $commit = (Invoke-Git -Argument ($Identity + @('commit-tree', $tree, '-F', $messageFile))).Lines[0].Trim()
    }
    finally { if ([IO.File]::Exists($messageFile)) { [IO.File]::Delete($messageFile) } }

    # 取下一個序號；update-ref 的預期值為全零 OID 時要求 ref 不存在，並行建立時後到者失敗後重試。
    # 不用空字串作預期值：pwsh 7.3 以前傳給原生命令時會丟棄空字串引數。
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        $existing = (Invoke-Git -Argument @('for-each-ref', '--format=%(refname)', ($RefPrefix + $Slug + '/'))).Lines
        $numbers = @($existing | Where-Object { $_ } | ForEach-Object { [int]($_.Substring($_.LastIndexOf('/') + 1)) })
        $next = if ($numbers.Count -eq 0) { 1 } else { ($numbers | Measure-Object -Maximum).Maximum + 1 }
        $refName = $RefPrefix + $Slug + '/' + $next
        $update = Invoke-Git -Argument @('update-ref', $refName, $commit, ('0' * $commit.Length)) -AllowFailure
        if ($update.Code -eq 0) {
            return [pscustomobject]@{
                ref = $refName
                commit = $commit
                present = @($entries | Where-Object { $_.state -eq 'present' }).Count
                absent = @($entries | Where-Object { $_.state -eq 'absent' }).Count
                paths = @($entries | ForEach-Object { $_.path })
            }
        }
    }
    throw ('無法建立檢查點 ref：' + $RefPrefix + $Slug + '/<n>')
}

function Get-CompareResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Manifest)

    foreach ($entry in $Manifest.entries) {
        $full = Join-Path $script:Root $entry.path
        $exists = [IO.File]::Exists($full)
        $current = $null
        if ($exists) { $current = (Invoke-Git -Argument @('hash-object', '--no-filters', '--', $full)).Lines[0].Trim() }
        $status = if ($entry.state -eq 'absent') {
            if ($exists) { 'created' } else { 'same' }
        }
        elseif (-not $exists) { 'missing' }
        elseif ($current -eq $entry.blob) { 'same' }
        else { 'modified' }
        [pscustomobject]@{ path = $entry.path; status = $status; checkpoint_blob = $entry.blob; current_blob = $current }
    }
}

$exitCode = 0
try {
    $top = & git -C $RepoRoot rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $top) { throw [CheckpointInputException]::new('不是 Git 工作樹：' + $RepoRoot + '。非 Git 專案改以檔案複製備份。') }
    $script:Root = [IO.Path]::GetFullPath(([string]@($top)[0]).Trim())

    if ($MorePath) {
        $unknown = @($MorePath | Where-Object { $_.StartsWith('-') })
        if ($unknown.Count -gt 0) { throw [CheckpointInputException]::new('無法辨識的參數：' + ($unknown -join ', ')) }
        $Path = @($Path) + @($MorePath)
    }
    if ($LineSlug -and $LineSlug -notmatch $SlugPattern) { throw [CheckpointInputException]::new('LineSlug 格式不符：' + $LineSlug) }

    switch ($Action) {
        'New' {
            if (-not $LineSlug) { throw [CheckpointInputException]::new('New 需要 -LineSlug') }
            if (-not $Path) { throw [CheckpointInputException]::new('New 需要 -Path') }
            $relative = @(Get-ExpandedPath -InputPath $Path)
            if ($relative.Count -eq 0) { throw [CheckpointInputException]::new('-Path 展開後沒有任何檔案') }
            $result = New-Checkpoint -Slug $LineSlug -RelativePath $relative -Subject $Message
            $result | ConvertTo-Json -Depth 5
        }
        'Compare' {
            if (-not $Ref) { throw [CheckpointInputException]::new('Compare 需要 -Ref') }
            $target = Resolve-CheckpointRef -Name $Ref
            $manifest = Get-CheckpointManifest -Commit $target.Commit
            $rows = @(Get-CompareResult -Manifest $manifest)
            if ($ShowDiff) {
                foreach ($row in $rows) {
                    $diffText = $null
                    if ($row.status -eq 'modified') {
                        # 目前內容以 --no-filters 寫成 blob，再做 blob 對 blob 的比對，避免行尾轉換造成整檔差異。
                        $currentBlob = (Invoke-Git -Argument @('hash-object', '-w', '--no-filters', '--', (Join-Path $script:Root $row.path))).Lines[0].Trim()
                        $diffText = (Invoke-Git -Argument @('diff', '--no-color', $row.checkpoint_blob, $currentBlob) -AllowFailure).Lines -join "`n"
                    }
                    $row | Add-Member -NotePropertyName diff -NotePropertyValue $diffText
                }
            }
            [pscustomobject]@{ ref = $target.Ref; created_at_utc = $manifest.created_at_utc; files = $rows } | ConvertTo-Json -Depth 5
        }
        'Restore' {
            if (-not $Ref) { throw [CheckpointInputException]::new('Restore 需要 -Ref') }
            $target = Resolve-CheckpointRef -Name $Ref
            $manifest = Get-CheckpointManifest -Commit $target.Commit
            $entries = @($manifest.entries)
            if ($Path) {
                $wanted = @(Get-ExpandedPath -InputPath $Path)
                $known = @($entries | ForEach-Object { $_.path })
                $unknown = @($wanted | Where-Object { $known -notcontains $_ })
                if ($unknown.Count -gt 0) { throw [CheckpointInputException]::new('檢查點不含這些路徑：' + ($unknown -join ', ')) }
                $entries = @($entries | Where-Object { $wanted -contains $_.path })
            }
            $changing = @(Get-CompareResult -Manifest ([pscustomobject]@{ entries = $entries }) | Where-Object { $_.status -ne 'same' })
            $safety = $null
            if ($changing.Count -gt 0 -and -not $NoSafetyCheckpoint -and -not $WhatIfPreference) {
                $safety = New-Checkpoint -Slug $manifest.line_slug -RelativePath @($changing | ForEach-Object { $_.path }) -Subject ('before restore of ' + $target.Ref)
            }
            $restored = New-Object System.Collections.Generic.List[string]
            $removed = New-Object System.Collections.Generic.List[string]
            foreach ($row in $changing) {
                $entry = $entries | Where-Object { $_.path -eq $row.path } | Select-Object -First 1
                $full = Join-Path $script:Root $row.path
                if ($entry.state -eq 'absent') {
                    if ($PSCmdlet.ShouldProcess($full, '刪除檢查點建立時不存在的檔案')) { [IO.File]::Delete($full); $removed.Add($row.path) }
                }
                elseif ($PSCmdlet.ShouldProcess($full, '以檢查點內容寫回')) {
                    Save-GitBlobToFile -Object $entry.blob -Destination $full
                    $restored.Add($row.path)
                }
            }
            [pscustomobject]@{
                ref = $target.Ref
                restored = $restored.ToArray()
                removed = $removed.ToArray()
                unchanged = $entries.Count - $changing.Count
                safety_checkpoint = if ($safety) { $safety.ref } else { $null }
            } | ConvertTo-Json -Depth 5
        }
        'List' {
            $pattern = if ($LineSlug) { $RefPrefix + $LineSlug + '/' } else { $RefPrefix }
            $lines = (Invoke-Git -Argument @('for-each-ref', '--format=%(refname)%09%(objectname)', $pattern)).Lines | Where-Object { $_ }
            $now = [DateTime]::UtcNow
            $rows = foreach ($line in $lines) {
                $parts = $line.Split("`t")
                $manifest = Get-CheckpointManifest -Commit $parts[1]
                $created = [DateTime]::Parse($manifest.created_at_utc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
                $age = [Math]::Floor(($now - $created.ToUniversalTime()).TotalDays)
                if ($OlderThanDays -ge 0 -and $age -lt $OlderThanDays) { continue }
                [pscustomobject]@{
                    ref = $parts[0]
                    line_slug = $manifest.line_slug
                    created_at_utc = $manifest.created_at_utc
                    age_days = [int]$age
                    branch = $manifest.branch
                    files = @($manifest.entries).Count
                }
            }
            [pscustomobject]@{ checkpoints = @($rows) } | ConvertTo-Json -Depth 5
        }
        'Remove' {
            if (-not $Ref -and -not $LineSlug) { throw [CheckpointInputException]::new('Remove 需要 -Ref 或 -LineSlug') }
            $targets = if ($Ref) { @(Resolve-CheckpointRef -Name $Ref) } else {
                @((Invoke-Git -Argument @('for-each-ref', '--format=%(refname)%09%(objectname)', ($RefPrefix + $LineSlug + '/'))).Lines | Where-Object { $_ } | ForEach-Object {
                        $parts = $_.Split("`t"); [pscustomobject]@{ Ref = $parts[0]; Commit = $parts[1] }
                    })
            }
            $deleted = New-Object System.Collections.Generic.List[string]
            $kept = New-Object System.Collections.Generic.List[object]
            if ($RecoverableOnly -and -not $IntegrationRef) { throw [CheckpointInputException]::new('-RecoverableOnly 需要 -IntegrationRef') }
            foreach ($item in $targets) {
                if ($RecoverableOnly) {
                    $manifest = Get-CheckpointManifest -Commit $item.Commit
                    $reason = $null
                    $notRecoverable = @($manifest.entries | Where-Object { -not $_.recoverable } | ForEach-Object { $_.path })
                    if ($notRecoverable.Count -gt 0) { $reason = '含無法由歷史取回的檔案：' + ($notRecoverable -join ', ') }
                    elseif (-not $manifest.head) { $reason = '建立時沒有 HEAD' }
                    elseif ((Invoke-Git -Argument @('merge-base', '--is-ancestor', $manifest.head, $IntegrationRef) -AllowFailure).Code -ne 0) { $reason = '建立時的 HEAD 不在 ' + $IntegrationRef + ' 的歷史中' }
                    if ($reason) { $kept.Add([pscustomobject]@{ ref = $item.Ref; reason = $reason }); continue }
                }
                if ($PSCmdlet.ShouldProcess($item.Ref, '刪除檢查點')) {
                    $null = Invoke-Git -Argument @('update-ref', '-d', $item.Ref, $item.Commit)
                    $deleted.Add($item.Ref)
                }
            }
            [pscustomobject]@{ deleted = $deleted.ToArray(); kept = $kept.ToArray() } | ConvertTo-Json -Depth 5
        }
    }
}
catch [CheckpointInputException] {
    [Console]::Error.WriteLine('CheckpointInputInvalid: ' + $_.Exception.Message)
    $exitCode = 2
}
catch {
    [Console]::Error.WriteLine('CheckpointFailed: ' + $_.Exception.Message)
    [Console]::Error.WriteLine($_.ScriptStackTrace)
    $exitCode = 1
}
exit $exitCode
