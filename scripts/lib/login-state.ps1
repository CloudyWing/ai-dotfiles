#Requires -Version 7.0
# 登入狀態檔（auth-state.json）的共用函式：work-root 判定、launchSettings.json 網址解析、狀態檔位置與判定、Playwright MCP 輸出目錄讀取。
# 狀態檔放在 repo 與 work-root 之外的狀態根目錄（預設 ~\.wing-ai，環境變數 AI_AGENTS_STATE_ROOT 可覆寫為其他絕對路徑，測試也以它指向暫存目錄），
# 位置為 <狀態根目錄>\login-state\<key>\auth-state.json，使外部執行者（agy 的工作目錄與 --add-dir、Codex 沙盒可讀根目錄）讀不到它；
# <key> 由 work-root 正規化後雜湊而得。舊位置見 Get-LoginStateLegacyPath，只供偵測與清除，不再讀作狀態檔。
# 只定義函式，不寫檔、不呼叫網路。只被 scripts\Use-LoginState.ps1 與 scripts\entry\60-login-state.ps1 載入，
# 不被選派入口（Select-DispatchExecutor.ps1）與 .githooks\Show-SetupReminder.ps1 載入。
# 本檔的函式不輸出狀態檔的內容，只回傳筆數、到期時間與狀態名稱。
Set-StrictMode -Version Latest

$script:LoginStateStackMarker = @('*.sln', '*.slnx', '*.csproj', 'package.json', 'pyproject.toml', 'requirements.txt', 'pom.xml', 'build.gradle', 'settings.gradle', 'go.mod')
$script:LoginStateSkipDirectory = @('bin', 'obj', 'node_modules', '.local', '.git')

function Get-LoginStateRoot {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    # 狀態根目錄：環境變數 AI_AGENTS_STATE_ROOT 優先，否則為使用者目錄下的 .wing-ai。
    # 覆寫值須為絕對路徑；相對路徑會依各行程的目前目錄解析出不同位置，因此拒絕。
    $override = $env:AI_AGENTS_STATE_ROOT
    if (-not [string]::IsNullOrWhiteSpace($override)) {
        $override = $override.Trim()
        if (-not [System.IO.Path]::IsPathFullyQualified($override)) { throw ('環境變數 AI_AGENTS_STATE_ROOT 必須是絕對路徑：' + $override) }
        return [System.IO.Path]::GetFullPath($override)
    }
    return (Join-Path ([System.Environment]::GetFolderPath('UserProfile')) '.wing-ai')
}

function Get-LoginStateKey {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$WorkRoot)

    # work-root 正規化（GetFullPath、去尾端分隔符、轉小寫）後以 UTF-8 計 SHA-256，取前 16 個十六進位小寫字元。
    $normalized = [System.IO.Path]::GetFullPath($WorkRoot).TrimEnd([char[]]@('\', '/')).ToLowerInvariant()
    $hash = [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($normalized))
    return ([System.Convert]::ToHexString($hash).ToLowerInvariant().Substring(0, 16))
}

function Get-LoginStatePath {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$WorkRoot)

    # 狀態檔位置：<狀態根目錄>\login-state\<key>\auth-state.json
    return (Join-Path (Join-Path (Join-Path (Get-LoginStateRoot) 'login-state') (Get-LoginStateKey -WorkRoot $WorkRoot)) 'auth-state.json')
}

function Test-LoginStateLocationSafe {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkRoot)

    # 檢查狀態檔目錄：(a) 不在 work-root 之內（正規化完整路徑、大小寫不敏感、以路徑分隔符為界）；
    # (b) 不在 Git 工作樹內（從狀態檔目錄往上第一個已存在的祖先目錄執行 git rev-parse --is-inside-work-tree；找不到 git 時略過）。
    # 回傳 Safe（布林）與 Reason（不符時的說明，符合時為空字串）。不寫檔。
    $stateDirectory = [System.IO.Path]::GetFullPath((Split-Path -Parent (Get-LoginStatePath -WorkRoot $WorkRoot))).TrimEnd([char[]]@('\', '/'))
    $rootFull = [System.IO.Path]::GetFullPath($WorkRoot).TrimEnd([char[]]@('\', '/'))
    if ($stateDirectory.Equals($rootFull, [System.StringComparison]::OrdinalIgnoreCase) -or
        $stateDirectory.StartsWith($rootFull + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Safe = $false; Reason = ('狀態檔目錄 ' + $stateDirectory + ' 位於 work-root 之內') }
    }
    $git = Get-Command -Name 'git' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $git) {
        $ancestor = $stateDirectory
        while (-not [string]::IsNullOrEmpty($ancestor) -and -not (Test-Path -LiteralPath $ancestor -PathType Container)) { $ancestor = [System.IO.Path]::GetDirectoryName($ancestor) }
        if (-not [string]::IsNullOrEmpty($ancestor)) {
            $inside = (& $git.Source -C $ancestor rev-parse --is-inside-work-tree 2>$null | Out-String).Trim()
            if ($LASTEXITCODE -eq 0 -and $inside -ceq 'true') {
                return [pscustomobject]@{ Safe = $false; Reason = ('狀態檔目錄 ' + $stateDirectory + ' 位於 Git 工作樹內') }
            }
        }
    }
    return [pscustomobject]@{ Safe = $true; Reason = '' }
}

function Get-LoginStateLegacyPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$WorkRoot)

    # 舊位置：<work-root>\.local\ai-sessions\test-context\auth-state.json。只供偵測與清除，不作為狀態檔讀取。
    return (Join-Path $WorkRoot '.local\ai-sessions\test-context\auth-state.json')
}

