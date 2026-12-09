#Requires -Version 7.0
# wing-ai mcp：以命令列問答登記 MCP 伺服器（mcp-lab、infra-lab、flaui、playwright）。
# 實際登記與檢查由 scripts\Register-McpServer.ps1 執行；本檔只負責問答、輸入驗證與呼叫。
# -RepoRoot 與 -PathRefresh 是測試接縫（腳本所在的 repo 根目錄、重新載入 PATH 的 scriptblock），正式呼叫不帶。
# 讀到 EOF（stdin 已關閉）時，確認題視為否，必填且沒有預設值的項目略過並計為失敗（訊息「未取得輸入」）。

$script:EntryMcpItemOrder = @('mcp-lab', 'infra-lab', 'flaui', 'playwright')

function Get-EntryWslDistribution {
    [CmdletBinding()]
    param()

    # 回傳 WSL 發行版名稱陣列；找不到 wsl 或命令失敗時回傳空陣列。
    $wsl = Get-EntryApplicationPath -Name 'wsl'
    if ([string]::IsNullOrWhiteSpace($wsl)) { return @() }
    $savedUtf8 = $env:WSL_UTF8
    try {
        $env:WSL_UTF8 = '1'
        $raw = (& $wsl --list --quiet 2>$null | Out-String)
        $exitCode = $LASTEXITCODE
    }
    catch { return @() }
    finally { $env:WSL_UTF8 = $savedUtf8 }
    if ($exitCode -ne 0) { return @() }
    return @($raw.Replace([string][char]0, '') -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
}

function Invoke-EntryRegisterScript {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string[]]$Argument
    )

    # 與直接執行 Register-McpServer.ps1 相同（同一個行程），回傳它的結束碼。
    $scriptPath = Join-Path $RepoRoot 'scripts\Register-McpServer.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
        Write-Host ('找不到腳本：' + $scriptPath)
        return 1
    }
    # 以 "-名稱 值" 形式的字串陣列組成具名參數（以 - 開頭的是參數名稱，其後不以 - 開頭的字串是它的值，否則為 switch）。
    $named = [ordered]@{}
    for ($index = 0; $index -lt $Argument.Count; $index++) {
        $token = $Argument[$index]
        if (-not $token.StartsWith('-')) { continue }
        $name = $token.Substring(1)
        if ($index + 1 -lt $Argument.Count -and -not $Argument[$index + 1].StartsWith('-')) { $named[$name] = $Argument[$index + 1]; $index++ }
        else { $named[$name] = [switch]::new($true) }
    }
    $global:LASTEXITCODE = 0
    try { $null = & $scriptPath @named }
    catch {
        Write-Host ('Register-McpServer.ps1 執行失敗：' + $_.Exception.Message)
        return 1
    }
    return [int]$LASTEXITCODE
}

function Invoke-EntryRegisterAndCheck {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string[]]$RegisterArgument,
        [Parameter(Mandatory)][string[]]$CheckArgument
    )

    # 登記後立即以 -Check 顯示結果；兩者的結束碼都為 0 才回傳 true。
    $registerExit = Invoke-EntryRegisterScript -RepoRoot $RepoRoot -Argument $RegisterArgument
    Write-Host ''
    Write-Host '登記結果檢查：'
    $checkExit = Invoke-EntryRegisterScript -RepoRoot $RepoRoot -Argument $CheckArgument
    return ($registerExit -eq 0 -and $checkExit -eq 0)
}

function Invoke-EntryMcpLabPrompt {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RepoRoot, [switch]$Replace)

    $hostName = $null
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $answer = Read-EntryAnswer -Prompt 'mcp-lab 主機位址' -Default '127.0.0.1'
        if ($null -eq $answer) {
            Write-Host 'mcp-lab：未取得輸入，略過。'
            return $false
        }
        if (Test-ClaudeMcpHostName -HostName $answer) { $hostName = $answer; break }
        Write-Host ('「' + $answer + '」不是有效的主機名稱或 IPv4 位址（只接受英數、連字號與句點分隔的標籤）。')
    }
    if ($null -eq $hostName) {
        Write-Host 'mcp-lab：連續 3 次輸入無效，略過。'
        return $false
    }
    $registerArgument = @('-McpLab', '-McpLabHost', $hostName)
    if ($Replace) { $registerArgument += '-Replace' }
    return (Invoke-EntryRegisterAndCheck -RepoRoot $RepoRoot -RegisterArgument $registerArgument -CheckArgument @('-Check', '-McpLab', '-McpLabHost', $hostName))
}

