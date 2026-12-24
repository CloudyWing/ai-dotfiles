#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scriptPath = (Resolve-Path (Join-Path $PSScriptRoot '..\Select-DispatchExecutor.ps1')).Path
$registryPath = (Resolve-Path (Join-Path $PSScriptRoot '..\dispatch\executor-registry.json')).Path
$libraryPath = (Resolve-Path (Join-Path $PSScriptRoot '..\lib\executor-registry.ps1')).Path
$healthLibraryPath = (Resolve-Path (Join-Path $PSScriptRoot '..\lib\codex-account-health.ps1')).Path
$agyHealthLibraryPath = (Resolve-Path (Join-Path $PSScriptRoot '..\lib\agy-health.ps1')).Path
$asciiJsonLibraryPath = (Resolve-Path (Join-Path $PSScriptRoot '..\lib\ascii-json.ps1')).Path
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('select-executor-' + [guid]::NewGuid().ToString('N'))
# 預設不讀真實帳號健康狀態檔：未指定 -MachineConfigPath 時一律指向不存在的 machine.json。
$noMachinePath = Join-Path $tempRoot 'no-machine\machine.json'
$hostPath = (Get-Process -Id $PID).Path
$failed = 0
$passed = 0
$script:DefaultRegistry = $null

function Test-Case {
    param([string]$Id, [scriptblock]$Check)
    try {
        if (-not (& $Check)) { throw '條件不成立' }
        $script:passed++
        Write-Output "PASS $Id"
    }
    catch {
        $script:failed++
        Write-Output "FAIL $Id $($_.Exception.Message)"
    }
}

function ConvertTo-QuotedArgument {
    param([AllowEmptyString()][string]$Value)

    if ($Value -ne '' -and $Value -notmatch '[\s"]') { return $Value }
    return '"' + ($Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

function Invoke-Selector {
    param([string[]]$Arguments = @(), [string]$Registry, [string]$WorkingDirectory, [switch]$NoDefaultMachine)

    # 未指定 -Registry 時使用 $script:DefaultRegistry（預設為空，即出貨登錄表）；T046 之後的 Codex 與 Claude 選派案例改指向不含 antigravity 節點的副本。
    if ([string]::IsNullOrWhiteSpace($Registry) -and -not [string]::IsNullOrWhiteSpace($script:DefaultRegistry)) { $Registry = $script:DefaultRegistry }
    $all = @('-NoProfile', '-NonInteractive', '-File', $scriptPath) + $Arguments
    if (-not $NoDefaultMachine -and @($Arguments) -notcontains '-MachineConfigPath') { $all += @('-MachineConfigPath', $noMachinePath) }
    if (-not [string]::IsNullOrWhiteSpace($Registry)) { $all += @('-RegistryPath', $Registry) }
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $hostPath
    $startInfo.Arguments = ($all | ForEach-Object { ConvertTo-QuotedArgument -Value $_ }) -join ' '
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) { $startInfo.WorkingDirectory = $WorkingDirectory }
    $startInfo.StandardOutputEncoding = [Text.Encoding]::UTF8
    $startInfo.StandardErrorEncoding = [Text.Encoding]::UTF8
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        $null = $process.Start()
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) { $process.Kill(); throw '選派入口逾時' }
        $process.WaitForExit()
        $json = $null
        $out = $stdoutTask.Result
        if (-not [string]::IsNullOrWhiteSpace($out)) { $json = $out | ConvertFrom-Json }
        return [pscustomobject]@{ ExitCode = $process.ExitCode; StdOut = $out; StdErr = $stderrTask.Result; Json = $json }
    }
    finally {
        $process.Dispose()
    }
}

function Split-Args {
    param([string]$Text)

    return @($Text -split '\s+' | Where-Object { $_ -ne '' })
}

function New-RegistryCopy {
    param([string]$Name, [scriptblock]$Mutate)

    $registry = Get-Content -LiteralPath $registryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    # 預設登錄表切換為不含 antigravity 節點的副本之後，衍生副本同樣不含 antigravity 節點。
    if (-not [string]::IsNullOrWhiteSpace($script:DefaultRegistry)) { $registry.executors = @($registry.executors | Where-Object { $_.platform -cne 'antigravity' }) }
    & $Mutate $registry
    $path = Join-Path $tempRoot ($Name + '.json')
    [IO.File]::WriteAllText($path, ($registry | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
    return $path
}

function Save-GitBlob {
    # 以位元組原樣取出 git 物件（經 PowerShell 管線會依主控台編碼轉碼而毀損 UTF-8）。
    param([string]$Repository, [string]$Spec, [string]$Destination)

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = 'git'
    foreach ($item in @('-C', $Repository, 'show', $Spec)) { [void]$startInfo.ArgumentList.Add($item) }
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $file = [IO.File]::Create($Destination)
        try { $process.StandardOutput.BaseStream.CopyTo($file) } finally { $file.Dispose() }
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw ('git show ' + $Spec + ' 失敗') }
    }
    finally { $process.Dispose() }
}