function Resolve-LoginStateWorkRoot {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$WorkRoot,
        [string]$StartPath = (Get-Location).Path
    )

    # 有 WorkRoot 時用它；否則從 StartPath 往上找最近的技術棧根標記，找不到時取 git rev-parse --show-toplevel，再找不到時取 StartPath。
    if (-not [string]::IsNullOrWhiteSpace($WorkRoot)) { return [System.IO.Path]::GetFullPath($WorkRoot) }
    $current = [System.IO.Path]::GetFullPath($StartPath)
    $directory = $current
    while (-not [string]::IsNullOrEmpty($directory)) {
        foreach ($pattern in $script:LoginStateStackMarker) {
            $hit = @(Get-ChildItem -LiteralPath $directory -Filter $pattern -File -ErrorAction SilentlyContinue)
            if ($hit.Count -gt 0) { return $directory }
        }
        $directory = [System.IO.Path]::GetDirectoryName($directory)
    }
    $git = Get-Command -Name 'git' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $git) {
        $top = (& $git.Source -C $current rev-parse --show-toplevel 2>$null | Out-String).Trim()
        if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($top)) { return [System.IO.Path]::GetFullPath($top) }
    }
    return $current
}

function Get-LaunchSettingsFile {
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][string]$WorkRoot, [int]$MaxDepth = 3)

    # work-root 本身與深度 MaxDepth 層內的 Properties\launchSettings.json，略過 bin、obj、node_modules、.local。
    $found = New-Object 'System.Collections.Generic.List[string]'
    $queue = New-Object 'System.Collections.Generic.Queue[object]'
    $queue.Enqueue([pscustomobject]@{ Path = $WorkRoot; Depth = 0 })
    while ($queue.Count -gt 0) {
        $item = $queue.Dequeue()
        $candidate = Join-Path $item.Path 'Properties\launchSettings.json'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { $found.Add($candidate) }
        if ($item.Depth -ge $MaxDepth) { continue }
        $children = @(Get-ChildItem -LiteralPath $item.Path -Directory -ErrorAction SilentlyContinue | Where-Object { $script:LoginStateSkipDirectory -notcontains $_.Name } | Sort-Object Name)
        foreach ($child in $children) { $queue.Enqueue([pscustomobject]@{ Path = $child.FullName; Depth = $item.Depth + 1 }) }
    }
    return $found.ToArray()
}

function Get-LaunchSettingsUrl {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkRoot)

    # 回傳 Url（依出現順序去重的本機 http 或 https 位址）與 Warning（解析失敗的檔案）。
    $urls = New-Object 'System.Collections.Generic.List[string]'
    $warnings = New-Object 'System.Collections.Generic.List[string]'
    $localHost = @('localhost', '127.0.0.1', '[::1]', '::1')
    foreach ($file in @(Get-LaunchSettingsFile -WorkRoot $WorkRoot)) {
        try { $settings = Get-Content -LiteralPath $file -Raw -Encoding utf8 | ConvertFrom-Json -AsHashTable }
        catch {
            $warnings.Add('無法解析 ' + $file + '：' + $_.Exception.Message)
            continue
        }
        if ($settings -isnot [System.Collections.IDictionary] -or -not $settings.Contains('profiles') -or $settings['profiles'] -isnot [System.Collections.IDictionary]) { continue }
        foreach ($profileName in $settings['profiles'].Keys) {
            $profile = $settings['profiles'][$profileName]
            if ($profile -isnot [System.Collections.IDictionary] -or -not $profile.Contains('applicationUrl') -or $profile['applicationUrl'] -isnot [string]) { continue }
            foreach ($raw in ($profile['applicationUrl'] -split ';')) {
                $text = $raw.Trim()
                if ([string]::IsNullOrWhiteSpace($text)) { continue }
                $uri = $null
                if (-not [System.Uri]::TryCreate($text, [System.UriKind]::Absolute, [ref]$uri)) { continue }
                if ($uri.Scheme -cne 'http' -and $uri.Scheme -cne 'https') { continue }
                if ($localHost -notcontains $uri.Host.ToLowerInvariant()) { continue }
                if (-not $urls.Contains($text)) { $urls.Add($text) }
            }
        }
    }
    return [pscustomobject]@{ Url = $urls.ToArray(); Warning = $warnings.ToArray() }
}

