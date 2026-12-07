#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$script = Join-Path $scriptsRoot 'Get-MemoryInventory.ps1'
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')

try {
    $root = New-TestDirectory -Name 'memory'
    $memoryB = Join-Path $root 'proj-b\memory'
    $memoryA = Join-Path $root 'proj-a\memory'
    $null = [IO.Directory]::CreateDirectory($memoryB)
    $null = [IO.Directory]::CreateDirectory($memoryA)
    $null = [IO.Directory]::CreateDirectory((Join-Path $root 'proj-c'))
    Write-TestUtf8 -Path (Join-Path $memoryB 'MEMORY.md') -Text "- [x](x.md)`n"
    Write-TestUtf8 -Path (Join-Path $memoryB 'fact.md') -Text "---`nname: customer-db`ndescription: '客戶正式庫版本'`nmetadata:`n  type: project`n---`n`n本文第一行`n`n本文第二行`n"
    Write-TestUtf8 -Path (Join-Path $memoryA 'plain.md') -Text "沒有 frontmatter`n"
    $before = (Get-ChildItem -LiteralPath $root -Recurse -File | ForEach-Object { $_.FullName + '|' + $_.Length }) -join ';'

    Test-Case 'MI01 列出條目、略過 MEMORY.md，依專案與檔名排序，缺少的欄位為 null，且不改動檔案' {
        $output = & pwsh -NoProfile -File $script -ProjectsRoot $root
        Assert-Equal 0 $LASTEXITCODE
        $result = ($output -join "`n") | ConvertFrom-Json
        Assert-Equal 2 @($result.entries).Count
        Assert-Equal 'proj-a' $result.entries[0].project
        Assert-True ($null -eq $result.entries[0].name)
        Assert-Equal 1 $result.entries[0].body_lines
        Assert-Equal 'customer-db' $result.entries[1].name
        Assert-Equal 'project' $result.entries[1].type
        Assert-Equal '客戶正式庫版本' $result.entries[1].description
        Assert-Equal 2 $result.entries[1].body_lines
        Assert-Equal $before ((Get-ChildItem -LiteralPath $root -Recurse -File | ForEach-Object { $_.FullName + '|' + $_.Length }) -join ';')
    }

    Test-Case 'MI02 ProjectsRoot 不存在時以結束碼 2 拒絕' {
        $null = & pwsh -NoProfile -File $script -ProjectsRoot (Join-Path $root 'missing') 2>$null
        Assert-Equal 2 $LASTEXITCODE
    }
}
finally {
    $exitCode = Complete-TestRun
}
exit $exitCode
