#Requires -Version 7.0
# 入口命令（wing-ai）的提權：判定目前行程是否提權、以 UAC 提權執行 Setup。
# 由分派器與測試載入；pull 提醒 hook 不載入本檔。
# 提權行程的輸出寫入暫存記錄檔，結束後由本行程印出並刪除記錄檔與結束碼旁檔。

function Test-EntryProcessElevated {
    [CmdletBinding()]
    param()

    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-EntryElevatedSetup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$PwshPath,
        [switch]$Elevate,
        [scriptblock]$ProcessStarter
    )

    # 回傳 Status（completed、declined、failed）、ExitCode、LogPath。
    # -Elevate：以 UAC 提權啟動；未帶時（目前行程已提權）直接啟動同一個包裝腳本。
    # -ProcessStarter：測試接縫，以 (PwshPath, 引數字串, 是否提權) 取代實際啟動行程；未提供時走正式路徑。
    $runnerPath = Join-Path $RepoRoot 'scripts\entry\Invoke-SetupRunner.ps1'
    $stamp = Get-Date -Format 'yyyyMMddHHmmss'
    $logPath = Join-Path ([System.IO.Path]::GetTempPath()) ('ai-agents-setup-' + $stamp + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.log')
    $exitPath = $logPath + '.exit'
    # 每個引數以雙引號包住，路徑含空白時不會被拆開。
    $argumentText = '-NoProfile -ExecutionPolicy Bypass -File "' + $runnerPath + '" -LogPath "' + $logPath + '"'
    $status = 'completed'
    $exitCode = 1
    try {
        if ($null -ne $ProcessStarter) {
            & $ProcessStarter $PwshPath $argumentText ([bool]$Elevate)
        }
        elseif ($Elevate) {
            # Start-Process 會把使用者拒絕 UAC 的 Win32Exception(1223) 包成 InvalidOperationException，
            # 改用 Process.Start 讓 Win32Exception 直接拋出，由下方 catch 判為 declined。
            $startInfo = New-Object System.Diagnostics.ProcessStartInfo
            $startInfo.FileName = $PwshPath
            $startInfo.Arguments = $argumentText
            $startInfo.Verb = 'runas'
            $startInfo.UseShellExecute = $true
            $process = [System.Diagnostics.Process]::Start($startInfo)
            if ($null -ne $process) {
                try { $process.WaitForExit() }
                finally { $process.Dispose() }
            }
        }
        else {
            Start-Process -FilePath $PwshPath -WindowStyle Hidden -Wait -ArgumentList $argumentText
        }
    }
    catch [System.ComponentModel.Win32Exception] {
        if ($_.Exception.NativeErrorCode -eq 1223) { $status = 'declined' }
        else {
            Write-Warning ('啟動 Setup 失敗：' + $_.Exception.Message)
            $status = 'failed'
        }
    }
    catch {
        Write-Warning ('啟動 Setup 失敗：' + $_.Exception.Message)
        $status = 'failed'
    }

    if ($status -ceq 'completed') {
        if (Test-Path -LiteralPath $logPath -PathType Leaf) {
            Write-Host ([System.IO.File]::ReadAllText($logPath, [System.Text.Encoding]::UTF8))
        }
        if (Test-Path -LiteralPath $exitPath -PathType Leaf) {
            $parsed = 0
            if ([int]::TryParse(([System.IO.File]::ReadAllText($exitPath)).Trim(), [ref]$parsed)) { $exitCode = $parsed }
        }
        else { $status = 'failed' }
    }
    foreach ($path in @($logPath, $exitPath)) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    }
    return [pscustomobject]@{ Status = $status; ExitCode = $exitCode; LogPath = $logPath }
}