function Get-LoginStateStatus {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [datetime]$NowUtc = [datetime]::UtcNow
    )

    # 狀態：missing（檔案不存在）、invalid（0 位元組、JSON 解析失敗、缺 cookies 或 origins 陣列、或兩者皆空）、
    # expired（有 expires 大於 0 的 Cookie，且它們全部已到期，又沒有 expires 為 -1 的工作階段 Cookie）、valid。
    $result = [pscustomobject]@{
        Status            = 'missing'
        Path              = $Path
        CookieCount       = 0
        OriginCount       = 0
        EarliestExpiryUtc = $null
        LastWriteTimeUtc  = $null
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $result }
    $item = Get-Item -LiteralPath $Path
    $result.LastWriteTimeUtc = $item.LastWriteTimeUtc
    $result.Status = 'invalid'
    if ($item.Length -eq 0) { return $result }
    try { $state = Get-Content -LiteralPath $Path -Raw -Encoding utf8 | ConvertFrom-Json -AsHashTable }
    catch { return $result }
    if ($state -isnot [System.Collections.IDictionary]) { return $result }
    if (-not $state.Contains('cookies') -or -not $state.Contains('origins')) { return $result }
    if ($state['cookies'] -isnot [System.Collections.IList] -or $state['origins'] -isnot [System.Collections.IList]) { return $result }
    $cookies = @($state['cookies'])
    $result.CookieCount = $cookies.Count
    $result.OriginCount = @($state['origins']).Count
    if ($result.CookieCount -eq 0 -and $result.OriginCount -eq 0) { return $result }

    $nowSeconds = [double][System.DateTimeOffset]::new([datetime]::SpecifyKind($NowUtc, [System.DateTimeKind]::Utc)).ToUnixTimeSeconds()
    $positive = New-Object 'System.Collections.Generic.List[double]'
    $hasSession = $false
    foreach ($cookie in $cookies) {
        if ($cookie -isnot [System.Collections.IDictionary] -or -not $cookie.Contains('expires')) { continue }
        $expires = 0.0
        if (-not [double]::TryParse([string]$cookie['expires'], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$expires)) { continue }
        if ($expires -gt 0) { $positive.Add($expires) }
        elseif ($expires -eq -1) { $hasSession = $true }
    }
    if ($positive.Count -gt 0) {
        $earliest = ($positive | Measure-Object -Minimum).Minimum
        $result.EarliestExpiryUtc = [System.DateTimeOffset]::FromUnixTimeSeconds([long][math]::Floor($earliest)).UtcDateTime
        $allExpired = (@($positive | Where-Object { $_ -gt $nowSeconds }).Count -eq 0)
        if ($allExpired -and -not $hasSession) {
            $result.Status = 'expired'
            return $result
        }
    }
    $result.Status = 'valid'
    return $result
}

function Get-PlaywrightMcpOutputDir {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$ClaudeConfigPath)

    # 讀 Claude Code 使用者層登記的 mcpServers.playwright.env.PLAYWRIGHT_MCP_OUTPUT_DIR，只讀不寫；讀不到時回傳 $null。
    if (-not (Test-Path -LiteralPath $ClaudeConfigPath -PathType Leaf)) { return $null }
    try { $config = Get-Content -LiteralPath $ClaudeConfigPath -Raw -Encoding utf8 | ConvertFrom-Json -AsHashTable }
    catch { return $null }
    if ($config -isnot [System.Collections.IDictionary] -or -not $config.Contains('mcpServers') -or $config['mcpServers'] -isnot [System.Collections.IDictionary]) { return $null }
    $servers = $config['mcpServers']
    if (-not $servers.Contains('playwright') -or $servers['playwright'] -isnot [System.Collections.IDictionary]) { return $null }
    $entry = $servers['playwright']
    if (-not $entry.Contains('env') -or $entry['env'] -isnot [System.Collections.IDictionary]) { return $null }
    if (-not $entry['env'].Contains('PLAYWRIGHT_MCP_OUTPUT_DIR') -or $entry['env']['PLAYWRIGHT_MCP_OUTPUT_DIR'] -isnot [string]) { return $null }
    $value = [string]$entry['env']['PLAYWRIGHT_MCP_OUTPUT_DIR']
    if ([string]::IsNullOrWhiteSpace($value) -or -not [System.IO.Path]::IsPathFullyQualified($value)) { return $null }
    return $value
}
