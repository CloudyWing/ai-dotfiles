#Requires -Version 7.0
<#
.SYNOPSIS
登記使用者同意的相依性安裝清單，清單內的安裝不再跳確認框。

.DESCRIPTION
由授權攔截先跳出確認框，使用者同意後本腳本才會執行。清單寫在 %LOCALAPPDATA%\ai-agents\install-approvals.json，
以 repo 的 Git 共用目錄為索引鍵，同一個 repo 的各工作樹共用；不在 Git 內時以目前目錄為索引鍵。

結束碼 0 為登記成功，1 為內容格式不合法或找不到指定的線，2 為執行失敗。

.PARAMETER Items
以分號分隔，每項為「工具|名稱|版本|來源」。版本寫確切版本，移除套件時寫 remove；來源 default 表示專案或工具的既有設定。

.PARAMETER Line
清單所屬的工作線。該線結案後清單失效；省略時清單在 24 小時後失效。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Items,

    [string]$Line = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$script:Tools = @('npm', 'nuget', 'dotnet-tool', 'dotnet-template', 'dotnet-workload', 'pip', 'winget', 'choco', 'scoop', 'psgallery', 'playwright')
$script:LineLessHours = 24
$script:LockTimeoutSeconds = 5

function Stop-Registration {
    param([string]$Message, [int]$ExitCode = 1)
    # 直接寫到標準輸出；呼叫端把函式的輸出指派給變數時，訊息才不會被吃掉。
    [Console]::Out.WriteLine($Message)
    exit $ExitCode
}

# 與 Invoke-GatedPush.ps1 的 Hide-UrlCredential 同一條規則。
function Hide-UrlCredential {
    param([string]$Text)
    $hidden = [regex]::Replace($Text, '(?<=[A-Za-z][A-Za-z0-9+.-]*://)[^/\s''"]*@', '')
    return [regex]::Replace($hidden, '(?<=[A-Za-z][A-Za-z0-9+.-]*://[^\s''"?#]*)\?[^\s''"#、，]*', '?…')
}

function ConvertTo-ApprovalItem {
    param([string]$Value)
    $result = foreach ($text in @($Value -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })) {
        $parts = @($text -split '\|' | ForEach-Object { $_.Trim() })
        $shown = Hide-UrlCredential $text
        if ($shown -cne $text) { Stop-Registration "帶有帳號密碼或查詢字串的網址不能登記。請把認證放在套件管理器既有的設定，來源寫 default 或不含認證的網址：$shown" }
        if ($parts.Count -ne 4 -or @($parts | Where-Object { $_ -eq '' }).Count -gt 0) { Stop-Registration "格式不合法，每項需為「工具|名稱|版本|來源」：$text" }
        if ($script:Tools -cnotcontains $parts[0]) { Stop-Registration "不認得的工具「$($parts[0])」，可用的值為 $($script:Tools -join '、')。" }
        if ($parts[2] -cne 'remove' -and $parts[2] -cnotmatch '^\d[0-9A-Za-z.+-]*$') { Stop-Registration "版本需寫確切版本或 remove：$text" }
        [ordered]@{ tool = $parts[0]; name = $parts[1]; version = $parts[2]; source = $parts[3] }
    }
    if (@($result).Count -eq 0) { Stop-Registration '沒有任何項目。' }
    return @($result)
}

