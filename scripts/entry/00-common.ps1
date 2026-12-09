#Requires -Version 7.0
# 入口命令（wing-ai）的共用函式：repo 根目錄、主 checkout 判定、外部命令解析、問答讀取、重新載入程序 PATH。
# 只定義函式，由分派器、pull 提醒 hook（.githooks\Show-SetupReminder.ps1）與測試以 dot-source 載入。
# 本檔是 hook 會載入的檔案，只讀取現況，不提權、不寫檔；問答（Read-EntryAnswer）只存在 scripts\entry\。

function Get-EntryRepoRoot {
    [CmdletBinding()]
    param()

    return [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
}

function ConvertTo-EntryNormalizedPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $full = [System.IO.Path]::GetFullPath($Path.Replace('/', '\'))
    $root = [System.IO.Path]::GetPathRoot($full)
    if (-not [System.String]::Equals($full, $root, [System.StringComparison]::OrdinalIgnoreCase)) {
        $full = $full.TrimEnd([char[]]@([char]92))
    }
    return $full
}

function Test-EntryExpectedRoot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [string]$UserProfile = $env:USERPROFILE
    )

    # 不展開 8.3 短檔名，只做路徑字串正規化後比對。
    if ([string]::IsNullOrWhiteSpace($UserProfile)) { return $false }
    $actual = ConvertTo-EntryNormalizedPath -Path $RepoRoot
    $expected = ConvertTo-EntryNormalizedPath -Path (Join-Path $UserProfile '.ai-agents')
    return [System.String]::Equals($actual, $expected, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-EntryApplicationPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    # 外部命令（git、winget、wsl、node、claude、pwsh）一律經此解析，測試以 PATH 前置假執行檔取代。
    $command = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $command) { return $null }
    return [string]$command.Source
}

function Test-EntryMainCheckout {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [string]$GitPath
    )

    # 連結 worktree 的 git-dir 位於 <common>\worktrees\<名稱>，與 git-common-dir 不同，判為 false。
    if ([string]::IsNullOrWhiteSpace($GitPath)) { $GitPath = Get-EntryApplicationPath -Name 'git' }
    if ([string]::IsNullOrWhiteSpace($GitPath)) { return $false }
    $gitDirectory = (& $GitPath -C $RepoRoot rev-parse --absolute-git-dir 2>$null | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($gitDirectory)) { return $false }
    $commonDirectory = (& $GitPath -C $RepoRoot rev-parse --path-format=absolute --git-common-dir 2>$null | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($commonDirectory)) { return $false }
    return [System.String]::Equals((ConvertTo-EntryNormalizedPath -Path $gitDirectory), (ConvertTo-EntryNormalizedPath -Path $commonDirectory), [System.StringComparison]::OrdinalIgnoreCase)
}

function Read-EntryAnswer {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [AllowEmptyString()][string]$Default = ''
    )

    # 讀到 EOF 回傳 $null；空白輸入回傳 Default（Default 也空時回傳空字串）。
    $suffix = if ([string]::IsNullOrEmpty($Default)) { '' } else { ' [' + $Default + ']' }
    Write-Host ($Prompt + $suffix + ': ') -NoNewline
    $line = [Console]::In.ReadLine()
    if ($null -eq $line) {
        Write-Host ''
        return $null
    }
    if ([string]::IsNullOrWhiteSpace($line)) { return $Default }
    return $line.Trim()
}

function Read-EntryConfirmation {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Prompt)

    # 只有 y 或 yes（不分大小寫）回傳 true；EOF、空白與其他輸入回傳 false。
    Write-Host ($Prompt + ' [y/N]: ') -NoNewline
    $line = [Console]::In.ReadLine()
    if ($null -eq $line) {
        Write-Host ''
        return $false
    }
    $answer = $line.Trim()
    return ($answer -ieq 'y' -or $answer -ieq 'yes')
}

function Update-EntryProcessPath {
    [CmdletBinding()]
    param()

    # winget 或 Setup 之後，讓目前行程找得到新安裝的命令。
    $machinePath = [System.Environment]::GetEnvironmentVariable('Path', 'Machine')
    $userPath = [System.Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = (@($machinePath, $userPath) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) -join ';'
}
