#Requires -Version 7.0
<#
.SYNOPSIS
逐一以子行程循序執行 scripts\tests\ 下符合樣式的非 live 測試，加總耗時。

.DESCRIPTION
預設樣式 Test-*.ps1 涵蓋 scripts\tests\ 第一層的全部非 live 測試；Invoke-*Live.ps1 與本檔不符合樣式，不會列入。
全部通過且總耗時小於 TimeLimitSeconds 時結束碼 0，否則結束碼 1。
任一檔案超過剩餘時間時終止該檔與其子行程並判為 TIMEOUT。這些測試都不呼叫服務端。
測試的環境前置不足（Node.js、git、codex、Windows PowerShell 5.1）時該檔判為 FAIL，不自動略過；以 Exclude 明確排除。缺少 Symbolic Link 權限或未啟用長路徑時，由各測試檔自行以 SKIP 略過相關案例。
每檔輸出一行 PASS、FAIL 或 TIMEOUT，全部通過時最後一行為 ALL PASSED，沒有任何檔案符合時輸出 NO TESTS MATCHED。

.PARAMETER Filter
列出測試檔的檔名樣式，預設 Test-*.ps1。

.PARAMETER Exclude
要排除的檔名，支援萬用字元。以 pwsh -File 呼叫時，多個檔名以逗號相連且不留空白（例如 -Exclude Test-A.ps1,Test-B.ps1）。

.PARAMETER TimeLimitSeconds
全部測試的總時限（秒），預設 3600。

.EXAMPLE
pwsh -NoProfile -File scripts\tests\Invoke-TestSuite.ps1

.EXAMPLE
pwsh -NoProfile -File scripts\tests\Invoke-TestSuite.ps1 -Filter 'Test-CodexRun*.ps1'

.EXAMPLE
pwsh -NoProfile -File scripts\tests\Invoke-TestSuite.ps1 -Filter 'Test-AgyRun*.ps1'

.EXAMPLE
pwsh -NoProfile -File scripts\tests\Invoke-TestSuite.ps1 -Exclude Test-CodexRunSandbox.ps1,Test-QuickInstall.ps1
#>
[CmdletBinding()]
param(
    [string]$Filter = 'Test-*.ps1',

    [string[]]$Exclude = @(),

    [ValidateRange(10, 14400)]
    [int]$TimeLimitSeconds = 3600
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

# pwsh -File 會把 -Exclude a,b 當成單一字串 'a,b' 傳入（寫成 'a','b' 時連引號一併保留），這裡一律以逗號再切開並去掉引號。
$excludePattern = @($Exclude | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().Trim([char[]]@("'", '"')) } | Where-Object { $_ -ne '' })
$files = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter $Filter -File | Where-Object {
        $name = $_.Name
        -not @($excludePattern | Where-Object { $name -like $_ })
    } | Sort-Object -Property Name)
if ($files.Count -eq 0) {
    Write-Output ('NO TESTS MATCHED ' + $Filter)
    exit 1
}

$hostPath = [Environment]::ProcessPath
$total = [Diagnostics.Stopwatch]::StartNew()
$results = New-Object 'System.Collections.Generic.List[object]'

foreach ($file in $files) {
    $remaining = $TimeLimitSeconds - $total.Elapsed.TotalSeconds
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $hostPath
    foreach ($item in @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $file.FullName)) { [void]$startInfo.ArgumentList.Add($item) }
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
    $startInfo.StandardErrorEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    $null = $process.Start()
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $timedOut = $false
    if ($remaining -le 0 -or -not $process.WaitForExit([int][Math]::Max(1, $remaining * 1000))) {
        $timedOut = $true
        try { $process.Kill($true) } catch { $null = $_ }
        # 終止後最多再等 10 秒，不無限期阻塞。
        $null = $process.WaitForExit(10000)
    }
    else {
        $process.WaitForExit()
    }
    $exitCode = if ($process.HasExited) { $process.ExitCode } else { -1 }
    # 孫行程若握著輸出管線，Task.Result 會無限期阻塞。只在兩個工作都完成時才取結果，逾時的輸出直接放棄。
    $drained = [System.Threading.Tasks.Task]::WaitAll(@($stdoutTask, $stderrTask), 5000)
    $output = if ($drained) { $stdoutTask.Result + $stderrTask.Result } else { '（輸出管線未在 5 秒內關閉，略過輸出）' }
    $process.Dispose()
    $stopwatch.Stop()
    $status = if ($timedOut) { 'TIMEOUT' } elseif ($exitCode -eq 0) { 'PASS' } else { 'FAIL' }
    $results.Add([pscustomobject]@{ Name = $file.Name; Status = $status; ExitCode = $exitCode; Seconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 1) })
    Write-Output ('{0} {1} exit={2} {3}s' -f $status, $file.Name, $exitCode, [math]::Round($stopwatch.Elapsed.TotalSeconds, 1))
    if ($status -ne 'PASS') {
        $lines = @($output -split '\r?\n' | Where-Object { $_ -match '^FAIL |^Error|例外|錯誤' } | Select-Object -First 15)
        foreach ($line in $lines) { Write-Output ('  ' + $line) }
    }
}

$total.Stop()
$failed = @($results | Where-Object { $_.Status -ne 'PASS' })
$overTime = $total.Elapsed.TotalSeconds -ge $TimeLimitSeconds
Write-Output ('TOTAL {0}s，檔案 {1} 個，失敗 {2} 個，時限 {3}s' -f [math]::Round($total.Elapsed.TotalSeconds, 1), $results.Count, $failed.Count, $TimeLimitSeconds)
if ($failed.Count -gt 0 -or $overTime) {
    foreach ($item in $failed) { Write-Output ('FAILED: ' + $item.Name + ' (' + $item.Status + ', ' + $item.Seconds + 's)') }
    if ($overTime) { Write-Output ('FAILED: 總耗時超過 ' + $TimeLimitSeconds + ' 秒') }
    exit 1
}
Write-Output 'ALL PASSED'
exit 0
