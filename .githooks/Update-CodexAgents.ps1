#Requires -Version 7.0
<#
.SYNOPSIS
    由 agents\shared\*.md 產生 Codex agent 定義（agents\codex\*.toml）並暫存。
.DESCRIPTION
    pre-commit 以 pwsh 呼叫。讀 agents\shared 的每個 .md（frontmatter 加 Markdown 本文），寫出對應的 toml，
    移除輸出目錄內沒有來源的 *.toml，最後以 git add 暫存輸出目錄。內容未變時不改檔。
    加 -Check 時只比對，有差異就列出並以結束碼 1 結束，不寫檔、不暫存。
    來源無效、沒有任何來源或寫入失敗時輸出原因並以結束碼 1 結束，阻擋 commit。
.PARAMETER RepoRoot
    要處理的 repo 根目錄，預設為本腳本所在 repo。
.PARAMETER Check
    只比對，不寫入、不暫存。
.PARAMETER NoStage
    寫檔但不執行 git add，供測試使用。
.PARAMETER FromIndex
    以暫存區（index）內的 agents/shared/*.md 內容產生，而不是工作樹的檔案。pre-commit 使用，使產生檔與這次 commit 內的來源一致。
    手動重產生不加此參數。
#>
[CmdletBinding()]
param(
    [string]$RepoRoot,

    [switch]$Check,

    [switch]$NoStage,

    [switch]$FromIndex
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

. (Join-Path $PSScriptRoot '..\scripts\lib\codex-agent-sync.ps1')

try {
    if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
    $outputDirectory = Get-CodexAgentGeneratedDirectory -RepoRoot $RepoRoot
    $sources = @()
    if ($FromIndex) {
        $listed = @(& git -C $RepoRoot -c core.quotepath=false ls-files -- 'agents/shared/*.md')
        if ($LASTEXITCODE -ne 0) { throw ('git ls-files 失敗，結束碼：' + $LASTEXITCODE) }
        foreach ($relativePath in $listed) {
            $indexText = @(& git -C $RepoRoot show (':' + $relativePath))
            if ($LASTEXITCODE -ne 0) { throw ('git show :' + $relativePath + ' 失敗，結束碼：' + $LASTEXITCODE) }
            $sources += Read-CodexAgentSource -Name ([IO.Path]::GetFileNameWithoutExtension($relativePath)) -Text ($indexText -join "`n")
        }
    }
    else {
        $sourceDirectory = Get-CodexAgentSourceDirectory -RepoRoot $RepoRoot
        if (Test-Path -LiteralPath $sourceDirectory -PathType Container) {
            foreach ($file in @(Get-ChildItem -LiteralPath $sourceDirectory -Filter '*.md' -File | Sort-Object -Property Name)) {
                $sources += Read-CodexAgentSource -Path $file.FullName
            }
        }
    }
    if (@($sources).Count -eq 0) { throw '找不到 agents/shared/*.md 來源，不產生也不刪除任何檔案。' }
    $changes = @(Sync-CodexAgentGeneratedFile -Sources $sources -OutputDirectory $outputDirectory -CheckOnly:$Check)
    foreach ($change in $changes) { Write-Host ('[codex-agents] ' + $change.action + '：' + $change.path) }
    if ($Check) {
        if ($changes.Count -gt 0) {
            Write-Host '[codex-agents] 產生檔與 agents/shared 來源不一致，請執行 pwsh -NoProfile -File .githooks\Update-CodexAgents.ps1'
            exit 1
        }
        exit 0
    }
    if (-not $NoStage) {
        & git -C $RepoRoot add -A -- 'agents/codex'
        if ($LASTEXITCODE -ne 0) { throw ('git add 失敗，結束碼：' + $LASTEXITCODE) }
    }
    exit 0
}
catch {
    [Console]::Error.WriteLine('[codex-agents] ' + $_.Exception.Message)
    exit 1
}