function Get-ListKey {
    param([string]$Directory)
    $value = $Directory
    $output = @(& git -C $Directory rev-parse --path-format=absolute --git-common-dir 2>$null)
    if ($LASTEXITCODE -eq 0 -and $output.Count -gt 0) { $value = [string]$output[0] }
    return $value.Replace('\', '/').TrimEnd('/').ToLowerInvariant()
}

# 目前所在的工作樹排在前面，同一條線的交接檔有多份時以它為準。
function Get-WorkRoot {
    param([string]$Directory)
    $roots = [System.Collections.Generic.List[string]]::new()
    $top = @(& git -C $Directory rev-parse --show-toplevel 2>$null)
    if ($LASTEXITCODE -ne 0 -or $top.Count -eq 0) {
        $roots.Add($Directory)
        return @($roots)
    }
    $roots.Add([IO.Path]::GetFullPath([string]$top[0]))
    foreach ($text in @(& git -C $Directory worktree list --porcelain 2>$null)) {
        if (-not $text.StartsWith('worktree ')) { continue }
        $path = [IO.Path]::GetFullPath($text.Substring(9))
        if (-not $roots.Contains($path)) { $roots.Add($path) }
    }
    return @($roots)
}

function Test-ValidEntry {
    param($Entry)
    $names = @($Entry.PSObject.Properties.Name)
    if ($names -notcontains 'key' -or $names -notcontains 'items') { return $false }
    if ($names -contains 'lineJson' -and $Entry.lineJson) {
        if (-not (Test-Path -LiteralPath $Entry.lineJson)) { return $false }
        return -not ($names -contains 'closureReport' -and $Entry.closureReport -and (Test-Path -LiteralPath $Entry.closureReport))
    }
    if ($names -notcontains 'createdAt') { return $false }
    $created = [DateTimeOffset]::MinValue
    if ($Entry.createdAt -is [DateTime]) { $created = [DateTimeOffset]$Entry.createdAt }
    elseif (-not [DateTimeOffset]::TryParse([string]$Entry.createdAt, [ref]$created)) { return $false }
    return ([DateTimeOffset]::Now - $created).TotalHours -lt $script:LineLessHours
}

# 單一項目時 PowerShell 會解開陣列，清單的 items 必須是陣列。
$approvals = @(ConvertTo-ApprovalItem -Value $Items)
if (-not $env:LOCALAPPDATA) { Stop-Registration '讀不到 LOCALAPPDATA，無法寫入清單。' 2 }
$directory = (Get-Location).ProviderPath
$entry = [ordered]@{
    key           = Get-ListKey -Directory $directory
    line          = $null
    lineJson      = $null
    closureReport = $null
    createdAt     = [DateTimeOffset]::Now.ToString('o')
    items         = $approvals
}

if ($Line -ne '') {
    if ($Line -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { Stop-Registration "線名稱不合法：$Line" }
    foreach ($root in @(Get-WorkRoot -Directory $directory)) {
        $lineJson = Join-Path $root ".local\ai-sessions\handoff\$Line\line.json"
        if (-not (Test-Path -LiteralPath $lineJson -PathType Leaf)) { continue }
        $entry.line = $Line
        $entry.lineJson = $lineJson
        $entry.closureReport = Join-Path $root ".local\ai-sessions\report\$Line\closure-report.md"
        break
    }
    if (-not $entry.lineJson) { Stop-Registration "找不到工作線「$Line」的 line.json。" }
    if (Test-Path -LiteralPath $entry.closureReport) { Stop-Registration "工作線「$Line」已結案，清單不會生效。" }
}

try {
    $folder = Join-Path $env:LOCALAPPDATA 'ai-agents'
    [void](New-Item -ItemType Directory -Path $folder -Force)
    $listPath = Join-Path $folder 'install-approvals.json'

    $lock = $null
    $deadline = [DateTime]::UtcNow.AddSeconds($script:LockTimeoutSeconds)
    while ($null -eq $lock) {
        try { $lock = [IO.File]::Open("$listPath.lock", [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
        catch {
            if ([DateTime]::UtcNow -ge $deadline) { throw '另一個登記正在寫入清單。' }
            Start-Sleep -Milliseconds 100
        }
    }
    try {
        $entries = @()
        if (Test-Path -LiteralPath $listPath) {
            try {
                $content = [IO.File]::ReadAllText($listPath) | ConvertFrom-Json
                if (@($content.PSObject.Properties.Name) -notcontains 'entries') { throw '缺少 entries。' }
                $entries = @($content.entries | Where-Object { $null -ne $_ -and (Test-ValidEntry -Entry $_) })
            }
            catch {
                Move-Item -LiteralPath $listPath -Destination "$listPath.bad" -Force
                Write-Output "原清單無法解析，已改名為 $listPath.bad 並重建。"
            }
        }
        $document = [ordered]@{ entries = @($entries) + @($entry) }
        $temporary = "$listPath.tmp"
        [IO.File]::WriteAllText($temporary, (ConvertTo-Json -InputObject $document -Depth 5), (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
        Move-Item -LiteralPath $temporary -Destination $listPath -Force
    }
    finally { $lock.Dispose() }
}
catch {
    Stop-Registration "無法寫入清單：$($_.Exception.Message)" 2
}

$scope = if ($entry.line) { "工作線「$($entry.line)」結案前有效" } else { "登記後 $($script:LineLessHours) 小時內有效" }
Write-Output "已登記 $(@($approvals).Count) 項，$scope。"
foreach ($item in @($approvals)) { Write-Output "- $($item.tool) $($item.name) $($item.version)（$($item.source)）" }
exit 0
