#Requires -Version 7.0
# agy 入口測試共用輔助。由各 Test-AgyRun*.ps1 在 dot-source codex-run-fixtures\TestHelpers.ps1 之後 dot-source，不單獨執行。

$script:AgyFixtureRoot = $PSScriptRoot
$script:AgyScriptsRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

function New-FakeAgyCmd {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Directory
    )

    # 在 Directory 寫 agy.cmd 與 fake-agy-body.ps1，cmd 內容為 pwsh -NoProfile -File <腳本> %*。回傳 agy.cmd 路徑。
    $null = [IO.Directory]::CreateDirectory($Directory)
    $bodyPath = Join-Path $Directory 'fake-agy-body.ps1'
    [IO.File]::Copy((Join-Path $script:AgyFixtureRoot 'fake-agy.ps1'), $bodyPath, $true)
    $cmdPath = Join-Path $Directory 'agy.cmd'
    $pwsh = [Environment]::ProcessPath
    [IO.File]::WriteAllText($cmdPath, ('@echo off' + "`r`n" + '"' + $pwsh + '" -NoProfile -File "' + $bodyPath + '" %*' + "`r`n" + 'exit /b %errorlevel%' + "`r`n"), (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
    return $cmdPath
}

function Get-AgySamplePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [ValidateSet('stdout', 'stderr')][string]$Stream = 'stdout'
    )

    return (Join-Path (Join-Path $script:AgyFixtureRoot 'samples') ($Name + '.' + $Stream + '.txt'))
}

function New-AgyTestRegistry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Directory,

        # 額外的 antigravity 執行者（id、model、effort、accepts、order 的雜湊表）。預設為 agy-review、agy-factcheck、agy-advisor 三個。
        [object[]]$Executor
    )

    # 複製真實登錄表，只附加 antigravity 執行者，不改動其他欄位。登錄表尚未登記 antigravity 執行者時，測試也能驗證入口。
    $null = [IO.Directory]::CreateDirectory($Directory)
    $raw = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $script:AgyScriptsRoot 'dispatch\executor-registry.json'), (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))) -AsHashTable -Depth 20
    $raw['executors'] = @($raw['executors'] | Where-Object { $_['platform'] -cne 'antigravity' })
    if ($null -eq $Executor) {
        $Executor = @(
            @{ id = 'agy-review'; accepts = @('review'); order = 28; model = 'gemini-fake-model'; effort = 'high'; gated = $false }
            @{ id = 'agy-factcheck'; accepts = @('factcheck'); order = 33; model = 'gemini-fake-model'; effort = 'medium'; gated = $false; tags = @('web') }
            @{ id = 'agy-advisor'; accepts = @('advise'); order = 38; model = 'gemini-fake-model'; effort = 'high'; gated = $true }
        )
    }
    foreach ($item in $Executor) {
        $tags = if ($item.ContainsKey('tags')) { @($item['tags']) } else { @() }
        $node = [ordered]@{
            id = [string]$item['id']; display = ('Agy ' + [string]$item['id']); platform = 'antigravity'; model = [string]$item['model']; effort = [string]$item['effort']
            family = 'gemini'; entry = 'scripts/Invoke-AgyRun.ps1'; accepts = @($item['accepts']); tags = $tags; when = [ordered]@{}; order = [int]$item['order']; gated = [bool]$item['gated']
        }
        # test 執行者的 MCP 伺服器（登錄表節點頂層的 mcpServers，結構同出貨登錄表）。
        if ($item.ContainsKey('mcpServers')) { $node['mcpServers'] = $item['mcpServers'] }
        $raw['executors'] += $node
    }
    $path = Join-Path $Directory 'executor-registry.json'
    Write-TestUtf8 -Path $path -Text (ConvertTo-Json -InputObject $raw -Depth 20)
    return $path
}

function Set-AgyScenario {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][hashtable]$Scenario
    )

    # 寫 <Directory>\scenario.json 並回傳路徑；呼叫紀錄在同目錄的 calls.jsonl。
    $null = [IO.Directory]::CreateDirectory($Directory)
    $path = Join-Path $Directory 'scenario.json'
    Write-TestUtf8 -Path $path -Text (ConvertTo-Json -InputObject $Scenario -Depth 12)
    return $path
}

function Get-AgyCall {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Directory)

    $path = Join-Path $Directory 'calls.jsonl'
    if (-not [IO.File]::Exists($path)) { return @() }
    return @(Get-Content -LiteralPath $path | ForEach-Object { ConvertFrom-Json -InputObject $_ })
}

function Get-AgyRunOutput {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$StdoutSample,
        [string]$StderrSample
    )

    # 把 samples 內的實際輸出複製到 Directory，回傳 Read-AgyOutput 需要的兩個路徑。
    $null = [IO.Directory]::CreateDirectory($Directory)
    $stdoutPath = Join-Path $Directory ($StdoutSample + '.stdout.txt')
    $stderrPath = Join-Path $Directory ($StdoutSample + '.stderr.txt')
    [IO.File]::Copy((Get-AgySamplePath -Name $StdoutSample -Stream stdout), $stdoutPath, $true)
    if ([string]::IsNullOrEmpty($StderrSample)) { $StderrSample = $StdoutSample }
    [IO.File]::Copy((Get-AgySamplePath -Name $StderrSample -Stream stderr), $stderrPath, $true)
    return [pscustomobject]@{ stdout = $stdoutPath; stderr = $stderrPath }
}
