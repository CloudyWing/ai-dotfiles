#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$script = Join-Path $scriptsRoot 'Invoke-AICheckpoint.ps1'
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')

function Invoke-Checkpoint {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Argument)

    $stderrPath = Join-Path (Get-TestTempRoot) ('cp-stderr-' + [guid]::NewGuid().ToString('N') + '.txt')
    try {
        $stdout = @(& pwsh -NoProfile -File $script @Argument 2>$stderrPath)
        $code = $LASTEXITCODE
        $stderr = if ([IO.File]::Exists($stderrPath)) { [IO.File]::ReadAllText($stderrPath) } else { '' }
    }
    finally { if ([IO.File]::Exists($stderrPath)) { [IO.File]::Delete($stderrPath) } }
    $text = ($stdout | ForEach-Object { [string]$_ }) -join "`n"
    $json = $null
    if (-not [string]::IsNullOrWhiteSpace($text)) { try { $json = ConvertFrom-Json -InputObject $text } catch { $json = $null } }
    return [pscustomobject]@{ Code = $code; Json = $json; Stderr = $stderr; Text = $text }
}

function Get-FileHashHex {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

try {
    $base = New-TestDirectory -Name 'checkpoint'
    $repo = New-TestGitRepository -Directory $base -WithWorktree
    $root = $repo.Root
    $null = Invoke-TestGit -WorkingDirectory $root -Argument @('config', 'core.autocrlf', 'true')
    [IO.File]::WriteAllText((Join-Path $root '.gitignore'), "ignored.log`n")
    [IO.File]::WriteAllBytes((Join-Path $root 'mixed.txt'), [Text.Encoding]::UTF8.GetBytes("a`r`nb`nc`r`n"))
    $null = Invoke-TestGit -WorkingDirectory $root -Argument @('add', '-A')
    $null = Invoke-TestGit -WorkingDirectory $root -Argument @('commit', '-q', '-m', 'fixture')

    $mixed = Join-Path $root 'mixed.txt'
    $bom = Join-Path $root '中文\bom.txt'
    $untracked = Join-Path $root 'untracked.txt'
    $ignored = Join-Path $root 'ignored.log'
    $later = Join-Path $root 'later.txt'
    [IO.File]::WriteAllBytes($mixed, [Text.Encoding]::UTF8.GetBytes("A`r`nb`nC`r`n"))
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $bom))
    [IO.File]::WriteAllBytes($bom, [byte[]](0xEF, 0xBB, 0xBF, 0x41, 0x0A))
    [IO.File]::WriteAllBytes($untracked, [Text.Encoding]::UTF8.GetBytes("new`n"))
    [IO.File]::WriteAllBytes($ignored, [Text.Encoding]::UTF8.GetBytes("secret`n"))
    $before = @{}
    foreach ($file in @($mixed, $bom, $untracked, $ignored)) { $before[$file] = Get-FileHashHex -Path $file }
    $statusBefore = (Invoke-TestGit -WorkingDirectory $root -Argument @('status', '--porcelain')) -join "`n"
    $headBefore = (Invoke-TestGit -WorkingDirectory $root -Argument @('rev-parse', 'HEAD'))[0]

    Test-Case 'CP-NEW 建立檢查點不改變分支、index 與工作樹' {
        $result = Invoke-Checkpoint @('-Action', 'New', '-RepoRoot', $root, '-LineSlug', 'line-a', '-Path', 'mixed.txt', '中文', 'untracked.txt', 'ignored.log', 'later.txt', '-Message', 'before batch')
        Assert-Equal 0 $result.Code $result.Stderr
        Assert-Equal 'refs/ai-checkpoints/line-a/1' $result.Json.ref
        Assert-Equal 4 $result.Json.present
        Assert-Equal 1 $result.Json.absent
        Assert-Equal $headBefore ((Invoke-TestGit -WorkingDirectory $root -Argument @('rev-parse', 'HEAD'))[0])
        Assert-Equal $statusBefore ((Invoke-TestGit -WorkingDirectory $root -Argument @('status', '--porcelain')) -join "`n")
        $branches = (Invoke-TestGit -WorkingDirectory $root -Argument @('for-each-ref', '--format=%(refname)', 'refs/heads/')) -join ','
        Assert-Equal 'refs/heads/line,refs/heads/main' $branches
    }

    Test-Case 'CP-RESTORE 還原後位元組與建立時相同，建立時不存在的檔案被刪除' {
        [IO.File]::WriteAllText($mixed, "junk`n")
        [IO.File]::Delete($untracked)
        [IO.File]::WriteAllText($ignored, "bad`n")
        [IO.File]::WriteAllBytes($bom, [byte[]](0x42))
        [IO.File]::WriteAllText($later, "created later`n")
        $compare = Invoke-Checkpoint @('-Action', 'Compare', '-RepoRoot', $root, '-Ref', 'line-a/1')
        Assert-Equal 0 $compare.Code $compare.Stderr
        $status = @{}
        foreach ($row in $compare.Json.files) { $status[$row.path] = $row.status }
        Assert-Equal 'modified' $status['mixed.txt']
        Assert-Equal 'missing' $status['untracked.txt']
        Assert-Equal 'created' $status['later.txt']
        Assert-Equal 'modified' $status['中文/bom.txt']

        $restore = Invoke-Checkpoint @('-Action', 'Restore', '-RepoRoot', $root, '-Ref', 'line-a/1')
        Assert-Equal 0 $restore.Code $restore.Stderr
        Assert-Equal 'refs/ai-checkpoints/line-a/2' $restore.Json.safety_checkpoint
        foreach ($file in $before.Keys) { Assert-Equal $before[$file] (Get-FileHashHex -Path $file) $file }
        Assert-True (-not [IO.File]::Exists($later))
        $again = Invoke-Checkpoint @('-Action', 'Compare', '-RepoRoot', $root, '-Ref', 'line-a/1')
        Assert-True (@($again.Json.files | Where-Object { $_.status -ne 'same' }).Count -eq 0)
    }

    Test-Case 'CP-UNDO 安全檢查點可把還原本身復原' {
        $undo = Invoke-Checkpoint @('-Action', 'Restore', '-RepoRoot', $root, '-Ref', 'line-a/2', '-Path', 'mixed.txt', '-NoSafetyCheckpoint')
        Assert-Equal 0 $undo.Code $undo.Stderr
        Assert-Equal "junk`n" ([IO.File]::ReadAllText($mixed))
        $null = Invoke-Checkpoint @('-Action', 'Restore', '-RepoRoot', $root, '-Ref', 'line-a/1', '-Path', 'mixed.txt', '-NoSafetyCheckpoint')
        Assert-Equal $before[$mixed] (Get-FileHashHex -Path $mixed)
    }

    Test-Case 'CP-WORKTREE 線工作樹建立的檢查點在移除工作樹後仍在 repo' {
        $wtFile = Join-Path $repo.Worktree 'readme.txt'
        $result = Invoke-Checkpoint @('-Action', 'New', '-RepoRoot', $repo.Worktree, '-LineSlug', 'line-b', '-Path', $wtFile)
        Assert-Equal 0 $result.Code $result.Stderr
        $null = Invoke-TestGit -WorkingDirectory $root -Argument @('worktree', 'remove', $repo.Worktree)
        $list = Invoke-Checkpoint @('-Action', 'List', '-RepoRoot', $root, '-LineSlug', 'line-b')
        Assert-Equal 0 $list.Code $list.Stderr
        Assert-Equal 'refs/ai-checkpoints/line-b/1' @($list.Json.checkpoints)[0].ref
        Assert-Equal 'line' @($list.Json.checkpoints)[0].branch
    }

    Test-Case 'CP-LIST-REMOVE 依天數篩選只讀，刪除整條線的檢查點' {
        $old = Invoke-Checkpoint @('-Action', 'List', '-RepoRoot', $root, '-OlderThanDays', '1')
        Assert-Equal 0 @($old.Json.checkpoints).Count
        $all = Invoke-Checkpoint @('-Action', 'List', '-RepoRoot', $root)
        Assert-Equal 3 @($all.Json.checkpoints).Count
        $removed = Invoke-Checkpoint @('-Action', 'Remove', '-RepoRoot', $root, '-LineSlug', 'line-a')
        Assert-Equal 0 $removed.Code $removed.Stderr
        Assert-Equal 2 @($removed.Json.deleted).Count
        $rest = (Invoke-TestGit -WorkingDirectory $root -Argument @('for-each-ref', '--format=%(refname)', 'refs/ai-checkpoints/')) -join ','
        Assert-Equal 'refs/ai-checkpoints/line-b/1' $rest
    }

    Test-Case 'CP-PRUNE 只刪除內容可由整合分支歷史取回的檢查點' {
        $kept = Invoke-Checkpoint @('-Action', 'New', '-RepoRoot', $root, '-LineSlug', 'line-d', '-Path', 'untracked.txt')
        Assert-Equal 0 $kept.Code $kept.Stderr
        Assert-Equal 2 (Invoke-Checkpoint @('-Action', 'Remove', '-RepoRoot', $root, '-LineSlug', 'line-d', '-RecoverableOnly')).Code
        $result = Invoke-Checkpoint @('-Action', 'Remove', '-RepoRoot', $root, '-LineSlug', 'line-d', '-RecoverableOnly', '-IntegrationRef', 'main')
        Assert-Equal 0 $result.Code $result.Stderr
        Assert-Equal 0 @($result.Json.deleted).Count
        Assert-True (@($result.Json.kept)[0].reason -like '*untracked.txt*')
        # line-b 的 readme.txt 由線工作樹在設定 autocrlf=true 之前 checkout，工作樹是 LF；目前設定下從 HEAD checkout 得到 CRLF，
        # 取不回原位元組，因此保留。這項預期依賴 fixture 的建立順序；可刪除的情形由 CP-PRUNE-GUARD 的 line-e 驗證。
        $pruned = Invoke-Checkpoint @('-Action', 'Remove', '-RepoRoot', $root, '-LineSlug', 'line-b', '-RecoverableOnly', '-IntegrationRef', 'main')
        Assert-Equal 0 $pruned.Code $pruned.Stderr
        Assert-Equal 0 @($pruned.Json.deleted).Count
        Assert-True (@($pruned.Json.kept)[0].reason -like '*readme.txt*') @($pruned.Json.kept)[0].reason
    }

    Test-Case 'CP-PRUNE-GUARD 行尾與 checkout 結果不同、已修改、HEAD 不在整合分支的檢查點都保留' {
        $clean = Join-Path $root 'guard-clean.txt'
        $eol = Join-Path $root 'guard-eol.txt'
        $dirty = Join-Path $root 'guard-dirty.txt'
        # autocrlf=true：checkout 產生 CRLF。guard-eol.txt 在工作樹是 LF，git diff 視為無差異，但 HEAD 取不回原位元組。
        [IO.File]::WriteAllBytes($clean, [Text.Encoding]::UTF8.GetBytes("x`r`n"))
        [IO.File]::WriteAllBytes($eol, [Text.Encoding]::UTF8.GetBytes("y`n"))
        [IO.File]::WriteAllBytes($dirty, [Text.Encoding]::UTF8.GetBytes("z`r`n"))
        $null = Invoke-TestGit -WorkingDirectory $root -Argument @('add', '--', 'guard-clean.txt', 'guard-eol.txt', 'guard-dirty.txt')
        $null = Invoke-TestGit -WorkingDirectory $root -Argument @('commit', '-q', '-m', 'guard fixture')
        Assert-Equal '' ((Invoke-TestGit -WorkingDirectory $root -Argument @('diff', '--name-only', 'HEAD', '--', 'guard-eol.txt')) -join '')
        [IO.File]::WriteAllBytes($dirty, [Text.Encoding]::UTF8.GetBytes("changed`r`n"))
        foreach ($pair in @(@('line-e', 'guard-clean.txt'), @('line-f', 'guard-eol.txt'), @('line-h', 'guard-dirty.txt'))) {
            $created = Invoke-Checkpoint @('-Action', 'New', '-RepoRoot', $root, '-LineSlug', $pair[0], '-Path', $pair[1])
            Assert-Equal 0 $created.Code $created.Stderr
        }
        $null = Invoke-TestGit -WorkingDirectory $root -Argument @('switch', '-q', '-c', 'guard-side')
        $null = Invoke-TestGit -WorkingDirectory $root -Argument @('commit', '-q', '--allow-empty', '-m', 'side')
        $side = Invoke-Checkpoint @('-Action', 'New', '-RepoRoot', $root, '-LineSlug', 'line-g', '-Path', 'guard-clean.txt')
        Assert-Equal 0 $side.Code $side.Stderr
        $null = Invoke-TestGit -WorkingDirectory $root -Argument @('switch', '-q', 'main')

        # 已加入 index 但 HEAD 沒有的檔案：cat-file --filters HEAD:<path> 失敗，判為取不回。
        $staged = Join-Path $root 'guard-staged.txt'
        [IO.File]::WriteAllBytes($staged, [Text.Encoding]::UTF8.GetBytes("s`r`n"))
        $null = Invoke-TestGit -WorkingDirectory $root -Argument @('add', '--', 'guard-staged.txt')
        $stagedCp = Invoke-Checkpoint @('-Action', 'New', '-RepoRoot', $root, '-LineSlug', 'line-j', '-Path', 'guard-staged.txt')
        Assert-Equal 0 $stagedCp.Code $stagedCp.Stderr

        $expected = @{ 'line-j' = 'guard-staged.txt'; 'line-e' = 'deleted'; 'line-f' = 'guard-eol.txt'; 'line-h' = 'guard-dirty.txt'; 'line-g' = 'main' }
        foreach ($slug in $expected.Keys) {
            $pruned = Invoke-Checkpoint @('-Action', 'Remove', '-RepoRoot', $root, '-LineSlug', $slug, '-RecoverableOnly', '-IntegrationRef', 'main')
            Assert-Equal 0 $pruned.Code $pruned.Stderr
            if ($expected[$slug] -eq 'deleted') { Assert-Equal 1 @($pruned.Json.deleted).Count $slug }
            else {
                Assert-Equal 0 @($pruned.Json.deleted).Count $slug
                Assert-True (@($pruned.Json.kept)[0].reason -like ('*' + $expected[$slug] + '*')) ($slug + '：' + @($pruned.Json.kept)[0].reason)
            }
        }
    }

    Test-Case 'CP-SHOWDIFF Compare -ShowDiff 的 stdout 仍是單一 JSON，差異放在各檔的 diff 欄' {
        $created = Invoke-Checkpoint @('-Action', 'New', '-RepoRoot', $root, '-LineSlug', 'line-i', '-Path', 'guard-dirty.txt', 'guard-clean.txt')
        Assert-Equal 0 $created.Code $created.Stderr
        [IO.File]::WriteAllBytes((Join-Path $root 'guard-dirty.txt'), [Text.Encoding]::UTF8.GetBytes("again`r`n"))
        $compare = Invoke-Checkpoint @('-Action', 'Compare', '-RepoRoot', $root, '-Ref', $created.Json.ref, '-ShowDiff')
        Assert-Equal 0 $compare.Code $compare.Stderr
        Assert-True ($null -ne $compare.Json) $compare.Text
        $row = @($compare.Json.files | Where-Object { $_.path -eq 'guard-dirty.txt' })[0]
        $same = @($compare.Json.files | Where-Object { $_.path -eq 'guard-clean.txt' })[0]
        Assert-Equal 'same' $same.status
        Assert-True ($null -eq $same.diff) 'same 列的 diff 應為 null'
        Assert-Equal 'modified' $row.status
        Assert-True ([string]$row.diff).Contains('+again') ([string]$row.diff)
    }

    Test-Case 'CP-INVALID 非 Git 目錄、repo 外路徑、錯誤 slug 與不存在的 ref 以結束碼 2 拒絕' {
        $plain = New-TestDirectory -Name 'plain'
        Assert-Equal 2 (Invoke-Checkpoint @('-Action', 'List', '-RepoRoot', $plain)).Code
        Assert-Equal 2 (Invoke-Checkpoint @('-Action', 'New', '-RepoRoot', $root, '-LineSlug', 'line-a', '-Path', (Join-Path $plain 'x.txt'))).Code
        Assert-Equal 2 (Invoke-Checkpoint @('-Action', 'New', '-RepoRoot', $root, '-LineSlug', 'Bad_Slug', '-Path', 'mixed.txt')).Code
        $missing = Invoke-Checkpoint @('-Action', 'Restore', '-RepoRoot', $root, '-Ref', 'line-a/9')
        Assert-Equal 2 $missing.Code
        Assert-True ($missing.Stderr -like '*CheckpointInputInvalid*')
    }
}
finally {
    $exitCode = Complete-TestRun
}
exit $exitCode