function New-FixtureRegistry {
    # 自建的假登錄表，執行者與類型名稱都與出貨登錄表無關。選派規則的案例一律用它，出貨登錄表增減執行者不影響這些案例。
    # 候選排序的設計：probe 類型的優先條件為 net、gui，五位候選的排序值與優先條件滿足情形刻意相反，
    # 只依排序值會得到 charlie、delta、golf、echo，依規則應為 echo、delta、golf、charlie。
    param([string]$Name, [scriptblock]$Mutate)

    $registry = [pscustomobject]@{
        schema          = 'ai-agents.executor-registry.v1'
        tags            = [pscustomobject]@{ hard = @('write', 'run', 'net', 'gui') }
        flags           = @('E', 'T')
        codexEfforts    = @('low', 'medium', 'high')
        agyEfforts      = @('low', 'medium', 'high', 'xhigh')
        retiredProfiles = @('old')
        maxIncomplete   = 3
        types           = [pscustomobject]@{
            edit  = [pscustomobject]@{ requiredFlags = @('E', 'T'); impliedTags = @('write'); forbiddenTags = @() }
            look  = [pscustomobject]@{ requiredFlags = @(); impliedTags = @(); forbiddenTags = @('write') }
            check = [pscustomobject]@{ requiredFlags = @(); impliedTags = @(); forbiddenTags = @('write') }
            probe = [pscustomobject]@{ requiredFlags = @(); impliedTags = @(); forbiddenTags = @('write'); preferred = @('net', 'gui') }
            ask   = [pscustomobject]@{ requiredFlags = @(); impliedTags = @(); forbiddenTags = @('write') }
        }
        executors       = @(
            [pscustomobject]@{ id = 'alpha'; display = 'Alpha'; platform = 'claude'; model = 'm-alpha'; selfRepair = $false; family = 'claude'; accepts = @('edit'); tags = @('write', 'run'); when = [pscustomobject]@{ E = $true; T = $false }; order = 10 }
            [pscustomobject]@{ id = 'bravo'; display = 'Bravo'; platform = 'codex'; profile = 'pb'; family = 'codex'; entry = 'scripts/Invoke-CodexRun.ps1'; profileSettings = [pscustomobject]@{ model = 'big'; effort = 'low'; subagentModel = 'tiny'; subagentEffort = 'low'; fallbackModels = @('mid', 'small') }; accepts = @('check'); tags = @(); when = [pscustomobject]@{}; order = 20 }
            [pscustomobject]@{ id = 'foxtrot'; display = 'Foxtrot'; platform = 'codex'; profile = 'pf'; family = 'codex'; entry = 'scripts/Invoke-Other.ps1'; profileSettings = [pscustomobject]@{ model = 'big'; effort = 'high'; subagentModel = 'tiny'; subagentEffort = 'low' }; accepts = @('ask'); tags = @(); when = [pscustomobject]@{}; order = 25 }
            [pscustomobject]@{ id = 'charlie'; display = 'Charlie'; platform = 'claude'; model = 'm-charlie'; selfRepair = $true; family = 'claude'; accepts = @('edit', 'look', 'check', 'probe', 'ask'); tags = @('write', 'run', 'gui'); when = [pscustomobject]@{}; order = 30 }
            [pscustomobject]@{ id = 'delta'; display = 'Delta'; platform = 'claude'; model = 'm-delta'; selfRepair = $true; family = 'claude'; accepts = @('edit', 'look', 'check', 'probe'); tags = @('write', 'run', 'net'); when = [pscustomobject]@{}; order = 40 }
            [pscustomobject]@{ id = 'golf'; display = 'Golf'; platform = 'claude'; model = 'm-golf'; selfRepair = $true; family = 'claude'; accepts = @('probe'); tags = @('net'); when = [pscustomobject]@{}; order = 45 }
            [pscustomobject]@{ id = 'echo'; display = 'Echo'; platform = 'claude'; model = 'm-echo'; selfRepair = $true; family = 'claude'; accepts = @('probe'); tags = @('net', 'gui'); when = [pscustomobject]@{}; order = 50 }
        )
    }
    if ($null -ne $Mutate) { & $Mutate $registry }
    $path = Join-Path $tempRoot ('fixture-' + $Name + '.json')
    [IO.File]::WriteAllText($path, ($registry | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
    return $path
}

function Invoke-Fixture {
    param([string]$ArgumentText, [string]$Registry)

    return (Invoke-Selector -Arguments (Split-Args $ArgumentText) -Registry $Registry)
}

function Get-ExecutorNode {
    param($Registry, [string]$Id)

    return @($Registry.executors | Where-Object { $_.id -eq $Id })[0]
}

function Assert-Selected {
    param([string]$ArgumentText, [string]$ExpectedId, [string]$ExpectedStatus = 'selected', [int]$ExpectedExit = 0)

    $r = Invoke-Selector -Arguments (Split-Args $ArgumentText)
    return ($r.ExitCode -eq $ExpectedExit -and $r.Json.status -eq $ExpectedStatus -and $r.Json.executor.id -eq $ExpectedId)
}

function Assert-Rejected {
    param([string]$ArgumentText, [string]$Code, [int]$ExpectedExit = 2, [string]$Registry)

    $r = Invoke-Selector -Arguments (Split-Args $ArgumentText) -Registry $Registry
    return ($r.ExitCode -eq $ExpectedExit -and $r.StdErr.StartsWith($Code) -and [string]::IsNullOrWhiteSpace($r.StdOut))
}

try {
    New-Item -ItemType Directory -Path $tempRoot | Out-Null

    # 檔案編碼與靜態性質
    $text = [IO.File]::ReadAllText($scriptPath)
    $libraryText = [IO.File]::ReadAllText($libraryPath)
    $healthLibraryText = [IO.File]::ReadAllText($healthLibraryPath)
    $agyHealthLibraryText = [IO.File]::ReadAllText($agyHealthLibraryPath)
    $asciiJsonLibraryText = [IO.File]::ReadAllText($asciiJsonLibraryPath)
    Test-Case S01 {
        $bytes = [IO.File]::ReadAllBytes($scriptPath)
        $tokens = $null; $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$errors)
        $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191 -and $errors.Count -eq 0
    }
    Test-Case S02 { $text -match '(?m)^#Requires -Version 7\.0' -and $text -match '(?m)^Set-StrictMode -Version Latest' }
    Test-Case S03 {
        # 選派入口與其載入的四個共用函式檔都不寫檔、不呼叫網路、不讀取環境變數。
        $forbidden = 'Set-Content|Add-Content|Out-File|New-Item|Remove-Item|Copy-Item|Move-Item|Rename-Item|Tee-Object|Export-|Invoke-WebRequest|Invoke-RestMethod|\$env:|GetEnvironmentVariable|WriteAllText|>>'
        $text -notmatch $forbidden -and $libraryText -notmatch $forbidden -and $healthLibraryText -notmatch $forbidden -and $agyHealthLibraryText -notmatch $forbidden -and $asciiJsonLibraryText -notmatch $forbidden
    }
    Test-Case S06 {
        # 選派入口只 dot-source 四個檔：以 $PSScriptRoot 為基準的 lib\executor-registry.ps1、lib\codex-account-health.ps1、lib\agy-health.ps1 與 lib\ascii-json.ps1；
        # 四個共用函式檔本身不 dot-source 任何檔，也不含頂層陳述（只定義函式）。選派入口不內嵌到期判定與共用函式的定義。
        $dotSourceFilter = { param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.InvocationOperator -eq [Management.Automation.Language.TokenKind]::Dot }
        $selectorAst = [Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$null)
        $dotSources = @($selectorAst.FindAll($dotSourceFilter, $true))
        $libraryAst = [Management.Automation.Language.Parser]::ParseFile($libraryPath, [ref]$null, [ref]$null)
        $libraryDotSources = @($libraryAst.FindAll($dotSourceFilter, $true))
        $libraryTopLevel = @($libraryAst.EndBlock.Statements | Where-Object { $_ -isnot [Management.Automation.Language.FunctionDefinitionAst] })
        $healthAst = [Management.Automation.Language.Parser]::ParseFile($healthLibraryPath, [ref]$null, [ref]$null)
        $healthDotSources = @($healthAst.FindAll($dotSourceFilter, $true))
        $healthTopLevel = @($healthAst.EndBlock.Statements | Where-Object { $_ -isnot [Management.Automation.Language.FunctionDefinitionAst] })
        $healthFunctionNames = @($healthAst.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
        $agyAst = [Management.Automation.Language.Parser]::ParseFile($agyHealthLibraryPath, [ref]$null, [ref]$null)
        $agyDotSources = @($agyAst.FindAll($dotSourceFilter, $true))
        $agyTopLevel = @($agyAst.EndBlock.Statements | Where-Object { $_ -isnot [Management.Automation.Language.FunctionDefinitionAst] })
        $agyFunctionNames = @($agyAst.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
        $asciiAst = [Management.Automation.Language.Parser]::ParseFile($asciiJsonLibraryPath, [ref]$null, [ref]$null)
        $asciiDotSources = @($asciiAst.FindAll($dotSourceFilter, $true))
        $asciiTopLevel = @($asciiAst.EndBlock.Statements | Where-Object { $_ -isnot [Management.Automation.Language.FunctionDefinitionAst] })
        $asciiFunctionNames = @($asciiAst.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
        $selectorFunctionNames = @($selectorAst.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
        $dotSources.Count -eq 4 -and $dotSources[0].Extent.Text -ceq '. $script:RegistryLibraryPath' -and $dotSources[1].Extent.Text -ceq '. $script:HealthLibraryPath' -and $dotSources[2].Extent.Text -ceq '. $script:AgyHealthLibraryPath' -and $dotSources[3].Extent.Text -ceq '. $script:AsciiJsonLibraryPath' -and
        $text -match [regex]::Escape("`$script:RegistryLibraryPath = Join-Path -Path `$PSScriptRoot -ChildPath 'lib\executor-registry.ps1'") -and
        $text -match [regex]::Escape("`$script:HealthLibraryPath = Join-Path -Path `$PSScriptRoot -ChildPath 'lib\codex-account-health.ps1'") -and
        $text -match [regex]::Escape("`$script:AgyHealthLibraryPath = Join-Path -Path `$PSScriptRoot -ChildPath 'lib\agy-health.ps1'") -and
        $text -match [regex]::Escape("`$script:AsciiJsonLibraryPath = Join-Path -Path `$PSScriptRoot -ChildPath 'lib\ascii-json.ps1'") -and
        $asciiDotSources.Count -eq 0 -and $asciiTopLevel.Count -eq 0 -and $asciiFunctionNames.Count -gt 0 -and $asciiFunctionNames -contains 'ConvertTo-AsciiJson' -and
        @($selectorFunctionNames | Where-Object { $asciiFunctionNames -contains $_ }).Count -eq 0 -and
        $agyDotSources.Count -eq 0 -and $agyTopLevel.Count -eq 0 -and $agyFunctionNames.Count -gt 0 -and
        @($selectorFunctionNames | Where-Object { $agyFunctionNames -contains $_ }).Count -eq 0 -and @($healthFunctionNames | Where-Object { $agyFunctionNames -contains $_ }).Count -eq 0 -and
        $text -notmatch '(?im)^\s*(Import-Module|using\s+module)' -and $libraryDotSources.Count -eq 0 -and $libraryTopLevel.Count -eq 0 -and
        $healthDotSources.Count -eq 0 -and $healthTopLevel.Count -eq 0 -and $healthFunctionNames.Count -gt 0 -and
        $text -notmatch 'expires_at_utc' -and @($selectorFunctionNames | Where-Object { $healthFunctionNames -contains $_ }).Count -eq 0 -and
        $text -notmatch 'function (Read-ExecutorRegistry|ConvertTo-ExecutorRegistry|ConvertTo-ValidatedRegistry)\b'
    }
    Test-Case S07 {
        # 共用函式檔不存在或有語法錯誤時，選派入口以 SelectorRegistryLibraryUnavailable 結束碼 1 明確失敗，stdout 為空。
        # 共用函式檔與選派入口同在一處時，以絕對路徑從其他工作目錄執行可正常載入（載入以選派入口所在位置為基準）。
        $isolated = Join-Path $tempRoot 'isolated'
        $null = New-Item -ItemType Directory -Path (Join-Path $isolated 'lib') -Force
        $isolatedScript = Join-Path $isolated 'Select-DispatchExecutor.ps1'
        Copy-Item -LiteralPath $scriptPath -Destination $isolatedScript
        $saved = $script:scriptPath
        try {
            $script:scriptPath = $isolatedScript
            $missing = Invoke-Selector -Arguments (Split-Args '-Type survey') -Registry $registryPath
            Set-Content -LiteralPath (Join-Path $isolated 'lib\executor-registry.ps1') -Value 'function Read-ExecutorRegistry { ' -Encoding utf8
            $broken = Invoke-Selector -Arguments (Split-Args '-Type survey') -Registry $registryPath
            Copy-Item -LiteralPath $libraryPath -Destination (Join-Path $isolated 'lib\executor-registry.ps1') -Force
            # 帳號健康記錄共用函式檔不存在或有語法錯誤時，以 SelectorHealthLibraryUnavailable 結束碼 1 明確失敗，stdout 為空。
            $healthMissing = Invoke-Selector -Arguments (Split-Args '-Type survey') -Registry $registryPath
            Set-Content -LiteralPath (Join-Path $isolated 'lib\codex-account-health.ps1') -Value 'function Get-CodexHealthContext { ' -Encoding utf8
            $healthBroken = Invoke-Selector -Arguments (Split-Args '-Type survey') -Registry $registryPath
            Copy-Item -LiteralPath $healthLibraryPath -Destination (Join-Path $isolated 'lib\codex-account-health.ps1') -Force
            # agy 健康記錄共用函式檔不存在或有語法錯誤時，以 SelectorAgyHealthLibraryUnavailable 結束碼 1 明確失敗，stdout 為空。
            $agyMissing = Invoke-Selector -Arguments (Split-Args '-Type survey') -Registry $registryPath
            Set-Content -LiteralPath (Join-Path $isolated 'lib\agy-health.ps1') -Value 'function Get-AgyHealthContext { ' -Encoding utf8
            $agyBroken = Invoke-Selector -Arguments (Split-Args '-Type survey') -Registry $registryPath
            Copy-Item -LiteralPath $agyHealthLibraryPath -Destination (Join-Path $isolated 'lib\agy-health.ps1') -Force
            # JSON 跳脫共用函式檔不存在或有語法錯誤時，以 SelectorAsciiJsonLibraryUnavailable 結束碼 1 明確失敗，stdout 為空。
            $asciiMissing = Invoke-Selector -Arguments (Split-Args '-Type survey') -Registry $registryPath
            Set-Content -LiteralPath (Join-Path $isolated 'lib\ascii-json.ps1') -Value 'function ConvertTo-AsciiJson { ' -Encoding utf8
            $asciiBroken = Invoke-Selector -Arguments (Split-Args '-Type survey') -Registry $registryPath
            Copy-Item -LiteralPath $asciiJsonLibraryPath -Destination (Join-Path $isolated 'lib\ascii-json.ps1') -Force
            $otherDirectory = Join-Path $tempRoot 'other-cwd'
            $null = New-Item -ItemType Directory -Path $otherDirectory -Force
            $loaded = Invoke-Selector -Arguments (Split-Args '-Type survey') -Registry $registryPath -WorkingDirectory $otherDirectory
        }
        finally { $script:scriptPath = $saved }
        $missing.ExitCode -eq 1 -and $missing.StdErr.StartsWith('SelectorRegistryLibraryUnavailable') -and [string]::IsNullOrWhiteSpace($missing.StdOut) -and
        $broken.ExitCode -eq 1 -and $broken.StdErr.StartsWith('SelectorRegistryLibraryUnavailable') -and [string]::IsNullOrWhiteSpace($broken.StdOut) -and
        $healthMissing.ExitCode -eq 1 -and $healthMissing.StdErr.StartsWith('SelectorHealthLibraryUnavailable') -and [string]::IsNullOrWhiteSpace($healthMissing.StdOut) -and
        $healthBroken.ExitCode -eq 1 -and $healthBroken.StdErr.StartsWith('SelectorHealthLibraryUnavailable') -and [string]::IsNullOrWhiteSpace($healthBroken.StdOut) -and
        $agyMissing.ExitCode -eq 1 -and $agyMissing.StdErr.StartsWith('SelectorAgyHealthLibraryUnavailable') -and [string]::IsNullOrWhiteSpace($agyMissing.StdOut) -and
        $agyBroken.ExitCode -eq 1 -and $agyBroken.StdErr.StartsWith('SelectorAgyHealthLibraryUnavailable') -and [string]::IsNullOrWhiteSpace($agyBroken.StdOut) -and
        $asciiMissing.ExitCode -eq 1 -and $asciiMissing.StdErr.StartsWith('SelectorAsciiJsonLibraryUnavailable') -and [string]::IsNullOrWhiteSpace($asciiMissing.StdOut) -and
        $asciiBroken.ExitCode -eq 1 -and $asciiBroken.StdErr.StartsWith('SelectorAsciiJsonLibraryUnavailable') -and [string]::IsNullOrWhiteSpace($asciiBroken.StdOut) -and
        $loaded.ExitCode -eq 0 -and $loaded.Json.executor.id -ceq 'sonnet'
    }
    Test-Case S04 {
        $bytes = [IO.File]::ReadAllBytes($registryPath)
        $registryJson = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
        -not ($bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) -and $registryJson.schema -eq 'ai-agents.executor-registry.v1'
    }
    Test-Case S05 {
        # 檔位名稱不再於腳本內寫死白名單，只由登錄表決定。
        $text -notmatch 'CodexProfileNames' -and $text -notmatch "'review', 'test', 'factcheck'"
    }
    Test-Case S08 {
        # 腳本內不寫死家族名稱（家族只是登錄表的說明欄位）。
        $text -cnotmatch "-c(ne|eq) '(claude|codex|gemini)'" -and $text -cnotmatch 'claude 或 codex'
    }

    # 出貨登錄表：詞彙與 -Describe
    $describe = Invoke-Selector -Arguments @('-Describe')
    $registryRaw = Get-Content -LiteralPath $registryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Test-Case D01 {
        $d = $describe.Json
        $describe.ExitCode -eq 0 -and @($d.tags.hard).Count -eq 9 -and (@($d.tags.hard) -contains 'uiux') -and (@($d.tags.hard) -contains 'external-review') -and (@($d.tags.hard) -contains 'deep-audit') -and $null -eq $d.tags.PSObject.Properties['constraint'] -and
        @($d.executors).Count -eq @($registryRaw.executors).Count -and @($d.types).Count -eq @($registryRaw.types.PSObject.Properties).Count -and (@($d.flags) -join ',') -eq 'E,T'
    }
    Test-Case D02 {
        $edit = @($describe.Json.types | Where-Object { $_.name -eq 'edit' })[0]
        $review = @($describe.Json.types | Where-Object { $_.name -eq 'review' })[0]
        (@($edit.requiredFlags) -join ',') -eq 'E,T' -and (@($review.requiredFlags) -join ',') -eq '' -and @($review.preferred).Count -eq 0 -and (@($review.skippableWhenTags) -join ',') -ceq 'external-review' -and @($edit.preferred).Count -eq 0 -and @($edit.skippableWhenTags).Count -eq 0 -and
        $null -eq $review.PSObject.Properties['crossFamily'] -and $null -eq $review.PSObject.Properties['degradable']
    }
    Test-Case D04 {
        # 顧問類型已移除：-Describe 不列 advise，也沒有任何類型宣告 skippable（review 只在帶 external-review 標籤時可略過，見 skippableWhenTags）。
        @($describe.Json.types | Where-Object { $_.name -eq 'advise' }).Count -eq 0 -and @($describe.Json.types | Where-Object { $_.skippable -eq $true }).Count -eq 0 -and $describe.Json.maxIncomplete -eq $registryRaw.maxIncomplete
    }
    Test-Case D05 {
        $factcheckNode = @($describe.Json.executors | Where-Object { $_.id -eq 'codex-factcheck' })[0]
        $testNode = @($describe.Json.executors | Where-Object { $_.id -eq 'codex-test' })[0]
        $deep = @($describe.Json.executors | Where-Object { $_.id -eq 'codex-deep-review' })
        $null -ne $factcheckNode -and (@($factcheckNode.accepts) -join ',') -eq 'generate,factcheck' -and (@($factcheckNode.tags) -join ',') -eq 'web,image-gen' -and $deep.Count -eq 0 -and (@($testNode.accepts) -join ',') -eq 'test'
    }
    Test-Case D06 {
        # -Describe 輸出每個 Codex 執行者的檔位設定（逐欄等於登錄表），Claude 執行者沒有。
        $codex = @($describe.Json.executors | Where-Object { $_.platform -eq 'codex' })
        $claude = @($describe.Json.executors | Where-Object { $_.platform -eq 'claude' })
        $rawCodex = @($registryRaw.executors | Where-Object { $_.platform -ceq 'codex' })
        $same = $codex.Count -eq $rawCodex.Count
        foreach ($row in $codex) {
            $node = @($rawCodex | Where-Object { $_.id -ceq $row.id })[0]
            if ($null -eq $node -or $null -eq $row.profileSettings) { $same = $false; continue }
            foreach ($key in @('model', 'effort', 'subagentModel', 'subagentEffort')) { if ($row.profileSettings.$key -cne $node.profileSettings.$key) { $same = $false } }
        }
        $same -and (@($claude | Where-Object { $null -ne $_.PSObject.Properties['profileSettings'] }).Count -eq 0)
    }
    Test-Case D03 {
        $profiles = @($describe.Json.executors | Where-Object { $_.platform -eq 'codex' } | ForEach-Object { $_.profile })
        $expected = @($registryRaw.executors | Where-Object { $_.platform -ceq 'codex' } | ForEach-Object { $_.profile })
        $expected.Count -gt 0 -and ($profiles -join ',') -ceq ($expected -join ',')
    }
    Test-Case D07 {
        # design 類型：不要求旗標、禁用 write、沒有優先條件、不可略過；受理者依排序為 agy-design、sonnet、opus（agy-design 只在帶 uiux 標籤時入選）。
        $design = @($describe.Json.types | Where-Object { $_.name -eq 'design' })[0]
        $acceptors = @($describe.Json.executors | Where-Object { @($_.accepts) -contains 'design' } | ForEach-Object { $_.id })
        $null -ne $design -and @($design.requiredFlags).Count -eq 0 -and (@($design.forbiddenTags) -join ',') -eq 'write,browse,desktop-control,external-review,deep-audit' -and @($design.preferred).Count -eq 0 -and $design.skippable -eq $false -and
        ($acceptors -join ',') -ceq 'agy-design,sonnet,opus'
    }
    Test-Case D08 {
        # -Describe 的 Claude 執行者含 selfRepair（haiku 為否，sonnet、opus 為是），Codex 執行者沒有。
        $byId = @{}
        foreach ($row in $describe.Json.executors) { $byId[$row.id] = $row }
        $codexRows = @($describe.Json.executors | Where-Object { $_.platform -eq 'codex' })
        $byId['haiku'].selfRepair -eq $false -and $byId['sonnet'].selfRepair -eq $true -and $byId['opus'].selfRepair -eq $true -and
        $codexRows.Count -gt 0 -and @($codexRows | Where-Object { $null -ne $_.PSObject.Properties['selfRepair'] }).Count -eq 0
    }

    # T046：出貨登錄表加入 antigravity 執行者後，除外部審查（codex-review 排序 28 先於 agy-review 30）外，同類任務的 antigravity 排序值在 Codex 之前。
    # 以下驗證 Codex 與 Claude 選派邏輯的案例（P、F、L、EN、H、X 系列）改指向「不含 antigravity 節點」的登錄表副本，期望值維持原意；
    # antigravity 的優先（外部審查為備援）、離線改派與健康記錄行為由出貨登錄表案例 AG 系列驗證。
    $codexOnlyRegistry = New-RegistryCopy 'codex-claude-only' { param($r) $r.executors = @($r.executors | Where-Object { $_.platform -cne 'antigravity' }) }
    $script:DefaultRegistry = $codexOnlyRegistry
    $shippedRegistryRaw = $registryRaw
    $registryRaw = Get-Content -LiteralPath $codexOnlyRegistry -Raw -Encoding UTF8 | ConvertFrom-Json

    # 每類任務的選派
    Test-Case P01 { Assert-Selected '-Type edit -E true -T false' 'haiku' }
    Test-Case P02 { Assert-Selected '-Type edit -E true -T true' 'sonnet' }
    Test-Case P03 { Assert-Selected '-Type edit -E false -T false' 'sonnet' }
    Test-Case P04 { Assert-Selected '-Type edit -E false -T true' 'sonnet' }
    Test-Case P05 { Assert-Selected '-Type edit -E true -T false -Tags build-test' 'haiku' }
    Test-Case P06 { Assert-Selected '-Type survey' 'sonnet' }
    Test-Case P07 { Assert-Selected '-Type test' 'codex-test' }
    Test-Case P08 { Assert-Selected '-Type test -Tags browse' 'codex-test' }
    Test-Case P09 { Assert-Selected '-Type test -Tags desktop-control' 'codex-test' }
    Test-Case P10 { Assert-Selected '-Type generate' 'codex-factcheck' }
    Test-Case P11 { Assert-Selected '-Type factcheck' 'codex-factcheck' }
    Test-Case P12 { Assert-Selected '-Type review -Tags external-review' 'codex-review' }
    Test-Case P14 {
        # advise 類型已移除：以 SelectorTypeInvalid、結束碼 2 拒絕，訊息中的 advise 只出現在被拒絕的輸入，可用類型清單不含它。
        $r = Invoke-Selector -Arguments (Split-Args '-Type advise')
        $r.ExitCode -eq 2 -and $r.StdErr.StartsWith('SelectorTypeInvalid') -and [string]::IsNullOrWhiteSpace($r.StdOut) -and @($r.StdErr -split 'advise').Count -eq 2
    }
    Test-Case P16 { Assert-Selected '-Type review' 'sonnet' }
    Test-Case P17 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type generate')
        (@($r.Json.labels.tags) -join ',') -eq 'image-gen' -and $r.Json.executor.profile -eq 'factcheck' -and $r.Json.executor.platform -eq 'codex' -and $null -eq $r.Json.executor.PSObject.Properties['model']
    }
    Test-Case P18 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type edit -E true -T false')
        $r.Json.executor.model -eq 'haiku' -and $r.Json.executor.platform -eq 'claude' -and $null -eq $r.Json.executor.PSObject.Properties['profile'] -and $r.Json.requiresUserDecision -eq $false
    }
    Test-Case P19 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type test -Tags browse,desktop-control')
        $r.ExitCode -eq 0 -and $r.Json.executor.id -eq 'codex-test' -and (@($r.Json.labels.tags) -join ',') -eq 'browse,desktop-control'
    }
    Test-Case P20 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type test -Tags web')
        $r.ExitCode -eq 0 -and $r.Json.executor.id -eq 'codex-test' -and @($r.Json.considered | Where-Object { $_.id -eq 'sonnet' })[0].reason -eq 'eligible-lower-priority'
    }


    Test-Case P21C {
        # 類型特徵 skippable：出貨登錄表沒有類型宣告它，沒有替代者的類型離線是 stopped；test 的瀏覽器標籤離線時由 sonnet 承接
        $skippable = @($registryRaw.types.PSObject.Properties | Where-Object { $null -ne $_.Value.PSObject.Properties['skippable'] -and $_.Value.skippable -eq $true } | ForEach-Object { $_.Name })
        $generate = Invoke-Selector -Arguments (Split-Args '-Type generate -Offline codex-factcheck')
        $browse = Invoke-Selector -Arguments (Split-Args '-Type test -Tags browse -Offline codex-test')
        $skippable.Count -eq 0 -and $generate.ExitCode -eq 22 -and $generate.Json.status -eq 'stopped' -and $browse.ExitCode -eq 0 -and $browse.Json.status -eq 'selected' -and $browse.Json.executor.id -ceq 'sonnet'
    }

    Test-Case P21D {
        # 行為來自特徵而不是類型名稱：把 skippable 設到 generate，generate 離線得到 omitted，沒有設定的 factcheck 離線仍選出 sonnet
        $path = New-RegistryCopy 'skippable-moved' { param($r) $r.types.generate | Add-Member -NotePropertyName skippable -NotePropertyValue $true }
        $generate = Invoke-Selector -Arguments (Split-Args '-Type generate -Offline codex-factcheck') -Registry $path
        $factcheck = Invoke-Selector -Arguments (Split-Args '-Type factcheck -Offline codex-factcheck') -Registry $path
        $generate.ExitCode -eq 21 -and $generate.Json.status -eq 'omitted' -and $factcheck.ExitCode -eq 0 -and $factcheck.Json.executor.id -eq 'sonnet'
    }

    Test-Case P21E {
        # 判定順序：skippable 類型在線時選出執行者；候選因未完成次數達上限而用盡時是 omitted。
        # 非 skippable 類型（review，不帶 external-review 標籤）同樣情況維持 needs-user-decision。
        $path = New-RegistryCopy 'skippable-exhausted' { param($r) $r.types.generate | Add-Member -NotePropertyName skippable -NotePropertyValue $true }
        $online = Invoke-Selector -Arguments (Split-Args '-Type generate') -Registry $path
        $exhausted = Invoke-Selector -Arguments ((Split-Args '-Type generate') + @('-Incomplete', ('codex-factcheck:' + $registryRaw.maxIncomplete))) -Registry $path
        $reviewLimit = ('sonnet:{0},opus:{0}' -f $registryRaw.maxIncomplete)
        $reviewExhausted = Invoke-Selector -Arguments ((Split-Args '-Type review') + @('-Incomplete', $reviewLimit))
        $online.ExitCode -eq 0 -and $online.Json.status -eq 'selected' -and $exhausted.ExitCode -eq 21 -and $exhausted.Json.status -eq 'omitted' -and $exhausted.Json.reason -eq 'all-candidates-exhausted' -and
        $reviewExhausted.ExitCode -eq 10 -and $reviewExhausted.Json.status -eq 'needs-user-decision'
    }

    Test-Case P21F {
        # skippable 為選填布林，未設定時為否；非布林值使登錄表無效
        $falseValue = New-RegistryCopy 'skippable-false' { param($r) $r.types.generate | Add-Member -NotePropertyName skippable -NotePropertyValue $false }
        $badText = New-RegistryCopy 'skippable-text' { param($r) $r.types.generate | Add-Member -NotePropertyName skippable -NotePropertyValue 'true' }
        $badNumber = New-RegistryCopy 'skippable-number' { param($r) $r.types.generate | Add-Member -NotePropertyName skippable -NotePropertyValue 1 }
        $a = Invoke-Selector -Arguments (Split-Args '-Type generate -Offline codex-factcheck')
        $b = Invoke-Selector -Arguments (Split-Args '-Type generate -Offline codex-factcheck') -Registry $falseValue
        $a.Json.status -eq 'stopped' -and $b.Json.status -eq 'stopped' -and
        (Assert-Rejected '-Type generate' 'SelectorRegistryInvalid' 3 $badText) -and (Assert-Rejected '-Type generate' 'SelectorRegistryInvalid' 3 $badNumber)
    }

    Test-Case P22 {
        $r = Invoke-Selector -Arguments ((Split-Args '-Type test') + @('-Offline', 'codex-test,codex-factcheck,codex-review'))
        $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and $r.Json.executor.id -eq 'sonnet'
    }
    Test-Case P23 {
        $r = Invoke-Selector -Arguments ((Split-Args '-Type test -Tags build-test') + @('-Offline', 'codex-test,codex-factcheck,codex-review'))
        $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and $r.Json.executor.id -eq 'sonnet'
    }

    Test-Case P24 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type generate')
        $r.ExitCode -eq 0 -and $r.Json.executor.id -eq 'codex-factcheck' -and $r.Json.executor.profile -eq 'factcheck'
    }
    Test-Case P25 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type factcheck')
        $r.ExitCode -eq 0 -and $r.Json.executor.id -eq 'codex-factcheck' -and $r.Json.executor.profile -eq 'factcheck'
    }
    Test-Case P26 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type test')
        $r.ExitCode -eq 0 -and $r.Json.executor.id -eq 'codex-test' -and @($r.Json.considered | Where-Object { $_.id -eq 'codex-factcheck' })[0].reason -eq 'type-not-accepted'
    }
    Test-Case P27 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type test -Tags image-gen')
        $r.ExitCode -eq 22 -and $r.Json.reason -eq 'no-eligible-executor'
    }
    Test-Case P28 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type review')
        $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and $r.Json.executor.id -eq 'sonnet' -and @($r.Json.considered).Count -eq @($registryRaw.executors).Count -and @($r.Json.considered | Where-Object { $_.id -eq 'codex-deep-review' }).Count -eq 0
    }
    Test-Case P29 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type design')
        $reasons = @{}
        foreach ($row in $r.Json.considered) { $reasons[$row.id] = $row.reason }
        $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and $r.Json.executor.id -ceq 'opus' -and -not [string]::IsNullOrWhiteSpace($r.Json.executor.model) -and
        (@($r.Json.candidates) -join ',') -ceq 'opus,sonnet' -and $reasons['haiku'] -ceq 'type-not-accepted' -and $reasons['codex-review'] -ceq 'type-not-accepted'
    }
    Test-Case P30 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type design -Offline opus')
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'sonnet' -and (@($r.Json.skipped | ForEach-Object { $_.id + ':' + $_.reason }) -join ',') -ceq 'opus:offline'
    }
    Test-Case P31 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type design -Offline sonnet,opus')
        $r.ExitCode -eq 22 -and $r.Json.status -eq 'stopped' -and $r.Json.reason -eq 'offline' -and $null -eq $r.Json.executor
    }
    Test-Case P32 {
        # selfRepair 只出現在 Claude 執行者的 executor 節點，值取自登錄表。
        $haiku = Invoke-Selector -Arguments (Split-Args '-Type edit -E true -T false')
        $sonnetEdit = Invoke-Selector -Arguments (Split-Args '-Type edit -E true -T true')
        $survey = Invoke-Selector -Arguments (Split-Args '-Type survey')
        $codex = Invoke-Selector -Arguments (Split-Args '-Type review -Tags external-review')
        $haiku.Json.executor.selfRepair -eq $false -and $sonnetEdit.Json.executor.selfRepair -eq $true -and $survey.Json.executor.selfRepair -eq $true -and
        $codex.Json.executor.id -ceq 'codex-review' -and $null -eq $codex.Json.executor.PSObject.Properties['selfRepair']
    }

    # 出貨登錄表的一般性質（不寫死執行者 id）：沒有離線與未完成時選中候選清單第一位；候選全部離線時停止。
    $generalCases = @(
        '-Type edit -E true -T false', '-Type edit -E true -T true', '-Type edit -E false -T false', '-Type edit -E false -T true',
        '-Type survey', '-Type design', '-Type test', '-Type generate', '-Type factcheck',
        '-Type review', '-Type review -Tags deep-audit', '-Type review -Tags external-review'
    )
    Test-Case O01 {
        foreach ($case in $generalCases) {
            $r = Invoke-Selector -Arguments (Split-Args $case)
            if ($r.ExitCode -ne 0 -or $r.Json.executor.id -ne @($r.Json.candidates)[0]) { throw "未選中候選清單第一位：$case" }
            if (@($r.Json.skipped).Count -ne 0 -or @($r.Json.unmetPreferences).Count -ne 0) { throw "一般選派不應有略過或未滿足的優先條件：$case" }
        }
        $true
    }
    Test-Case O02 {
        foreach ($case in $generalCases) {
            $first = Invoke-Selector -Arguments (Split-Args $case)
            $r = Invoke-Selector -Arguments ((Split-Args $case) + @('-Offline', (@($first.Json.candidates) -join ',')))
            # 類型宣告 skippable，或任務標籤命中類型的 skippableWhenTags 者回報 omitted（結束碼 21），其餘回報 stopped（結束碼 22）
            $typeName = ([regex]::Match($case, '-Type (\S+)')).Groups[1].Value
            $caseTags = @(([regex]::Match($case, '-Tags (\S+)')).Groups[1].Value -split ',' | Where-Object { $_ -ne '' })
            $whenTags = @(); if ($null -ne $registryRaw.types.$typeName.PSObject.Properties['skippableWhenTags']) { $whenTags = @($registryRaw.types.$typeName.skippableWhenTags) }
            $skippable = ($null -ne $registryRaw.types.$typeName.PSObject.Properties['skippable'] -and $registryRaw.types.$typeName.skippable -eq $true) -or @($caseTags | Where-Object { $whenTags -contains $_ }).Count -gt 0
            $expectedStatus = if ($skippable) { 'omitted' } else { 'stopped' }
            $expectedExit = if ($skippable) { 21 } else { 22 }
            if ($r.ExitCode -ne $expectedExit -or $r.Json.status -ne $expectedStatus -or $r.Json.reason -ne 'offline' -or $null -ne $r.Json.executor) { throw "候選全部離線後仍有執行者：$case" }
        }
        $true
    }

    # 標註驗證失敗
    Test-Case V01 { Assert-Rejected '-Type bogus' 'SelectorTypeInvalid' }
    Test-Case V02 { Assert-Rejected '-E true' 'SelectorTypeInvalid' }
    Test-Case V03 { Assert-Rejected '-Type edit -T false' 'SelectorFlagMissing' }
    Test-Case V04 { Assert-Rejected '-Type edit -E true' 'SelectorFlagMissing' }
    Test-Case V05 { Assert-Rejected '-Type survey -E true' 'SelectorFlagNotAllowed' }
    Test-Case V06 { Assert-Rejected '-Type review -T false' 'SelectorFlagNotAllowed' }
    Test-Case V08 { Assert-Rejected '-Type edit -E maybe -T false' 'SelectorFlagMissing' }
    Test-Case V09 { Assert-Rejected '-Type survey -Tags telepathy' 'SelectorTagInvalid' }
    Test-Case V10 { Assert-Rejected '-Type survey -Tags family' 'SelectorTagInvalid' }
    Test-Case V11 { Assert-Rejected '-Type survey -Tags write' 'SelectorTagNotAllowed' }
    Test-Case V12 { Assert-Rejected '-Type review -Tags write' 'SelectorTagNotAllowed' }
    Test-Case V13 {
        # -ImplementerFamily 已移除：任何值都以 SelectorFlagRemoved、結束碼 2 拒絕，訊息說明審查改為內部兩層。
        $r = Invoke-Selector -Arguments (Split-Args '-Type review -ImplementerFamily claude')
        $r.ExitCode -eq 2 -and $r.StdErr.StartsWith('SelectorFlagRemoved') -and $r.StdErr.Contains('ImplementerFamily') -and [string]::IsNullOrWhiteSpace($r.StdOut)
    }
    Test-Case V14 { Assert-Rejected '-Type review -ImplementerFamily nonexistent-family' 'SelectorFlagRemoved' }
    Test-Case V15 { Assert-Rejected '-Type survey -Offline ghost' 'SelectorExecutorUnknown' }
    Test-Case V16 { Assert-Rejected '-Type survey -EscalateFrom ghost' 'SelectorFlagRemoved' }
    Test-Case V17 { Assert-Rejected '-Type edit -E true -T false -Offline sonnet,ghost' 'SelectorExecutorUnknown' }
    Test-Case V18 { Assert-Rejected '-Type generate -Tags write' 'SelectorTagNotAllowed' }

    Test-Case V19 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type test -Offline codex-test codex-review')
        $r.ExitCode -eq 2 -and $r.StdErr.StartsWith('SelectorParameterBinding') -and $r.StdErr.Contains('-Offline codex-test,codex-review') -and $r.StdErr -notmatch 'SelectorFlagNotAllowed' -and $r.StdErr -notmatch '旗標 E' -and [string]::IsNullOrWhiteSpace($r.StdOut)
    }
    Test-Case V20 {
        # review 不再要求實作者家族：不帶 -ImplementerFamily 直接選出輕審的 sonnet。
        Assert-Selected '-Type review' 'sonnet'
    }
    Test-Case V21 {
        # 逗號連接的多值仍正常綁定，多個 -Tags 位置參數同樣回報參數綁定錯誤。
        $ok = Invoke-Selector -Arguments (Split-Args '-Type test -Tags browse,desktop-control')
        $bad = Invoke-Selector -Arguments (Split-Args '-Type test -Tags browse desktop-control')
        $ok.ExitCode -eq 0 -and $bad.ExitCode -eq 2 -and $bad.StdErr.StartsWith('SelectorParameterBinding')
    }

    Test-Case V22 { Assert-Rejected '-Type review -Deep true' 'SelectorFlagRemoved' }
    Test-Case V23 { Assert-Rejected '-Type review -Deep false' 'SelectorFlagRemoved' }
    Test-Case V24 { Assert-Rejected '-Type edit -E true -T false -Deep true' 'SelectorFlagRemoved' }
    Test-Case V25 { Assert-Rejected '-Type design -Tags write' 'SelectorTagNotAllowed' }
    Test-Case V26 { Assert-Rejected '-Type design -E true' 'SelectorFlagNotAllowed' }

    # 離線改派
    Test-Case F01 {
        # 輕審的 sonnet 離線時由 opus 承接，沒有未滿足的優先條件。
        $r = Invoke-Selector -Arguments (Split-Args '-Type review -Offline sonnet')
        $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and $r.Json.executor.id -eq 'opus' -and @($r.Json.unmetPreferences).Count -eq 0 -and $null -eq $r.Json.PSObject.Properties['degradations']
    }
    Test-Case F03 {
        foreach ($case in @('-Type test -Tags browse', '-Type test -Tags desktop-control')) {
            $r = Invoke-Selector -Arguments ((Split-Args $case) + @('-Offline', 'codex-test'))
            if ($r.ExitCode -ne 0 -or $r.Json.status -ne 'selected' -or $r.Json.executor.id -cne 'sonnet') { throw "codex-test 離線時未選出 sonnet：$case" }
        }
        $generate = Invoke-Selector -Arguments ((Split-Args '-Type generate') + @('-Offline', 'codex-factcheck'))
        if ($generate.ExitCode -ne 22 -or $generate.Json.status -ne 'stopped' -or $generate.Json.reason -ne 'offline' -or $null -ne $generate.Json.executor) { throw '-Type generate 離線未停止' }
        $true
    }
    Test-Case F04 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type factcheck -Offline codex-factcheck')
        $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and $r.Json.executor.id -eq 'sonnet' -and @($r.Json.unmetPreferences).Count -eq 0
    }
    $allCodex = 'codex-test,codex-factcheck,codex-review'
    Test-Case F06 {
        $test = Invoke-Selector -Arguments ((Split-Args '-Type test -Tags browse') + @('-Offline', $allCodex))
        $generate = Invoke-Selector -Arguments ((Split-Args '-Type generate') + @('-Offline', $allCodex))
        $factcheck = Invoke-Selector -Arguments ((Split-Args '-Type factcheck') + @('-Offline', $allCodex))
        $review = Invoke-Selector -Arguments ((Split-Args '-Type review') + @('-Offline', $allCodex))
        $test.ExitCode -eq 0 -and $test.Json.status -eq 'selected' -and $test.Json.executor.id -ceq 'sonnet' -and
        $generate.ExitCode -eq 22 -and $generate.Json.status -eq 'stopped' -and
        $factcheck.ExitCode -eq 0 -and $factcheck.Json.executor.id -eq 'sonnet' -and @($factcheck.Json.unmetPreferences).Count -eq 0 -and
        $review.ExitCode -eq 0 -and $review.Json.status -eq 'selected' -and $review.Json.executor.id -eq 'sonnet'
    }
    Test-Case F23 {
        foreach ($case in @('-Type test -Tags browse', '-Type test -Tags desktop-control')) {
            $r = Invoke-Selector -Arguments ((Split-Args $case) + @('-Offline', $allCodex))
            if ($r.ExitCode -ne 0 -or $r.Json.status -ne 'selected' -or $r.Json.executor.id -cne 'sonnet') { throw "全 Codex 離線時未選出 sonnet：$case" }
        }
        $generate = Invoke-Selector -Arguments ((Split-Args '-Type generate') + @('-Offline', $allCodex))
        if ($generate.ExitCode -ne 22 -or $generate.Json.status -ne 'stopped' -or $null -ne $generate.Json.executor) { throw '全 Codex 離線時 generate 未停止' }
        $true
    }
    Test-Case F07 {
        $edit = Invoke-Selector -Arguments ((Split-Args '-Type edit -E true -T false') + @('-Offline', $allCodex))
        $survey = Invoke-Selector -Arguments ((Split-Args '-Type survey') + @('-Offline', $allCodex))
        $edit.Json.executor.id -eq 'haiku' -and $survey.Json.executor.id -eq 'sonnet'
    }
    Test-Case F08 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type edit -E true -T false -Offline haiku')
        $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and $r.Json.executor.id -eq 'sonnet'
    }
    Test-Case F09 {
        # 前兩位候選離線時由候選清單的下一位承接；候選全部離線才停止。
        $first = Invoke-Selector -Arguments (Split-Args '-Type edit -E true -T false')
        $candidates = @($first.Json.candidates)
        $r = Invoke-Selector -Arguments ((Split-Args '-Type edit -E true -T false') + @('-Offline', (@($candidates[0], $candidates[1]) -join ',')))
        $candidates.Count -ge 3 -and $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and $r.Json.executor.id -eq $candidates[2] -and @($r.Json.skipped).Count -eq 2
    }
    Test-Case F10 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type review -Offline sonnet')
        $reasons = @{}
        foreach ($row in $r.Json.considered) { $reasons[$row.id] = $row.reason }
        $reasons['sonnet'] -eq 'offline' -and $reasons['opus'] -eq 'selected' -and $reasons['codex-review'] -eq 'tag-required:external-review' -and $reasons['codex-factcheck'] -eq 'type-not-accepted'
    }

    Test-Case F11 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type factcheck -Offline codex-test')
        $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and $r.Json.executor.id -eq 'codex-factcheck'
    }
    Test-Case F12 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type generate -Offline codex-test')
        $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and $r.Json.executor.id -eq 'codex-factcheck'
    }

    # 以下各組使用自建登錄表（New-FixtureRegistry），不依賴出貨登錄表的執行者。
    $fixture = New-FixtureRegistry 'base'

    # 必要條件與優先條件的比對
    Test-Case M01 {
        # 兩個優先條件逐項比較：先比 net，再比 gui，都相同才依排序值。
        $r = Invoke-Fixture '-Type probe' $fixture
        $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and (@($r.Json.candidates) -join ',') -eq 'echo,delta,golf,charlie' -and $r.Json.executor.id -eq 'echo' -and
        @($r.Json.unmetPreferences).Count -eq 0 -and (@($r.Json.labels.prefer) -join ',') -eq 'net,gui' -and $r.Json.reason -eq 'best-match'
    }
    Test-Case M02 {
        # 第一項優先條件的重要性高於第二項：delta 只滿足 net、charlie 只滿足 gui，delta 在前。
        $r = Invoke-Fixture '-Type probe -Offline echo' $fixture
        $r.Json.executor.id -eq 'delta' -and (@($r.Json.unmetPreferences) -join ',') -eq 'gui' -and $r.Json.dispatchLine -ceq '[派工] 交給 Delta：probe；未滿足優先條件 gui；已略過 echo（離線）'
    }
    Test-Case M03 {
        # 優先條件全部相同時依排序值：delta（40）與 golf（45）都只滿足 net。
        $r = Invoke-Fixture '-Type probe -Offline echo,delta' $fixture
        $r.Json.executor.id -eq 'golf' -and (@($r.Json.skipped | ForEach-Object { $_.id + ':' + $_.reason }) -join ',') -eq 'echo:offline,delta:offline'
    }
    Test-Case M04 {
        # 沒有優先條件的類型只依排序值；任務以 -Prefer 宣告後改變順序。
        $plain = Invoke-Fixture '-Type look' $fixture
        $prefer = Invoke-Fixture '-Type look -Prefer net' $fixture
        (@($plain.Json.candidates) -join ',') -eq 'charlie,delta' -and $plain.Json.executor.id -eq 'charlie' -and
        (@($prefer.Json.candidates) -join ',') -eq 'delta,charlie' -and $prefer.Json.executor.id -eq 'delta' -and (@($prefer.Json.labels.prefer) -join ',') -eq 'net'
    }
    Test-Case M05 {
        # -Prefer 接在類型的 preferred 之後，重複者不再加入；類型的優先條件仍先比較。
        $r = Invoke-Fixture '-Type probe -Prefer gui,run,net' $fixture
        (@($r.Json.labels.prefer) -join ',') -eq 'net,gui,run' -and (@($r.Json.candidates) -join ',') -eq 'echo,delta,golf,charlie'
    }
    Test-Case M06 {
        # 必要條件先於優先條件：-Tags 排除不具備的執行者，不論其優先條件多符合。
        $r = Invoke-Fixture '-Type probe -Tags gui' $fixture
        $reasons = @{}
        foreach ($row in $r.Json.considered) { $reasons[$row.id] = $row.reason }
        (@($r.Json.candidates) -join ',') -eq 'echo,charlie' -and $reasons['delta'] -eq 'tag-missing:gui' -and $reasons['golf'] -eq 'tag-missing:gui' -and $reasons['alpha'] -eq 'type-not-accepted'
    }
    Test-Case M07 {
        # 沒有任何執行者符合必要條件。
        $r = Invoke-Fixture '-Type look -Tags gui,net' $fixture
        $r.ExitCode -eq 22 -and $r.Json.status -eq 'stopped' -and $r.Json.reason -eq 'no-eligible-executor' -and @($r.Json.candidates).Count -eq 0
    }
    Test-Case M08 {
        # 實作者家族不參與選派：check 沒有優先條件，候選只依排序值，Codex 的 bravo 排在最前。
        $r = Invoke-Fixture '-Type check' $fixture
        $r.Json.executor.id -eq 'bravo' -and @($r.Json.unmetPreferences).Count -eq 0 -and (@($r.Json.candidates) -join ',') -eq 'bravo,charlie,delta' -and (@($r.Json.labels.PSObject.Properties.Name | Where-Object { $_ -like '*amily*' }).Count -eq 0)
    }
    Test-Case M09 {
        Assert-Rejected '-Type look -Prefer telepathy' 'SelectorPreferInvalid' 2 $fixture
    }
    Test-Case M11 {
        # family 不再是優先條件：-Prefer family 與 -ImplementerFamily 都被拒絕。
        (Assert-Rejected '-Type look -Prefer family' 'SelectorPreferInvalid' 2 $fixture) -and (Assert-Rejected '-Type look -ImplementerFamily claude' 'SelectorFlagRemoved' 2 $fixture)
    }
    Test-Case FM01 {
        # 登錄表的 family 只是說明欄位，不參與選派：虛構家族的執行者依排序值排序，與實作者家族無關。
        $zetaRegistry = New-FixtureRegistry 'fm-zeta' {
            param($r)
            $r.executors = @($r.executors) + @([pscustomobject]@{ id = 'zulu'; display = 'Zulu'; platform = 'claude'; model = 'm-zulu'; selfRepair = $true; family = 'zeta'; accepts = @('check'); tags = @(); when = [pscustomobject]@{}; order = 99 })
        }
        $r = Invoke-Fixture '-Type check -Offline bravo' $zetaRegistry
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'charlie' -and (@($r.Json.candidates) -join ',') -ceq 'bravo,charlie,delta,zulu'
    }

    # 不可用時的選派
    Test-Case U01 {
        # 首選不可用時選出下一位，狀態仍是 selected、結束碼 0，並標出未滿足的優先條件與被略過者。
        $r = Invoke-Fixture '-Type check -Offline bravo' $fixture
        $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and $r.Json.executor.id -eq 'charlie' -and @($r.Json.unmetPreferences).Count -eq 0 -and
        $r.Json.requiresUserDecision -eq $false -and $null -eq $r.Json.PSObject.Properties['degradations'] -and
        $r.Json.dispatchLine -ceq '[派工] 交給 Charlie：check；已略過 bravo（離線）' -and
        # 處置規則的位置須指向存在的檔案。
        (Test-Path -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) $r.Json.handlingReference) -PathType Leaf)
    }
    Test-Case U02 {
        # 選派入口不保存不可用狀態：下一次不帶 -Offline 的呼叫仍先選首選。
        $null = Invoke-Fixture '-Type check -Offline bravo' $fixture
        $r = Invoke-Fixture '-Type check' $fixture
        $r.Json.executor.id -eq 'bravo' -and @($r.Json.skipped).Count -eq 0 -and $r.Json.dispatchLine -ceq '[派工] 交給 Bravo：check'
    }
    Test-Case U03 {
        $r = Invoke-Fixture '-Type check -Offline bravo,charlie,delta' $fixture
        $r.ExitCode -eq 22 -and $r.Json.status -eq 'stopped' -and $r.Json.reason -eq 'offline' -and $null -eq $r.Json.executor -and $r.Json.requiresUserDecision -eq $false -and
        $r.Json.dispatchLine -ceq '[派工] 停止，沒有可用的執行者：check；已略過 bravo（離線）、charlie（離線）、delta（離線）'
    }
    Test-Case U05 {
        # 輸出不再有 degraded 狀態、降級字樣與已移除的欄位。
        $r = Invoke-Fixture '-Type check -Offline bravo' $fixture
        $r.StdOut -notmatch 'degrad' -and $r.Json.dispatchLine -notmatch '降級' -and $null -eq $r.Json.labels.PSObject.Properties['escalateFrom']
    }

    # 未完成次數與切換
    Test-Case I01 {
        # 未達上限不切換。
        $r = Invoke-Fixture '-Type edit -E true -T false -Incomplete alpha:2' $fixture
        $r.ExitCode -eq 0 -and $r.Json.executor.id -eq 'alpha' -and @($r.Json.skipped).Count -eq 0 -and $r.Json.labels.incomplete.alpha -eq 2
    }
    Test-Case I02 {
        # 達上限即自動換下一位，不需使用者決定。
        $r = Invoke-Fixture '-Type edit -E true -T false -Incomplete alpha:3' $fixture
        $r.ExitCode -eq 0 -and $r.Json.status -eq 'selected' -and $r.Json.executor.id -eq 'charlie' -and $r.Json.requiresUserDecision -eq $false -and
        $r.Json.dispatchLine -ceq '[派工] 交給 Charlie：改檔，範圍已列明、不需建置測試；已略過 alpha（未完成次數已達上限）' -and
        @($r.Json.considered | Where-Object { $_.id -eq 'alpha' })[0].reason -eq 'incomplete-limit'
    }
    Test-Case I03 {
        $r = Invoke-Fixture '-Type edit -E true -T false -Incomplete alpha:3,charlie:4' $fixture
        $r.ExitCode -eq 0 -and $r.Json.executor.id -eq 'delta'
    }
    Test-Case I04 {
        # 最後一位也達上限：回傳需使用者決定，結束碼 10，沒有執行者。
        $r = Invoke-Fixture '-Type edit -E true -T false -Incomplete alpha:3,charlie:3,delta:3' $fixture
        $r.ExitCode -eq 10 -and $r.Json.status -eq 'needs-user-decision' -and $r.Json.reason -eq 'all-candidates-exhausted' -and $null -eq $r.Json.executor -and $r.Json.requiresUserDecision -eq $true -and
        $r.Json.dispatchLine -ceq '[派工] 需你決定，目前沒有可交付的執行者：改檔，範圍已列明、不需建置測試；已略過 alpha（未完成次數已達上限）、charlie（未完成次數已達上限）、delta（未完成次數已達上限）'
    }
    Test-Case I05 {
        # 不是候選的執行者的次數不影響結果（E=否時 alpha 不符合 when）。
        $r = Invoke-Fixture '-Type edit -E false -T true -Incomplete alpha:9' $fixture
        $r.ExitCode -eq 0 -and $r.Json.executor.id -eq 'charlie' -and @($r.Json.skipped).Count -eq 0
    }
    Test-Case I06 {
        # 離線與未完成並存：有人因未完成上限被略過且沒有人可選時為需使用者決定；全部只是離線時為停止。
        $mixed = Invoke-Fixture '-Type look -Offline charlie -Incomplete delta:3' $fixture
        $offline = Invoke-Fixture '-Type look -Offline charlie,delta' $fixture
        $mixed.ExitCode -eq 10 -and $mixed.Json.status -eq 'needs-user-decision' -and $offline.ExitCode -eq 22 -and $offline.Json.status -eq 'stopped'
    }
    Test-Case I07 {
        # 上限取自登錄表 maxIncomplete。
        $two = New-FixtureRegistry 'max-two' { param($r) $r.maxIncomplete = 2 }
        (Invoke-Fixture '-Type edit -E true -T false -Incomplete alpha:2' $two).Json.executor.id -eq 'charlie' -and (Invoke-Fixture '-Type edit -E true -T false -Incomplete alpha:1' $two).Json.executor.id -eq 'alpha'
    }
    Test-Case I08 {
        # 首選達上限後由候選清單的下一位承接。
        $r = Invoke-Fixture '-Type check -Incomplete bravo:3' $fixture
        $r.ExitCode -eq 0 -and $r.Json.executor.id -eq 'charlie' -and @($r.Json.unmetPreferences).Count -eq 0
    }
    Test-Case I09 { Assert-Rejected '-Type look -Incomplete charlie' 'SelectorIncompleteInvalid' 2 $fixture }
    Test-Case I10 { Assert-Rejected '-Type look -Incomplete charlie:x' 'SelectorIncompleteInvalid' 2 $fixture }
    Test-Case I11 { Assert-Rejected '-Type look -Incomplete ghost:1' 'SelectorExecutorUnknown' 2 $fixture }
    Test-Case I12 { Assert-Rejected '-Type look -Incomplete charlie:1,charlie:2' 'SelectorIncompleteInvalid' 2 $fixture }
    Test-Case I14 {
        # 同一 id 重複時即使次數相同也拒絕（以單一逗號連接的字串傳入）。
        $single = Invoke-Fixture '-Type look -Incomplete charlie:1,charlie:1' $fixture
        $single.ExitCode -eq 2 -and $single.StdErr.StartsWith('SelectorIncompleteInvalid') -and [string]::IsNullOrWhiteSpace($single.StdOut)
    }
    Test-Case I15 {
        # 次數的範圍為 0 至上限（999），與登錄表 maxIncomplete 的上限相同：邊界值可用，超過即拒絕並在訊息寫明範圍。
        $zero = Invoke-Fixture '-Type look -Incomplete charlie:0' $fixture
        $top = Invoke-Fixture '-Type look -Incomplete charlie:999' $fixture
        $over = Invoke-Fixture '-Type look -Incomplete charlie:1000' $fixture
        $huge = Invoke-Fixture '-Type look -Incomplete charlie:99999999999999999999' $fixture
        $negative = Invoke-Fixture '-Type look -Incomplete charlie:-1' $fixture
        $zero.ExitCode -eq 0 -and $zero.Json.executor.id -eq 'charlie' -and $zero.Json.labels.incomplete.charlie -eq 0 -and
        $top.ExitCode -eq 0 -and $top.Json.executor.id -eq 'delta' -and $top.Json.labels.incomplete.charlie -eq 999 -and
        $over.ExitCode -eq 2 -and $over.StdErr.StartsWith('SelectorIncompleteInvalid') -and $over.StdErr.Contains('999') -and
        $huge.ExitCode -eq 2 -and $huge.StdErr.StartsWith('SelectorIncompleteInvalid') -and
        $negative.ExitCode -eq 2 -and $negative.StdErr.StartsWith('SelectorIncompleteInvalid')
    }
    Test-Case I16 {
        # 登錄表 maxIncomplete 設為上限時，合法的 -Incomplete 次數可以到達這個門檻。
        $top = New-FixtureRegistry 'max-top' { param($r) $r.maxIncomplete = 999 }
        $below = Invoke-Fixture '-Type look -Incomplete charlie:998' $top
        $reached = Invoke-Fixture '-Type look -Incomplete charlie:999' $top
        $describe = Invoke-Selector -Arguments @('-Describe') -Registry $top
        $below.Json.executor.id -eq 'charlie' -and $reached.Json.executor.id -eq 'delta' -and $describe.Json.maxIncomplete -eq 999
    }
    Test-Case I13 {
        # -EscalateFrom 已移除，訊息指向 -Incomplete。
        $r = Invoke-Fixture '-Type edit -E true -T false -EscalateFrom alpha' $fixture
        $r.ExitCode -eq 2 -and $r.StdErr.StartsWith('SelectorFlagRemoved') -and $r.StdErr.Contains('-Incomplete') -and [string]::IsNullOrWhiteSpace($r.StdOut)
    }

    # 備援 model 與新欄位的登錄表驗證
    Test-Case B01 {
        $r = Invoke-Selector -Arguments @('-Describe') -Registry $fixture
        $bravo = @($r.Json.executors | Where-Object { $_.id -eq 'bravo' })[0]
        $foxtrot = @($r.Json.executors | Where-Object { $_.id -eq 'foxtrot' })[0]
        $r.ExitCode -eq 0 -and (@($bravo.profileSettings.fallbackModels) -join ',') -eq 'mid,small' -and @($foxtrot.profileSettings.fallbackModels).Count -eq 0 -and $r.Json.maxIncomplete -eq 3 -and
        $null -eq $bravo.PSObject.Properties['escalatesTo'] -and $null -eq $bravo.PSObject.Properties['escalationOnly']
    }
    Test-Case B03 {
        # 空陣列與省略都合法：preferred 為空陣列的類型沒有優先條件，fallbackModels 為空陣列的執行者沒有備援 model。
        $path = New-FixtureRegistry 'empty-arrays' { param($r) $r.types.probe.preferred = @(); $r.executors[1].profileSettings.fallbackModels = @() }
        $describe = Invoke-Selector -Arguments @('-Describe') -Registry $path
        $check = @($describe.Json.types | Where-Object { $_.name -eq 'probe' })[0]
        $bravo = @($describe.Json.executors | Where-Object { $_.id -eq 'bravo' })[0]
        $describe.ExitCode -eq 0 -and @($check.preferred).Count -eq 0 -and @($bravo.profileSettings.fallbackModels).Count -eq 0 -and (Invoke-Fixture '-Type probe' $path).ExitCode -eq 0
    }
    Test-Case B02 {
        $invalid = [ordered]@{
            'fallback-dup'        = { param($r) $r.executors[1].profileSettings.fallbackModels = @('mid', 'mid') }
            'fallback-primary'    = { param($r) $r.executors[1].profileSettings.fallbackModels = @('big') }
            'fallback-bad-name'   = { param($r) $r.executors[1].profileSettings.fallbackModels = @('has space') }
            'max-zero'            = { param($r) $r.maxIncomplete = 0 }
            'max-over-limit'      = { param($r) $r.maxIncomplete = 1000 }
            'max-int64'           = { param($r) $r.maxIncomplete = 4294967296 }
            'max-string'          = { param($r) $r.maxIncomplete = '3' }
            'max-fraction'        = { param($r) $r.maxIncomplete = 2.5 }
            'preferred-scalar'    = { param($r) $r.types.probe.preferred = 'net' }
            'preferred-family'    = { param($r) $r.types.probe.preferred = @('family') }
            'constraint-present'  = { param($r) $r.tags | Add-Member -NotePropertyName constraint -NotePropertyValue @('family') }
            'tags-over-nine'      = { param($r) $r.tags.hard = @('write', 'run', 'net', 'gui', 't5', 't6', 't7', 't8', 't9', 't10') }
            'when-tags-scalar'    = { param($r) $r.types.look | Add-Member -NotePropertyName skippableWhenTags -NotePropertyValue 'net' }
            'when-tags-unknown'   = { param($r) $r.types.look | Add-Member -NotePropertyName skippableWhenTags -NotePropertyValue @('telepathy') }
            'when-tags-dup'       = { param($r) $r.types.look | Add-Member -NotePropertyName skippableWhenTags -NotePropertyValue @('net', 'net') }
            'when-tags-nonstring' = { param($r) $r.types.look | Add-Member -NotePropertyName skippableWhenTags -NotePropertyValue @(1) }
            'by-type-scalar'      = { param($r) $r.executors[0] | Add-Member -NotePropertyName maxIncompleteByType -NotePropertyValue 1 }
            'by-type-key'         = { param($r) $r.executors[0] | Add-Member -NotePropertyName maxIncompleteByType -NotePropertyValue ([pscustomobject]@{ look = 1 }) }
            'by-type-zero'        = { param($r) $r.executors[0] | Add-Member -NotePropertyName maxIncompleteByType -NotePropertyValue ([pscustomobject]@{ edit = 0 }) }
            'by-type-over'        = { param($r) $r.executors[0] | Add-Member -NotePropertyName maxIncompleteByType -NotePropertyValue ([pscustomobject]@{ edit = 1000 }) }
            'by-type-text'        = { param($r) $r.executors[0] | Add-Member -NotePropertyName maxIncompleteByType -NotePropertyValue ([pscustomobject]@{ edit = '1' }) }
            'by-type-fraction'    = { param($r) $r.executors[0] | Add-Member -NotePropertyName maxIncompleteByType -NotePropertyValue ([pscustomobject]@{ edit = 1.5 }) }
            'fallback-scalar'     = { param($r) $r.executors[1].profileSettings.fallbackModels = 'mid' }
            'max-missing'         = { param($r) $r.PSObject.Properties.Remove('maxIncomplete') }
            'preferred-unknown'   = { param($r) $r.types.look | Add-Member -NotePropertyName preferred -NotePropertyValue @('telepathy') }
            'preferred-dup'       = { param($r) $r.types.probe.preferred = @('net', 'net') }
            'type-no-executor'    = { param($r) $r.types | Add-Member -NotePropertyName orphan -NotePropertyValue ([pscustomobject]@{ requiredFlags = @(); impliedTags = @(); forbiddenTags = @() }) }
            'removed-crossfamily' = { param($r) $r.types.check | Add-Member -NotePropertyName crossFamily -NotePropertyValue $true }
            'removed-degradable'  = { param($r) $r.types.check | Add-Member -NotePropertyName degradable -NotePropertyValue @('family') }
            'removed-escalatesto' = { param($r) $r.executors[0] | Add-Member -NotePropertyName escalatesTo -NotePropertyValue 'charlie' }
            'removed-esc-only'    = { param($r) $r.executors[6] | Add-Member -NotePropertyName escalationOnly -NotePropertyValue $true }
            'removed-onoffline'   = { param($r) $r.executors[1] | Add-Member -NotePropertyName onOffline -NotePropertyValue ([pscustomobject]@{ check = 'stop' }) }
            'removed-gated'       = { param($r) $r.executors[1] | Add-Member -NotePropertyName gated -NotePropertyValue $true }
        }
        foreach ($name in $invalid.Keys) {
            $path = New-FixtureRegistry $name $invalid[$name]
            if (-not (Assert-Rejected '-Type look' 'SelectorRegistryInvalid' 3 $path)) { throw "登錄表應被判定無效：$name" }
        }
        $true
    }
    Test-Case B04 {
        # 假登錄表的 -Describe：Claude 執行者含 selfRepair，Codex 執行者沒有。
        $r = Invoke-Selector -Arguments @('-Describe') -Registry $fixture
        $byId = @{}
        foreach ($row in $r.Json.executors) { $byId[$row.id] = $row }
        $r.ExitCode -eq 0 -and $byId['alpha'].selfRepair -eq $false -and $byId['charlie'].selfRepair -eq $true -and $null -eq $byId['bravo'].PSObject.Properties['selfRepair']
    }

    # 登錄表驗證失敗（暫存複本）
    Test-Case R01 {
        $path = New-RegistryCopy 'dup-id' { param($r) $r.executors[1].id = $r.executors[0].id }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R02 {
        $path = New-RegistryCopy 'dup-order' { param($r) $r.executors[1].order = 10 }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R03 {
        $path = New-RegistryCopy 'tag-overflow' { param($r) $r.tags.hard = @($r.tags.hard) + @('extra-tag', 'extra-tag-2') }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R06 {
        $retired = [string]@($registryRaw.retiredProfiles)[0]
        $path = New-RegistryCopy 'profile-retired' { param($r) (Get-ExecutorNode $r 'codex-test').profile = $retired }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R07 {
        # 退役名單完全由登錄表的 retiredProfiles 決定：改名單後，原名單內的名稱可用，新名單內的名稱被拒絕。
        $path = New-RegistryCopy 'retired-custom' { param($r) $r.retiredProfiles = @('zzz-retired'); (Get-ExecutorNode $r 'codex-test').profile = 'zzz-retired' }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
        $path2 = New-RegistryCopy 'retired-custom-ok' { param($r) $r.retiredProfiles = @('zzz-retired'); (Get-ExecutorNode $r 'codex-test').profile = 'implement' }
        $r2 = Invoke-Selector -Arguments (Split-Args '-Describe') -Registry $path2
        $r2.ExitCode -eq 0
    }
    Test-Case R08 { Assert-Rejected '-Type survey' 'SelectorRegistryNotFound' 3 (Join-Path $tempRoot 'missing.json') }
    Test-Case R09 {
        $path = New-RegistryCopy 'empty-executors' { param($r) $r.executors = @() }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R10 {
        $path = Join-Path $tempRoot 'zero-bytes.json'
        [IO.File]::WriteAllBytes($path, [byte[]]@())
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R11 {
        $path = Join-Path $tempRoot 'not-json.json'
        [IO.File]::WriteAllText($path, '{ not json', (New-Object Text.UTF8Encoding($false)))
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R12 {
        $path = New-RegistryCopy 'unknown-tag' { param($r) (Get-ExecutorNode $r 'sonnet').tags = @('write', 'telepathy') }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R15 {
        $path = New-RegistryCopy 'unknown-type' { param($r) (Get-ExecutorNode $r 'sonnet').accepts = @('edit', 'survey', 'review', 'factcheck', 'dream') }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R16 {
        $path = New-RegistryCopy 'when-flag' { param($r) (Get-ExecutorNode $r 'codex-test').when = [pscustomobject]@{ Deep = $true } }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R19 {
        $path = New-RegistryCopy 'codex-no-profile' { param($r) $node = Get-ExecutorNode $r 'codex-review'; $node.PSObject.Properties.Remove('profile') }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R19A {
        $path = New-RegistryCopy 'no-profile-settings' { param($r) (Get-ExecutorNode $r 'codex-review').PSObject.Properties.Remove('profileSettings') }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R19B {
        $path = New-RegistryCopy 'no-effort' { param($r) (Get-ExecutorNode $r 'codex-test').profileSettings.PSObject.Properties.Remove('effort') }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R19C {
        $path = New-RegistryCopy 'bad-model-value' { param($r) (Get-ExecutorNode $r 'codex-review').profileSettings.model = 'x"; [evil]' }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R19D {
        $path = New-RegistryCopy 'duplicate-profile' { param($r) (Get-ExecutorNode $r 'codex-factcheck').profile = 'review' }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R19E {
        # 新增檔位只改登錄表即可通過驗證（不再有腳本內白名單）。
        $path = New-RegistryCopy 'new-profile' { param($r) (Get-ExecutorNode $r 'codex-factcheck').profile = 'factcheck-2' }
        $r = Invoke-Selector -Arguments (Split-Args '-Describe') -Registry $path
        $r.ExitCode -eq 0
    }
    Test-Case R19F {
        $path = New-RegistryCopy 'claude-with-settings' { param($r) (Get-ExecutorNode $r 'sonnet') | Add-Member -NotePropertyName profileSettings -NotePropertyValue ([pscustomobject]@{ model = 'm' }) }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R19G {
        $path = New-RegistryCopy 'platform-case' { param($r) (Get-ExecutorNode $r 'codex-review').platform = 'Codex' }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R19H {
        $path = New-RegistryCopy 'effort-not-allowed' { param($r) (Get-ExecutorNode $r 'codex-review').profileSettings.effort = 'turbo' }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R19I {
        $path = New-RegistryCopy 'subagent-effort-not-allowed' { param($r) (Get-ExecutorNode $r 'codex-review').profileSettings.subagentEffort = 'turbo' }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R19J {
        $path = New-RegistryCopy 'id-newline' { param($r) (Get-ExecutorNode $r 'codex-review').id = "codex-x`n[evil]" }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R19K {
        $path = New-RegistryCopy 'no-efforts-list' { param($r) $r.PSObject.Properties.Remove('codexEfforts') }
        Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R20 {
        $path = New-RegistryCopy 'bad-schema' { param($r) $r.schema = 'ai-agents.executor-registry.v0' }
        Assert-Rejected '-Describe' 'SelectorRegistryInvalid' 3 $path
    }
    Test-Case R21 {
        $path = New-RegistryCopy 'unchanged' { param($r) }
        $r = Invoke-Selector -Arguments (Split-Args '-Type edit -E true -T false') -Registry $path
        $r.ExitCode -eq 0 -and $r.Json.executor.id -eq 'haiku'
    }
    Test-Case R22 {
        $path = New-RegistryCopy 'haiku-demoted' { param($r) (Get-ExecutorNode $r 'haiku').order = 60 }
        $r = Invoke-Selector -Arguments (Split-Args '-Type edit -E true -T false') -Registry $path
        $r.ExitCode -eq 0 -and $r.Json.executor.id -eq 'sonnet'
    }
    Test-Case R23 {
        $path = New-RegistryCopy 'sonnet-first' { param($r) (Get-ExecutorNode $r 'sonnet').order = 5 }
        $r = Invoke-Selector -Arguments (Split-Args '-Type edit -E true -T false') -Registry $path
        $r.ExitCode -eq 0 -and $r.Json.executor.id -eq 'sonnet'
    }

    Test-Case R24 {
        $path = New-RegistryCopy 'no-retired-list' { param($r) $r.PSObject.Properties.Remove('retiredProfiles') ; (Get-ExecutorNode $r 'codex-review').profile = 'implement' }
        $r3 = Invoke-Selector -Arguments (Split-Args '-Describe') -Registry $path
        $r3.ExitCode -eq 0
    }
    Test-Case R25 {
        # Claude 執行者的 selfRepair 缺少或不是布林、Codex 執行者帶有 selfRepair，登錄表一律無效。
        $missing = New-RegistryCopy 'self-repair-missing' { param($r) [void](Get-ExecutorNode $r 'sonnet').PSObject.Properties.Remove('selfRepair') }
        $text = New-RegistryCopy 'self-repair-text' { param($r) (Get-ExecutorNode $r 'sonnet').selfRepair = 'true' }
        $number = New-RegistryCopy 'self-repair-number' { param($r) (Get-ExecutorNode $r 'sonnet').selfRepair = 1 }
        $nullValue = New-RegistryCopy 'self-repair-null' { param($r) (Get-ExecutorNode $r 'sonnet').selfRepair = $null }
        $onCodex = New-RegistryCopy 'self-repair-codex' { param($r) (Get-ExecutorNode $r 'codex-review') | Add-Member -NotePropertyName selfRepair -NotePropertyValue $true }
        (Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $missing) -and (Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $text) -and
        (Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $number) -and (Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $nullValue) -and
        (Assert-Rejected '-Type survey' 'SelectorRegistryInvalid' 3 $onCodex) -and
        # 拒絕原因必須是 selfRepair，避免變體因其他欄位被拒而誤判通過。
        (@(@($missing, $text, $number, $nullValue, $onCodex) | Where-Object { (Invoke-Selector -Arguments (Split-Args '-Type survey') -Registry $_).StdErr -notmatch 'selfRepair' }).Count -eq 0)
    }

    # 決定性
    Test-Case X01 {
        foreach ($case in @('-Type edit -E true -T false -Label 範例', '-Type review -Offline sonnet', '-Type factcheck', '-Type test -Tags browse -Offline codex-test', '-Type edit -E true -T false -EscalateFrom haiku')) {
            # 現在時間是輸入之一：固定 -NowUtc 後兩次輸出才會相同。
            $first = Invoke-Selector -Arguments ((Split-Args $case) + @('-NowUtc', '2026-12-04T00:00:00Z'))
            $second = Invoke-Selector -Arguments ((Split-Args $case) + @('-NowUtc', '2026-12-04T00:00:00Z'))
            if ($first.StdOut -cne $second.StdOut -or $first.ExitCode -ne $second.ExitCode) { throw "輸出不一致：$case" }
        }
        $a = Invoke-Selector -Arguments @('-Describe')
        $b = Invoke-Selector -Arguments @('-Describe')
        $a.StdOut -ceq $b.StdOut
    }
    Test-Case X02 {
        $a = Invoke-Selector -Arguments (Split-Args '-Type survey -Offline codex-test,codex-review')
        $b = Invoke-Selector -Arguments (Split-Args '-Type survey -Offline codex-review,codex-test')
        $a.StdOut -ceq $b.StdOut -or ($a.Json.executor.id -eq $b.Json.executor.id -and $a.ExitCode -eq $b.ExitCode)
    }
    Test-Case X03 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type survey')
        $r.StdOut -notmatch '[^\u0000-\u007F]' -and $r.Json.schema -eq 'ai-agents.executor-selection.v1' -and @($r.Json.considered).Count -eq @($registryRaw.executors).Count
    }

    # dispatchLine 格式
    Test-Case L01 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type edit -E true -T false')
        $r.Json.dispatchLine -ceq '[派工] 交給 Haiku subagent：改檔，範圍已列明、不需建置測試'
    }
    Test-Case L02 {
        $r = Invoke-Selector -Arguments @('-Type', 'edit', '-E', 'false', '-T', 'true', '-Label', 'P3 重構')
        $r.Json.dispatchLine -ceq '[派工] 交給 Sonnet subagent：P3 重構，改檔，範圍需自行探索、需要建置測試'
    }
    Test-Case L03 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type review -Tags external-review')
        $r.Json.dispatchLine -ceq '[派工] 交給 Codex review：審查' -and $r.Json.dispatchLine -notmatch ' E=| T='
    }
    Test-Case L04 {
        # 輕審的 sonnet 離線：直接由 opus 承接，判定行不再有家族相關說明。
        $r = Invoke-Selector -Arguments (Split-Args '-Type review -Offline sonnet')
        $r.Json.dispatchLine -ceq '[派工] 交給 Opus subagent：審查；已略過 sonnet（離線）'
    }
    Test-Case L07 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type generate -Offline codex-factcheck')
        $r.Json.dispatchLine -ceq '[派工] 停止，沒有可用的執行者：產生影像；已略過 codex-factcheck（離線）'
    }
    Test-Case L09 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type test')
        $r.Json.dispatchLine -ceq '[派工] 交給 Codex test：測試取證'
    }

    Test-Case L10 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type generate')
        $r.Json.dispatchLine -ceq '[派工] 交給 Codex factcheck：產生影像'
    }
    Test-Case L11 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type factcheck')
        $r.Json.dispatchLine -ceq '[派工] 交給 Codex factcheck：事實查核'
    }
    Test-Case L12 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type design')
        $r.Json.dispatchLine -ceq '[派工] 交給 Opus subagent：設計起草'
    }
    Test-Case L13 {
        $r = Invoke-Selector -Arguments @('-Type', 'design', '-Label', 'P1 起草')
        $r.Json.dispatchLine -ceq '[派工] 交給 Opus subagent：P1 起草，設計起草'
    }

    # 登錄表 entry 欄位（審查、事實校閱、影像產生切到新入口，測試取證維持現行入口）
    Test-Case EN01 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type review -Tags external-review')
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'codex-review' -and $r.Json.executor.entry -ceq 'scripts/Invoke-CodexRun.ps1' -and $r.Json.executor.profile -ceq 'review'
    }
    Test-Case EN02 {
        $cases = @(
            @('-Type test', 'codex-test', 'scripts/Invoke-CodexRun.ps1'), @('-Type generate', 'codex-factcheck', 'scripts/Invoke-CodexRun.ps1'),
            @('-Type factcheck', 'codex-factcheck', 'scripts/Invoke-CodexRun.ps1'))
        @($cases | Where-Object {
                $r = Invoke-Selector -Arguments (Split-Args $_[0])
                -not ($r.ExitCode -eq 0 -and $r.Json.executor.id -ceq $_[1] -and $r.Json.executor.entry -ceq $_[2])
            }).Count -eq 0
    }
    Test-Case EN09 {
        # 測試取證：Codex test 優先承接 MCP 操作（browse、desktop-control、web）；建置與測試命令（build-test）、
        # 以及 browse 加 build-test 的組合（Codex 不具 build-test）由 sonnet 承接。
        $browse = Invoke-Selector -Arguments (Split-Args '-Type test -Tags browse')
        $desktop = Invoke-Selector -Arguments (Split-Args '-Type test -Tags desktop-control')
        $build = Invoke-Selector -Arguments (Split-Args '-Type test -Tags build-test')
        $browseBuild = Invoke-Selector -Arguments (Split-Args '-Type test -Tags browse,build-test')
        $browse.ExitCode -eq 0 -and $browse.Json.executor.id -ceq 'codex-test' -and $desktop.ExitCode -eq 0 -and $desktop.Json.executor.id -ceq 'codex-test' `
            -and $build.ExitCode -eq 0 -and $build.Json.executor.id -ceq 'sonnet' -and $browseBuild.ExitCode -eq 0 -and $browseBuild.Json.status -ceq 'selected' -and $browseBuild.Json.executor.id -ceq 'sonnet'
    }
    Test-Case EN15 {
        # 經 Invoke-CodexRun.ps1 的 test 全數離線時，入口以 -Tags browse 重新選派（Get-RunFallbackSelection）：Sonnet 同時具 browse 與 desktop-control，選出 sonnet。
        $offline = @('-Offline', 'codex-test,codex-factcheck,codex-review')
        $browse = Invoke-Selector -Arguments ((Split-Args '-Type test -Tags browse') + $offline)
        $desktop = Invoke-Selector -Arguments ((Split-Args '-Type test -Tags desktop-control') + $offline)
        $browse.ExitCode -eq 0 -and $browse.Json.status -ceq 'selected' -and $browse.Json.executor.id -ceq 'sonnet' `
            -and $desktop.ExitCode -eq 0 -and $desktop.Json.status -ceq 'selected' -and $desktop.Json.executor.id -ceq 'sonnet'
    }
    Test-Case EN11 {
        # codex-test 離線：browse 與 desktop-control 各選出 sonnet，considered 的 codex-test 為 offline，dispatchLine 標明已略過 codex-test。
        foreach ($tag in @('browse', 'desktop-control')) {
            $r = Invoke-Selector -Arguments (Split-Args ('-Type test -Tags ' + $tag + ' -Offline codex-test'))
            $reasons = @{}
            foreach ($row in $r.Json.considered) { $reasons[$row.id] = $row.reason }
            if ($r.ExitCode -ne 0 -or $r.Json.status -cne 'selected' -or $r.Json.executor.id -cne 'sonnet') { throw "未選出 sonnet：$tag" }
            if ($reasons['codex-test'] -cne 'offline' -or $reasons['sonnet'] -cne 'selected') { throw "considered 不符：$tag" }
            if (-not $r.Json.dispatchLine.Contains('已略過 codex-test（離線）')) { throw "dispatchLine 缺少略過說明：$tag" }
        }
        $true
    }
    Test-Case EN12 {
        # 同一任務 codex-test 未完成達上限：轉給 sonnet；Codex 具備且可用時仍以 Codex 為優先。
        $moved = Invoke-Selector -Arguments (Split-Args '-Type test -Tags browse -Incomplete codex-test:3')
        $first = Invoke-Selector -Arguments (Split-Args '-Type test -Tags desktop-control')
        $moved.ExitCode -eq 0 -and $moved.Json.status -ceq 'selected' -and $moved.Json.executor.id -ceq 'sonnet' -and $first.Json.executor.id -ceq 'codex-test'
    }
    Test-Case EN13 {
        # 六種非 test 類型帶 browse 或 desktop-control 一律以 SelectorTagNotAllowed、結束碼 2 拒絕，標籤語意只留給 test。
        $cases = @('-Type edit -E true -T false', '-Type survey', '-Type design', '-Type generate', '-Type factcheck', '-Type review')
        $bad = @()
        foreach ($case in $cases) {
            foreach ($tag in @('browse', 'desktop-control')) {
                if (-not (Assert-Rejected ($case + ' -Tags ' + $tag) 'SelectorTagNotAllowed')) { $bad += ($case + ' / ' + $tag) }
            }
        }
        if ($bad.Count -gt 0) { throw ('未被拒絕：' + ($bad -join '；')) }
        $true
    }
    Test-Case EN14 {
        # 登錄表：sonnet 具兩個標籤且排序值大於 codex-test，test 維持禁用 write。
        $sonnet = Get-ExecutorNode $registryRaw 'sonnet'
        $codexTest = Get-ExecutorNode $registryRaw 'codex-test'
        @($sonnet.tags) -contains 'browse' -and @($sonnet.tags) -contains 'desktop-control' -and $sonnet.order -gt $codexTest.order -and
        (@($registryRaw.types.test.forbiddenTags) -join ',') -ceq 'write,external-review,deep-audit' -and @($sonnet.accepts) -contains 'test'
    }
    Test-Case EN03 {
        $r = Invoke-Selector -Arguments (Split-Args '-Type survey')
        $r.ExitCode -eq 0 -and $r.Json.executor.platform -ceq 'claude' -and $null -eq $r.Json.executor.PSObject.Properties['entry']
    }
    Test-Case EN04 {
        $r = Invoke-Selector -Arguments (Split-Args '-Describe')
        $rows = @($r.Json.executors)
        $codexRows = @($rows | Where-Object { $_.platform -ceq 'codex' })
        $claudeRows = @($rows | Where-Object { $_.platform -ceq 'claude' })
        $entries = @($codexRows | ForEach-Object { $_.id + '=' + $_.entry })
        $rawEntries = @($registryRaw.executors | Where-Object { $_.platform -ceq 'codex' } | ForEach-Object { $_.id + '=' + $_.entry })
        $r.ExitCode -eq 0 -and $codexRows.Count -eq $rawEntries.Count -and @($claudeRows | Where-Object { $null -ne $_.PSObject.Properties['entry'] }).Count -eq 0 -and
        ($entries -join ',') -ceq ($rawEntries -join ',')
    }
    Test-Case EN05 {
        $missing = New-RegistryCopy 'entry-missing' { param($r) [void](Get-ExecutorNode $r 'codex-review').PSObject.Properties.Remove('entry') }
        Assert-Rejected -ArgumentText '-Type review -Tags external-review' -Code 'SelectorRegistryInvalid' -ExpectedExit 3 -Registry $missing
    }
    Test-Case EN06 {
        $traversal = New-RegistryCopy 'entry-traversal' { param($r) (Get-ExecutorNode $r 'codex-review').entry = '../x.ps1' }
        $spaced = New-RegistryCopy 'entry-space' { param($r) (Get-ExecutorNode $r 'codex-review').entry = 'scripts/a b.ps1' }
        $nested = New-RegistryCopy 'entry-nested' { param($r) (Get-ExecutorNode $r 'codex-review').entry = 'scripts/sub/x.ps1' }
        $notScript = New-RegistryCopy 'entry-ext' { param($r) (Get-ExecutorNode $r 'codex-review').entry = 'scripts/Invoke-CodexRun.cmd' }
        (Assert-Rejected -ArgumentText '-Type review -Tags external-review' -Code 'SelectorRegistryInvalid' -ExpectedExit 3 -Registry $traversal) -and
        (Assert-Rejected -ArgumentText '-Type review -Tags external-review' -Code 'SelectorRegistryInvalid' -ExpectedExit 3 -Registry $spaced) -and
        (Assert-Rejected -ArgumentText '-Type review -Tags external-review' -Code 'SelectorRegistryInvalid' -ExpectedExit 3 -Registry $nested) -and
        (Assert-Rejected -ArgumentText '-Type review -Tags external-review' -Code 'SelectorRegistryInvalid' -ExpectedExit 3 -Registry $notScript)
    }
    Test-Case EN07 {
        $claudeEntry = New-RegistryCopy 'entry-claude' { param($r) (Get-ExecutorNode $r 'sonnet') | Add-Member -NotePropertyName entry -NotePropertyValue 'scripts/Invoke-CodexRun.ps1' }
        Assert-Rejected -ArgumentText '-Type survey' -Code 'SelectorRegistryInvalid' -ExpectedExit 3 -Registry $claudeEntry
    }
    Test-Case EN08 {
        $switchedBack = New-RegistryCopy 'entry-switch-back' { param($r) (Get-ExecutorNode $r 'codex-review').entry = 'scripts/Invoke-Other.ps1' }
        $r = Invoke-Selector -Arguments (Split-Args '-Type review -Tags external-review') -Registry $switchedBack
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'codex-review' -and $r.Json.executor.entry -ceq 'scripts/Invoke-Other.ps1' -and $r.Json.dispatchLine -ceq '[派工] 交給 Codex review：審查'
    }
    # 帳號健康記錄：選派入口唯讀讀取 machine.json 同目錄的 codex-account-health.json，到期自動恢復。
    $healthNow = '2026-12-04T00:00:00Z'
    $reviewFallbackModel = [string]@(@((Get-Content -LiteralPath $registryPath -Raw -Encoding UTF8 | ConvertFrom-Json).executors | Where-Object { $_.id -ceq 'codex-review' })[0].profileSettings.fallbackModels)[0]
    $utf8NoBom = New-Object Text.UTF8Encoding($false)
    function New-HealthEnvironment {
        param([string]$Name, [string[]]$AccountName = @('acct-a', 'acct-b'), [string]$RawHealthText)

        # 在 tempRoot 下建 health-<Name>\machine.json 與各帳號目錄（review 檔位的主要 model 為 gpt-6.2-sol，test 檔位為 gpt-6.1-terra）。
        $root = Join-Path $tempRoot ('health-' + $Name)
        $null = New-Item -ItemType Directory -Path $root -Force
        $accounts = @()
        foreach ($item in $AccountName) {
            # 登記帳號的 codex_home 以 GetFullPath 正規化（展開 8.3 短檔名），健康記錄也以正規化後的路徑比對。
            $accountHome = [IO.Path]::GetFullPath((Join-Path $root $item))
            $null = New-Item -ItemType Directory -Path $accountHome -Force
            [IO.File]::WriteAllText((Join-Path $accountHome 'review.config.toml'), "model = `"gpt-6.2-sol`"`n", $utf8NoBom)
            [IO.File]::WriteAllText((Join-Path $accountHome 'test.config.toml'), "model = `"gpt-6.1-terra`"`n", $utf8NoBom)
            $accounts += [ordered]@{ name = $item; codex_home = $accountHome }
        }
        $machine = Join-Path $root 'machine.json'
        [IO.File]::WriteAllText($machine, ([ordered]@{ schema = 'ai-agents.machine.v1'; codex_accounts = @($accounts) } | ConvertTo-Json -Depth 5), $utf8NoBom)
        $healthPath = Join-Path $root 'codex-account-health.json'
        if ($PSBoundParameters.ContainsKey('RawHealthText')) { [IO.File]::WriteAllText($healthPath, $RawHealthText, $utf8NoBom) }
        return [pscustomobject]@{ Root = $root; Machine = $machine; Health = $healthPath; Accounts = $accounts }
    }
    function New-HealthEntry {
        param($Environment, [string]$Account, [string]$Reason, [string]$Profile = 'review', [string]$Model = 'gpt-6.2-sol', [string]$ExpiresUtc = '2026-12-04T01:00:00Z')

        $accountHome = @($Environment.Accounts | Where-Object { $_.name -eq $Account })[0].codex_home
        return [ordered]@{
            account_name = $Account; codex_home = $accountHome; profile = $Profile; model = $(if ($Reason -ceq 'usage-limit') { $null } else { $Model }); reason_code = $Reason
            recorded_at_utc = '2026-12-03T23:00:00Z'; expires_at_utc = $ExpiresUtc; evidence = [ordered]@{ test = 'fixture' }
        }
    }
    function Write-HealthEntries {
        param($Environment, [object[]]$Entry)

        [IO.File]::WriteAllText($Environment.Health, ([ordered]@{ schema = 'ai-agents.codex-account-health.v1'; entries = @($Entry) } | ConvertTo-Json -Depth 6), $utf8NoBom)
    }
    function Invoke-HealthSelect {
        param($Environment, [string]$ExtraArguments = '', [string]$TypeArguments = '-Type review -Tags external-review')

        return Invoke-Selector -Arguments ((Split-Args $TypeArguments) + (Split-Args $ExtraArguments) + @('-MachineConfigPath', $Environment.Machine, '-NowUtc', $healthNow))
    }
    function Get-DirectoryListing {
        param([string]$Path)

        return (Get-ChildItem -LiteralPath $Path -Recurse -Force | Sort-Object FullName | ForEach-Object { '{0}|{1}|{2}' -f $_.FullName, $(if ($_.PSIsContainer) { 0 } else { $_.Length }), $(if ($_.PSIsContainer) { 0 } else { $_.LastWriteTimeUtc.Ticks }) }) -join "`n"
    }
    Test-Case H01 {
        # 沒有健康狀態檔：不略過，labels.health 為 absent、來源為參數。
        $e = New-HealthEnvironment 'h01'
        $r = Invoke-HealthSelect $e
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'codex-review' -and @($r.Json.skipped).Count -eq 0 -and
        $r.Json.labels.health.state -ceq 'absent' -and $r.Json.labels.health.source -ceq 'param' -and $r.Json.labels.health.path -ceq $e.Health
    }
    Test-Case H02 {
        # usage-limit 在全部登記帳號上有效：Codex 執行者略過，原因為 account-health，until_utc 取各帳號到期時間的最小值；外部審查沒有其他可用者，回報 omitted（不改由 Claude 補審）。
        $e = New-HealthEnvironment 'h02'
        Write-HealthEntries $e @((New-HealthEntry $e 'acct-a' 'usage-limit' -ExpiresUtc '2026-12-04T05:00:00Z'), (New-HealthEntry $e 'acct-b' 'usage-limit' -ExpiresUtc '2026-12-04T03:00:00Z'))
        $r = Invoke-HealthSelect $e
        $skip = @($r.Json.skipped)
        $r.ExitCode -eq 21 -and $r.Json.status -ceq 'omitted' -and $null -eq $r.Json.executor -and $skip.Count -eq 1 -and $skip[0].id -ceq 'codex-review' -and $skip[0].reason -ceq 'account-health' -and
        (@($skip[0].kinds) -join ',') -ceq 'usage-limit' -and $r.StdOut -match '"until_utc":\s*"2026-12-04T03:00:00Z"' -and $r.Json.labels.health.state -ceq 'ok' -and
        $r.Json.dispatchLine.Contains('已略過 codex-review（帳號額度用完，記錄至 ') -and $r.Json.dispatchLine -notmatch '離線'
    }
    Test-Case H03 {
        # 只有部分帳號 usage-limit：仍有可用帳號，不略過。
        $e = New-HealthEnvironment 'h03'
        Write-HealthEntries $e @((New-HealthEntry $e 'acct-a' 'usage-limit'))
        $r = Invoke-HealthSelect $e
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'codex-review' -and @($r.Json.skipped).Count -eq 0
    }
    Test-Case H04 {
        # 到期時間等於現在視為已過期，晚一秒仍有效。
        $edge = New-HealthEnvironment 'h04a'
        Write-HealthEntries $edge @((New-HealthEntry $edge 'acct-a' 'usage-limit' -ExpiresUtc $healthNow), (New-HealthEntry $edge 'acct-b' 'usage-limit' -ExpiresUtc $healthNow))
        $later = New-HealthEnvironment 'h04b'
        Write-HealthEntries $later @((New-HealthEntry $later 'acct-a' 'usage-limit' -ExpiresUtc '2026-12-04T00:00:01Z'), (New-HealthEntry $later 'acct-b' 'usage-limit' -ExpiresUtc '2026-12-04T00:00:01Z'))
        $rEdge = Invoke-HealthSelect $edge
        $rLater = Invoke-HealthSelect $later
        $rEdge.Json.executor.id -ceq 'codex-review' -and @($rEdge.Json.skipped).Count -eq 0 -and @($rLater.Json.skipped).Count -eq 1 -and $rLater.Json.status -ceq 'omitted'
    }
    Test-Case H05 {
        # model-not-supported：主要 model 被擋但備援 model 可用時不略過；兩個 model 都被擋才略過，判定行寫不支援檔位 model。
        $primaryOnly = New-HealthEnvironment 'h05a'
        Write-HealthEntries $primaryOnly @((New-HealthEntry $primaryOnly 'acct-a' 'model-not-supported'), (New-HealthEntry $primaryOnly 'acct-b' 'model-not-supported'))
        $both = New-HealthEnvironment 'h05b'
        Write-HealthEntries $both @(
            (New-HealthEntry $both 'acct-a' 'model-not-supported'), (New-HealthEntry $both 'acct-a' 'model-not-supported' -Model $reviewFallbackModel),
            (New-HealthEntry $both 'acct-b' 'model-not-supported'), (New-HealthEntry $both 'acct-b' 'model-not-supported' -Model $reviewFallbackModel))
        $r1 = Invoke-HealthSelect $primaryOnly
        $r2 = Invoke-HealthSelect $both
        $skip = @($r2.Json.skipped)
        $r1.Json.executor.id -ceq 'codex-review' -and @($r1.Json.skipped).Count -eq 0 -and
        $skip.Count -eq 1 -and (@($skip[0].kinds) -join ',') -ceq 'model-not-supported' -and $r2.Json.dispatchLine.Contains('已略過 codex-review（帳號不支援檔位 model，記錄至 ')
    }
    Test-Case H06 {
        # 一個帳號 usage-limit、另一個帳號 model 全擋：略過，kinds 兩類都列出，判定行寫額度用完或不支援檔位 model。
        $e = New-HealthEnvironment 'h06'
        Write-HealthEntries $e @(
            (New-HealthEntry $e 'acct-a' 'usage-limit'),
            (New-HealthEntry $e 'acct-b' 'model-not-supported'), (New-HealthEntry $e 'acct-b' 'model-not-supported' -Model $reviewFallbackModel))
        $r = Invoke-HealthSelect $e
        $skip = @($r.Json.skipped)
        $skip.Count -eq 1 -and (@($skip[0].kinds) -join ',') -ceq 'model-not-supported,usage-limit' -and $r.Json.dispatchLine.Contains('已略過 codex-review（帳號額度用完或不支援檔位 model，記錄至 ')
    }
    Test-Case H07 {
        # 健康狀態檔無法解析：視為沒有記錄，labels.health.state 為 invalid，不阻擋派工。
        $e = New-HealthEnvironment 'h07' -RawHealthText '{ not json'
        $r = Invoke-HealthSelect $e
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'codex-review' -and $r.Json.labels.health.state -ceq 'invalid' -and @($r.Json.skipped).Count -eq 0
    }
    Test-Case H08 {
        # machine.json 不存在或沒有登記帳號：視為沒有記錄，state 為 machine-unreadable，結束碼仍為 0。
        $missing = Invoke-Selector -Arguments (Split-Args '-Type review -Tags external-review')
        $noAccount = New-HealthEnvironment 'h08' -AccountName @()
        $empty = Invoke-HealthSelect $noAccount
        $missing.ExitCode -eq 0 -and $missing.Json.labels.health.state -ceq 'machine-unreadable' -and $missing.Json.executor.id -ceq 'codex-review' -and
        $empty.ExitCode -eq 0 -and $empty.Json.labels.health.state -ceq 'machine-unreadable' -and $empty.Json.executor.id -ceq 'codex-review'
    }
    Test-Case H09 {
        # -Offline 先於帳號健康判定：同一執行者同時符合時略過原因為 offline；-Incomplete 達上限的執行者同時被健康記錄擋住時原因為 account-health。
        $e = New-HealthEnvironment 'h09'
        Write-HealthEntries $e @((New-HealthEntry $e 'acct-a' 'usage-limit'), (New-HealthEntry $e 'acct-b' 'usage-limit'))
        $offline = Invoke-HealthSelect $e '-Offline codex-review'
        $incomplete = Invoke-HealthSelect $e '-Incomplete codex-review:3'
        @($offline.Json.skipped).Count -eq 1 -and $offline.Json.skipped[0].reason -ceq 'offline' -and $null -eq $offline.Json.skipped[0].PSObject.Properties['kinds'] -and
        @($incomplete.Json.skipped).Count -eq 1 -and $incomplete.Json.skipped[0].reason -ceq 'account-health'
    }
    Test-Case H10 {
        # usage-limit 以帳號為單位，不分檔位：記錄寫在 review 檔位，test 檔位的 Codex 執行者同樣被略過。
        $e = New-HealthEnvironment 'h10'
        Write-HealthEntries $e @((New-HealthEntry $e 'acct-a' 'usage-limit' -Profile 'review'), (New-HealthEntry $e 'acct-b' 'usage-limit' -Profile 'review'))
        $r = Invoke-HealthSelect $e -TypeArguments '-Type test -Tags browse'
        $r.ExitCode -eq 0 -and @($r.Json.skipped | Where-Object { $_.id -ceq 'codex-test' -and $_.reason -ceq 'account-health' }).Count -eq 1
    }
    Test-Case H11 {
        # -NowUtc 無法解析：結束碼 2，錯誤碼 SelectorNowInvalid，stdout 為空。
        $e = New-HealthEnvironment 'h11'
        $r = Invoke-Selector -Arguments ((Split-Args '-Type review -Tags external-review') + @('-MachineConfigPath', $e.Machine, '-NowUtc', 'not-a-time'))
        $r.ExitCode -eq 2 -and $r.StdErr.StartsWith('SelectorNowInvalid') -and [string]::IsNullOrWhiteSpace($r.StdOut)
    }
    Test-Case H12 {
        # 選派入口不寫檔：執行前後健康狀態檔的位元組與目錄內容完全相同（已到期的項目不被清除）。
        $e = New-HealthEnvironment 'h12'
        Write-HealthEntries $e @((New-HealthEntry $e 'acct-a' 'usage-limit' -ExpiresUtc '2026-12-03T00:00:00Z'), (New-HealthEntry $e 'acct-b' 'usage-limit'))
        $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($e.Health))
        $listing = Get-DirectoryListing $e.Root
        $null = Invoke-HealthSelect $e
        $before -ceq [Convert]::ToBase64String([IO.File]::ReadAllBytes($e.Health)) -and $listing -ceq (Get-DirectoryListing $e.Root)
    }
    Test-Case H13 {
        # 未指定 -MachineConfigPath 時以純檔案讀取解出主 checkout：獨立 repo 與連結 worktree 都指向主 checkout 的 .local\machine.json，
        # 解不出時（沒有 .git）labels.health.source 為 none、state 為 unresolved。測試使用隔離複本，不讀真實 repo 的狀態檔。
        function New-SelectorCopy {
            param([string]$Directory)

            $null = New-Item -ItemType Directory -Path (Join-Path $Directory 'scripts\lib') -Force
            Copy-Item -LiteralPath $scriptPath -Destination (Join-Path $Directory 'scripts\Select-DispatchExecutor.ps1')
            Copy-Item -LiteralPath $libraryPath -Destination (Join-Path $Directory 'scripts\lib\executor-registry.ps1')
            Copy-Item -LiteralPath $healthLibraryPath -Destination (Join-Path $Directory 'scripts\lib\codex-account-health.ps1')
            Copy-Item -LiteralPath $agyHealthLibraryPath -Destination (Join-Path $Directory 'scripts\lib\agy-health.ps1')
            Copy-Item -LiteralPath $asciiJsonLibraryPath -Destination (Join-Path $Directory 'scripts\lib\ascii-json.ps1')
            return (Join-Path $Directory 'scripts\Select-DispatchExecutor.ps1')
        }
        $main = Join-Path $tempRoot 'default-main'
        $null = New-Item -ItemType Directory -Path (Join-Path $main '.git\worktrees\wt1') -Force
        [IO.File]::WriteAllText((Join-Path $main '.git\worktrees\wt1\commondir'), "..\..`n", $utf8NoBom)
        $null = New-Item -ItemType Directory -Path (Join-Path $main '.local') -Force
        $mainScript = New-SelectorCopy $main
        $linked = Join-Path $tempRoot 'default-linked'
        $linkedScript = New-SelectorCopy $linked
        [IO.File]::WriteAllText((Join-Path $linked '.git'), ('gitdir: ' + (Join-Path $main '.git\worktrees\wt1') + "`n"), $utf8NoBom)
        $bare = Join-Path $tempRoot 'default-bare'
        $bareScript = New-SelectorCopy $bare
        $e = New-HealthEnvironment 'default-env'
        Copy-Item -LiteralPath $e.Machine -Destination (Join-Path $main '.local\machine.json')
        $saved = $script:scriptPath
        try {
            $arguments = @('-Type', 'review', '-Tags', 'external-review', '-NowUtc', $healthNow)
            $script:scriptPath = $mainScript
            $inMain = Invoke-Selector -Arguments $arguments -Registry $registryPath -NoDefaultMachine
            $script:scriptPath = $linkedScript
            $inLinked = Invoke-Selector -Arguments $arguments -Registry $registryPath -NoDefaultMachine
            $script:scriptPath = $bareScript
            $inBare = Invoke-Selector -Arguments $arguments -Registry $registryPath -NoDefaultMachine
        }
        finally { $script:scriptPath = $saved }
        $expected = Join-Path $main '.local\codex-account-health.json'
        $inMain.ExitCode -eq 0 -and $inMain.Json.labels.health.source -ceq 'resolved' -and $inMain.Json.labels.health.path -ceq $expected -and $inMain.Json.labels.health.state -ceq 'absent' -and
        $inLinked.ExitCode -eq 0 -and $inLinked.Json.labels.health.source -ceq 'resolved' -and $inLinked.Json.labels.health.path -ceq $expected -and
        $inBare.ExitCode -eq 0 -and $inBare.Json.labels.health.source -ceq 'none' -and $inBare.Json.labels.health.state -ceq 'unresolved'
    }
    Test-Case H14 {
        # -MachineConfigPath 為裸檔名（工作目錄即 machine.json 所在目錄）：解析成完整路徑後讀同目錄狀態檔，正常選派；指向磁碟機根目錄（沒有父目錄）時降級為 machine-unreadable，不中止。
        $e = New-HealthEnvironment 'h14'
        Write-HealthEntries $e @((New-HealthEntry $e 'acct-a' 'usage-limit'), (New-HealthEntry $e 'acct-b' 'usage-limit'))
        $bare = Invoke-Selector -Arguments (@('-Type', 'review', '-Tags', 'external-review', '-MachineConfigPath', 'machine.json', '-NowUtc', $healthNow)) -WorkingDirectory $e.Root
        $dotted = Invoke-Selector -Arguments (@('-Type', 'review', '-Tags', 'external-review', '-MachineConfigPath', '.\machine.json', '-NowUtc', $healthNow)) -WorkingDirectory $e.Root
        $driveRoot = Invoke-Selector -Arguments (@('-Type', 'review', '-Tags', 'external-review', '-MachineConfigPath', [IO.Path]::GetPathRoot($e.Root), '-NowUtc', $healthNow))
        $bare.ExitCode -eq 21 -and $bare.Json.status -ceq 'omitted' -and @($bare.Json.skipped).Count -eq 1 -and $bare.Json.skipped[0].reason -ceq 'account-health' -and
        $bare.Json.labels.health.state -ceq 'ok' -and $bare.Json.labels.health.source -ceq 'param' -and ([IO.Path]::GetFullPath($bare.Json.labels.health.path) -ieq [IO.Path]::GetFullPath($e.Health)) -and
        $dotted.ExitCode -eq 21 -and $dotted.Json.status -ceq 'omitted' -and $dotted.Json.labels.health.state -ceq 'ok' -and @($dotted.Json.skipped).Count -eq 1 -and
        $driveRoot.ExitCode -eq 0 -and $driveRoot.Json.labels.health.state -ceq 'machine-unreadable' -and $driveRoot.Json.executor.id -ceq 'codex-review' -and
        $null -eq $driveRoot.Json.labels.health.path -and $driveRoot.StdOut -match '"health":\s*\{[^}]*"path":\s*null'
    }
    Test-Case H15 {
        # 健康記錄只影響 Codex 執行者：同一組參數下，Claude 執行者（survey）的選中者、候選清單與略過清單在有記錄與無記錄時完全相同。
        $withRecords = New-HealthEnvironment 'h15a'
        Write-HealthEntries $withRecords @((New-HealthEntry $withRecords 'acct-a' 'usage-limit'), (New-HealthEntry $withRecords 'acct-b' 'usage-limit'), (New-HealthEntry $withRecords 'acct-a' 'model-not-supported'))
        $noRecords = New-HealthEnvironment 'h15b'
        $a = Invoke-HealthSelect $withRecords -TypeArguments '-Type survey'
        $b = Invoke-HealthSelect $noRecords -TypeArguments '-Type survey'
        $a.ExitCode -eq 0 -and $b.ExitCode -eq 0 -and $a.Json.executor.platform -ceq 'claude' -and $a.Json.executor.id -ceq $b.Json.executor.id -and
        ((ConvertTo-Json -InputObject @($a.Json.candidates) -Depth 6) -ceq (ConvertTo-Json -InputObject @($b.Json.candidates) -Depth 6)) -and
        @($a.Json.skipped).Count -eq 0 -and @($b.Json.skipped).Count -eq 0 -and $a.Json.labels.health.state -ceq 'ok' -and $b.Json.labels.health.state -ceq 'absent'
    }
    Test-Case H16 {
        # labels.health.nowUtc 為注入的 -NowUtc（毫秒精度 UTC 文字）；未注入時為系統時鐘附近的時間。
        $e = New-HealthEnvironment 'h16'
        $injected = Invoke-HealthSelect $e
        $clockBefore = [DateTimeOffset]::UtcNow
        $clock = Invoke-Selector -Arguments ((Split-Args '-Type review -Tags external-review') + @('-MachineConfigPath', $e.Machine))
        $clockAfter = [DateTimeOffset]::UtcNow
        # ConvertFrom-Json 會把時間字串轉成 DateTime，注入值以原始 stdout 文字比對。
        $clockNow = [DateTimeOffset]$clock.Json.labels.health.nowUtc
        $injected.ExitCode -eq 0 -and $injected.StdOut -match '"nowUtc":\s*"2026-12-04T00:00:00\.000Z"' -and $clock.ExitCode -eq 0 -and $clockNow -ge $clockBefore.AddSeconds(-2) -and $clockNow -le $clockAfter.AddSeconds(2)
    }
    Test-Case H17 {
        # 狀態檔 schema 錯誤、缺必填欄位、項目不是物件時：與沒有狀態檔相同的選派結果（選中者、候選清單、略過清單），labels.health.state 為 invalid。
        $baseline = New-HealthEnvironment 'h17base'
        $expected = Invoke-HealthSelect $baseline
        $wrongSchema = New-HealthEnvironment 'h17a' -RawHealthText '{"schema":"ai-agents.codex-account-health.v9","entries":[]}'
        $missingField = New-HealthEnvironment 'h17b'
        $partial = New-HealthEntry $missingField 'acct-a' 'usage-limit'
        $partial.Remove('profile')
        Write-HealthEntries $missingField @($partial, (New-HealthEntry $missingField 'acct-b' 'usage-limit'))
        $notObject = New-HealthEnvironment 'h17c' -RawHealthText '{"schema":"ai-agents.codex-account-health.v1","entries":["x"]}'
        $noEntries = New-HealthEnvironment 'h17d' -RawHealthText '{"schema":"ai-agents.codex-account-health.v1"}'
        $ok = $expected.ExitCode -eq 0 -and $expected.Json.labels.health.state -ceq 'absent'
        foreach ($case in @($wrongSchema, $missingField, $notObject, $noEntries)) {
            $r = Invoke-HealthSelect $case
            $ok = $ok -and $r.ExitCode -eq 0 -and $r.Json.labels.health.state -ceq 'invalid' -and $r.Json.executor.id -ceq $expected.Json.executor.id -and @($r.Json.skipped).Count -eq 0 -and
            ((ConvertTo-Json -InputObject @($r.Json.candidates) -Depth 6) -ceq (ConvertTo-Json -InputObject @($expected.Json.candidates) -Depth 6))
        }
        $ok
    }
    # antigravity 執行者節點（T013）：假登錄表加入第三平台節點後的驗證與輸出
    function New-AgyFixtureNode {
        param([string]$Id = 'agy-one', [int]$Order = 55, [hashtable]$Override = @{})

        $node = [ordered]@{ id = $Id; display = 'Agy'; platform = 'antigravity'; model = 'gemini-fixture'; effort = 'high'; family = 'gemini'; entry = 'scripts/Invoke-AgyRun.ps1'; accepts = @('look'); tags = @('net'); when = [pscustomobject]@{}; order = $Order }
        foreach ($key in $Override.Keys) {
            if ($null -eq $Override[$key]) { $node.Remove($key) } else { $node[$key] = $Override[$key] }
        }
        return [pscustomobject]$node
    }
    function New-AgyRegistry {
        param([string]$Name, [hashtable]$Override = @{}, [scriptblock]$Mutate)

        # New-FixtureRegistry 也有名為 $Mutate 的參數；內層區塊以動態範圍解析變數名稱，改用不同名稱的區域變數避免取到自己而無限遞迴。
        $extraMutate = $Mutate
        $nodeOverride = $Override
        return (New-FixtureRegistry $Name {
                param($r)
                $r.executors = @($r.executors) + @(New-AgyFixtureNode -Override $nodeOverride)
                if ($null -ne $extraMutate) { & $extraMutate $r }
            })
    }
    Test-Case A01 {
        $path = New-AgyRegistry 'a01'
        $r = Invoke-Fixture '-Describe' $path
        $row = @($r.Json.executors | Where-Object { $_.id -ceq 'agy-one' })[0]
        $r.ExitCode -eq 0 -and $row.platform -ceq 'antigravity' -and $row.model -ceq 'gemini-fixture' -and $row.effort -ceq 'high' -and $row.entry -ceq 'scripts/Invoke-AgyRun.ps1' -and
        $null -eq $row.PSObject.Properties['profile'] -and $null -eq $row.PSObject.Properties['profileSettings'] -and $null -eq $row.PSObject.Properties['selfRepair'] -and
        (@($r.Json.agyEfforts) -join ',') -ceq 'low,medium,high,xhigh'
    }
    Test-Case A02 { Assert-Rejected '-Type look' 'SelectorRegistryInvalid' 3 (New-AgyRegistry 'a02' @{ model = 'claude-x' }) }
    Test-Case A03 { Assert-Rejected '-Type look' 'SelectorRegistryInvalid' 3 (New-AgyRegistry 'a03' @{ family = 'codex' }) }
    Test-Case A04 { Assert-Rejected '-Type look' 'SelectorRegistryInvalid' 3 (New-AgyRegistry 'a04' @{ effort = 'ultra' }) }
    Test-Case A05 { Assert-Rejected '-Type look' 'SelectorRegistryInvalid' 3 (New-AgyRegistry 'a05' @{ effort = $null }) }
    Test-Case A06 {
        $all = @('gemini-x-low', 'gemini-x-medium', 'gemini-x-high', 'gemini-x-xhigh', 'gemini-x-max')
        $bad = @($all | Where-Object { (Invoke-Fixture '-Type look' (New-AgyRegistry ('a06-' + $_) @{ model = $_ })).ExitCode -ne 3 })
        $bad.Count -eq 0
    }
    Test-Case A07 {
        # 其他平台的節點不得有 effort
        $claude = New-FixtureRegistry 'a07a' { param($r) $r.executors[0] | Add-Member -NotePropertyName effort -NotePropertyValue 'high' }
        $codex = New-FixtureRegistry 'a07b' { param($r) $r.executors[1] | Add-Member -NotePropertyName effort -NotePropertyValue 'high' }
        (Invoke-Fixture '-Type look' $claude).ExitCode -eq 3 -and (Invoke-Fixture '-Type look' $codex).ExitCode -eq 3
    }
    Test-Case A08 {
        $selfRepair = New-AgyRegistry 'a08a' @{ selfRepair = $false }
        $profile = New-AgyRegistry 'a08b' @{ profile = 'implement' }
        $settings = New-AgyRegistry 'a08c' @{ profileSettings = [pscustomobject]@{ model = 'x' } }
        (Invoke-Fixture '-Type look' $selfRepair).ExitCode -eq 3 -and (Invoke-Fixture '-Type look' $profile).ExitCode -eq 3 -and (Invoke-Fixture '-Type look' $settings).ExitCode -eq 3
    }
    Test-Case A09 {
        # onlyForTags 不是 tags 的子集、不是陣列或重複時拒絕
        $notSubset = New-AgyRegistry 'a09a' @{ onlyForTags = @('gui') }
        $notArray = New-AgyRegistry 'a09b' @{ onlyForTags = 'net' }
        $duplicate = New-AgyRegistry 'a09c' @{ onlyForTags = @('net', 'net') }
        (Invoke-Fixture '-Type look' $notSubset).ExitCode -eq 3 -and (Invoke-Fixture '-Type look' $notArray).ExitCode -eq 3 -and (Invoke-Fixture '-Type look' $duplicate).ExitCode -eq 3
    }
    Test-Case A10 {
        # 沒有 agyEfforts 時，含 antigravity 執行者的登錄表被拒絕；沒有 antigravity 執行者時不要求 agyEfforts
        $without = New-AgyRegistry 'a10a' -Mutate { param($r) $r.PSObject.Properties.Remove('agyEfforts') }
        $withoutNoAgy = New-FixtureRegistry 'a10b' { param($r) $r.PSObject.Properties.Remove('agyEfforts') }
        (Invoke-Fixture '-Type look' $without).ExitCode -eq 3 -and (Invoke-Fixture '-Type look' $withoutNoAgy).ExitCode -eq 0
    }
    Test-Case A11 {
        # entry 必須是 scripts 下的 .ps1
        $bad = New-AgyRegistry 'a11a' @{ entry = '../x.ps1' }
        $missing = New-AgyRegistry 'a11b' @{ entry = $null }
        (Invoke-Fixture '-Type look' $bad).ExitCode -eq 3 -and (Invoke-Fixture '-Type look' $missing).ExitCode -eq 3
    }
    Test-Case A12 {
        # 選出的 antigravity 執行者輸出 model、effort、entry，沒有 profile
        $path = New-AgyRegistry 'a12' @{ order = 5 }
        $r = Invoke-Fixture '-Type look -Offline charlie,delta' $path
        $e = $r.Json.executor
        $r.ExitCode -eq 0 -and $e.id -ceq 'agy-one' -and $e.model -ceq 'gemini-fixture' -and $e.effort -ceq 'high' -and $e.entry -ceq 'scripts/Invoke-AgyRun.ps1' -and
        $null -eq $e.PSObject.Properties['profile'] -and $null -eq $e.PSObject.Properties['selfRepair'] -and $e.platform -ceq 'antigravity'
    }
    Test-Case A13 {
        # onlyForTags：任務有效標籤未涵蓋時以 tag-required 排除，涵蓋時成為候選
        $path = New-AgyRegistry 'a13' @{ accepts = @('probe'); onlyForTags = @('net'); order = 5 }
        $without = Invoke-Fixture '-Type probe' $path
        $with = Invoke-Fixture '-Type probe -Tags net' $path
        $reason = @($without.Json.considered | Where-Object { $_.id -ceq 'agy-one' })[0].reason
        $reason -ceq 'tag-required:net' -and @($without.Json.candidates) -cnotcontains 'agy-one' -and @($with.Json.candidates) -ccontains 'agy-one'
    }
    Test-Case A14 {
        # onlyForTags 未宣告的 antigravity 節點不受該條件影響；-Describe 只在有值時輸出 onlyForTags
        $plain = Invoke-Fixture '-Describe' (New-AgyRegistry 'a14a')
        $tagged = Invoke-Fixture '-Describe' (New-AgyRegistry 'a14b' @{ onlyForTags = @('net') })
        $plainRow = @($plain.Json.executors | Where-Object { $_.id -ceq 'agy-one' })[0]
        $taggedRow = @($tagged.Json.executors | Where-Object { $_.id -ceq 'agy-one' })[0]
        $null -eq $plainRow.PSObject.Properties['onlyForTags'] -and (@($taggedRow.onlyForTags) -join ',') -ceq 'net'
    }
    Test-Case A15 {
        # antigravity 節點頂層的 mcpServers 通過與 Codex 共用的驗證，-Describe 不輸出 mcpServers
        $server = [ordered]@{ command = 'npx'; args = @('-y', '@playwright/mcp'); envVars = @('PLAYWRIGHT_MCP_OUTPUT_DIR'); enabledTools = @('browser_navigate', 'browser_snapshot') }
        $path = New-AgyRegistry 'a15' @{ mcpServers = [ordered]@{ playwright = $server } }
        $r = Invoke-Fixture '-Describe' $path
        $row = @($r.Json.executors | Where-Object { $_.id -ceq 'agy-one' })[0]
        $r.ExitCode -eq 0 -and $row.platform -ceq 'antigravity' -and $null -eq $row.PSObject.Properties['mcpServers']
    }
    Test-Case A16 {
        # antigravity 的 mcpServers 驗證與 Codex 相同：enabledTools 空、名稱不合法、未知欄位、command 含不合法字元、省略 command 卻有 args 都拒絕
        $cases = @{
            'a16a' = @{ mcpServers = [ordered]@{ pw = [ordered]@{ command = 'cmd'; enabledTools = @() } } }
            'a16b' = @{ mcpServers = [ordered]@{ 'Bad Name' = [ordered]@{ command = 'cmd'; enabledTools = @('t') } } }
            'a16c' = @{ mcpServers = [ordered]@{ pw = [ordered]@{ command = 'cmd'; enabledTools = @('t'); url = 'x' } } }
            'a16d' = @{ mcpServers = [ordered]@{ pw = [ordered]@{ command = 'a b;c'; enabledTools = @('t') } } }
            'a16e' = @{ mcpServers = [ordered]@{ pw = [ordered]@{ args = @('x'); enabledTools = @('t') } } }
        }
        $bad = @($cases.Keys | Where-Object { (Invoke-Fixture '-Type look' (New-AgyRegistry $_ $cases[$_])).ExitCode -ne 3 })
        $bad.Count -eq 0
    }
    Test-Case A17 {
        # 只有 antigravity 節點可有頂層 mcpServers，Claude 與 Codex 節點有則拒絕
        $server = [ordered]@{ command = 'cmd'; enabledTools = @('t') }
        $claude = New-FixtureRegistry 'a17a' { param($r) $r.executors[0] | Add-Member -NotePropertyName mcpServers -NotePropertyValue ([pscustomobject]@{ pw = [pscustomobject]$server }) }
        $codex = New-FixtureRegistry 'a17b' { param($r) $r.executors[1] | Add-Member -NotePropertyName mcpServers -NotePropertyValue ([pscustomobject]@{ pw = [pscustomobject]$server }) }
        (Invoke-Fixture '-Type look' $claude).ExitCode -eq 3 -and (Invoke-Fixture '-Type look' $codex).ExitCode -eq 3
    }
    # AG 系列：出貨登錄表（含 antigravity 執行者）的選派行為（T043、T046）
    function Invoke-ShippedSelect {
        param([string]$ArgumentText, [string[]]$Extra = @())

        return (Invoke-Selector -Arguments ((Split-Args $ArgumentText) + $Extra) -Registry $registryPath)
    }
    function New-AgyHealthEnvironment {
        param([string]$Name, [object[]]$Entry = @(), [string]$RawText)

        $root = Join-Path $tempRoot ('agyhealth-' + $Name)
        $null = New-Item -ItemType Directory -Path $root -Force
        $machine = Join-Path $root 'machine.json'
        [IO.File]::WriteAllText($machine, '{"schema":"ai-agents.machine.v1","codex_accounts":[]}', $utf8NoBom)
        $healthFile = Join-Path $root 'agy-health.json'
        if ($PSBoundParameters.ContainsKey('RawText')) { [IO.File]::WriteAllText($healthFile, $RawText, $utf8NoBom) }
        elseif ($Entry.Count -gt 0) { [IO.File]::WriteAllText($healthFile, ([ordered]@{ schema = 'ai-agents.agy-health.v1'; entries = @($Entry) } | ConvertTo-Json -Depth 6), $utf8NoBom) }
        return [pscustomobject]@{ Machine = $machine; Health = $healthFile }
    }
    function New-AgyHealthEntry {
        param([string]$Reason, [string]$ExecutorId = 'agy-review', [string]$Model = 'gemini-4-neon', [string]$ExpiresUtc = '2026-12-04T01:00:00Z')

        return [ordered]@{ executor_id = $ExecutorId; model = $Model; reason_code = $Reason; recorded_at_utc = '2026-12-03T23:00:00Z'; expires_at_utc = $ExpiresUtc; evidence = [ordered]@{ test = 'fixture' } }
    }
    $agyNow = @('-NowUtc', '2026-12-04T00:00:00Z')
    Test-Case AG01 {
        # 外部審查先選 Codex（codex-review 排序 28 先於 agy-review 30），Codex 離線時備援為 agy-review；factcheck 先選 antigravity；不帶 external-review 的 review 由 Claude 審查者承接
        $review = Invoke-ShippedSelect '-Type review -Tags external-review'
        $agyReview = Invoke-ShippedSelect '-Type review -Tags external-review -Offline codex-review'
        $factcheck = Invoke-ShippedSelect '-Type factcheck'
        $review.ExitCode -eq 0 -and $review.Json.executor.id -ceq 'codex-review' -and $review.Json.executor.platform -ceq 'codex' -and $review.Json.executor.entry -ceq 'scripts/Invoke-CodexRun.ps1' -and
        $agyReview.ExitCode -eq 0 -and $agyReview.Json.executor.id -ceq 'agy-review' -and $agyReview.Json.executor.platform -ceq 'antigravity' -and $agyReview.Json.executor.model -ceq 'gemini-4-neon' -and $agyReview.Json.executor.effort -ceq 'high' -and
        $null -eq $agyReview.Json.executor.PSObject.Properties['profile'] -and $agyReview.Json.executor.entry -ceq 'scripts/Invoke-AgyRun.ps1' -and
        $factcheck.Json.executor.id -ceq 'agy-factcheck'
    }
    Test-Case AG02 {
        # agy 不受理的類型維持原執行者：edit 與 design 沿用 Claude；test 由 agy-test 受理（排序 18 在 codex-test 之前），離線改選 codex-test，再離線改選 sonnet
        $test = Invoke-ShippedSelect '-Type test'
        $offline = Invoke-ShippedSelect '-Type test -Offline agy-test'
        $claude = Invoke-ShippedSelect '-Type test -Tags browse -Offline agy-test,codex-test'
        $edit = Invoke-ShippedSelect '-Type edit -E true -T false'
        $design = Invoke-ShippedSelect '-Type design'
        $test.Json.executor.id -ceq 'agy-test' -and $test.Json.executor.entry -ceq 'scripts/Invoke-AgyRun.ps1' -and (@($test.Json.candidates) -join ',') -ceq 'agy-test,codex-test,sonnet' -and
        $offline.Json.executor.id -ceq 'codex-test' -and $claude.Json.executor.id -ceq 'sonnet' -and
        $edit.Json.executor.id -ceq 'haiku' -and $design.Json.executor.id -ceq 'opus'
    }
    Test-Case AG03 {
        # 外部審查的候選只有兩位外部審查者（codex-review 先於 agy-review），Claude 審查者因缺少 external-review 標籤排除；實作者家族不參與排序
        $r = Invoke-ShippedSelect '-Type review -Tags external-review'
        $reasons = @{}
        foreach ($row in $r.Json.considered) { $reasons[$row.id] = $row.reason }
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'codex-review' -and @($r.Json.unmetPreferences).Count -eq 0 -and (@($r.Json.candidates) -join ',') -ceq 'codex-review,agy-review' -and
        $reasons['sonnet'] -ceq 'tag-missing:external-review' -and $reasons['opus'] -ceq 'tag-missing:external-review'
    }
    Test-Case AG04 {
        # 外部審查的 Codex 離線時改派 antigravity 備援，兩者都離線時略過（omitted，不改由 Claude 補審）；factcheck 的 antigravity 離線時改派同類 Codex
        $agy = Invoke-ShippedSelect '-Type review -Tags external-review -Offline codex-review'
        $none = Invoke-ShippedSelect '-Type review -Tags external-review -Offline agy-review,codex-review'
        $factcheck = Invoke-ShippedSelect '-Type factcheck -Offline agy-factcheck'
        $agy.Json.executor.id -ceq 'agy-review' -and $none.ExitCode -eq 21 -and $none.Json.status -ceq 'omitted' -and $null -eq $none.Json.executor -and
        $factcheck.Json.executor.id -ceq 'codex-factcheck'
    }
    Test-Case AG05 {
        # 未完成次數達上限的外部審查者略過，改選下一位（Codex 先，達上限後改選 agy-review）
        $r = Invoke-ShippedSelect ('-Type review -Tags external-review -Incomplete codex-review:' + $shippedRegistryRaw.maxIncomplete)
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'agy-review' -and @($r.Json.skipped | Where-Object { $_.id -ceq 'codex-review' -and $_.reason -ceq 'incomplete-limit' }).Count -eq 1
    }
    Test-Case AG06 {
        # -Describe 列出五位 antigravity 執行者，輸出 model 與 effort，沒有 profile、selfRepair 與 profileSettings，並附 agyEfforts
        $r = Invoke-ShippedSelect '-Describe'
        $rows = @($r.Json.executors | Where-Object { $_.platform -ceq 'antigravity' })
        $ids = ($rows | ForEach-Object { $_.id }) -join ','
        $r.ExitCode -eq 0 -and $rows.Count -eq 5 -and $ids -ceq 'agy-test,agy-review,agy-factcheck,agy-generate,agy-design' -and
        @($rows | Where-Object { $null -ne $_.PSObject.Properties['profile'] -or $null -ne $_.PSObject.Properties['selfRepair'] -or $null -ne $_.PSObject.Properties['profileSettings'] }).Count -eq 0 -and
        @($rows | Where-Object { [string]::IsNullOrWhiteSpace([string]$_.model) -or [string]::IsNullOrWhiteSpace([string]$_.effort) }).Count -eq 0 -and (@($r.Json.agyEfforts) -join ',') -ceq 'low,medium,high,xhigh'
    }
    Test-Case AG07 {
        # 健康記錄檔不存在時 labels.agyHealth.state 為 absent，仍可選 antigravity（Codex 優先，離線後備援為 agy-review）
        $env1 = New-AgyHealthEnvironment 'absent'
        $r = Invoke-ShippedSelect '-Type review -Tags external-review -Offline codex-review' (@('-MachineConfigPath', $env1.Machine) + $agyNow)
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'agy-review' -and $r.Json.labels.agyHealth.state -ceq 'absent' -and $r.Json.labels.agyHealth.path -ceq $env1.Health -and (@($r.Json.skipped | ForEach-Object { $_.id }) -join ',') -ceq 'codex-review'
    }
    Test-Case AG08 {
        # usage-limit 有效時全部 antigravity 執行者都略過，原因為 agy-health：外部審查（Codex 離線時備援為 agy-review）沒有可用者而 omitted，factcheck 改選 Codex；到期後恢復；預設選派時 codex-review 先被選中，排在後面的 agy-review 不再判定，因此不出現在 skipped（健康記錄在選派前已讀入）
        $env1 = New-AgyHealthEnvironment 'usage' -Entry @(New-AgyHealthEntry 'usage-limit' -ExpiresUtc '2026-12-04T01:00:00Z')
        $blocked = Invoke-ShippedSelect '-Type review -Tags external-review -Offline codex-review' (@('-MachineConfigPath', $env1.Machine) + $agyNow)
        $default = Invoke-ShippedSelect '-Type review -Tags external-review' (@('-MachineConfigPath', $env1.Machine) + $agyNow)
        $factcheck = Invoke-ShippedSelect '-Type factcheck' (@('-MachineConfigPath', $env1.Machine) + $agyNow)
        $expired = Invoke-ShippedSelect '-Type review -Tags external-review -Offline codex-review' (@('-MachineConfigPath', $env1.Machine, '-NowUtc', '2026-12-04T01:00:00Z'))
        $row = @($blocked.Json.skipped | Where-Object { $_.id -ceq 'agy-review' })[0]
        $fcRow = @($factcheck.Json.skipped | Where-Object { $_.id -ceq 'agy-factcheck' })[0]
        $blocked.ExitCode -eq 21 -and $blocked.Json.status -ceq 'omitted' -and $blocked.Json.labels.agyHealth.state -ceq 'ok' -and $row.reason -ceq 'agy-health' -and (@($row.kinds) -join ',') -ceq 'usage-limit' -and
        $default.Json.executor.id -ceq 'codex-review' -and @($default.Json.skipped).Count -eq 0 -and
        $factcheck.Json.executor.id -ceq 'codex-factcheck' -and @($factcheck.Json.skipped | Where-Object { $_.id -ceq 'agy-factcheck' }).Count -eq 1 -and
        $fcRow.reason -ceq 'agy-health' -and (@($fcRow.kinds) -join ',') -ceq 'usage-limit' -and $factcheck.Json.dispatchLine -match 'Antigravity 額度用完' -and
        $blocked.Json.dispatchLine -match 'Antigravity 額度用完' -and $expired.Json.executor.id -ceq 'agy-review' -and (@($expired.Json.skipped | ForEach-Object { $_.id }) -join ',') -ceq 'codex-review'
    }
    Test-Case AG09 {
        # model-not-supported 只擋 model 相同的執行者（Codex 離線時外部審查的備援為 agy-review，據此觀察 agy-review 是否被擋）
        $same = New-AgyHealthEnvironment 'unsupported-same' -Entry @(New-AgyHealthEntry 'model-not-supported' -Model 'gemini-4-neon')
        $other = New-AgyHealthEnvironment 'unsupported-other' -Entry @(New-AgyHealthEntry 'model-not-supported' -Model 'gemini-other')
        $blocked = Invoke-ShippedSelect '-Type review -Tags external-review -Offline codex-review' (@('-MachineConfigPath', $same.Machine) + $agyNow)
        $free = Invoke-ShippedSelect '-Type review -Tags external-review -Offline codex-review' (@('-MachineConfigPath', $other.Machine) + $agyNow)
        $fcBlocked = Invoke-ShippedSelect '-Type factcheck' (@('-MachineConfigPath', $same.Machine) + $agyNow)
        $row = @($blocked.Json.skipped | Where-Object { $_.id -ceq 'agy-review' })[0]
        $fcRow = @($fcBlocked.Json.skipped | Where-Object { $_.id -ceq 'agy-factcheck' })[0]
        $blocked.ExitCode -eq 21 -and $blocked.Json.status -ceq 'omitted' -and (@($row.kinds) -join ',') -ceq 'model-not-supported' -and $blocked.Json.dispatchLine -match 'Antigravity 不支援該 model' -and
        $fcBlocked.Json.executor.id -ceq 'codex-factcheck' -and $fcRow.reason -ceq 'agy-health' -and (@($fcRow.kinds) -join ',') -ceq 'model-not-supported' -and
        $free.Json.executor.id -ceq 'agy-review' -and (@($free.Json.skipped | ForEach-Object { $_.id }) -join ',') -ceq 'codex-review'
    }
    Test-Case AG10 {
        # 健康記錄檔毀損時 state 為 invalid，不擋任何 antigravity 執行者（Codex 離線後備援仍選 agy-review）
        $bad = New-AgyHealthEnvironment 'invalid' -RawText '{ not json'
        $wrongSchema = New-AgyHealthEnvironment 'wrong-schema' -RawText '{"schema":"other","entries":[]}'
        $a = Invoke-ShippedSelect '-Type review -Tags external-review -Offline codex-review' (@('-MachineConfigPath', $bad.Machine) + $agyNow)
        $b = Invoke-ShippedSelect '-Type review -Tags external-review -Offline codex-review' (@('-MachineConfigPath', $wrongSchema.Machine) + $agyNow)
        $a.ExitCode -eq 0 -and $a.Json.executor.id -ceq 'agy-review' -and $a.Json.labels.agyHealth.state -ceq 'invalid' -and $b.Json.labels.agyHealth.state -ceq 'invalid' -and $b.Json.executor.id -ceq 'agy-review'
    }
    Test-Case AG11 {
        # 健康記錄只影響 antigravity：Codex 執行者不因 agy 記錄略過（略過的只有 agy-test），選派入口不寫入或建立 agy-health.json
        $env1 = New-AgyHealthEnvironment 'readonly' -Entry @(New-AgyHealthEntry 'usage-limit')
        $before = [IO.File]::ReadAllText($env1.Health)
        $r = Invoke-ShippedSelect '-Type test' (@('-MachineConfigPath', $env1.Machine) + $agyNow)
        $absent = New-AgyHealthEnvironment 'readonly-absent'
        $null = Invoke-ShippedSelect '-Type review -Tags external-review -Offline codex-review' (@('-MachineConfigPath', $absent.Machine) + $agyNow)
        $r.Json.executor.id -ceq 'codex-test' -and (@($r.Json.skipped | ForEach-Object { $_.id }) -join ',') -ceq 'agy-test' -and [IO.File]::ReadAllText($env1.Health) -ceq $before -and -not (Test-Path -LiteralPath $absent.Health)
    }
    Test-Case AG12 {
        # UIUX 分流：帶 uiux 標籤的 design 選中 agy-design，離線改選 opus（design 的 Claude 順序為 Opus 先）；未帶標籤的 design 候選清單不含 agy-design，原因為 tag-required:uiux
        $tagged = Invoke-ShippedSelect '-Type design -Tags uiux'
        $offline = Invoke-ShippedSelect '-Type design -Tags uiux -Offline agy-design'
        $plain = Invoke-ShippedSelect '-Type design'
        $plainRow = @($plain.Json.considered | Where-Object { $_.id -ceq 'agy-design' })[0]
        $tagged.Json.executor.id -ceq 'agy-design' -and $tagged.Json.executor.entry -ceq 'scripts/Invoke-AgyRun.ps1' -and (@($tagged.Json.candidates) -join ',') -ceq 'agy-design,opus,sonnet' -and
        $offline.Json.executor.id -ceq 'opus' -and
        $plain.Json.executor.id -ceq 'opus' -and (@($plain.Json.candidates) -join ',') -ceq 'opus,sonnet' -and $plainRow.reason -ceq 'tag-required:uiux'
    }
    Test-Case AG13 {
        # agy-design 的其他類型與其他標籤：不受理 review，帶 uiux 的 test 與 edit 不選 agy-design；Claude 執行者帶 uiux 標籤（opus 與 sonnet 受理 design 時皆可滿足）
        $edit = Invoke-ShippedSelect '-Type edit -Tags uiux -E true -T false'
        $review = Invoke-ShippedSelect '-Type review -Tags uiux'
        $rawDesign = @($shippedRegistryRaw.executors | Where-Object { $_.id -ceq 'agy-design' })[0]
        $claudeTags = @($shippedRegistryRaw.executors | Where-Object { $_.platform -ceq 'claude' -and $_.id -cne 'haiku' } | ForEach-Object { @($_.tags) -contains 'uiux' })
        $edit.ExitCode -eq 0 -and $edit.Json.executor.id -cne 'agy-design' -and $review.Json.executor.id -cne 'agy-design' -and
        $rawDesign.order -eq 45 -and (@($rawDesign.onlyForTags) -join ',') -ceq 'uiux' -and (@($claudeTags | Where-Object { -not $_ }).Count -eq 0)
    }
    Test-Case AG14 {
        # 影像產生：agy-generate（image-gen）排在 codex-factcheck 之前，離線改選 codex-factcheck，兩者都離線為 stopped；agy-test 不受理 generate
        $selected = Invoke-ShippedSelect '-Type generate'
        $offline = Invoke-ShippedSelect '-Type generate -Offline agy-generate'
        $both = Invoke-ShippedSelect '-Type generate -Offline agy-generate,codex-factcheck'
        $describe = Invoke-ShippedSelect '-Describe'
        $ids = @($describe.Json.executors | ForEach-Object { $_.id })
        $selected.Json.executor.id -ceq 'agy-generate' -and (@($selected.Json.candidates) -join ',') -ceq 'agy-generate,codex-factcheck' -and
        $selected.Json.executor.entry -ceq 'scripts/Invoke-AgyRun.ps1' -and $selected.Json.dispatchLine -ceq '[派工] 交給 Antigravity generate：產生影像' -and
        $offline.Json.executor.id -ceq 'codex-factcheck' -and $both.ExitCode -eq 22 -and $both.Json.status -ceq 'stopped' -and
        ($ids -ccontains 'agy-test') -and ($ids -ccontains 'agy-generate') -and ($ids -ccontains 'agy-design')
    }
    Test-Case AG15 {
        # agy-test 的登錄內容：排序 18、受理 test、標籤 web、browse、desktop-control，playwright 與 flaui-mcp 兩個 MCP 伺服器各自只開放需要的工具，flaui-mcp 的 command 不寫入登錄表
        $raw = @($shippedRegistryRaw.executors | Where-Object { $_.id -ceq 'agy-test' })[0]
        $codexRaw = @($shippedRegistryRaw.executors | Where-Object { $_.id -ceq 'codex-test' })[0]
        $servers = @($raw.mcpServers.PSObject.Properties.Name) -join ','
        $codexServers = @($codexRaw.profileSettings.mcpServers.PSObject.Properties.Name) -join ','
        $sameTools = $true
        foreach ($name in $raw.mcpServers.PSObject.Properties.Name) {
            if ((@($raw.mcpServers.$name.enabledTools) -join ',') -cne (@($codexRaw.profileSettings.mcpServers.$name.enabledTools) -join ',')) { $sameTools = $false }
        }
        $raw.order -eq 18 -and $raw.platform -ceq 'antigravity' -and (@($raw.accepts) -join ',') -ceq 'test' -and (@($raw.tags | Sort-Object) -join ',') -ceq 'browse,desktop-control,web' -and
        $servers -ceq $codexServers -and $sameTools -and $null -eq $raw.mcpServers.'flaui-mcp'.PSObject.Properties['command'] -and $null -eq $raw.PSObject.Properties['profileSettings']
    }
    Test-Case AG16 {
        # agy-test 的健康記錄與未完成次數：usage-limit 有效時略過並改選 codex-test；未完成次數達上限同樣略過；model-not-supported 只擋 model 相同者
        $usage = New-AgyHealthEnvironment 'ag16-usage' -Entry @(New-AgyHealthEntry 'usage-limit' -ExecutorId 'agy-test' -Model 'gemini-4-hydrogen')
        $model = New-AgyHealthEnvironment 'ag16-model' -Entry @(New-AgyHealthEntry 'model-not-supported' -ExecutorId 'agy-test' -Model 'gemini-other')
        $blocked = Invoke-ShippedSelect '-Type test' (@('-MachineConfigPath', $usage.Machine) + $agyNow)
        $free = Invoke-ShippedSelect '-Type test' (@('-MachineConfigPath', $model.Machine) + $agyNow)
        $incomplete = Invoke-ShippedSelect ('-Type test -Incomplete agy-test:' + $shippedRegistryRaw.maxIncomplete)
        $blocked.Json.executor.id -ceq 'codex-test' -and $free.Json.executor.id -ceq 'agy-test' -and $incomplete.Json.executor.id -ceq 'codex-test'
    }
    # RT 系列：審查分層（輕審、深審、外部審查）與其選派。出貨登錄表，未完成次數以 -Incomplete 傳入。
    Test-Case RT01 {
        # 輕審（預設）：sonnet，候選 sonnet,opus，沒有未滿足的優先條件，判定行不含家族說明；外部審查者因缺少 external-review 標籤排除。
        $r = Invoke-ShippedSelect '-Type review'
        $reasons = @{}
        foreach ($row in $r.Json.considered) { $reasons[$row.id] = $row.reason }
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'sonnet' -and (@($r.Json.candidates) -join ',') -ceq 'sonnet,opus' -and @($r.Json.unmetPreferences).Count -eq 0 -and
        $r.Json.dispatchLine -ceq '[派工] 交給 Sonnet subagent：審查' -and $reasons['agy-review'] -ceq 'tag-required:external-review' -and $reasons['codex-review'] -ceq 'tag-required:external-review'
    }
    Test-Case RT02 {
        # 輕審的 sonnet 未完成 1 次（review 上限為 1）或離線即由 opus 承接；兩者都用盡才需使用者決定，都離線為停止。
        $incomplete = Invoke-ShippedSelect '-Type review -Incomplete sonnet:1'
        $offline = Invoke-ShippedSelect '-Type review -Offline sonnet'
        $both = Invoke-ShippedSelect '-Type review -Incomplete sonnet:1,opus:3'
        $stopped = Invoke-ShippedSelect '-Type review -Offline sonnet,opus'
        $row = @($incomplete.Json.skipped | Where-Object { $_.id -ceq 'sonnet' })[0]
        $incomplete.ExitCode -eq 0 -and $incomplete.Json.executor.id -ceq 'opus' -and $row.reason -ceq 'incomplete-limit' -and
        $offline.ExitCode -eq 0 -and $offline.Json.executor.id -ceq 'opus' -and
        $both.ExitCode -eq 10 -and $both.Json.status -ceq 'needs-user-decision' -and
        $stopped.ExitCode -eq 22 -and $stopped.Json.status -ceq 'stopped'
    }
    Test-Case RT03 {
        # 深審（deep-audit）：只有 opus，沒有備援；opus 達上限為 needs-user-decision（候選仍只有 opus），離線為 stopped，sonnet 的次數不影響結果。
        $r = Invoke-ShippedSelect '-Type review -Tags deep-audit'
        $reasons = @{}
        foreach ($row in $r.Json.considered) { $reasons[$row.id] = $row.reason }
        $exhausted = Invoke-ShippedSelect '-Type review -Tags deep-audit -Incomplete opus:3'
        $offline = Invoke-ShippedSelect '-Type review -Tags deep-audit -Offline opus'
        $sonnetUsed = Invoke-ShippedSelect '-Type review -Tags deep-audit -Incomplete sonnet:3'
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'opus' -and (@($r.Json.candidates) -join ',') -ceq 'opus' -and $reasons['sonnet'] -ceq 'tag-missing:deep-audit' -and
        $reasons['agy-review'] -ceq 'tag-required:external-review' -and $reasons['codex-review'] -ceq 'tag-required:external-review' -and
        $exhausted.ExitCode -eq 10 -and $exhausted.Json.reason -ceq 'all-candidates-exhausted' -and (@($exhausted.Json.candidates) -join ',') -ceq 'opus' -and $null -eq $exhausted.Json.executor -and
        $offline.ExitCode -eq 22 -and $offline.Json.reason -ceq 'offline' -and $null -eq $offline.Json.executor -and $sonnetUsed.Json.executor.id -ceq 'opus'
    }
    Test-Case RT04 {
        # 外部審查（external-review）：codex-review 先、agy-review 次之；Claude 審查者排除；達未完成上限（3）換下一位。
        $r = Invoke-ShippedSelect '-Type review -Tags external-review'
        $reasons = @{}
        foreach ($row in $r.Json.considered) { $reasons[$row.id] = $row.reason }
        $next = Invoke-ShippedSelect '-Type review -Tags external-review -Offline codex-review'
        $limit = Invoke-ShippedSelect '-Type review -Tags external-review -Incomplete codex-review:3'
        $r.ExitCode -eq 0 -and $r.Json.executor.id -ceq 'codex-review' -and (@($r.Json.candidates) -join ',') -ceq 'codex-review,agy-review' -and
        $reasons['sonnet'] -ceq 'tag-missing:external-review' -and $reasons['opus'] -ceq 'tag-missing:external-review' -and
        $next.Json.executor.id -ceq 'agy-review' -and $limit.Json.executor.id -ceq 'agy-review' -and @($limit.Json.skipped | Where-Object { $_.id -ceq 'codex-review' -and $_.reason -ceq 'incomplete-limit' }).Count -eq 1
    }
    Test-Case RT05 {
        # 外部審查者全部不可用（離線、達上限、帳號或 agy 健康記錄）一律為 omitted、結束碼 21、不選 Claude 執行者；判定行以「不執行」開頭並列出略過原因。
        $offline = Invoke-ShippedSelect '-Type review -Tags external-review -Offline agy-review,codex-review'
        $limit = Invoke-ShippedSelect '-Type review -Tags external-review -Incomplete agy-review:3,codex-review:3'
        $agyHealth = New-AgyHealthEnvironment 'rt05' -Entry @(New-AgyHealthEntry 'usage-limit' -ExpiresUtc '2026-12-04T01:00:00Z')
        $health = Invoke-ShippedSelect '-Type review -Tags external-review -Offline codex-review' (@('-MachineConfigPath', $agyHealth.Machine) + $agyNow)
        $healthSkips = @($health.Json.skipped | ForEach-Object { $_.id + ':' + $_.reason }) -join ','
        $offline.ExitCode -eq 21 -and $offline.Json.status -ceq 'omitted' -and $null -eq $offline.Json.executor -and $offline.Json.dispatchLine.StartsWith('[派工] 不執行，沒有可用的執行者，這項工作可以不做：審查；已略過 codex-review（離線）、agy-review（離線）') -and
        $limit.ExitCode -eq 21 -and $limit.Json.status -ceq 'omitted' -and $limit.Json.reason -ceq 'all-candidates-exhausted' -and
        $health.ExitCode -eq 21 -and $health.Json.status -ceq 'omitted' -and $healthSkips -ceq 'codex-review:offline,agy-review:agy-health'
    }
    Test-Case RT06 {
        # 帶 -Label：判定行標示層級（深審、輕審、外部審查）。
        $deep = Invoke-ShippedSelect '-Type review -Tags deep-audit -Label 深審'
        $light = Invoke-ShippedSelect '-Type review -Label 輕審'
        $external = Invoke-ShippedSelect '-Type review -Tags external-review -Label 外部審查'
        $skipped = Invoke-ShippedSelect '-Type review -Tags external-review -Label 外部審查 -Offline agy-review,codex-review'
        $deep.Json.dispatchLine -ceq '[派工] 交給 Opus subagent：深審，審查' -and $light.Json.dispatchLine -ceq '[派工] 交給 Sonnet subagent：輕審，審查' -and
        $external.Json.dispatchLine -ceq '[派工] 交給 Codex review：外部審查，審查' -and $skipped.Json.dispatchLine.StartsWith('[派工] 不執行，沒有可用的執行者，這項工作可以不做：外部審查，審查；已略過 ')
    }
    Test-Case RT07 {
        # review 以外的類型上限不變：sonnet 在 edit 上的未完成上限仍為登錄表 maxIncomplete（3），1 次不略過；達 3 次才換 opus。
        $one = Invoke-ShippedSelect '-Type edit -E true -T false -Incomplete haiku:3,sonnet:1'
        $three = Invoke-ShippedSelect '-Type edit -E true -T false -Incomplete haiku:3,sonnet:3'
        $one.ExitCode -eq 0 -and $one.Json.executor.id -ceq 'sonnet' -and $three.ExitCode -eq 0 -and $three.Json.executor.id -ceq 'opus'
    }
    Test-Case RT08 {
        # -Describe：review 類型的 skippableWhenTags、sonnet 的 maxIncompleteByType（review 為 1）、opus 帶 deep-audit、兩位外部審查者帶 external-review 且 onlyForTags 相同。
        $d = (Invoke-ShippedSelect '-Describe').Json
        $review = @($d.types | Where-Object { $_.name -ceq 'review' })[0]
        $byId = @{}
        foreach ($row in $d.executors) { $byId[$row.id] = $row }
        $review.skippable -eq $false -and (@($review.skippableWhenTags) -join ',') -ceq 'external-review' -and
        $byId['sonnet'].maxIncompleteByType.review -eq 1 -and @($byId['sonnet'].maxIncompleteByType.PSObject.Properties).Count -eq 1 -and $null -eq $byId['opus'].PSObject.Properties['maxIncompleteByType'] -and
        (@($byId['opus'].tags) -contains 'deep-audit') -and (@($byId['sonnet'].tags) -notcontains 'deep-audit') -and
        (@($byId['agy-review'].onlyForTags) -join ',') -ceq 'external-review' -and (@($byId['codex-review'].onlyForTags) -join ',') -ceq 'external-review'
    }
    Test-Case RT09 {
        # 標籤只限 review：其餘六個類型帶 external-review 或 deep-audit 以 SelectorTagNotAllowed、結束碼 2 拒絕。
        $bad = @()
        foreach ($case in @('-Type edit -E true -T false', '-Type survey', '-Type design', '-Type test', '-Type generate', '-Type factcheck')) {
            foreach ($tag in @('external-review', 'deep-audit')) {
                if (-not (Assert-Rejected ($case + ' -Tags ' + $tag) 'SelectorTagNotAllowed')) { $bad += ($case + ' / ' + $tag) }
            }
        }
        if ($bad.Count -gt 0) { throw ('未被拒絕：' + ($bad -join '；')) }
        $true
    }
    Test-Case RT10 {
        # 同時帶 deep-audit 與 external-review 沒有任何執行者符合，因 skippableWhenTags 回報 omitted。
        $r = Invoke-ShippedSelect '-Type review -Tags deep-audit,external-review'
        $r.ExitCode -eq 21 -and $r.Json.status -ceq 'omitted' -and $r.Json.reason -ceq 'no-eligible-executor' -and @($r.Json.candidates).Count -eq 0
    }
    Test-Case RT11 {
        # 舊登錄表沒有 external-review 標籤時：-Tags external-review 以 SelectorTagInvalid、結束碼 2 結束，stdout 無輸出。
        $legacy = New-RegistryCopy 'rt11-legacy' {
            param($r)
            $r.tags.hard = @($r.tags.hard | Where-Object { $_ -cne 'external-review' })
            foreach ($type in $r.types.PSObject.Properties) { $type.Value.forbiddenTags = @($type.Value.forbiddenTags | Where-Object { $_ -cne 'external-review' }) }
            $r.types.review.skippableWhenTags = @()
            foreach ($node in $r.executors) {
                if ($node.PSObject.Properties['onlyForTags']) { $node.onlyForTags = @($node.onlyForTags | Where-Object { $_ -cne 'external-review' }) }
                $node.tags = @($node.tags | Where-Object { $_ -cne 'external-review' })
            }
        }
        Assert-Rejected '-Type review -Tags external-review' 'SelectorTagInvalid' 2 $legacy
    }
    Test-Case RT12 {
        # -Prefer 只接受硬能力標籤：family 與未知值以 SelectorPreferInvalid 拒絕；硬能力標籤（uiux）仍可用。
        (Assert-Rejected '-Type review -Prefer family' 'SelectorPreferInvalid') -and (Assert-Rejected '-Type review -Prefer telepathy' 'SelectorPreferInvalid') -and
        (Invoke-ShippedSelect '-Type design -Prefer uiux').ExitCode -eq 0
    }
    Test-Case RT13 {
        # maxIncompleteByType 以類型為單位：fixture 的 charlie 在 look 上限為 1、其餘類型沿用 maxIncomplete；其他執行者不受影響。
        $path = New-FixtureRegistry 'rt13' { param($r) $r.executors[3] | Add-Member -NotePropertyName maxIncompleteByType -NotePropertyValue ([pscustomobject]@{ look = 1 }) }
        $look = Invoke-Fixture '-Type look -Incomplete charlie:1' $path
        $edit = Invoke-Fixture '-Type edit -E false -T true -Incomplete charlie:1' $path
        $describe = Invoke-Selector -Arguments @('-Describe') -Registry $path
        $charlie = @($describe.Json.executors | Where-Object { $_.id -ceq 'charlie' })[0]
        $look.Json.executor.id -ceq 'delta' -and $edit.Json.executor.id -ceq 'charlie' -and $charlie.maxIncompleteByType.look -eq 1
    }
    Test-Case RT14 {
        # skippableWhenTags 以任務標籤判定：fixture 的 look 類型宣告 skippableWhenTags=net 時，帶 net 的任務無候選為 omitted，不帶 net 為 stopped。
        $path = New-FixtureRegistry 'rt14' { param($r) $r.types.look | Add-Member -NotePropertyName skippableWhenTags -NotePropertyValue @('net') }
        $withTag = Invoke-Fixture '-Type look -Tags net -Offline delta' $path
        $withoutTag = Invoke-Fixture '-Type look -Offline charlie,delta' $path
        $withTag.ExitCode -eq 21 -and $withTag.Json.status -ceq 'omitted' -and $withoutTag.ExitCode -eq 22 -and $withoutTag.Json.status -ceq 'stopped'
    }
    # orderByType：只在該類型的候選排序使用的排序值
    Test-Case OT01 {
        # 出貨登錄表：design 的候選為 opus,sonnet 且選 opus；opus 離線或達上限改選 sonnet；兩者都不可用時分別為 stopped 與 needs-user-decision；uiux 的第一選擇維持 agy-design，離線後 Claude 順序為 opus 先。
        $plain = Invoke-ShippedSelect '-Type design'
        $offline = Invoke-ShippedSelect '-Type design -Offline opus'
        $limit = Invoke-ShippedSelect '-Type design -Incomplete opus:3'
        $bothOffline = Invoke-ShippedSelect '-Type design -Offline opus,sonnet'
        $bothLimit = Invoke-ShippedSelect '-Type design -Incomplete opus:3,sonnet:3'
        $uiux = Invoke-ShippedSelect '-Type design -Tags uiux'
        $uiuxOffline = Invoke-ShippedSelect '-Type design -Tags uiux -Offline agy-design'
        $plain.Json.executor.id -ceq 'opus' -and (@($plain.Json.candidates) -join ',') -ceq 'opus,sonnet' -and $plain.Json.executor.order -eq 90 -and
        $offline.Json.executor.id -ceq 'sonnet' -and $limit.Json.executor.id -ceq 'sonnet' -and
        $bothOffline.ExitCode -eq 22 -and $bothLimit.ExitCode -eq 10 -and
        $uiux.Json.executor.id -ceq 'agy-design' -and (@($uiux.Json.candidates) -join ',') -ceq 'agy-design,opus,sonnet' -and $uiuxOffline.Json.executor.id -ceq 'opus'
    }
    Test-Case OT02 {
        # -Describe：opus 的 orderByType 為 design 46，order 維持 90；沒有宣告 orderByType 的執行者不輸出該欄位。
        $d = (Invoke-ShippedSelect '-Describe').Json
        $byId = @{}
        foreach ($row in $d.executors) { $byId[$row.id] = $row }
        $byId['opus'].orderByType.design -eq 46 -and @($byId['opus'].orderByType.PSObject.Properties).Count -eq 1 -and $byId['opus'].order -eq 90 -and
        $null -eq $byId['sonnet'].PSObject.Properties['orderByType'] -and $null -eq $byId['haiku'].PSObject.Properties['orderByType']
    }
    Test-Case OT03 {
        # 其他類型的候選順序不受 orderByType 影響：survey、review、factcheck 的 Claude 順序仍為 sonnet,opus；edit 為 haiku,sonnet,opus。
        $survey = Invoke-ShippedSelect '-Type survey'
        $review = Invoke-ShippedSelect '-Type review'
        $factcheck = Invoke-ShippedSelect '-Type factcheck'
        $edit = Invoke-ShippedSelect '-Type edit -E true -T false'
        $survey.Json.executor.id -ceq 'sonnet' -and (@($survey.Json.candidates) -join ',') -ceq 'sonnet,opus' -and
        $review.Json.executor.id -ceq 'sonnet' -and (@($review.Json.candidates) -join ',') -ceq 'sonnet,opus' -and
        (@($factcheck.Json.candidates) -join ',') -ceq 'agy-factcheck,codex-factcheck,sonnet,opus' -and
        $edit.Json.executor.id -ceq 'haiku' -and (@($edit.Json.candidates) -join ',') -ceq 'haiku,sonnet,opus'
    }
    Test-Case OT04 {
        # 假登錄表：delta 對 look 宣告 orderByType=5 時 look 的候選為 delta,charlie，edit 的候選順序不變；executor.order 維持 order。
        $base = Invoke-Fixture '-Type look' $fixture
        $path = New-FixtureRegistry 'ot04' { param($r) $r.executors[4] | Add-Member -NotePropertyName orderByType -NotePropertyValue ([pscustomobject]@{ look = 5 }) }
        $look = Invoke-Fixture '-Type look' $path
        $editBase = Invoke-Fixture '-Type edit -E false -T true' $fixture
        $edit = Invoke-Fixture '-Type edit -E false -T true' $path
        $describe = Invoke-Selector -Arguments @('-Describe') -Registry $path
        $delta = @($describe.Json.executors | Where-Object { $_.id -ceq 'delta' })[0]
        (@($base.Json.candidates) -join ',') -ceq 'charlie,delta' -and (@($look.Json.candidates) -join ',') -ceq 'delta,charlie' -and $look.Json.executor.id -ceq 'delta' -and $look.Json.executor.order -eq 40 -and
        (@($edit.Json.candidates) -join ',') -ceq (@($editBase.Json.candidates) -join ',') -and $delta.orderByType.look -eq 5
    }
    Test-Case OT05 {
        # orderByType 無效的登錄表一律以 SelectorRegistryInvalid、結束碼 3 拒絕：非物件、鍵不在 accepts、值非整數、與 order 或其他 orderByType 值重複。
        $invalid = [ordered]@{
            'obt-scalar'    = { param($r) $r.executors[3] | Add-Member -NotePropertyName orderByType -NotePropertyValue 5 }
            'obt-key'       = { param($r) $r.executors[0] | Add-Member -NotePropertyName orderByType -NotePropertyValue ([pscustomobject]@{ look = 5 }) }
            'obt-text'      = { param($r) $r.executors[3] | Add-Member -NotePropertyName orderByType -NotePropertyValue ([pscustomobject]@{ look = '5' }) }
            'obt-fraction'  = { param($r) $r.executors[3] | Add-Member -NotePropertyName orderByType -NotePropertyValue ([pscustomobject]@{ look = 5.5 }) }
            'obt-dup-order' = { param($r) $r.executors[3] | Add-Member -NotePropertyName orderByType -NotePropertyValue ([pscustomobject]@{ look = 10 }) }
            'obt-dup-other' = { param($r) $r.executors[3] | Add-Member -NotePropertyName orderByType -NotePropertyValue ([pscustomobject]@{ look = 5 }); $r.executors[4] | Add-Member -NotePropertyName orderByType -NotePropertyValue ([pscustomobject]@{ look = 5 }) }
            'obt-dup-self'  = { param($r) $r.executors[3] | Add-Member -NotePropertyName orderByType -NotePropertyValue ([pscustomobject]@{ look = 5; check = 5 }) }
        }
        foreach ($name in $invalid.Keys) {
            $path = New-FixtureRegistry $name $invalid[$name]
            if (-not (Assert-Rejected '-Type look' 'SelectorRegistryInvalid' 3 $path)) { throw "登錄表應被判定無效：$name" }
        }
        $true
    }
    # 結束碼與 stderr 格式彙整
    Test-Case Z01 {
        $codes = @{}
        $codes[0] = (Invoke-Fixture '-Type look' $fixture).ExitCode
        $codes[10] = (Invoke-Fixture '-Type look -Incomplete charlie:3,delta:3' $fixture).ExitCode
        $codes[22] = (Invoke-Fixture '-Type look -Offline charlie,delta' $fixture).ExitCode
        $codes[2] = (Invoke-Fixture '-Type nope' $fixture).ExitCode
        $codes[3] = (Invoke-Selector -Arguments (Split-Args '-Type look') -Registry (Join-Path $tempRoot 'absent.json')).ExitCode
        @(@(0, 10, 22, 2, 3) | Where-Object { $codes[$_] -ne $_ }).Count -eq 0
    }
}
catch {
    $failed++
    Write-Output "FAIL setup $($_.Exception.Message)"
}
finally {
    if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
}
Write-Output "PASSED: $passed"
Write-Output "FAILED: $failed"
if ($failed -gt 0) { exit 1 }
exit 0
