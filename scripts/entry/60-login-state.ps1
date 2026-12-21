#Requires -Version 7.0
# wing-ai login-state：以 Playwright codegen 開啟受測程式，讓使用者以測試帳號登入後存下登入狀態檔
# <狀態根目錄>\login-state\<key>\auth-state.json（位置與 key 見 scripts\lib\login-state.ps1），同目錄另寫 work-root.txt 供人辨識。
# 存檔前檢查狀態檔目錄不在 work-root 與 Git 工作樹之內，不符時停止（結束碼 1），不存檔也不刪舊檔。
# 狀態檔等同登入憑證，任何步驟都不輸出它的內容。存檔成功後會刪除舊位置（<work-root>\.local\ai-sessions\test-context 目錄下）的狀態檔。
# 缺少 Node.js、Playwright 或 Google Chrome 時只列出安裝命令，不執行安裝；codegen 一律以 npx --no-install 啟動，缺少套件時失敗而不下載。
# -RepoRoot 與 -ReachabilityCheck 是測試接縫（腳本所在的 repo 根目錄、網址可達檢查的 scriptblock），正式呼叫不帶。
# 結束碼以最後一個管線輸出（[int]）回傳：0 表示已存下狀態檔，1 表示停止或失敗。

function Test-EntryLoginStateUrlReachable {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Url)

    # 收到任何 HTTP 回應（含 3xx、4xx、5xx）即視為可達；連線失敗或逾時為不可達。
    try {
        $null = Invoke-WebRequest -Uri $Url -TimeoutSec 5 -SkipCertificateCheck -MaximumRedirection 0 -SkipHttpErrorCheck
        return $true
    }
    catch { return $false }
}

function Get-EntryLoginStateMissingPrerequisite {
    [CmdletBinding()]
    param()

    # 回傳缺少項目的說明與安裝命令（每項一行）；齊備時回傳空陣列。
    $missing = New-Object 'System.Collections.Generic.List[string]'
    $nodeMajor = Get-EntryNodeMajorVersion
    if ($null -eq $nodeMajor -or $nodeMajor -lt 20) { $missing.Add('Node.js 20 以上：winget install OpenJS.NodeJS.LTS') }
    $npx = Get-EntryApplicationPath -Name 'npx'
    $playwrightReady = $false
    if (-not [string]::IsNullOrWhiteSpace($npx)) {
        try {
            $global:LASTEXITCODE = 0
            $null = & $npx --no-install playwright --version 2>&1
            $playwrightReady = ($LASTEXITCODE -eq 0)
        }
        catch { $playwrightReady = $false }
    }
    if (-not $playwrightReady) { $missing.Add('Playwright：npm install -g playwright') }
    if (-not (Test-EntryChromeInstalled)) { $missing.Add('Google Chrome：winget install Google.Chrome') }
    return $missing.ToArray()
}

function Select-EntryLoginStateUrl {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkRoot)

    # 回傳網址字串；取不到時回傳 $null（輸出已說明原因）。
    $found = Get-LaunchSettingsUrl -WorkRoot $WorkRoot
    foreach ($warning in @($found.Warning)) { Write-Host ('警告：' + $warning) }
    $candidates = @($found.Url)
    if ($candidates.Count -eq 1) {
        Write-Host ('網址取自 launchSettings.json：' + $candidates[0])
        return $candidates[0]
    }
    if ($candidates.Count -ge 2) {
        Write-Host 'launchSettings.json 有多個本機網址：'
        for ($index = 0; $index -lt $candidates.Count; $index++) { Write-Host ('  ' + ($index + 1) + '. ' + $candidates[$index]) }
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            $answer = Read-EntryAnswer -Prompt '要登入的網址（編號）' -Default '1'
            if ($null -eq $answer) { Write-Host '未取得網址'; return $null }
            if ($answer -match '^\d+$' -and [int]$answer -ge 1 -and [int]$answer -le $candidates.Count) { return $candidates[[int]$answer - 1] }
            Write-Host ('「' + $answer + '」不是有效的編號。')
        }
        Write-Host '連續 3 次輸入無效，未取得網址'
        return $null
    }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $answer = Read-EntryAnswer -Prompt '受測程式的網址（例如 http://localhost:5000）' -Default ''
        if ($null -eq $answer) { Write-Host '未取得網址'; return $null }
        $uri = $null
        if ([System.Uri]::TryCreate($answer, [System.UriKind]::Absolute, [ref]$uri) -and ($uri.Scheme -ceq 'http' -or $uri.Scheme -ceq 'https')) { return $answer }
        Write-Host ('「' + $answer + '」不是絕對的 http 或 https 網址。')
    }
    Write-Host '連續 3 次輸入無效，未取得網址'
    return $null
}