function Invoke-EntryInfraLabPrompt {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RepoRoot, [switch]$Replace)

    $distributions = @(Get-EntryWslDistribution)
    if ($distributions.Count -gt 0) {
        Write-Host '可用的 WSL 發行版：'
        for ($index = 0; $index -lt $distributions.Count; $index++) { Write-Host ('  ' + ($index + 1) + '. ' + $distributions[$index]) }
    }
    else { Write-Host '沒有取得 WSL 發行版清單（找不到 wsl 或命令失敗），請直接輸入名稱。' }

    # 已登記的值作為預設：args 為 -d <發行版> -e bash <WSL 內路徑>/scripts/mcp.sh。
    $registeredDistro = $null
    $registeredRepo = $null
    $registered = Get-ClaudeUserMcpServer
    if ($null -eq $registered.Error -and $registered.Servers.Contains('infra-lab')) {
        $registeredArgs = Get-ClaudeMcpEntryValue $registered.Servers['infra-lab'] 'args'
        if ($registeredArgs -is [array] -and $registeredArgs.Count -eq 5 -and $registeredArgs[1] -is [string] -and $registeredArgs[4] -is [string]) {
            $registeredDistro = [string]$registeredArgs[1]
            if (([string]$registeredArgs[4]).EndsWith('/scripts/mcp.sh')) { $registeredRepo = ([string]$registeredArgs[4]).Substring(0, ([string]$registeredArgs[4]).Length - '/scripts/mcp.sh'.Length) }
        }
    }
    $defaultDistro = ''
    if ($distributions.Count -gt 0) {
        $defaultDistro = if ($null -ne $registeredDistro -and ($distributions -ccontains $registeredDistro)) { $registeredDistro } else { $distributions[0] }
    }
    $defaultRepo = if ($null -ne $registeredRepo) { $registeredRepo } else { '' }

    $distro = $null
    $wslRepo = $null
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $distroAnswer = Read-EntryAnswer -Prompt 'WSL 發行版（名稱或編號）' -Default $defaultDistro
        if ($null -eq $distroAnswer) { Write-Host 'infra-lab：未取得輸入，略過。'; return $false }
        if ($distroAnswer -match '^\d+$' -and [int]$distroAnswer -ge 1 -and [int]$distroAnswer -le $distributions.Count) { $distroAnswer = $distributions[[int]$distroAnswer - 1] }
        $repoAnswer = Read-EntryAnswer -Prompt 'infra-lab 在 WSL 內的路徑（task mcp:config 印出的路徑，例如 /home/me/infra-lab）' -Default $defaultRepo
        if ($null -eq $repoAnswer) { Write-Host 'infra-lab：未取得輸入，略過。'; return $false }
        if (Test-ClaudeMcpInfraLabValue -Distro $distroAnswer -WslRepo $repoAnswer) { $distro = $distroAnswer; $wslRepo = $repoAnswer; break }
        Write-Host '發行版或路徑不符合格式（發行版為英數、句點、底線與連字號；路徑以 / 開頭且不以 / 結尾，只含英數與 . _ / @ + ~ -）。'
    }
    if ($null -eq $distro) {
        Write-Host 'infra-lab：連續 3 次輸入無效，略過。'
        return $false
    }
    $registerArgument = @('-InfraLab', '-InfraLabDistro', $distro, '-InfraLabWslRepo', $wslRepo)
    if ($Replace) { $registerArgument += '-Replace' }
    return (Invoke-EntryRegisterAndCheck -RepoRoot $RepoRoot -RegisterArgument $registerArgument -CheckArgument @('-Check', '-InfraLab', '-InfraLabDistro', $distro, '-InfraLabWslRepo', $wslRepo))
}

