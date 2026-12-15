#Requires -Version 7.0
# agy 全域權限設定的唯讀檢查。入口（Invoke-AgyRun.ps1 的前置檢查）與 Setup 的 -Check（lib\setup-check.ps1）共用本檔，
# 兩者不各自實作寫入類規則的辨識。
# 本檔只定義函式，載入時不設定任何變數，不載入其他檔案，也不依賴 run-common 或 codex-run 的任何函式。
# 只讀檔，不寫檔、不刪檔、不啟動外部行程、不呼叫網路、不讀取環境變數。

function Get-AgySettingsPath {
    [CmdletBinding()]
    param(
        # 使用者家目錄。省略時取目前使用者的家目錄。
        [string]$UserProfile = [Environment]::GetFolderPath('UserProfile'),

        # 覆寫 settings.json 的路徑（測試與診斷用）。省略時為 <家目錄>\.gemini\antigravity-cli\settings.json。
        [string]$SettingsPath
    )

    # 回傳 { settings; config }。config 為與 antigravity-cli 同層的 config\config.json（共用 permissions 的存放處）。
    # 指定 SettingsPath 時，config 取其上兩層下的 config\config.json（SettingsPath 位於 <根>\antigravity-cli\settings.json 的結構下）。
    if ([string]::IsNullOrWhiteSpace($SettingsPath)) {
        $gemini = Join-Path $UserProfile '.gemini'
        return [pscustomobject]@{
            settings = Join-Path $gemini 'antigravity-cli\settings.json'
            config = Join-Path $gemini 'config\config.json'
        }
    }
    $cliDirectory = Split-Path -Parent $SettingsPath
    $root = if ([string]::IsNullOrEmpty($cliDirectory)) { '' } else { Split-Path -Parent $cliDirectory }
    return [pscustomobject]@{
        settings = $SettingsPath
        config = $(if ([string]::IsNullOrEmpty($root)) { 'config\config.json' } else { Join-Path $root 'config\config.json' })
    }
}

function Get-AgyPermissionRuleClass {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Rule
    )

    # allow 規則的分類。回傳 write（寫入類）、read（唯讀已知動作）或 unknown（無法辨識，視為不安全）。
    # 寫入類：以 write_file(、command(、unsandboxed( 開頭，以及 mcp( 開頭且目標不在唯讀已知工具清單者。
    # 唯讀已知動作：read_file(、read_url(。其他動作（含 execute_url( 與非字串項目）一律為 unknown。
    if ($Rule -isnot [string] -or [string]::IsNullOrWhiteSpace($Rule)) { return 'unknown' }
    $text = $Rule.Trim()
    if ($text -imatch '^(write_file|command|unsandboxed)\(') { return 'write' }
    if ($text -imatch '^mcp\((?<target>.*)\)\s*$') {
        $readOnlyMcpTool = @()
        if ($readOnlyMcpTool -contains $Matches['target']) { return 'read' }
        return 'write'
    }
    if ($text -imatch '^(read_file|read_url)\(') { return 'read' }
    return 'unknown'
}

function Read-AgyPermissionAllow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        # settings 為 permissions.allow；config 另含 userSettings.permissions.allow（共用 permissions）。
        [Parameter(Mandatory)]
        [ValidateSet('settings', 'config')]
        [string]$Kind
    )

    # 回傳 { state; rules }。state 為 absent（檔案不存在）、ok、unparseable（無法解析為 JSON 物件，或 allow 不是陣列）。
    if (-not [IO.File]::Exists($Path)) { return [pscustomobject]@{ state = 'absent'; rules = @() } }
    try {
        $text = [IO.File]::ReadAllText($Path, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
        if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
        $document = ConvertFrom-Json -InputObject $text -Depth 50
        if ($document -isnot [pscustomobject]) { throw 'not-object' }
        $containers = New-Object 'System.Collections.Generic.List[object]'
        $containers.Add($document)
        if ($Kind -ceq 'config') {
            $userSettings = $document.PSObject.Properties['userSettings']
            if ($null -ne $userSettings -and $userSettings.Value -is [pscustomobject]) { $containers.Add($userSettings.Value) }
        }
        $rules = New-Object 'System.Collections.Generic.List[object]'
        foreach ($container in $containers) {
            $permissions = $container.PSObject.Properties['permissions']
            if ($null -eq $permissions -or $null -eq $permissions.Value) { continue }
            if ($permissions.Value -isnot [pscustomobject]) { throw 'permissions-not-object' }
            $allow = $permissions.Value.PSObject.Properties['allow']
            if ($null -eq $allow -or $null -eq $allow.Value) { continue }
            if ($allow.Value -isnot [array]) { throw 'allow-not-array' }
            foreach ($rule in $allow.Value) { $rules.Add($rule) }
        }
        return [pscustomobject]@{ state = 'ok'; rules = @($rules.ToArray()) }
    }
    catch {
        return [pscustomobject]@{ state = 'unparseable'; rules = @() }
    }
}

function Test-AgyPermissionSettings {
    [CmdletBinding()]
    param(
        # settings.json 的路徑。
        [Parameter(Mandatory)]
        [string]$SettingsPath,

        # config.json 的路徑。省略時依 Get-AgySettingsPath 由 SettingsPath 推得。
        [string]$ConfigPath
    )

    # 回傳 { status; findings; files }。status：ok（兩個檔案都不存在，或 allow 規則都不是寫入類也都可辨識）、
    # mismatch（至少一條 allow 規則為寫入類或無法辨識）、unknown（有檔案無法解析，且沒有 mismatch 的證據）。
    # findings 每項為 { file; rule; reason }，reason 為 write-class 或 unknown-action。files 為每個檢查對象的 { path; state }。
    if ([string]::IsNullOrWhiteSpace($ConfigPath)) { $ConfigPath = [string](Get-AgySettingsPath -SettingsPath $SettingsPath).config }
    $findings = New-Object 'System.Collections.Generic.List[object]'
    $files = New-Object 'System.Collections.Generic.List[object]'
    $anyUnparseable = $false
    foreach ($target in @(@($SettingsPath, 'settings'), @($ConfigPath, 'config'))) {
        $read = Read-AgyPermissionAllow -Path ([string]$target[0]) -Kind ([string]$target[1])
        $files.Add([pscustomobject]@{ path = [string]$target[0]; state = [string]$read.state })
        if ($read.state -ceq 'unparseable') { $anyUnparseable = $true; continue }
        foreach ($rule in @($read.rules)) {
            $class = Get-AgyPermissionRuleClass -Rule $rule
            if ($class -ceq 'read') { continue }
            $findings.Add([pscustomobject]@{ file = [string]$target[0]; rule = $(if ($rule -is [string]) { [string]$rule } else { ConvertTo-Json -InputObject $rule -Compress -Depth 3 }); reason = $(if ($class -ceq 'write') { 'write-class' } else { 'unknown-action' }) })
        }
    }
    $status = if ($findings.Count -gt 0) { 'mismatch' } elseif ($anyUnparseable) { 'unknown' } else { 'ok' }
    return [pscustomobject]@{ status = $status; findings = @($findings.ToArray()); files = @($files.ToArray()) }
}