function Invoke-EntryLoginState {
    [CmdletBinding(PositionalBinding = $false)]
    param(
        [string]$Url,
        [string]$WorkRoot,
        [string]$RepoRoot = (Get-EntryRepoRoot),
        [scriptblock]$ReachabilityCheck
    )

    . (Join-Path $RepoRoot 'scripts\lib\login-state.ps1')
    if ($null -eq $ReachabilityCheck) { $ReachabilityCheck = { param($Target) Test-EntryLoginStateUrlReachable -Url $Target } }

    # 1. work-root
    $root = Resolve-LoginStateWorkRoot -WorkRoot $WorkRoot
    Write-Host ('work-root: ' + $root)

    # 2. 狀態檔位置：不得在 work-root 或 Git 工作樹之內，否則外部執行者讀得到或會進版控；不符時不存檔、不刪舊檔
    $location = Test-LoginStateLocationSafe -WorkRoot $root
    if (-not $location.Safe) {
        Write-Host ('停止：' + $location.Reason + '，狀態檔不可放在這裡；請把使用者層級的環境變數 AI_AGENTS_STATE_ROOT 設為 work-root 與 Git 工作樹以外的絕對路徑，重新開啟終端機與 Claude 後重試')
        return 1
    }

    # 3. 前置檢查
    $missing = @(Get-EntryLoginStateMissingPrerequisite)
    if ($missing.Count -gt 0) {
        Write-Host '缺少下列前置項目，請先安裝後重試（本命令不自行安裝）：'
        foreach ($line in $missing) { Write-Host ('  ' + $line) }
        return 1
    }

    # 4. 網址
    if ([string]::IsNullOrWhiteSpace($Url)) {
        $Url = Select-EntryLoginStateUrl -WorkRoot $root
        if ([string]::IsNullOrWhiteSpace($Url)) { return 1 }
    }
    else {
        $uri = $null
        if (-not ([System.Uri]::TryCreate($Url, [System.UriKind]::Absolute, [ref]$uri) -and ($uri.Scheme -ceq 'http' -or $uri.Scheme -ceq 'https'))) {
            Write-Host ('-Url 必須是絕對的 http 或 https 網址：' + $Url)
            return 1
        }
    }

    # 5. 可達檢查
    if (-not [bool](@(& $ReachabilityCheck $Url)[-1])) {
        Write-Host ('無法連線 ' + $Url + '，請先啟動受測程式')
        return 1
    }

    # 6. 產生：先寫暫存檔（與狀態檔同目錄，位於 repo 與 work-root 之外），驗證通過才取代 auth-state.json
    $statePath = Get-LoginStatePath -WorkRoot $root
    $stateDirectory = Split-Path -Parent $statePath
    $null = New-Item -ItemType Directory -Path $stateDirectory -Force
    $temporaryPath = Join-Path $stateDirectory ('auth-state.' + $PID + '.tmp.json')
    $npx = Get-EntryApplicationPath -Name 'npx'
    Write-Host '在開啟的瀏覽器以測試帳號登入，完成後關閉瀏覽器視窗'
    $codegenExit = 1
    try {
        $global:LASTEXITCODE = 0
        & $npx --no-install playwright codegen --channel chrome ('--save-storage=' + $temporaryPath) $Url | Out-Host
        $codegenExit = [int]$LASTEXITCODE
    }
    catch {
        Write-Host ('playwright codegen 執行失敗：' + $_.Exception.Message)
    }

    # 7. 驗證與取代
    try {
        $status = Get-LoginStateStatus -Path $temporaryPath
        if ($codegenExit -eq 0 -and $status.Status -ceq 'valid') {
            Move-Item -LiteralPath $temporaryPath -Destination $statePath -Force
            # work-root.txt 只供人辨識，寫入失敗只警告，不影響後續步驟與結束碼
            try { [System.IO.File]::WriteAllText((Join-Path $stateDirectory 'work-root.txt'), $root + [System.Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false))) }
            catch { Write-Host ('警告：無法寫入 work-root.txt：' + $_.Exception.Message) }
            $expiry = if ($null -eq $status.EarliestExpiryUtc) { '無到期值' } else { $status.EarliestExpiryUtc.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture) }
            Write-Host ('login-state: saved ' + $statePath)
            Write-Host ('Cookie 數：' + $status.CookieCount + '，最早到期：' + $expiry)
            # 8. 移除舊位置的狀態檔（在 work-root 之內，外部執行者讀得到）；刪除失敗只警告，不影響結束碼
            $legacyPath = Get-LoginStateLegacyPath -WorkRoot $root
            if (Test-Path -LiteralPath $legacyPath -PathType Leaf) {
                try {
                    Remove-Item -LiteralPath $legacyPath -Force -ErrorAction Stop
                    Write-Host ('已移除舊位置的狀態檔：' + $legacyPath)
                }
                catch { Write-Host ('警告：無法移除舊位置的狀態檔 ' + $legacyPath + '：' + $_.Exception.Message + '；請手動刪除') }
            }
            return 0
        }
        if ($codegenExit -ne 0) { Write-Host ('playwright codegen 結束碼為 ' + $codegenExit + '，未更新登入狀態檔') }
        else { Write-Host ('登入狀態檔無效（' + $status.Status + '），未更新；請確認已登入後再關閉瀏覽器視窗') }
        return 1
    }
    finally {
        if (Test-Path -LiteralPath $temporaryPath -PathType Leaf) { Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue }
    }
}
