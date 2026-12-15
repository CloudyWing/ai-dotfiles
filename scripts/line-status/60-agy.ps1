#Requires -Version 7.0
# 線狀態彙整的Antigravity 的安裝判定、權限狀態與額度查詢函式。只定義函式，不單獨執行；由 Get-LineStatus.ps1 依檔名排序 dot-source，
# 使用同一次載入的其他 line-status 函式，以及 Get-LineStatus.ps1 設定的 $script: 狀態。

function Get-AgyExecutablePath {
    # 判定同 Setup-AIGlobalConfig.ps1 的 agy 安裝判定：PATH 上有 agy，或預設安裝位置 %LOCALAPPDATA%\agy\bin\agy.exe 存在。
    # 不啟動 agy。找不到時回傳空字串。
    $executable = ''
    $command = Get-Command -Name 'agy' -ErrorAction SilentlyContinue
    if ($null -ne $command) { $executable = [string]$command.Source }
    if ([string]::IsNullOrWhiteSpace($executable) -and -not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $defaultPath = Join-Path -Path $env:LOCALAPPDATA -ChildPath 'agy\bin\agy.exe'
        if (Test-Path -LiteralPath $defaultPath -PathType Leaf) { $executable = $defaultPath }
    }
    return $executable
}

function Get-AgyPermissionStatus {
    param(
        [string]$SettingsPath,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$Warnings
    )

    # 回傳 ok、mismatch、unknown 或 $null。檢查規則共用 lib\agy-settings.ps1（只讀），本檔不另做第二套；不輸出規則原文。
    # 檢查函式無法載入或執行失敗時回傳 $null 並在 Warnings 加註，不讓腳本失敗。
    try {
        . (Join-Path -Path $script:LineStatusScriptRoot -ChildPath 'lib\agy-settings.ps1')
        $paths = if ([string]::IsNullOrWhiteSpace($SettingsPath)) {
            Get-AgySettingsPath -UserProfile $env:USERPROFILE
        }
        else {
            Get-AgySettingsPath -SettingsPath $SettingsPath
        }
        $result = Test-AgyPermissionSettings -SettingsPath ([string]$paths.settings) -ConfigPath ([string]$paths.config)
        $status = [string]$result.status
        if ($status -ceq 'ok' -or $status -ceq 'mismatch' -or $status -ceq 'unknown') { return $status }
        return $null
    }
    catch {
        $Warnings.Add('Antigravity 權限設定無法檢查，未標示權限狀態')
        return $null
    }
}

function Get-AgyUsage {
    param(
        [Parameter(Mandatory)]
        [string]$ExecutablePath,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$Warnings
    )

    # 執行 agy usage --json（唯讀查詢，逾時 10 秒），回傳 Buckets 與 Error。Buckets 為平坦的額度視窗陣列（Group、Id、Window、RemainingPercent、ResetsAtUtc），
    # 刻意攤平，避免 ConvertTo-Json 的深度上限截斷巢狀物件；Error 為失敗分類文字（結束碼 N、查詢逾時（10 秒）、輸出無法解析、無法啟動 agy），成功時為 $null。
    # 失敗時 Buckets 為 $null，並在 Warnings 加註，不讓腳本失敗；分類文字與警告都不含 agy 的輸出原文。
    $failure = $null
    $buckets = New-Object -TypeName System.Collections.Generic.List[object]
    try {
        $result = Invoke-ExternalCommand -FilePath $ExecutablePath -ArgumentList @('usage', '--json') -TimeoutSeconds $script:AgyUsageTimeoutSeconds
        if ($result.ExitCode -ne 0) {
            $failure = '結束碼 {0}' -f $result.ExitCode
        }
        else {
            $document = $result.StdOut | ConvertFrom-Json -ErrorAction Stop
            $status = Get-ObjectValue -Object $document -Name 'status'
            $command = Get-ObjectValue -Object $document -Name 'command'
            $data = Get-ObjectValue -Object $command -Name 'data'
            $groups = Get-ObjectValue -Object $data -Name 'groups'
            if ($status -cne 'SUCCESS' -or $null -eq $groups) {
                $failure = '輸出無法解析'
            }
            else {
                foreach ($group in @($groups)) {
                    $groupName = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $group -Name 'name')
                    if ($null -eq $groupName) { continue }
                    foreach ($bucket in @(Get-ObjectValue -Object $group -Name 'buckets')) {
                        $window = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $bucket -Name 'window')
                        $fraction = Get-ObjectValue -Object $bucket -Name 'remaining_fraction'
                        if ($null -eq $window -or $fraction -isnot [ValueType] -or $fraction -is [bool] -or $fraction -is [DateTime]) { continue }
                        $clamped = [math]::Min(1.0, [math]::Max(0.0, [double]$fraction))
                        $resetsAt = ConvertTo-UtcDateTime -Value (Get-ObjectValue -Object $bucket -Name 'reset_time')
                        $buckets.Add([pscustomobject][ordered]@{
                                Group            = $groupName
                                Id               = ConvertTo-TextOrNull -Value (Get-ObjectValue -Object $bucket -Name 'id')
                                Window           = $window
                                RemainingPercent = [math]::Round($clamped * 100.0, 1)
                                ResetsAtUtc      = ConvertTo-IsoUtcText -Value $resetsAt
                            })
                    }
                }
                if ($buckets.Count -eq 0) { $failure = '輸出無法解析' }
            }
        }
    }
    catch {
        $failure = if ($_.Exception.Message -match '逾時（') { '查詢逾時（{0} 秒）' -f $script:AgyUsageTimeoutSeconds }
        elseif ($_.Exception -is [System.ComponentModel.Win32Exception] -or $_.Exception.InnerException -is [System.ComponentModel.Win32Exception]) { '無法啟動 agy' }
        else { '輸出無法解析' }
    }

    if ($null -ne $failure) {
        $Warnings.Add(('Antigravity 額度無法查詢（{0}），未顯示額度' -f $failure))
        return [pscustomobject]@{ Buckets = $null; Error = $failure }
    }
    return [pscustomobject]@{ Buckets = $buckets.ToArray(); Error = $null }
}
