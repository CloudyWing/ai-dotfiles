#Requires -Version 7.0
<#
.SYNOPSIS
列出 Claude Code 各專案自動記憶的條目，供逐筆依規則與記憶的分界分類。

.DESCRIPTION
讀取 <ProjectsRoot>\<專案>\memory\*.md（MEMORY.md 索引除外），每筆輸出專案目錄名、檔案絕對路徑、frontmatter 的 name、type 與 description，以及本文行數。
只讀，不修改、不刪除任何檔案。分類（已有規則、與規則矛盾、規則缺口、應移至 AGENTS.local.md、適合留在記憶）由模型依
rules\claude\20-coordination.md「規則、本機檔案與自動記憶的分界」逐筆對照現行條文判定，本腳本不做判定。
frontmatter 缺少或無法解析的欄位輸出為 null。

stdout 輸出 ASCII 跳脫的 JSON：{ projects_root, entries: [...] }，entries 依專案目錄名與檔名的序數排序。
結束碼：0 成功；2 ProjectsRoot 不存在；1 其他錯誤。

.PARAMETER ProjectsRoot
Claude Code 專案設定目錄，預設為 $HOME\.claude\projects。
#>
[CmdletBinding()]
param(
    [string]$ProjectsRoot = (Join-Path $HOME '.claude\projects')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

function Get-FrontmatterValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Line,
        [Parameter(Mandatory)][string]$Key
    )

    foreach ($item in $Line) {
        $match = [regex]::Match($item, '^\s*' + [regex]::Escape($Key) + ':\s*(.*?)\s*$')
        if ($match.Success) {
            $value = $match.Groups[1].Value
            if ($value.Length -ge 2 -and (($value.StartsWith('"') -and $value.EndsWith('"')) -or ($value.StartsWith("'") -and $value.EndsWith("'")))) { $value = $value.Substring(1, $value.Length - 2) }
            if ($value -eq '') { return $null }
            return $value
        }
    }
    return $null
}

try {
    if (-not [IO.Directory]::Exists($ProjectsRoot)) {
        [Console]::Error.WriteLine('ProjectsRootNotFound: ' + $ProjectsRoot)
        exit 2
    }
    $entries = New-Object System.Collections.Generic.List[object]
    $projects = [IO.Directory]::GetDirectories($ProjectsRoot)
    [Array]::Sort($projects, [StringComparer]::Ordinal)
    foreach ($project in $projects) {
        $memoryDir = Join-Path $project 'memory'
        if (-not [IO.Directory]::Exists($memoryDir)) { continue }
        $files = @([IO.Directory]::GetFiles($memoryDir, '*.md') | Where-Object { [IO.Path]::GetFileName($_) -ine 'MEMORY.md' })
        [Array]::Sort($files, [StringComparer]::Ordinal)
        foreach ($file in $files) {
            $lines = [IO.File]::ReadAllLines($file)
            $frontmatter = @()
            $bodyStart = 0
            if ($lines.Count -gt 0 -and $lines[0].Trim() -eq '---') {
                for ($index = 1; $index -lt $lines.Count; $index++) {
                    if ($lines[$index].Trim() -eq '---') { $frontmatter = @($lines[1..($index - 1)]); $bodyStart = $index + 1; break }
                }
            }
            $bodyLines = if ($bodyStart -lt $lines.Count) { @($lines[$bodyStart..($lines.Count - 1)] | Where-Object { $_.Trim() -ne '' }).Count } else { 0 }
            $entries.Add([ordered]@{
                    project = [IO.Path]::GetFileName($project)
                    path = $file
                    name = Get-FrontmatterValue -Line $frontmatter -Key 'name'
                    type = Get-FrontmatterValue -Line $frontmatter -Key 'type'
                    description = Get-FrontmatterValue -Line $frontmatter -Key 'description'
                    body_lines = $bodyLines
                })
        }
    }
    $json = [ordered]@{ projects_root = $ProjectsRoot; entries = $entries.ToArray() } | ConvertTo-Json -Depth 5 -EscapeHandling EscapeNonAscii
    [Console]::Out.WriteLine($json)
    exit 0
}
catch {
    [Console]::Error.WriteLine('MemoryInventoryFailed: ' + $_.Exception.Message)
    exit 1
}
