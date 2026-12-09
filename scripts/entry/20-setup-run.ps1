#Requires -Version 7.0
# 入口命令（wing-ai）的 Setup 檢查：以子行程執行 Setup-AIGlobalConfig.ps1 -Check -AsJson，解析並分類不符項目。
# 只讀，由分派器、pull 提醒 hook（.githooks\Show-SetupReminder.ps1）與測試以 dot-source 載入；提權與寫入在 25-elevate.ps1，hook 不載入該檔。

# Setup 重跑後可以修正的類別。其餘類別（含未列於此表的新類別）需要使用者手動處理，不因它們提權。
$script:EntrySetupFixableCategory = @(
    'tool-dir', 'link', 'orphan', 'plugin-marketplace', 'plugin', 'legacy-hook', 'claude-settings',
    'git-hooks-path', 'git-excludes', 'codex-profile-link', 'codex-profile-orphan', 'codex-mcp-command', 'entry-path'
)

$script:EntrySetupCategoryLabel = @{
    'prerequisite'            = '前置軟體'
    'long-paths'              = 'Windows 長路徑'
    'config-root'             = '設定來源檔案'
    'tool-dir'                = '工具目錄'
    'link'                    = '符號連結'
    'orphan'                  = '斷鍊孤兒'
    'plugin-marketplace'      = 'Claude plugin marketplace'
    'plugin'                  = 'Claude plugin'
    'legacy-hook'             = '舊 hook 註冊'
    'claude-settings'         = 'Claude settings.json 共用設定'
    'git-hooks-path'          = 'Git core.hooksPath'
    'git-excludes'            = 'Git core.excludesFile'
    'entry-path'              = '入口命令（使用者 PATH）'
    'codex-machine'           = 'Codex 派工帳號登記'
    'codex-profile-generated' = 'Codex 檔位產生檔'
    'codex-profile-link'      = 'Codex 檔位設定檔連結'
    'codex-profile-orphan'    = 'Codex 帳號目錄的斷鍊檔位連結'
    'codex-mcp-command'       = 'Codex 帳號的 MCP 指令'
    'agy-cli'                 = 'Antigravity（agy）安裝'
    'agy-permissions'         = 'Antigravity 全域權限設定'
    'agy-legacy-link'         = 'Antigravity 殘留舊設定連結'
}

function Invoke-EntrySetupCheck {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$PwshPath,
        [int]$TimeoutSeconds = 120
    )

    # 回傳 ExitCode、Result（解析後的 JSON）、Error（空、timeout、parse、exit-<碼>）、RawOutput。
    $setupPath = Join-Path $RepoRoot 'scripts\Setup-AIGlobalConfig.ps1'
    $command = '[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); & ''' + $setupPath.Replace("'", "''") + ''' -Check -AsJson; exit $LASTEXITCODE'
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $PwshPath
    foreach ($argument in @('-NoProfile', '-NonInteractive', '-Command', $command)) { $startInfo.ArgumentList.Add($argument) }
    $startInfo.WorkingDirectory = $RepoRoot
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $startInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $process.StandardInput.Close()
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            try { $process.Kill($true) } catch { }
            return [pscustomobject]@{ ExitCode = -1; Result = $null; Error = 'timeout'; RawOutput = '' }
        }
        $process.WaitForExit()
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        $exitCode = $process.ExitCode
    }
    finally { $process.Dispose() }

    $raw = ($stdout + $stderr).Trim()
    $result = $null
    try { $result = $stdout | ConvertFrom-Json -ErrorAction Stop }
    catch { return [pscustomobject]@{ ExitCode = $exitCode; Result = $null; Error = 'parse'; RawOutput = $raw } }
    if ($null -eq $result -or $null -eq $result.PSObject.Properties['items'] -or $null -eq $result.PSObject.Properties['allOk']) {
        return [pscustomobject]@{ ExitCode = $exitCode; Result = $null; Error = 'parse'; RawOutput = $raw }
    }
    $errorText = if ($exitCode -eq 0 -or $exitCode -eq 1) { '' } else { 'exit-' + $exitCode }
    return [pscustomobject]@{ ExitCode = $exitCode; Result = $result; Error = $errorText; RawOutput = $raw }
}

function Get-EntrySetupIssue {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Result)

    # 回傳 status 不是 ok 的項目，每筆加上 Fixable（Setup 重跑可修正者為 true）。
    $found = foreach ($item in @($Result.items)) {
        if ($item.status -ceq 'ok') { continue }
        $fixable = $script:EntrySetupFixableCategory -ccontains [string]$item.category
        Add-Member -InputObject $item -NotePropertyName 'Fixable' -NotePropertyValue $fixable -Force -PassThru
    }
    return @($found)
}

function Format-EntrySetupIssue {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Issue)

    $userProfile = [string]$env:USERPROFILE
    foreach ($item in $Issue) {
        $categoryName = if ($script:EntrySetupCategoryLabel.ContainsKey([string]$item.category)) { $script:EntrySetupCategoryLabel[[string]$item.category] } else { [string]$item.category }
        $path = [string]$item.path
        if (-not [string]::IsNullOrEmpty($userProfile)) { $path = $path.Replace($userProfile, '~') }
        $line = '  [' + $item.label + '] ' + $categoryName + ' ' + $path
        if (-not $item.Fixable) { $line += '（Setup 無法修正，需手動處理）' }
        Write-Host $line
    }
}
