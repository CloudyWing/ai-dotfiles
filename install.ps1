#Requires -Version 5.1
# 新機器的一行安裝：安裝 git、pwsh 與 Claude Code（缺少時經 winget），clone 本 repo 到 <USERPROFILE>\.ai-agents，再交給 wing-ai install 完成 Setup 與入口註冊。
# 以 irm | ForEach-Object { $_.TrimStart([char]0xFEFF) } | Invoke-Expression 執行；全部內容包在 & { } 內，嚴格模式與錯誤設定不殘留在使用者的工作階段。
# 不使用 exit（Invoke-Expression 執行時會關閉使用者的視窗），停止一律 return 並印出原因。
# 本檔須維持 Windows PowerShell 5.1 可解析，不使用 &&、||、??、?.、$IsWindows 與 -Parallel。

& {
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    $repoUrl = 'https://github.com/CloudyWing/ai-dotfiles.git'

    function Update-InstallProcessPath {
        $machinePath = [System.Environment]::GetEnvironmentVariable('Path', 'Machine')
        $userPath = [System.Environment]::GetEnvironmentVariable('Path', 'User')
        $env:Path = (@($machinePath, $userPath) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) -join ';'
    }

    function Test-InstallCommand {
        param([string]$Name)
        return ($null -ne (Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue))
    }

    function Invoke-InstallNative {
        # 原生命令寫入 stderr 時，在 Windows PowerShell 5.1 的 Stop 模式會變成終止錯誤；以 Continue 執行並以結束碼判定。
        # 命令的 stdout 以 Out-Host 直接顯示，不進入函式的輸出，回傳值只有結束碼。
        param([string]$FilePath, [string[]]$Argument)
        $saved = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $global:LASTEXITCODE = 0
            & $FilePath @Argument | Out-Host
            return [int]$LASTEXITCODE
        }
        finally { $ErrorActionPreference = $saved }
    }

    function Install-InstallPackage {
        # 回傳 true 表示安裝成功且命令已出現在 PATH。
        param([string]$PackageId, [string]$CommandName)
        Write-Host ('安裝 ' + $PackageId + '（winget）')
        $exitCode = Invoke-InstallNative -FilePath 'winget' -Argument @('install', '--id', $PackageId, '-e', '--source', 'winget')
        if ($exitCode -ne 0) {
            Write-Host ('安裝失敗：' + $PackageId + '，結束碼 ' + $exitCode + '。')
            return $false
        }
        Update-InstallProcessPath
        if (-not (Test-InstallCommand -Name $CommandName)) {
            Write-Host ('已安裝 ' + $PackageId + '，但目前的 PATH 找不到 ' + $CommandName + '。請開新的 PowerShell 視窗後重新執行安裝命令。')
            return $false
        }
        return $true
    }

    function Format-InstallRepoUrl {
        param([string]$Url)
        $text = $Url.Trim().ToLowerInvariant().TrimEnd('/')
        if ($text.EndsWith('.git')) { $text = $text.Substring(0, $text.Length - 4) }
        return $text
    }

    if (-not (Test-InstallCommand -Name 'winget')) {
        Write-Host '找不到 winget。請從 Microsoft Store 安裝「應用程式安裝程式」（App Installer）後，重新執行安裝命令。'
        return
    }

    if (-not (Test-InstallCommand -Name 'git')) {
        if (-not (Install-InstallPackage -PackageId 'Git.Git' -CommandName 'git')) { return }
    }
    if (-not (Test-InstallCommand -Name 'pwsh')) {
        if (-not (Install-InstallPackage -PackageId 'Microsoft.PowerShell' -CommandName 'pwsh')) { return }
    }

    $target = Join-Path $env:USERPROFILE '.ai-agents'
    if (-not (Test-Path -LiteralPath $target)) {
        Write-Host ('clone ' + $repoUrl + ' 到 ' + $target)
        $cloneExit = Invoke-InstallNative -FilePath 'git' -Argument @('clone', $repoUrl, $target)
        if ($cloneExit -ne 0) {
            Write-Host ('git clone 失敗，結束碼 ' + $cloneExit + '。')
            return
        }
    }
    else {
        $origin = ''
        $savedPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try { $origin = [string](& git -C $target remote get-url origin 2>$null | Select-Object -First 1) }
        finally { $ErrorActionPreference = $savedPreference }
        if ([string]::IsNullOrWhiteSpace($origin) -or (Format-InstallRepoUrl -Url $origin) -cne (Format-InstallRepoUrl -Url $repoUrl)) {
            Write-Host ('目標已存在且不是本 repo 的 clone：' + $target)
            return
        }
        Write-Host ($target + ' 已存在，略過 clone')
    }

    if (-not (Test-InstallCommand -Name 'claude')) {
        if (-not (Install-InstallPackage -PackageId 'Anthropic.ClaudeCode' -CommandName 'claude')) { return }
    }

    $entry = Join-Path $target 'bin\wing-ai.ps1'
    if (-not (Test-Path -LiteralPath $entry -PathType Leaf)) {
        Write-Host ('找不到入口腳本：' + $entry)
        return
    }
    $installExit = Invoke-InstallNative -FilePath 'pwsh' -Argument @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $entry, 'install')
    Write-Host ('wing-ai install 結束碼：' + $installExit)
}
