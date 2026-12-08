#Requires -Version 7.0
[CmdletBinding()]
param()

# agy 全域權限設定的唯讀檢查（lib\agy-settings.ps1）：寫入類 allow 規則的辨識與路徑推導。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $scriptsRoot 'lib\agy-settings.ps1')

function New-SettingsEnvironment {
    param([string]$Name, [object]$SettingsJson, [object]$ConfigJson)
    $root = New-TestDirectory -Name $Name
    $settings = Join-Path $root 'antigravity-cli\settings.json'
    $config = Join-Path $root 'config\config.json'
    if ($null -ne $SettingsJson) { Write-TestUtf8 -Path $settings -Text $SettingsJson }
    if ($null -ne $ConfigJson) { Write-TestUtf8 -Path $config -Text $ConfigJson }
    return [pscustomobject]@{ Root = $root; Settings = $settings; Config = $config }
}

Test-Case 'S01 家目錄預設路徑：settings 與 config 位置' {
    $paths = Get-AgySettingsPath -UserProfile 'C:\Users\x'
    Assert-Equal 'C:\Users\x\.gemini\antigravity-cli\settings.json' $paths.settings
    Assert-Equal 'C:\Users\x\.gemini\config\config.json' $paths.config
}
Test-Case 'S02 指定 settings 路徑時 config 取其上兩層下的 config\config.json' {
    # Split-Path 會檢查磁碟機是否存在，因此以測試自己的暫存目錄（必然位於存在的磁碟機）當根，不寫死磁碟機代號。
    $root = New-TestDirectory -Name 's02'
    $settingsPath = Join-Path $root 'antigravity-cli\settings.json'
    $paths = Get-AgySettingsPath -SettingsPath $settingsPath
    Assert-Equal $settingsPath $paths.settings
    Assert-Equal (Join-Path $root 'config\config.json') $paths.config
}
Test-Case 'S03 兩個檔案都不存在：ok' {
    $env1 = New-SettingsEnvironment -Name 's03' -SettingsJson $null -ConfigJson $null
    $result = Test-AgyPermissionSettings -SettingsPath $env1.Settings
    Assert-Equal 'ok' $result.status
    Assert-Equal 0 @($result.findings).Count
    Assert-Equal @('absent', 'absent') @($result.files | ForEach-Object { $_.state })
}
Test-Case 'S04 allow 只有唯讀規則：ok' {
    $env1 = New-SettingsEnvironment -Name 's04' -SettingsJson '{"permissions":{"allow":["read_file(*)","read_url(https://example.com/*)"]}}' -ConfigJson $null
    Assert-Equal 'ok' (Test-AgyPermissionSettings -SettingsPath $env1.Settings).status
}
Test-Case 'S05 write_file、command、unsandboxed 規則：mismatch、write-class' {
    foreach ($rule in @('write_file(*)', 'command(git status)', 'unsandboxed(*)', 'WRITE_FILE(C:/x)')) {
        $env1 = New-SettingsEnvironment -Name 's05' -SettingsJson ('{"permissions":{"allow":["' + $rule + '"]}}') -ConfigJson $null
        $result = Test-AgyPermissionSettings -SettingsPath $env1.Settings
        Assert-Equal 'mismatch' $result.status ($rule + ' 應為 mismatch')
        Assert-Equal 'write-class' $result.findings[0].reason
        Assert-Equal $rule $result.findings[0].rule
    }
}
Test-Case 'S06 mcp 規則（目標不在唯讀清單）視為寫入類' {
    $env1 = New-SettingsEnvironment -Name 's06' -SettingsJson '{"permissions":{"allow":["mcp(server.tool)"]}}' -ConfigJson $null
    $result = Test-AgyPermissionSettings -SettingsPath $env1.Settings
    Assert-Equal 'mismatch' $result.status
    Assert-Equal 'write-class' $result.findings[0].reason
}
Test-Case 'S07 無法辨識的動作與非字串項目：mismatch、unknown-action' {
    $env1 = New-SettingsEnvironment -Name 's07' -SettingsJson '{"permissions":{"allow":["execute_url(*)", 42]}}' -ConfigJson $null
    $result = Test-AgyPermissionSettings -SettingsPath $env1.Settings
    Assert-Equal 'mismatch' $result.status
    Assert-Equal @('unknown-action', 'unknown-action') @($result.findings | ForEach-Object { $_.reason })
}
Test-Case 'S08 config.json 的 userSettings.permissions.allow 與頂層 permissions.allow 都會檢查' {
    $env1 = New-SettingsEnvironment -Name 's08' -SettingsJson $null -ConfigJson '{"userSettings":{"permissions":{"allow":["command(*)"]}},"permissions":{"allow":["write_file(*)"]}}'
    $result = Test-AgyPermissionSettings -SettingsPath $env1.Settings
    Assert-Equal 'mismatch' $result.status
    Assert-Equal 2 @($result.findings).Count
    Assert-True (@($result.findings | ForEach-Object { $_.file } | Select-Object -Unique)[0] -ceq $env1.Config) 'finding 應指出 config.json'
}
Test-Case 'S09 檔案無法解析且沒有 mismatch 證據：unknown' {
    $env1 = New-SettingsEnvironment -Name 's09' -SettingsJson '{ not json' -ConfigJson $null
    $result = Test-AgyPermissionSettings -SettingsPath $env1.Settings
    Assert-Equal 'unknown' $result.status
    Assert-Equal 'unparseable' $result.files[0].state
}
Test-Case 'S10 一個檔案無法解析、另一個檔案有寫入類規則：仍為 mismatch' {
    $env1 = New-SettingsEnvironment -Name 's10' -SettingsJson '{ not json' -ConfigJson '{"permissions":{"allow":["write_file(*)"]}}'
    Assert-Equal 'mismatch' (Test-AgyPermissionSettings -SettingsPath $env1.Settings).status
}
Test-Case 'S11 allow 不是陣列：視為無法解析' {
    $env1 = New-SettingsEnvironment -Name 's11' -SettingsJson '{"permissions":{"allow":"write_file(*)"}}' -ConfigJson $null
    Assert-Equal 'unknown' (Test-AgyPermissionSettings -SettingsPath $env1.Settings).status
}
Test-Case 'S12 deny 規則不列入檢查，沒有 permissions 區段為 ok' {
    $env1 = New-SettingsEnvironment -Name 's12' -SettingsJson '{"permissions":{"deny":["write_file(*)"]},"theme":"dark"}' -ConfigJson '{"userSettings":{"x":1}}'
    Assert-Equal 'ok' (Test-AgyPermissionSettings -SettingsPath $env1.Settings).status
}
Test-Case 'S13 檔案開頭有 BOM 仍可解析' {
    $env1 = New-SettingsEnvironment -Name 's13' -SettingsJson ([string][char]0xFEFF + '{"permissions":{"allow":["command(*)"]}}') -ConfigJson $null
    Assert-Equal 'mismatch' (Test-AgyPermissionSettings -SettingsPath $env1.Settings).status
}
Test-Case 'S14 檢查不寫入任何檔案（前後雜湊相同）' {
    $env1 = New-SettingsEnvironment -Name 's14' -SettingsJson '{"permissions":{"allow":["command(*)"]}}' -ConfigJson '{"permissions":{"allow":["read_file(*)"]}}'
    $before = @((Get-FileHash -LiteralPath $env1.Settings).Hash, (Get-FileHash -LiteralPath $env1.Config).Hash)
    $null = Test-AgyPermissionSettings -SettingsPath $env1.Settings
    Assert-Equal $before @((Get-FileHash -LiteralPath $env1.Settings).Hash, (Get-FileHash -LiteralPath $env1.Config).Hash)
    Assert-Equal 2 @(Get-ChildItem -LiteralPath $env1.Root -Recurse -File).Count
}

exit (Complete-TestRun)
