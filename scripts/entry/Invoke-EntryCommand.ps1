#Requires -Version 7.0
# 入口命令（wing-ai）的分派器：依第一個引數選子命令，其餘引數原樣轉送。
# 不宣告 param 也不加 [CmdletBinding()]，以 $args 取值：分派器的職責是無損轉送任意腳本的參數，
# 宣告 param 會吃掉 -WhatIf、-Verbose 等共通參數，或使單一引數與具名參數在轉送時遺失參數名稱，與直接執行目標腳本的結果不同。
# 轉送寫法固定為下列 $forward 兩行，不得改用 $a, $b = $args、List[object] 複製或 ValueFromRemainingArguments。
# 環境變數 AI_AGENTS_ENTRY_SCRIPT_ROOT 只供測試：有值時，原樣轉送的 8 支腳本改以該目錄為根目錄解析（預設為 <repo>\scripts）。

$command = if ($args.Count -gt 0) { [string]$args[0] } else { '' }
$forward = if ($args.Count -gt 1) { ,@($args[1..($args.Count - 1)]) } else { ,@() }

foreach ($entryFile in @(Get-ChildItem -LiteralPath $PSScriptRoot -File | Where-Object { $_.Name -match '^\d\d-.*\.ps1$' } | Sort-Object Name)) {
    . $entryFile.FullName
}

# 原樣轉送的腳本：名稱即腳本檔名（不含 .ps1）。
$passThroughCommand = @(
    'Register-McpServer'
    'New-CodexDispatchAccount'
    'Clear-CodexAccountHealth'
    'Clear-AgyHealth'
    'Get-LineCost'
    'Get-ClaudeSessionUsage'
    'Invoke-WorkOverviewCleanup'
    'Get-MemoryInventory'
)
$internalCommand = [ordered]@{
    'install'     = '在新電腦完成 Setup 與入口註冊（提權執行 Setup）'
    'update'      = 'git pull --rebase 後以 Setup -Check 判定，需要時提權重跑 Setup'
    'mcp'         = '以命令列問答登記 MCP 伺服器（mcp-lab、infra-lab、flaui、playwright）'
    'login-state' = '以 Playwright codegen 登入受測程式並存下登入狀態檔'
}

function Show-EntryUsage {
    Write-Host 'wing-ai <子命令> [引數...]'
    Write-Host ''
    Write-Host '內建子命令：'
    foreach ($name in $internalCommand.Keys) { Write-Host ('  {0,-28} {1}' -f $name, $internalCommand[$name]) }
    Write-Host ''
    Write-Host '原樣轉送到 scripts 目錄的腳本（參數與直接執行該腳本相同）：'
    foreach ($name in $passThroughCommand) { Write-Host ('  ' + $name) }
    Write-Host ''
    Write-Host '  help                         顯示本說明'
}

$global:LASTEXITCODE = 0
if ([string]::IsNullOrEmpty($command)) {
    Show-EntryUsage
    exit 1
}
if ($command -ieq 'help') {
    Show-EntryUsage
    exit 0
}

$internalMatch = @($internalCommand.Keys | Where-Object { $_ -ieq $command })
if ($internalMatch.Count -eq 1) {
    $result = switch ($internalMatch[0]) {
        'install' { @(Invoke-EntryInstall @forward) }
        'update' { @(Invoke-EntryUpdate @forward) }
        'mcp' { @(Invoke-EntryMcpPrompt @forward) }
        'login-state' { @(Invoke-EntryLoginState @forward) }
    }
    if (@($result).Count -eq 0 -or @($result)[-1] -isnot [int]) { exit 1 }
    exit @($result)[-1]
}

$passThroughMatch = @($passThroughCommand | Where-Object { $_ -ieq $command })
if ($passThroughMatch.Count -eq 1) {
    $scriptRoot = if ([string]::IsNullOrWhiteSpace($env:AI_AGENTS_ENTRY_SCRIPT_ROOT)) { Split-Path -Parent $PSScriptRoot } else { $env:AI_AGENTS_ENTRY_SCRIPT_ROOT }
    $scriptPath = Join-Path $scriptRoot ($passThroughMatch[0] + '.ps1')
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
        Write-Host ('找不到腳本：' + $scriptPath)
        exit 1
    }
    $global:LASTEXITCODE = 0
    & $scriptPath @forward
    exit $LASTEXITCODE
}

Write-Host ('未知的子命令 ' + $command)
Show-EntryUsage
exit 1
