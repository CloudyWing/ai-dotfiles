#Requires -Version 7.0
[CmdletBinding()]
param()

# scripts/lib/login-state.ps1 與 scripts/Use-LoginState.ps1 的測試：
# 狀態檔判定（missing、invalid、expired、valid）、Stage 與 Clear（暫存、清掉 24 小時前的舊檔、讀不到輸出目錄）、
# launchSettings.json 網址解析（單一、多個、非本機位址、解析失敗）、work-root 判定、版控排除檢查，以及輸出不含狀態檔內容。
# 所有檔案都在暫存目錄內；Claude Code 使用者層登記檔以 -ClaudeConfigPath 指向暫存的假檔案，不讀寫真實的 ~\.claude.json。

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$useScript = Join-Path $repoRoot 'scripts\Use-LoginState.ps1'
$pwshCommand = Get-Command -Name 'pwsh' -ErrorAction Stop
$pwshPath = if ([string]::IsNullOrWhiteSpace($pwshCommand.Source)) { $pwshCommand.Path } else { $pwshCommand.Source }
$tempBase = Join-Path ([IO.Path]::GetTempPath()) ('use-login-state-' + [guid]::NewGuid().ToString('N'))
$utf8 = New-Object System.Text.UTF8Encoding($false)
$secretCookieValue = 'SECRET-COOKIE-VALUE-12345'
$failed = 0
$passed = 0

. (Join-Path $repoRoot 'scripts\lib\login-state.ps1')

function Test-Case {
    param([string]$Id, [scriptblock]$Check)
    try {
        $output = @(& $Check)
        $result = if ($output.Count -gt 0) { $output[-1] } else { $false }
        if (-not $result) { throw '條件不成立' }
        $script:passed++
        Write-Output "PASS $Id"
    }
    catch {
        $script:failed++
        Write-Output "FAIL $Id $($_.Exception.Message)"
    }
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message = '')
    if ($Expected -cne $Actual) { throw ("預期 [$Expected]，實際 [$Actual] $Message") }
}

