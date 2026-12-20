#Requires -Version 7.0
# 線狀態彙整的各線派工 token 彙整函式。只定義函式，不單獨執行；由 Get-LineStatus.ps1 依檔名排序 dot-source，
# 使用同一次載入的其他 line-status 函式，以及 Get-LineStatus.ps1 設定的 $script: 狀態。
# token 數值只供面板顯示，不參與任何派工判定。

function Get-LineDispatchToken {
    param(
        [Parameter(Mandatory)]
        [string]$Root,

        [Parameter(Mandatory)]
        [string]$LineSlug,

        [bool]$Closed = $false
    )

    # 已結案的線不彙整；Get-LineCost.ps1 缺檔、執行失敗、輸出無法解析或沒有可加總的用量時回傳 $null。
    if ($Closed) { return $null }
    try {
        $costScript = Join-Path -Path $script:LineStatusScriptRoot -ChildPath 'Get-LineCost.ps1'
        if (-not (Test-Path -LiteralPath $costScript -PathType Leaf)) { return $null }
        # 以同一個行程的子腳本呼叫，不為每條線另外啟動 pwsh；失敗時 Get-LineCost.ps1 不輸出 JSON，解析不到即視為沒有資料。
        $stdout = & $costScript -WorkRoot $Root -LineSlug $LineSlug 2>$null
        if ($null -eq $stdout) { return $null }
        $cost = ($stdout -join "`n") | ConvertFrom-Json
        $totals = Get-ObjectValue -Object (Get-ObjectValue -Object $cost -Name 'codex') -Name 'totals'
        if ($null -eq $totals) { return $null }
        $runsWithUsage = Get-ObjectValue -Object $totals -Name 'runs_with_usage'
        if ($null -eq $runsWithUsage -or [long]$runsWithUsage -le 0) { return $null }
        $inputTokens = Get-ObjectValue -Object $totals -Name 'input_tokens'
        $cachedTokens = Get-ObjectValue -Object $totals -Name 'cached_input_tokens'
        $outputTokens = Get-ObjectValue -Object $totals -Name 'output_tokens'
        if ($null -eq $inputTokens -or $null -eq $cachedTokens -or $null -eq $outputTokens) { return $null }
        return [pscustomobject][ordered]@{
            inputTokens       = [long]$inputTokens
            cachedInputTokens = [long]$cachedTokens
            outputTokens      = [long]$outputTokens
            incomplete        = [bool](Get-ObjectValue -Object $totals -Name 'usage_incomplete')
        }
    }
    catch {
        return $null
    }
}
