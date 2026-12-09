#Requires -Version 7.0
# 提權包裝：在提權行程內執行 Setup-AIGlobalConfig.ps1，輸出同時寫入記錄檔，結束碼以 ASCII 寫入 <LogPath>.exit。
# 由 25-elevate.ps1 的 Invoke-EntryElevatedSetup 啟動；Setup 位於本檔上一層目錄（scripts\）。
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$LogPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$setupPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Setup-AIGlobalConfig.ps1'
$exitCode = 1
try {
    $global:LASTEXITCODE = 0
    & $setupPath *>&1 | ForEach-Object { $_.ToString() } | Tee-Object -LiteralPath $LogPath
    $exitCode = $LASTEXITCODE
}
catch {
    [System.IO.File]::AppendAllText($LogPath, ($_ | Out-String), (New-Object System.Text.UTF8Encoding($false)))
    $exitCode = 1
}
finally {
    [System.IO.File]::WriteAllText($LogPath + '.exit', [string]$exitCode, [System.Text.Encoding]::ASCII)
}
exit $exitCode
