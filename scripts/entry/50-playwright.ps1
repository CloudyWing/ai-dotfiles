#Requires -Version 7.0
# wing-ai mcp 的 Playwright MCP 前置：Node.js（主版號 20 以上）、npx 與 Google Chrome。缺少時經 winget 安裝，每一項安裝前都先詢問。
# 外部命令一律經 Get-EntryApplicationPath 解析；測試以 PATH 前置假執行檔，並以 -PathRefresh（scriptblock）取代重新載入 PATH 的動作，正式呼叫不帶。
# Chrome 的位置取自 ProgramFiles、ProgramFiles(x86) 與 LOCALAPPDATA 環境變數；測試接縫 AI_AGENTS_CHROME_BASE_DIRS（以分號分隔的目錄）設定時取代這三個來源。

function Get-EntryNodeMajorVersion {
    [CmdletBinding()]
    param()

    # node --version 輸出 v<主版號>.<次版號>.<修訂號>；找不到 node 或輸出無法判讀時回傳 $null。
    $node = Get-EntryApplicationPath -Name 'node'
    if ([string]::IsNullOrWhiteSpace($node)) { return $null }
    try { $text = (& $node --version 2>$null | Out-String).Trim() }
    catch { return $null }
    $match = [regex]::Match($text, '^v(\d+)\.')
    if (-not $match.Success) { return $null }
    return [int]$match.Groups[1].Value
}

function Test-EntryChromeInstalled {
    [CmdletBinding()]
    param()

    $candidate = New-Object 'System.Collections.Generic.List[string]'
    $bases = if ([string]::IsNullOrWhiteSpace($env:AI_AGENTS_CHROME_BASE_DIRS)) { @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA) } else { @($env:AI_AGENTS_CHROME_BASE_DIRS -split ';') }
    foreach ($base in $bases) {
        if (-not [string]::IsNullOrWhiteSpace($base)) { $candidate.Add((Join-Path $base 'Google\Chrome\Application\chrome.exe')) }
    }
    foreach ($path in $candidate) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { return $true }
    }
    return $false
}

function Invoke-EntryWingetInstall {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [Parameter(Mandatory)][string]$DisplayName
    )

    # 回傳 declined（使用者不同意）、installed 或 failed。
    Write-Host ('將以 winget 安裝 ' + $DisplayName + '（' + $PackageId + '）')
    if (-not (Read-EntryConfirmation -Prompt ('是否安裝 ' + $DisplayName + '？'))) { return 'declined' }
    $winget = Get-EntryApplicationPath -Name 'winget'
    if ([string]::IsNullOrWhiteSpace($winget)) { return 'failed' }
    $global:LASTEXITCODE = 0
    & $winget install --id $PackageId -e --source winget | Out-Host
    if ($LASTEXITCODE -eq 0) { return 'installed' }
    Write-Host ($DisplayName + ' 安裝失敗，結束碼 ' + $LASTEXITCODE + '。')
    return 'failed'
}

function Invoke-EntryPlaywrightSetup {
    [CmdletBinding()]
    param([scriptblock]$PathRefresh)

    # 回傳前置是否齊備（true 才可登記 Playwright MCP）。
    if ($null -eq $PathRefresh) { $PathRefresh = { Update-EntryProcessPath } }
    $winget = Get-EntryApplicationPath -Name 'winget'
    if ([string]::IsNullOrWhiteSpace($winget)) {
        Write-Host '找不到 winget，無法安裝 Playwright 需要的 Node.js 與 Chrome。請安裝「應用程式安裝程式」（App Installer）後重試，或手動安裝 Node.js 20 以上與 Google Chrome。'
        Write-Host '未登記 Playwright MCP。'
        return $false
    }

    $problem = $false
    $nodeMajor = Get-EntryNodeMajorVersion
    if ($null -eq $nodeMajor -or $nodeMajor -lt 20) {
        if ($null -eq $nodeMajor) { Write-Host '找不到 Node.js。' } else { Write-Host ('Node.js 版本為 ' + $nodeMajor + '，低於需要的 20。') }
        $nodeResult = Invoke-EntryWingetInstall -PackageId 'OpenJS.NodeJS.LTS' -DisplayName 'Node.js LTS'
        if ($nodeResult -cne 'installed') { $problem = $true }
    }
    if (-not (Test-EntryChromeInstalled)) {
        Write-Host '找不到 Google Chrome。'
        $chromeResult = Invoke-EntryWingetInstall -PackageId 'Google.Chrome' -DisplayName 'Google Chrome'
        if ($chromeResult -cne 'installed') { $problem = $true }
    }
    if ($problem) {
        Write-Host '未登記 Playwright MCP。'
        return $false
    }

    & $PathRefresh
    $missing = New-Object 'System.Collections.Generic.List[string]'
    $recheckedMajor = Get-EntryNodeMajorVersion
    if ($null -eq $recheckedMajor -or $recheckedMajor -lt 20) { $missing.Add('Node.js 20 以上') }
    if ([string]::IsNullOrWhiteSpace((Get-EntryApplicationPath -Name 'npx'))) { $missing.Add('npx') }
    if (-not (Test-EntryChromeInstalled)) { $missing.Add('Google Chrome') }
    if ($missing.Count -gt 0) {
        Write-Host ('安裝後仍找不到：' + ($missing -join '、') + '。請開新的 pwsh 視窗後重試。')
        Write-Host '未登記 Playwright MCP。'
        return $false
    }
    return $true
}
