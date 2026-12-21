#Requires -Version 7.0
# 測試共用的等待條件函式。由測試腳本與 TestHelpers.ps1 dot-source，不單獨執行，檔名刻意不符 Test-*.ps1。

function Wait-TestCondition {
    # 輪詢條件直到成立或逾時：成立回傳 $true，逾時回傳 $false，由呼叫端自行斷言。條件腳本區塊擲出的例外視為不成立。
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][scriptblock]$Condition,
        [Parameter(Mandatory)][ValidateRange(0, 3600)][double]$TimeoutSeconds,
        [ValidateRange(10, 60000)][int]$IntervalMilliseconds = 100
    )

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ($true) {
        $satisfied = $false
        try { $satisfied = [bool](& $Condition) } catch { $satisfied = $false }
        if ($satisfied) { return $true }
        if ([DateTime]::UtcNow -ge $deadline) { return $false }
        Start-Sleep -Milliseconds $IntervalMilliseconds
    }
}