function New-TestDirectory {
    $path = Join-Path $tempBase ([guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path $path -Force
    return $path
}

function Write-StateFile {
    param([string]$WorkRoot, [string]$Json)
    $path = Join-Path $WorkRoot '.local\ai-sessions\test-context\auth-state.json'
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force
    [IO.File]::WriteAllText($path, $Json, $utf8)
    return $path
}

function New-StateJson {
    param([double[]]$Expires = @(-1), [int]$Origins = 1)
    $cookies = @(foreach ($value in $Expires) { [ordered]@{ name = 'session'; value = $secretCookieValue; domain = 'localhost'; path = '/'; expires = $value; httpOnly = $true; secure = $false; sameSite = 'Lax' } })
    $originList = @(for ($index = 0; $index -lt $Origins; $index++) { [ordered]@{ origin = 'http://localhost:5000'; localStorage = @() } })
    return ([ordered]@{ cookies = $cookies; origins = $originList } | ConvertTo-Json -Depth 6)
}

function Write-ClaudeConfig {
    param([string]$OutputDir, [switch]$WithoutPlaywright)
    $path = Join-Path (New-TestDirectory) 'claude.json'
    $servers = [ordered]@{}
    if (-not $WithoutPlaywright) { $servers['playwright'] = [ordered]@{ type = 'stdio'; command = 'cmd'; args = @('/c', 'npx', '-y', '@playwright/mcp@latest'); env = [ordered]@{ PLAYWRIGHT_MCP_OUTPUT_DIR = $OutputDir } } }
    [IO.File]::WriteAllText($path, ([ordered]@{ mcpServers = $servers } | ConvertTo-Json -Depth 6), $utf8)
    return $path
}

function Invoke-Use {
    # 以子行程執行 Use-LoginState.ps1，回傳結束碼、原始輸出與解析後的 key=value。
    param([string[]]$Argument)
    $global:LASTEXITCODE = 0
    $text = (& $pwshPath -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $useScript @Argument 2>&1 | Out-String)
    $code = $LASTEXITCODE
    $values = @{}
    foreach ($line in ($text -split "`r?`n")) {
        $index = $line.IndexOf('=')
        if ($index -gt 0) { $values[$line.Substring(0, $index)] = $line.Substring($index + 1) }
    }
    return [pscustomobject]@{ ExitCode = $code; Text = $text; Value = $values }
}

try {
    $null = New-Item -ItemType Directory -Path $tempBase -Force
    $fixedNow = '2026-12-20T12:00:00Z'
    $futureSeconds = [double][DateTimeOffset]::Parse('2027-12-20T00:00:00Z').ToUnixTimeSeconds()
    $pastSeconds = [double][DateTimeOffset]::Parse('2026-01-01T00:00:00Z').ToUnixTimeSeconds()

    Test-Case 'S01 Status：狀態檔不存在為 missing，結束碼 1，last_write_time_utc 為 none' {
        $root = New-TestDirectory
        $run = Invoke-Use -Argument @('-Action', 'Status', '-WorkRoot', $root)
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-Equal 'missing' $run.Value['status']
        Assert-Equal 'none' $run.Value['last_write_time_utc']
        Assert-Equal 'none' $run.Value['earliest_expiry_utc']
        $true
    }
    Test-Case 'S02 Status：0 位元組為 invalid' {
        $root = New-TestDirectory
        $null = Write-StateFile -WorkRoot $root -Json ''
        $run = Invoke-Use -Argument @('-Action', 'Status', '-WorkRoot', $root)
        Assert-Equal 'invalid' $run.Value['status'] $run.Text
        Assert-Equal 1 $run.ExitCode
        $true
    }
    Test-Case 'S03 Status：壞 JSON 為 invalid' {
        $root = New-TestDirectory
        $null = Write-StateFile -WorkRoot $root -Json '{ "cookies": [ '
        $run = Invoke-Use -Argument @('-Action', 'Status', '-WorkRoot', $root)
        Assert-Equal 'invalid' $run.Value['status'] $run.Text
        $true
    }
    Test-Case 'S04 Status：缺 origins 陣列、或 cookies 與 origins 皆空為 invalid' {
        $root = New-TestDirectory
        $null = Write-StateFile -WorkRoot $root -Json '{ "cookies": [ { "name": "a", "value": "b", "expires": -1 } ] }'
        $missingOrigins = Invoke-Use -Argument @('-Action', 'Status', '-WorkRoot', $root)
        $null = Write-StateFile -WorkRoot $root -Json '{ "cookies": [], "origins": [] }'
        $bothEmpty = Invoke-Use -Argument @('-Action', 'Status', '-WorkRoot', $root)
        Assert-Equal 'invalid' $missingOrigins.Value['status'] $missingOrigins.Text
        Assert-Equal 'invalid' $bothEmpty.Value['status'] $bothEmpty.Text
        $true
    }
    Test-Case 'S05 Status：Cookie 的 expires 全部已過期且沒有工作階段 Cookie 為 expired，並輸出最早到期時間' {
        $root = New-TestDirectory
        $null = Write-StateFile -WorkRoot $root -Json (New-StateJson -Expires @($pastSeconds))
        $run = Invoke-Use -Argument @('-Action', 'Status', '-WorkRoot', $root, '-NowUtc', $fixedNow)
        Assert-Equal 'expired' $run.Value['status'] $run.Text
        Assert-Equal 1 $run.ExitCode
        Assert-Equal '2026-01-01T00:00:00Z' $run.Value['earliest_expiry_utc']
        $true
    }
    Test-Case 'S06 Status：含 expires 為 -1 的工作階段 Cookie 時為 valid；cookie_count 與 origin_count 正確' {
        $root = New-TestDirectory
        $null = Write-StateFile -WorkRoot $root -Json (New-StateJson -Expires @($pastSeconds, -1) -Origins 2)
        $run = Invoke-Use -Argument @('-Action', 'Status', '-WorkRoot', $root, '-NowUtc', $fixedNow)
        Assert-Equal 'valid' $run.Value['status'] $run.Text
        Assert-Equal 0 $run.ExitCode
        Assert-Equal '2' $run.Value['cookie_count']
        Assert-Equal '2' $run.Value['origin_count']
        $true
    }
    Test-Case 'S07 Status：仍有未到期的 Cookie 為 valid；earliest_expiry_utc 為最早的到期時間' {
        $root = New-TestDirectory
        $null = Write-StateFile -WorkRoot $root -Json (New-StateJson -Expires @($futureSeconds, ($futureSeconds + 86400)))
        $run = Invoke-Use -Argument @('-Action', 'Status', '-WorkRoot', $root, '-NowUtc', $fixedNow)
        Assert-Equal 'valid' $run.Value['status'] $run.Text
        Assert-Equal '2027-12-20T00:00:00Z' $run.Value['earliest_expiry_utc']
        $true
    }
    Test-Case 'S08 輸出不含狀態檔內容：Cookie 的值字串不出現在 Status、Stage、Clear 的輸出' {
        $root = New-TestDirectory
        $null = Write-StateFile -WorkRoot $root -Json (New-StateJson)
        $outputDir = New-TestDirectory
        $config = Write-ClaudeConfig -OutputDir $outputDir
        $texts = @(
            (Invoke-Use -Argument @('-Action', 'Status', '-WorkRoot', $root)).Text
            (Invoke-Use -Argument @('-Action', 'Stage', '-WorkRoot', $root, '-RunKey', 'k1', '-ClaudeConfigPath', $config)).Text
            (Invoke-Use -Argument @('-Action', 'Clear', '-WorkRoot', $root, '-RunKey', 'k1', '-ClaudeConfigPath', $config)).Text
        )
        foreach ($text in $texts) { Assert-True (-not $text.Contains($secretCookieValue)) '輸出含有 Cookie 的值' }
        $true
    }
    Test-Case 'S09 Stage：讀不到 Playwright 輸出目錄時為 unavailable，指出補救命令，結束碼 1' {
        $root = New-TestDirectory
        $null = Write-StateFile -WorkRoot $root -Json (New-StateJson)
        $config = Write-ClaudeConfig -OutputDir 'C:\unused' -WithoutPlaywright
        $run = Invoke-Use -Argument @('-Action', 'Stage', '-WorkRoot', $root, '-RunKey', 'k1', '-ClaudeConfigPath', $config)
        Assert-Equal 1 $run.ExitCode $run.Text
        Assert-Equal 'unavailable' $run.Value['status']
        Assert-Equal 'playwright-output-dir-missing' $run.Value['reason']
        Assert-True ($run.Value['remedy'] -like '*Register-McpServer.ps1 -Playwright -Replace*') $run.Text
        $missingFile = Invoke-Use -Argument @('-Action', 'Stage', '-WorkRoot', $root, '-RunKey', 'k1', '-ClaudeConfigPath', (Join-Path $tempBase 'no-such.json'))
        Assert-Equal 'unavailable' $missingFile.Value['status']
        $true
    }
    Test-Case 'S10 Stage：狀態檔不是 valid 時輸出該狀態並結束碼 1，不建立暫存檔' {
        $root = New-TestDirectory
        $outputDir = New-TestDirectory
        $config = Write-ClaudeConfig -OutputDir $outputDir
        $run = Invoke-Use -Argument @('-Action', 'Stage', '-WorkRoot', $root, '-RunKey', 'k1', '-ClaudeConfigPath', $config)
        Assert-Equal 1 $run.ExitCode
        Assert-Equal 'missing' $run.Value['status']
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $outputDir 'login-state'))) '不應建立 login-state 目錄'
        $true
    }
    Test-Case 'S11 Stage：複製到 <輸出目錄>\login-state\<RunKey>.json，輸出 staged 與路徑，並刪除 24 小時前的其他檔案（保留近期檔與自己的檔）' {
        $root = New-TestDirectory
        $source = Write-StateFile -WorkRoot $root -Json (New-StateJson)
        $outputDir = New-TestDirectory
        $config = Write-ClaudeConfig -OutputDir $outputDir
        $stageDir = Join-Path $outputDir 'login-state'
        $null = New-Item -ItemType Directory -Path $stageDir -Force
        $old = Join-Path $stageDir 'old-run.json'
        $recent = Join-Path $stageDir 'recent-run.json'
        [IO.File]::WriteAllText($old, '{}', $utf8)
        [IO.File]::WriteAllText($recent, '{}', $utf8)
        (Get-Item -LiteralPath $old).LastWriteTimeUtc = [datetime]::UtcNow.AddHours(-25)
        (Get-Item -LiteralPath $recent).LastWriteTimeUtc = [datetime]::UtcNow.AddHours(-1)
        $run = Invoke-Use -Argument @('-Action', 'Stage', '-WorkRoot', $root, '-RunKey', 'run-1', '-ClaudeConfigPath', $config)
        Assert-Equal 0 $run.ExitCode $run.Text
        Assert-Equal 'staged' $run.Value['status']
        $expectedPath = Join-Path $stageDir 'run-1.json'
        Assert-Equal $expectedPath $run.Value['staged_path']
        Assert-True (Test-Path -LiteralPath $expectedPath -PathType Leaf) '暫存檔不存在'
        Assert-Equal (Get-FileHash -LiteralPath $source).Hash (Get-FileHash -LiteralPath $expectedPath).Hash
        Assert-True (-not (Test-Path -LiteralPath $old)) '24 小時前的舊檔應被刪除'
        Assert-True (Test-Path -LiteralPath $recent) '近期的檔案應保留'
        $true
    }
    Test-Case 'S12 Clear：存在時 cleared 並刪除，再執行為 absent；輸出目錄讀不到時為 absent；結束碼皆 0' {
        $root = New-TestDirectory
        $null = Write-StateFile -WorkRoot $root -Json (New-StateJson)
        $outputDir = New-TestDirectory
        $config = Write-ClaudeConfig -OutputDir $outputDir
        $null = Invoke-Use -Argument @('-Action', 'Stage', '-WorkRoot', $root, '-RunKey', 'run-1', '-ClaudeConfigPath', $config)
        $first = Invoke-Use -Argument @('-Action', 'Clear', '-WorkRoot', $root, '-RunKey', 'run-1', '-ClaudeConfigPath', $config)
        $second = Invoke-Use -Argument @('-Action', 'Clear', '-WorkRoot', $root, '-RunKey', 'run-1', '-ClaudeConfigPath', $config)
        $noConfig = Invoke-Use -Argument @('-Action', 'Clear', '-WorkRoot', $root, '-RunKey', 'run-1', '-ClaudeConfigPath', (Join-Path $tempBase 'no-such.json'))
        Assert-Equal 'cleared' $first.Value['status']
        Assert-Equal 'absent' $second.Value['status']
        Assert-Equal 'absent' $noConfig.Value['status']
        Assert-Equal 0 ($first.ExitCode + $second.ExitCode + $noConfig.ExitCode)
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $outputDir 'login-state\run-1.json'))) '暫存檔應已刪除'
        $true
    }
    Test-Case 'S13 參數錯誤結束碼 2：未知的 Action、缺 WorkRoot、Stage 缺 RunKey、RunKey 含路徑字元' {
        $root = New-TestDirectory
        Assert-Equal 2 (Invoke-Use -Argument @('-Action', 'Delete', '-WorkRoot', $root)).ExitCode
        Assert-Equal 2 (Invoke-Use -Argument @('-Action', 'Status')).ExitCode
        Assert-Equal 2 (Invoke-Use -Argument @('-Action', 'Stage', '-WorkRoot', $root)).ExitCode
        Assert-Equal 2 (Invoke-Use -Argument @('-Action', 'Clear', '-WorkRoot', $root, '-RunKey', '..\evil')).ExitCode
        Assert-Equal 2 (Invoke-Use -Argument @('-Action', 'Stage', '-WorkRoot', $root, '-RunKey', 'a b')).ExitCode
        $true
    }

    Test-Case 'L01 launchSettings.json 只有一個本機網址：回傳該網址' {
        $root = New-TestDirectory
        $propertyDir = Join-Path $root 'Properties'
        $null = New-Item -ItemType Directory -Path $propertyDir -Force
        [IO.File]::WriteAllText((Join-Path $propertyDir 'launchSettings.json'), '{ "profiles": { "Web": { "applicationUrl": "http://localhost:5000" } } }', $utf8)
        $found = Get-LaunchSettingsUrl -WorkRoot $root
        Assert-Equal 1 @($found.Url).Count
        Assert-Equal 'http://localhost:5000' @($found.Url)[0]
        Assert-Equal 0 @($found.Warning).Count
        $true
    }
    Test-Case 'L02 launchSettings.json 多個網址（含以 ; 分隔、重複、子專案的檔案）：依出現順序去重，略過 bin 與 node_modules 內的檔案' {
        $root = New-TestDirectory
        $propertyDir = Join-Path $root 'src\Web\Properties'
        $null = New-Item -ItemType Directory -Path $propertyDir -Force
        [IO.File]::WriteAllText((Join-Path $propertyDir 'launchSettings.json'), '{ "profiles": { "Http": { "applicationUrl": "https://localhost:7001;http://localhost:5001" }, "Again": { "applicationUrl": "http://localhost:5001" } } }', $utf8)
        $ignoredDir = Join-Path $root 'node_modules\x\Properties'
        $null = New-Item -ItemType Directory -Path $ignoredDir -Force
        [IO.File]::WriteAllText((Join-Path $ignoredDir 'launchSettings.json'), '{ "profiles": { "N": { "applicationUrl": "http://localhost:9999" } } }', $utf8)
        $found = Get-LaunchSettingsUrl -WorkRoot $root
        Assert-Equal 'https://localhost:7001,http://localhost:5001' (@($found.Url) -join ',')
        $true
    }
    Test-Case 'L03 非本機位址與非 http 位址被濾除；127.0.0.1 與 [::1] 保留' {
        $root = New-TestDirectory
        $propertyDir = Join-Path $root 'Properties'
        $null = New-Item -ItemType Directory -Path $propertyDir -Force
        [IO.File]::WriteAllText((Join-Path $propertyDir 'launchSettings.json'), '{ "profiles": { "A": { "applicationUrl": "http://example.com:5000;http://127.0.0.1:5002;http://[::1]:5003;ftp://localhost:21;http://0.0.0.0:5004" } } }', $utf8)
        $found = Get-LaunchSettingsUrl -WorkRoot $root
        Assert-Equal 'http://127.0.0.1:5002,http://[::1]:5003' (@($found.Url) -join ',')
        $true
    }
    Test-Case 'L04 launchSettings.json 解析失敗：回傳警告，不丟例外，網址為空' {
        $root = New-TestDirectory
        $propertyDir = Join-Path $root 'Properties'
        $null = New-Item -ItemType Directory -Path $propertyDir -Force
        [IO.File]::WriteAllText((Join-Path $propertyDir 'launchSettings.json'), '{ not json', $utf8)
        $found = Get-LaunchSettingsUrl -WorkRoot $root
        Assert-Equal 0 @($found.Url).Count
        Assert-Equal 1 @($found.Warning).Count
        $true
    }
    Test-Case 'W01 Resolve-LoginStateWorkRoot：有 -WorkRoot 時用它；否則取往上最近的技術棧根標記；沒有標記時取起點' {
        $root = New-TestDirectory
        $project = Join-Path $root 'src\Web'
        $null = New-Item -ItemType Directory -Path (Join-Path $project 'Pages') -Force
        [IO.File]::WriteAllText((Join-Path $project 'Web.csproj'), '<Project />', $utf8)
        Assert-Equal $project (Resolve-LoginStateWorkRoot -WorkRoot '' -StartPath (Join-Path $project 'Pages'))
        $explicit = New-TestDirectory
        Assert-Equal $explicit (Resolve-LoginStateWorkRoot -WorkRoot $explicit -StartPath (Join-Path $project 'Pages'))
        $true
    }
    Test-Case 'G01 Test-LoginStateIgnored：非 Git 工作樹為 true；工作樹內 .local 未被忽略為 false，被忽略為 true' {
        $plain = New-TestDirectory
        $repo = New-TestDirectory
        & git -C $repo init --quiet
        Assert-Equal 0 $LASTEXITCODE
        $emptyConfig = Join-Path $tempBase 'empty-gitconfig'
        [IO.File]::WriteAllText($emptyConfig, '', $utf8)
        $saved = @($env:GIT_CONFIG_GLOBAL, $env:GIT_CONFIG_NOSYSTEM, $env:XDG_CONFIG_HOME)
        try {
            # 使用者的全域 excludes 可能已忽略 .local，測試改用空的全域設定。
            $env:GIT_CONFIG_GLOBAL = $emptyConfig
            $env:GIT_CONFIG_NOSYSTEM = '1'
            $env:XDG_CONFIG_HOME = $tempBase
            $notIgnored = Test-LoginStateIgnored -WorkRoot $repo
            [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), ".local/`n", $utf8)
            $ignored = Test-LoginStateIgnored -WorkRoot $repo
        }
        finally { $env:GIT_CONFIG_GLOBAL = $saved[0]; $env:GIT_CONFIG_NOSYSTEM = $saved[1]; $env:XDG_CONFIG_HOME = $saved[2] }
        Assert-True (Test-LoginStateIgnored -WorkRoot $plain) '非 Git 工作樹應為 true'
        Assert-True (-not $notIgnored) '.local 未被忽略應為 false'
        Assert-True $ignored '.local 被忽略應為 true'
        $true
    }
    Test-Case 'C01 Get-PlaywrightMcpOutputDir：讀得到時回傳設定值；缺檔、缺 playwright、相對路徑回傳 null' {
        $outputDir = New-TestDirectory
        Assert-Equal $outputDir (Get-PlaywrightMcpOutputDir -ClaudeConfigPath (Write-ClaudeConfig -OutputDir $outputDir))
        Assert-True ($null -eq (Get-PlaywrightMcpOutputDir -ClaudeConfigPath (Join-Path $tempBase 'none.json'))) '缺檔應為 null'
        Assert-True ($null -eq (Get-PlaywrightMcpOutputDir -ClaudeConfigPath (Write-ClaudeConfig -OutputDir $outputDir -WithoutPlaywright))) '缺 playwright 應為 null'
        Assert-True ($null -eq (Get-PlaywrightMcpOutputDir -ClaudeConfigPath (Write-ClaudeConfig -OutputDir 'relative\dir'))) '相對路徑應為 null'
        $true
    }
}
catch {
    $failed++
    Write-Output "FAIL test-use-login-state $($_.Exception.Message)"
}
finally {
    if (Test-Path -LiteralPath $tempBase) { Remove-Item -LiteralPath $tempBase -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Output "PASSED: $passed"
Write-Output "FAILED: $failed"
if ($failed -gt 0) { exit 1 }
exit 0