function Invoke-EntryFlaUIPrompt {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RepoRoot, [switch]$Replace)

    $defaultPath = if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) { '' } else { Join-Path $env:LOCALAPPDATA 'Programs\FlaUI-MCP\FlaUI.Mcp.exe' }
    if ($defaultPath.Length -gt 0 -and (Test-Path -LiteralPath $defaultPath -PathType Leaf)) {
        $registerArgument = @('-FlaUI')
        if ($Replace) { $registerArgument += '-Replace' }
        return (Invoke-EntryRegisterAndCheck -RepoRoot $RepoRoot -RegisterArgument $registerArgument -CheckArgument @('-Check', '-FlaUI'))
    }
    $path = $null
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $answer = Read-EntryAnswer -Prompt 'FlaUI.Mcp.exe 的完整路徑（直接按 Enter 略過）' -Default ''
        if ($null -eq $answer) {
            Write-Host 'flaui：未取得輸入，略過。'
            return $false
        }
        if ([string]::IsNullOrWhiteSpace($answer)) {
            Write-Host 'flaui：略過。'
            return $true
        }
        if ([IO.Path]::IsPathFullyQualified($answer) -and (Test-Path -LiteralPath $answer -PathType Leaf)) { $path = $answer; break }
        Write-Host ('找不到檔案或不是完整路徑：' + $answer)
    }
    if ($null -eq $path) {
        Write-Host 'flaui：連續 3 次輸入無效，略過。'
        return $false
    }
    $registerArgument = @('-FlaUI', '-FlaUIPath', $path)
    if ($Replace) { $registerArgument += '-Replace' }
    return (Invoke-EntryRegisterAndCheck -RepoRoot $RepoRoot -RegisterArgument $registerArgument -CheckArgument @('-Check', '-FlaUI', '-FlaUIPath', $path))
}

function Invoke-EntryPlaywrightPrompt {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RepoRoot, [switch]$Replace, [scriptblock]$PathRefresh)

    if (-not (Invoke-EntryPlaywrightSetup -PathRefresh $PathRefresh)) { return $false }
    $registerArgument = @('-Playwright')
    if ($Replace) { $registerArgument += '-Replace' }
    return (Invoke-EntryRegisterAndCheck -RepoRoot $RepoRoot -RegisterArgument $registerArgument -CheckArgument @('-Check', '-Playwright'))
}

function Invoke-EntryMcpPrompt {
    [CmdletBinding(PositionalBinding = $false)]
    param(
        [Parameter(ValueFromRemainingArguments)][string[]]$Item = @(),
        [switch]$Replace,
        [string]$RepoRoot = (Get-EntryRepoRoot),
        [scriptblock]$PathRefresh
    )

    # 結束碼：所選項目的登記與檢查都成功為 0，其餘為 1。以最後一個管線輸出（[int]）回傳。
    . (Join-Path $RepoRoot 'scripts\lib\claude-user-config.ps1')

    $selected = New-Object 'System.Collections.Generic.List[string]'
    foreach ($name in @($Item | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
        $match = @($script:EntryMcpItemOrder | Where-Object { $_ -ieq $name })
        if ($match.Count -ne 1) {
            Write-Host ('未知的項目 ' + $name + '；可用項目：' + ($script:EntryMcpItemOrder -join '、'))
            return 1
        }
        if (-not $selected.Contains($match[0])) { $selected.Add($match[0]) }
    }
    # 沒有指定項目時逐項詢問，同意的項目立即進行該項的問答與登記，再詢問下一項。
    $interactive = ($selected.Count -eq 0)
    $attempted = 0
    $failed = New-Object 'System.Collections.Generic.List[string]'
    foreach ($name in $script:EntryMcpItemOrder) {
        if ($interactive) {
            if (-not (Read-EntryConfirmation -Prompt ('是否登記 ' + $name + '？'))) { continue }
        }
        elseif (-not $selected.Contains($name)) { continue }
        $attempted++
        Write-Host ''
        Write-Host ('=== ' + $name + ' ===')
        $ok = switch ($name) {
            'mcp-lab' { Invoke-EntryMcpLabPrompt -RepoRoot $RepoRoot -Replace:$Replace }
            'infra-lab' { Invoke-EntryInfraLabPrompt -RepoRoot $RepoRoot -Replace:$Replace }
            'flaui' { Invoke-EntryFlaUIPrompt -RepoRoot $RepoRoot -Replace:$Replace }
            'playwright' { Invoke-EntryPlaywrightPrompt -RepoRoot $RepoRoot -Replace:$Replace -PathRefresh $PathRefresh }
        }
        if (@($ok)[-1] -ne $true) { $failed.Add($name) }
    }
    if ($attempted -eq 0) {
        Write-Host '沒有選擇任何項目，未登記。'
        return 0
    }
    Write-Host ''
    if ($failed.Count -eq 0) {
        Write-Host '所選項目都已完成。新登記的 MCP 需要重新啟動 Claude Code 的 Session 才會載入。'
        return 0
    }
    Write-Host ('未完成的項目：' + ($failed -join '、'))
    return 1
}
