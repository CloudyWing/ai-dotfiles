#Requires -Version 7.0
# Claude Code 使用者層設定模組：MCP 登記範本與計畫（含不經範本的固定形狀 stdio 登記計畫）、官方外掛安裝、settings.json 合併、前置軟體與連接埠探測。
# 由 Setup-AIGlobalConfig.ps1 與 Register-McpServer.ps1 在版本判斷之後以 dot-source 載入，只定義函式，不在載入時執行任何動作。
# Claude CLI 的呼叫函式（Invoke-ClaudeCli、Get-ClaudeList、Get-ClaudeProperty）定義在本檔；測試以同名函式替身取代。
# 寫入邊界：MCP 登記只經 Claude CLI 的 mcp add 子命令，以及只在 -Replace 下執行的 mcp remove 子命令；使用者層登記檔只做唯讀讀取與備份，且一律以 -AsHashTable 剖析（該檔含僅大小寫不同的鍵）。
# 檔案寫入只發生在 Invoke-ClaudeSettingsApply（備份、manifest.txt、暫存檔與取代 settings.json）、Invoke-ClaudeMcpRegister 在 -Replace 前的使用者層登記檔備份，以及 Register-McpServer.ps1 的 Codex 設定檔寫入；
# 兩者共用本檔的受保護寫入（Resolve-ConfigWriteTarget、Save-ConfigFileBackup、Write-ConfigFileGuarded）：連結解析到實際目標、備份取自讀到的位元組、取代前確認原檔未被改動。

function Invoke-ClaudeCli {
    param([string[]]$Arguments)
    $claude = Get-Command claude -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $claude) { return $null }
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = & $claude.Source @Arguments 2>&1 | Out-String
        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
    } finally { $ErrorActionPreference = $previousPreference }
}

function Get-ClaudeList {
    param([string[]]$Arguments)
    $result = Invoke-ClaudeCli $Arguments
    if ($null -eq $result -or $result.ExitCode -ne 0) { throw "Claude CLI 查詢失敗：$($result.Output)" }
    try { $parsed = ConvertFrom-Json -InputObject $result.Output -ErrorAction Stop } catch { throw "Claude CLI JSON 解析失敗：$($result.Output)" }
    if ($result.Output.TrimStart() -notmatch '^\[') { throw 'Claude CLI 清單格式不符。' }
    return ,@($parsed)
}

function Get-ClaudeProperty {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Test-ClaudeUserConfigDateKindSupported {
    # ConvertFrom-Json 的 -DateKind 由 PowerShell 7.5 加入；之前的版本會把日期樣式的字串轉成 DateTime，序列化時可能改寫格式。
    return (Get-Command -Name 'ConvertFrom-Json').Parameters.ContainsKey('DateKind')
}

function ConvertFrom-ClaudeUserConfigJson {
    # 統一的 JSON 剖析：根為陣列時不展開；支援 DateKind 的版本以字串保留日期樣式的值，避免序列化時改寫格式。
    param(
        [Parameter(Mandatory)][string]$Text,
        [switch]$AsHashTable
    )

    $parameters = @{ InputObject = $Text; NoEnumerate = $true; ErrorAction = 'Stop' }
    if ($AsHashTable) { $parameters['AsHashTable'] = $true }
    if (Test-ClaudeUserConfigDateKindSupported) { $parameters['DateKind'] = 'String' }
    return ConvertFrom-Json @parameters
}

function Test-ClaudeUserConfigJsonObject {
    # -is [pscustomobject] 對以 PSObject 包裝的陣列也為 true，改以實際型別判定。
    param($Value)
    return ($null -ne $Value) -and ($Value.GetType().FullName -ceq 'System.Management.Automation.PSCustomObject')
}

function Test-ClaudeUserConfigJsonNumber {
    param($Value)
    return ($null -ne $Value) -and ($Value -is [ValueType]) -and ($Value -isnot [bool]) -and ($Value -isnot [datetime]) -and ($Value -isnot [char])
}

function Test-ClaudeUserConfigJsonEqual {
    param($Left, $Right)

    if ($null -eq $Left -and $null -eq $Right) { return $true }
    if ($null -eq $Left -or $null -eq $Right) { return $false }
    if (Test-ClaudeUserConfigJsonObject $Left) {
        if (-not (Test-ClaudeUserConfigJsonObject $Right)) { return $false }
        $leftNames = @($Left.PSObject.Properties | ForEach-Object { $_.Name })
        $rightNames = @($Right.PSObject.Properties | ForEach-Object { $_.Name })
        if ($leftNames.Count -ne $rightNames.Count) { return $false }
        foreach ($name in $leftNames) {
            if ($rightNames -cnotcontains $name) { return $false }
            if (-not (Test-ClaudeUserConfigJsonEqual $Left.PSObject.Properties[$name].Value $Right.PSObject.Properties[$name].Value)) { return $false }
        }
        return $true
    }
    if ($Left -is [array]) {
        if ($Right -isnot [array] -or $Left.Count -ne $Right.Count) { return $false }
        for ($i = 0; $i -lt $Left.Count; $i++) {
            if (-not (Test-ClaudeUserConfigJsonEqual $Left[$i] $Right[$i])) { return $false }
        }
        return $true
    }
    if ($Left -is [string]) { return ($Right -is [string]) -and ($Left -ceq $Right) }
    if ($Left -is [bool]) { return ($Right -is [bool]) -and ($Left -eq $Right) }
    if (Test-ClaudeUserConfigJsonNumber $Left) { return (Test-ClaudeUserConfigJsonNumber $Right) -and ([double]$Left -eq [double]$Right) }
    return $Left -ceq $Right
}

function Copy-ClaudeUserConfigNode {
    # 深層複製 ConvertFrom-Json 產生的節點（物件、陣列、純量），回傳新節點，不共用參考。
    param($Node)

    if ($null -eq $Node) { return $null }
    if (Test-ClaudeUserConfigJsonObject $Node) {
        $copy = [pscustomobject]@{}
        foreach ($property in $Node.PSObject.Properties) {
            $copy | Add-Member -NotePropertyName $property.Name -NotePropertyValue (Copy-ClaudeUserConfigNode $property.Value)
        }
        return $copy
    }
    if ($Node -is [array]) {
        $items = New-Object 'System.Collections.Generic.List[object]'
        foreach ($item in $Node) { $items.Add((Copy-ClaudeUserConfigNode $item)) }
        return , $items.ToArray()
    }
    return $Node
}

function Read-ClaudeMcpTemplate {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "找不到 MCP 範本：$Path" }
    try { $document = ConvertFrom-ClaudeUserConfigJson -Text ([IO.File]::ReadAllText($Path)) -AsHashTable }
    catch { throw "MCP 範本無法剖析為 JSON：$($_.Exception.Message)" }
    if ($document -isnot [System.Collections.IDictionary] -or -not $document.ContainsKey('servers') -or $document['servers'] -isnot [array]) {
        throw 'MCP 範本的根必須是含 servers 陣列的物件。'
    }

    $allowedKeys = @('name', 'type', 'url', 'command', 'args')
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $servers = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $document['servers']) {
        if ($entry -isnot [System.Collections.IDictionary]) { throw 'MCP 範本的 servers 項目必須是物件。' }
        foreach ($key in $entry.Keys) {
            if ($allowedKeys -cnotcontains $key) { throw "MCP 範本含不允許的欄位：$key" }
        }
        $name = if ($entry.ContainsKey('name')) { $entry['name'] } else { $null }
        if ($name -isnot [string] -or $name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\z') { throw 'MCP 範本的 name 缺少或格式不正確。' }
        if (-not $seen.Add($name)) { throw "MCP 範本的名稱重複：$name" }
        $type = if ($entry.ContainsKey('type')) { $entry['type'] } else { $null }
        if ($type -ceq 'http') {
            $url = if ($entry.ContainsKey('url')) { $entry['url'] } else { $null }
            if ($url -isnot [string] -or $url -cnotmatch '^http://127\.0\.0\.1:\d{2,5}/mcp\z') { throw "MCP 範本 $name 的 url 必須是 http://127.0.0.1:<埠號>/mcp。" }
            if ($entry.ContainsKey('command') -or $entry.ContainsKey('args')) { throw "MCP 範本 $name 為 http，不得含 command 或 args。" }
            $servers.Add([pscustomobject]@{ Name = $name; Type = 'http'; Url = $url; Command = $null; Args = @() })
        }
        elseif ($type -ceq 'stdio') {
            $command = if ($entry.ContainsKey('command')) { $entry['command'] } else { $null }
            $arguments = if ($entry.ContainsKey('args')) { $entry['args'] } else { $null }
            if ($command -isnot [string] -or [string]::IsNullOrWhiteSpace($command)) { throw "MCP 範本 $name 缺少 command。" }
            if ($arguments -isnot [array] -or $arguments.Count -eq 0) { throw "MCP 範本 $name 缺少 args。" }
            foreach ($argument in $arguments) {
                if ($argument -isnot [string]) { throw "MCP 範本 $name 的 args 只能是字串。" }
            }
            if ($entry.ContainsKey('url')) { throw "MCP 範本 $name 為 stdio，不得含 url。" }
            $servers.Add([pscustomobject]@{ Name = $name; Type = 'stdio'; Url = $null; Command = $command; Args = @($arguments) })
        }
        else { throw "MCP 範本 $name 的 type 必須是 http 或 stdio。" }
    }
    return $servers.ToArray()
}

function Get-ClaudeUserMcpServer {
    [CmdletBinding()]
    param([string]$Path = (Join-Path $env:USERPROFILE '.claude.json'))

    $result = [pscustomobject]@{ Exists = $false; Servers = @{}; Error = $null }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $result }
    $result.Exists = $true
    try { $document = ConvertFrom-ClaudeUserConfigJson -Text ([IO.File]::ReadAllText($Path)) -AsHashTable }
    catch { $result.Error = 'parse'; return $result }
    if ($document -isnot [System.Collections.IDictionary]) { $result.Error = 'not-object'; return $result }
    if (-not $document.ContainsKey('mcpServers')) { return $result }
    $servers = $document['mcpServers']
    if ($servers -isnot [System.Collections.IDictionary]) { $result.Error = 'not-object'; return $result }
    $result.Servers = $servers
    return $result
}

function Test-ClaudeMcpInfraLabValue {
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$Distro,
        [AllowNull()][AllowEmptyString()][string]$WslRepo
    )

    # 白名單之外的字元一律拒絕（含空白、引號、反斜線、& | < > ^ %、控制字元）。claude 可能是 .cmd 外殼，避免命令列注入。
    # 結尾以 \z 判定，$ 會放行結尾的換行。
    if ([string]::IsNullOrEmpty($Distro) -or [string]::IsNullOrEmpty($WslRepo)) { return $false }
    if ($Distro -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z') { return $false }
    if ($WslRepo -cnotmatch '^/[A-Za-z0-9._/@+~-]{0,255}\z') { return $false }
    if ($WslRepo.EndsWith('/')) { return $false }
    return $true
}

function Test-ClaudeMcpHostName {
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$HostName)

    # 白名單理由同 Test-ClaudeMcpInfraLabValue：主機名稱會進入 claude 的命令列，claude 可能是 .cmd 外殼。
    # 只接受英數、連字號與以句點分隔的標籤（含 IPv4 位址），每個標籤不超過 63 字元、不以連字號開頭或結尾，總長不超過 253。結尾以 \z 判定。
    if ([string]::IsNullOrEmpty($HostName)) { return $false }
    return ($HostName -cmatch '^(?=.{1,253}\z)[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*\z')
}

function ConvertTo-ClaudeMcpHttpUrl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TemplateUrl,
        [Parameter(Mandatory)][string]$HostName
    )

    # 範本網址的格式由 Read-ClaudeMcpTemplate 鎖定為 http://127.0.0.1:<埠號>/mcp，只換掉主機。
    return $TemplateUrl.Replace('http://127.0.0.1:', ('http://' + $HostName + ':'))
}

function Get-ClaudeMcpRegisteredHttpHost {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Template,
        [AllowNull()]$Existing
    )

    # 範本中已登記的 http 伺服器若網址都符合 http://<主機>:<範本埠號>/mcp 且主機一致，回傳該主機；
    # 沒有任何已登記者、任一筆格式或埠號不符、主機未通過 Test-ClaudeMcpHostName 或主機不一致時回傳 $null。
    if ($null -eq $Existing -or $Existing -isnot [System.Collections.IDictionary]) { return $null }
    $hosts = New-Object 'System.Collections.Generic.List[string]'
    foreach ($server in @($Template | Where-Object { $_.Type -eq 'http' })) {
        if (-not $Existing.Contains($server.Name)) { continue }
        $entryUrl = Get-ClaudeMcpEntryValue $Existing[$server.Name] 'url'
        if ($entryUrl -isnot [string]) { return $null }
        $match = [regex]::Match($entryUrl, '^http://(?<host>[^/:]+):(?<port>\d{2,5})/mcp\z')
        if (-not $match.Success) { return $null }
        $templatePort = [regex]::Match($server.Url, ':(?<port>\d{2,5})/mcp\z').Groups['port'].Value
        if ($match.Groups['port'].Value -cne $templatePort) { return $null }
        $registeredHost = $match.Groups['host'].Value
        if (-not (Test-ClaudeMcpHostName -HostName $registeredHost)) { return $null }
        $hosts.Add($registeredHost)
    }
    if ($hosts.Count -eq 0) { return $null }
    foreach ($candidate in $hosts) {
        if ($candidate -ine $hosts[0]) { return $null }
    }
    return $hosts[0]
}

function Get-ClaudeMcpEntryValue {
    # 取使用者層登記項目的欄位值；項目不是物件或欄位不存在時回傳 $null。
    # 以 `,` 包一層再回傳，避免管線把單元素陣列展開成單一值、把 [] 展開成 $null，使型別檢查看到的是檔案裡的原始型別。
    param($Entry, [string]$Name)

    if ($Entry -isnot [System.Collections.IDictionary]) { return $null }
    if (-not $Entry.Contains($Name)) { return $null }
    return , $Entry[$Name]
}

function Get-ClaudeMcpStdioArguments {
    # 以範本的 args 代入佔位符，回傳實際要傳給伺服器命令的引數。
    param($Server, [string]$Distro, [string]$WslRepo)

    $values = New-Object 'System.Collections.Generic.List[string]'
    foreach ($argument in $Server.Args) {
        $values.Add($argument.Replace('{distro}', $Distro).Replace('{wslRepo}', $WslRepo))
    }
    return $values.ToArray()
}

function Get-ClaudeMcpPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Template,
        [AllowNull()]$Existing,
        [AllowNull()][AllowEmptyString()][string]$Distro,
        [AllowNull()][AllowEmptyString()][string]$WslRepo,
        # http 伺服器的主機（預設 127.0.0.1），網址由範本的埠號與此主機組成。
        [string]$HttpHost = '127.0.0.1'
    )

    if (-not (Test-ClaudeMcpHostName -HostName $HttpHost)) { throw "HttpHost 未通過主機名稱驗證：$HttpHost" }
    $plan = New-Object 'System.Collections.Generic.List[object]'
    foreach ($server in $Template) {
        $name = $server.Name
        $differing = New-Object 'System.Collections.Generic.List[string]'
        $action = 'unchanged'
        $arguments = $null
        # ReplaceArguments：可組出新登記內容時等於 add 的引數（-Replace 取代既有登記用），否則 $null。
        $replaceArguments = $null
        $expectedUrl = $null
        $exists = ($null -ne $Existing) -and ($Existing -is [System.Collections.IDictionary]) -and $Existing.Contains($name)

        if ($server.Type -eq 'http') {
            $expectedUrl = ConvertTo-ClaudeMcpHttpUrl -TemplateUrl $server.Url -HostName $HttpHost
            $replaceArguments = @('mcp', 'add', '--transport', 'http', '--scope', 'user', $name, $expectedUrl)
            if (-not $exists) {
                $action = 'add'
                $arguments = $replaceArguments
            }
            else {
                $entry = $Existing[$name]
                $entryType = Get-ClaudeMcpEntryValue $entry 'type'
                $entryUrl = Get-ClaudeMcpEntryValue $entry 'url'
                if ($entryType -isnot [string] -or $entryType -cne 'http') { $differing.Add('type') }
                if ($entryUrl -isnot [string] -or $entryUrl -ne $expectedUrl) { $differing.Add('url') }
            }
        }
        else {
            $valuesValid = Test-ClaudeMcpInfraLabValue -Distro $Distro -WslRepo $WslRepo
            if ($valuesValid) {
                $replaceArguments = @('mcp', 'add', '--transport', 'stdio', '--scope', 'user', $name, '--', $server.Command) + @(Get-ClaudeMcpStdioArguments -Server $server -Distro $Distro -WslRepo $WslRepo)
            }
            if (-not $exists) {
                if ($valuesValid) {
                    $action = 'add'
                    $arguments = $replaceArguments
                }
                else { $action = 'needs-values' }
            }
            else {
                $entry = $Existing[$name]
                $entryType = Get-ClaudeMcpEntryValue $entry 'type'
                $entryCommand = Get-ClaudeMcpEntryValue $entry 'command'
                $entryArgs = Get-ClaudeMcpEntryValue $entry 'args'
                if ($entryType -isnot [string] -or $entryType -cne 'stdio') { $differing.Add('type') }
                $commandLeaf = if ($entryCommand -is [string]) { $entryCommand.Replace('/', '\').Split('\')[-1] } else { $null }
                if ($null -eq $commandLeaf -or $commandLeaf -ine $server.Command) { $differing.Add('command') }
                $argsShapeOk = ($entryArgs -is [array]) -and ($entryArgs.Count -eq 5)
                if ($argsShapeOk) {
                    foreach ($item in $entryArgs) { if ($item -isnot [string]) { $argsShapeOk = $false } }
                }
                if ($argsShapeOk) {
                    $argsShapeOk = ($entryArgs[0] -ceq '-d') -and ($entryArgs[2] -ceq '-e') -and ($entryArgs[3] -ceq 'bash') -and
                    $entryArgs[4].StartsWith('/') -and $entryArgs[4].EndsWith('/scripts/mcp.sh')
                }
                $argsMatchesProvided = $true
                if ($argsShapeOk) {
                    if (-not [string]::IsNullOrEmpty($Distro) -and $entryArgs[1] -cne $Distro) { $argsMatchesProvided = $false }
                    if (-not [string]::IsNullOrEmpty($WslRepo) -and $entryArgs[4] -cne ($WslRepo + '/scripts/mcp.sh')) { $argsMatchesProvided = $false }
                }
                if (-not $argsShapeOk -or -not $argsMatchesProvided) { $differing.Add('args') }
            }
        }

        if ($action -eq 'unchanged' -and $differing.Count -gt 0) { $action = 'differs' }
        $plan.Add([pscustomobject]@{
                Name             = $name
                Action           = $action
                DifferingField   = $differing.ToArray()
                Arguments        = $arguments
                ReplaceArguments = $replaceArguments
                ExpectedUrl      = $expectedUrl
            })
    }
    return $plan.ToArray()
}

function Test-ClaudeMcpLocalPath {
    # 固定形狀的 stdio 登記（Get-ClaudeFixedStdioMcpPlan）會把路徑交給 claude 命令列：須為完整的 Windows 絕對路徑，
    # 且不含引號、命令分隔與展開用字元（" ' & | < > ^ % ! ;、反引號）與控制字元，長度不超過 260。理由同 Test-ClaudeMcpInfraLabValue（claude 可能是 .cmd 外殼）。
    # 空白允許，由 PowerShell 以單一引數傳遞。
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Path)

    if ([string]::IsNullOrEmpty($Path) -or $Path.Length -gt 260) { return $false }
    if (-not [IO.Path]::IsPathFullyQualified($Path)) { return $false }
    if ($Path -cmatch '["''&|<>^%!;`\x00-\x1f\x7f]') { return $false }
    return $true
}

function Get-ClaudeFixedStdioMcpPlan {
    # 固定形狀的 stdio 登記計畫（Playwright MCP 與 FlaUI.Mcp）：不經範本，內容由呼叫端提供的定義決定。
    # Definition 欄位：Name、Command、Args（字串陣列）、Env（有序 hashtable 或 $null）、CommandMatch（cmd-leaf：命令的檔名為 cmd 或 cmd.exe；path：不分大小寫比對完整路徑）、
    #   PathValues（登記時須通過 Test-ClaudeMcpLocalPath 的路徑，含 Command 與 Env 內的路徑值）。
    # Existing 為 Get-ClaudeUserMcpServer 的 Servers。回傳單一計畫項目，欄位與 Get-ClaudeMcpPlan 相同（Name、Action、DifferingField、Arguments），可直接交給 Invoke-ClaudeMcpRegister。
    # Action：add；invalid-path（名稱不存在且路徑驗證未通過，不呼叫 claude）；unchanged；differs（已存在但 type、command、args、env 任一不同，保留現有登記）。
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Definition,
        [AllowNull()]$Existing
    )

    $name = $Definition.Name
    $exists = ($null -ne $Existing) -and ($Existing -is [System.Collections.IDictionary]) -and $Existing.Contains($name)
    $differing = New-Object 'System.Collections.Generic.List[string]'
    $action = 'unchanged'
    $arguments = $null

    # ReplaceArguments：路徑全部通過驗證時等於 add 的引數（-Replace 取代既有登記用），否則 $null。
    $pathsValid = $true
    foreach ($pathValue in @($Definition.PathValues)) {
        if (-not (Test-ClaudeMcpLocalPath -Path $pathValue)) { $pathsValid = $false }
    }
    $replaceArguments = $null
    if ($pathsValid) {
        # -e 之後緊接 --transport：伺服器名稱不得直接接在 --env 之後。
        $replaceArguments = @('mcp', 'add')
        if ($null -ne $Definition.Env) {
            foreach ($key in $Definition.Env.Keys) { $replaceArguments += @('-e', ('{0}={1}' -f $key, $Definition.Env[$key])) }
        }
        $replaceArguments += @('--transport', 'stdio', '--scope', 'user', $name, '--', $Definition.Command)
        $replaceArguments += @($Definition.Args)
    }

    if (-not $exists) {
        if ($pathsValid) {
            $action = 'add'
            $arguments = $replaceArguments
        }
        else { $action = 'invalid-path' }
    }
    else {
        $entry = $Existing[$name]
        $entryType = Get-ClaudeMcpEntryValue $entry 'type'
        $entryCommand = Get-ClaudeMcpEntryValue $entry 'command'
        # args 為 [] 的登記（claude mcp add 對無引數的伺服器就是這樣存）取得空陣列，與欄位不存在（$null）分開。
        $entryArgs = Get-ClaudeMcpEntryValue $entry 'args'
        $entryEnv = Get-ClaudeMcpEntryValue $entry 'env'
        if ($entryType -isnot [string] -or $entryType -cne 'stdio') { $differing.Add('type') }

        $commandMatches = $false
        if ($entryCommand -is [string]) {
            if ($Definition.CommandMatch -ceq 'cmd-leaf') {
                $leaf = $entryCommand.Replace('/', '\').Split('\')[-1]
                $commandMatches = ($leaf -ieq 'cmd') -or ($leaf -ieq 'cmd.exe')
            }
            else { $commandMatches = ($entryCommand -ieq $Definition.Command) }
        }
        if (-not $commandMatches) { $differing.Add('command') }

        $expectedArgs = @($Definition.Args)
        # 預期沒有引數時，登記的 args 缺少或為 [] 都視為相符。
        $argsMatch = ($expectedArgs.Count -eq 0 -and $null -eq $entryArgs) -or (($entryArgs -is [array]) -and ($entryArgs.Count -eq $expectedArgs.Count))
        if ($argsMatch) {
            for ($i = 0; $i -lt $expectedArgs.Count; $i++) {
                if ($entryArgs[$i] -isnot [string] -or $entryArgs[$i] -cne $expectedArgs[$i]) { $argsMatch = $false }
            }
        }
        if (-not $argsMatch) { $differing.Add('args') }

        if ($null -ne $Definition.Env) {
            $envMatch = $entryEnv -is [System.Collections.IDictionary]
            if ($envMatch) {
                foreach ($key in $Definition.Env.Keys) {
                    if (-not $entryEnv.Contains($key) -or $entryEnv[$key] -isnot [string] -or $entryEnv[$key] -ine $Definition.Env[$key]) { $envMatch = $false }
                }
            }
            if (-not $envMatch) { $differing.Add('env') }
        }
        if ($differing.Count -gt 0) { $action = 'differs' }
    }
    return [pscustomobject]@{
        Name             = $name
        Action           = $action
        DifferingField   = $differing.ToArray()
        Arguments        = $arguments
        ReplaceArguments = $replaceArguments
        ExpectedUrl      = $null
    }
}

function Get-ClaudeMcpPlanMessage {
    # differs、needs-values 與 invalid-path 的固定說明文字，不印出現有值（現有值可能含使用者加入的權杖）。
    param([Parameter(Mandatory)]$Item)

    if ($Item.Action -eq 'invalid-path') {
        return "$($Item.Name) 尚未登記，且要寫入的路徑不是完整的絕對路徑或含有不允許的字元（引號、& | < > ^ % ! ;、反引號、控制字元），未呼叫 claude；改用不含這些字元的完整路徑後重新執行登記腳本"
    }

    if ($Item.Action -eq 'differs') {
        $fields = @($Item.DifferingField) -join '、'
        $message = "$($Item.Name) 的 $fields 與預期不同，保留現有登記；要改用預期內容時加上 -Replace 重新執行"
        $expectedUrl = Get-ClaudeProperty -Object $Item -Name 'ExpectedUrl'
        if (-not [string]::IsNullOrEmpty([string]$expectedUrl)) { $message += "（預期網址：$expectedUrl）" }
        return $message
    }
    if ($Item.Action -eq 'needs-values') {
        return "$($Item.Name) 尚未登記，且缺少或未通過驗證的 -InfraLabDistro、-InfraLabWslRepo；值取自在 WSL 內執行 task mcp:config 時印出的命令，補上兩個參數後重新執行登記腳本"
    }
    return ''
}

function Invoke-ClaudeMcpRegister {
    # -Replace 且項目為 differs 時取代既有登記：第一次取代前把使用者層登記檔（UserMcpPath）讀到的位元組備份到 BackupRoot，
    # 接著 claude mcp remove，成功後才 add。remove 失敗回傳 failed（不 add）；add 失敗回傳 replace-failed（舊登記已移除，訊息含備份檔路徑）。
    # 項目沒有 ReplaceArguments（缺少或未通過驗證的值）時回傳 needs-values，不備份、不 remove。
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][object[]]$Plan,
        [switch]$Replace,
        [string]$BackupRoot,
        [string]$UserMcpPath
    )

    $results = New-Object 'System.Collections.Generic.List[object]'
    $backupContext = New-ConfigBackupContext
    $backupPath = $null
    foreach ($item in $Plan) {
        if ($Replace -and $item.Action -eq 'differs') {
            $replaceArguments = Get-ClaudeProperty -Object $item -Name 'ReplaceArguments'
            if ($null -eq $replaceArguments) {
                $results.Add([pscustomobject]@{ Name = $item.Name; Status = 'needs-values'; Message = "$($item.Name) 與預期不同，但缺少或未通過驗證的值，無法取代；補上有效的值後重新執行" })
                continue
            }
            if (-not $PSCmdlet.ShouldProcess($item.Name, '取代 MCP 登記（使用者層）')) {
                $results.Add([pscustomobject]@{ Name = $item.Name; Status = 'whatif'; Message = '預演，未執行' })
                continue
            }
            try {
                if ($null -eq $backupPath) {
                    if ([string]::IsNullOrEmpty($BackupRoot) -or [string]::IsNullOrEmpty($UserMcpPath)) { throw '取代登記需要 BackupRoot 與 UserMcpPath，未備份，未取代。' }
                    $originalBytes = [IO.File]::ReadAllBytes($UserMcpPath)
                    $backupPath = Save-ConfigFileBackup -Context $backupContext -BackupRoot $BackupRoot -RelativePath 'claude\.claude.json' -Bytes $originalBytes -SourcePath $UserMcpPath -Operation 'mcp-replace'
                }
                $removed = Invoke-ClaudeCli -Arguments @('mcp', 'remove', $item.Name, '--scope', 'user')
                if ($null -eq $removed) { throw '找不到 claude 命令。' }
                if ($removed.ExitCode -ne 0) { throw ("移除舊登記失敗，結束碼 {0}：{1}" -f $removed.ExitCode, $removed.Output.Trim()) }
            }
            catch {
                $results.Add([pscustomobject]@{ Name = $item.Name; Status = 'failed'; Message = $_.Exception.Message })
                continue
            }
            try {
                $added = Invoke-ClaudeCli -Arguments $replaceArguments
                if ($null -eq $added) { throw '找不到 claude 命令。' }
                if ($added.ExitCode -ne 0) { throw ("結束碼 {0}：{1}" -f $added.ExitCode, $added.Output.Trim()) }
                $results.Add([pscustomobject]@{ Name = $item.Name; Status = 'replaced'; Message = '' })
            }
            catch {
                $results.Add([pscustomobject]@{ Name = $item.Name; Status = 'replace-failed'; Message = ("舊登記已移除，新登記失敗；備份檔：{0}；原因：{1}" -f $backupPath, $_.Exception.Message) })
            }
            continue
        }
        if ($item.Action -ne 'add') {
            $results.Add([pscustomobject]@{ Name = $item.Name; Status = $item.Action; Message = (Get-ClaudeMcpPlanMessage -Item $item) })
            continue
        }
        if (-not $PSCmdlet.ShouldProcess($item.Name, '登記 MCP 伺服器（使用者層）')) {
            $results.Add([pscustomobject]@{ Name = $item.Name; Status = 'whatif'; Message = '預演，未執行' })
            continue
        }
        try {
            $outcome = Invoke-ClaudeCli -Arguments $item.Arguments
            if ($null -eq $outcome) { throw '找不到 claude 命令。' }
            if ($outcome.ExitCode -ne 0) { throw ("結束碼 {0}：{1}" -f $outcome.ExitCode, $outcome.Output.Trim()) }
            $results.Add([pscustomobject]@{ Name = $item.Name; Status = 'added'; Message = '' })
        }
        catch {
            $results.Add([pscustomobject]@{ Name = $item.Name; Status = 'failed'; Message = $_.Exception.Message })
        }
    }
    return $results.ToArray()
}

function Get-ClaudeRequiredOfficialPlugin {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TemplatePath)

    if (-not (Test-Path -LiteralPath $TemplatePath -PathType Leaf)) { return @() }
    $template = ConvertFrom-ClaudeUserConfigJson -Text ([IO.File]::ReadAllText($TemplatePath)) -AsHashTable
    if ($template -isnot [System.Collections.IDictionary] -or -not $template.Contains('enabledPlugins')) { return @() }
    $plugins = $template['enabledPlugins']
    if ($plugins -isnot [System.Collections.IDictionary]) { return @() }
    $required = New-Object 'System.Collections.Generic.List[string]'
    foreach ($id in $plugins.Keys) {
        if ($plugins[$id] -is [bool] -and $plugins[$id] -and ([string]$id).EndsWith('@claude-plugins-official', [System.StringComparison]::OrdinalIgnoreCase)) {
            $required.Add([string]$id)
        }
    }
    return $required.ToArray()
}

function Install-ClaudeOfficialPlugin {
    [CmdletBinding(SupportsShouldProcess)]
    # SettingsPath：使用者的 settings.json。enabledPlugins 內該外掛被設為 false 時視為使用者的決定，不安裝也不啟用，回傳 user-disabled。
    param(
        [Parameter(Mandatory)][string]$PluginId,
        [string]$SettingsPath
    )

    $marketplaceName = 'claude-plugins-official'
    $skipped = $false
    if (-not [string]::IsNullOrEmpty($SettingsPath) -and (Test-ClaudePluginUserDisabled -SettingsPath $SettingsPath -PluginId $PluginId)) {
        return [pscustomobject]@{ Status = 'user-disabled'; Message = '' }
    }
    try {
        $marketplaces = Get-ClaudeList @('plugin', 'marketplace', 'list', '--json')
        $marketplaceFound = @($marketplaces | Where-Object { (Get-ClaudeProperty $_ 'name') -eq $marketplaceName }).Count -gt 0
        if (-not $marketplaceFound) {
            if ($PSCmdlet.ShouldProcess($marketplaceName, '新增官方 marketplace')) {
                $outcome = Invoke-ClaudeCli -Arguments @('plugin', 'marketplace', 'add', 'anthropics/claude-plugins-official')
                if ($null -eq $outcome -or $outcome.ExitCode -ne 0) { throw ("plugin marketplace add 失敗：{0}" -f $(if ($null -eq $outcome) { '找不到 claude 命令。' } else { $outcome.Output.Trim() })) }
            }
            else { $skipped = $true }
        }

        $plugins = Get-ClaudeList @('plugin', 'list', '--json')
        $installed = @($plugins | Where-Object { (Get-ClaudeProperty $_ 'id') -eq $PluginId })
        if ($installed.Count -eq 0) {
            if (-not $PSCmdlet.ShouldProcess($PluginId, '安裝外掛')) { return [pscustomobject]@{ Status = 'whatif'; Message = '預演，未執行' } }
            $outcome = Invoke-ClaudeCli -Arguments @('plugin', 'install', $PluginId, '--scope', 'user')
            if ($null -eq $outcome -or $outcome.ExitCode -ne 0) { throw ("plugin install 失敗：{0}" -f $(if ($null -eq $outcome) { '找不到 claude 命令。' } else { $outcome.Output.Trim() })) }
            return [pscustomobject]@{ Status = 'installed'; Message = '' }
        }
        if ((Get-ClaudeProperty $installed[0] 'enabled') -ne $true) {
            if (-not $PSCmdlet.ShouldProcess($PluginId, '啟用外掛')) { return [pscustomobject]@{ Status = 'whatif'; Message = '預演，未執行' } }
            $outcome = Invoke-ClaudeCli -Arguments @('plugin', 'enable', $PluginId)
            if ($null -eq $outcome -or $outcome.ExitCode -ne 0) { throw ("plugin enable 失敗：{0}" -f $(if ($null -eq $outcome) { '找不到 claude 命令。' } else { $outcome.Output.Trim() })) }
            return [pscustomobject]@{ Status = 'enabled'; Message = '' }
        }
        if ($skipped) { return [pscustomobject]@{ Status = 'whatif'; Message = '預演，未執行' } }
        return [pscustomobject]@{ Status = 'unchanged'; Message = '' }
    }
    catch {
        return [pscustomobject]@{ Status = 'failed'; Message = $_.Exception.Message }
    }
}

function Resolve-ConfigWriteTarget {
    # 決定要寫入的實際檔案。一般檔案為本身；符號連結（含連結鏈）解析到最後的目標檔案，寫入目標而不是以一般檔案取代連結；
    # 硬連結（LinkType 為 HardLink）原地寫入以保留連結關係。解析不到目標、目標不是檔案，或是無法解析目標的其他重分析點（例如雲端同步的預留位置）時 Ok 為 $false，Message 說明原因，呼叫端不得寫入。
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $result = [ordered]@{ Ok = $false; Path = $Path; InPlace = $false; Message = '' }
    $current = $Path
    try {
        for ($hop = 0; $hop -lt 16; $hop++) {
            $item = Get-Item -LiteralPath $current -Force -ErrorAction Stop
            if ($item.PSIsContainer) { $result.Message = "$current 是目錄，不是檔案"; return [pscustomobject]$result }
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
                $result.Ok = $true
                $result.Path = $current
                $result.InPlace = ([string]$item.LinkType -ceq 'HardLink')
                return [pscustomobject]$result
            }
            $target = @($item.Target) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -First 1
            if ($null -eq $target) { $result.Message = "$current 是無法解析目標的重分析點"; return [pscustomobject]$result }
            $targetPath = [string]$target
            if ($targetPath.StartsWith('\??\')) { $targetPath = $targetPath.Substring(4) }
            if (-not [IO.Path]::IsPathRooted($targetPath)) { $targetPath = Join-Path (Split-Path -Parent $current) $targetPath }
            $current = [IO.Path]::GetFullPath($targetPath)
        }
        $result.Message = "$Path 的連結層數過多"
    }
    catch { $result.Message = "無法解析 $Path 的連結目標：" + $_.Exception.Message }
    return [pscustomobject]$result
}

function Test-ConfigBytesEqual {
    param([AllowNull()][byte[]]$Left, [AllowNull()][byte[]]$Right)

    if ($null -eq $Left -or $null -eq $Right) { return ($null -eq $Left -and $null -eq $Right) }
    if ($Left.Length -ne $Right.Length) { return $false }
    return ([Convert]::ToBase64String($Left) -ceq [Convert]::ToBase64String($Right))
}

function New-ConfigBackupContext {
    # 一次執行共用一個備份目錄；目錄在第一次備份時才建立。
    return [pscustomobject]@{ Directory = $null }
}

function Save-ConfigFileBackup {
    # 把讀到的原檔位元組寫成備份（不是再從原檔複製，備份內容必為寫入計畫所依據的內容）。RelativePath 標示來源，
    # 同一個 Context 的各檔案放在同一個備份目錄下，manifest.txt 每個檔案追加一行。回傳備份檔的完整路徑，失敗時丟例外。
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$BackupRoot,
        [Parameter(Mandatory)][string]$RelativePath,
        # 0 位元組的原檔也要能備份：空陣列與 $null 都視為空內容。
        [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()][byte[]]$Bytes,
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$Operation
    )

    if ($null -eq $Bytes) { $Bytes = [byte[]]@() }
    if ($null -eq $Context.Directory) {
        $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
        $backupDirectory = Join-Path $BackupRoot $stamp
        $suffix = 0
        while (Test-Path -LiteralPath $backupDirectory) { $suffix++; $backupDirectory = Join-Path $BackupRoot ('{0}_{1}' -f $stamp, $suffix) }
        New-Item -ItemType Directory -Path $backupDirectory -Force | Out-Null
        $Context.Directory = $backupDirectory
    }
    $backupPath = Join-Path $Context.Directory $RelativePath
    $parent = Split-Path -Parent $backupPath
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    [IO.File]::WriteAllBytes($backupPath, $Bytes)
    if (-not (Test-Path -LiteralPath $backupPath -PathType Leaf)) { throw '備份檔寫入後不存在。' }
    $manifestLine = ((Get-Date -Format o) + " | $SourcePath | $Operation`n")
    [IO.File]::AppendAllText((Join-Path $Context.Directory 'manifest.txt'), $manifestLine, (New-Object System.Text.UTF8Encoding($false)))
    return $backupPath
}

function Write-ConfigFileGuarded {
    # 取代檔案前先重讀原檔並與讀取時的位元組比對：不同代表其他程式在這段時間改過它，不寫入，回傳 'changed'。
    # ExpectedBytes 為 $null 表示預期檔案不存在（建立新檔）：此時目標已存在也回傳 'changed'。
    # 預設寫暫存檔（建在實際目標旁）後取代；InPlace 時直接覆寫原檔（硬連結）。寫入後讀回比對，不符時丟例外。
    # 回傳 'written' 或 'changed'；其他失敗丟例外，暫存檔由本函式清除。
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowNull()][byte[]]$ExpectedBytes,
        [Parameter(Mandatory)][byte[]]$NewBytes,
        [switch]$InPlace
    )

    $currentBytes = $null
    if ([IO.File]::Exists($Path)) { $currentBytes = [IO.File]::ReadAllBytes($Path) }
    if (-not (Test-ConfigBytesEqual -Left $currentBytes -Right $ExpectedBytes)) { return 'changed' }
    if ($InPlace) {
        [IO.File]::WriteAllBytes($Path, $NewBytes)
    }
    else {
        $temporaryPath = $Path + '.tmp-' + [guid]::NewGuid().ToString('N')
        try {
            [IO.File]::WriteAllBytes($temporaryPath, $NewBytes)
            $recheckBytes = $null
            if ([IO.File]::Exists($Path)) { $recheckBytes = [IO.File]::ReadAllBytes($Path) }
            if (-not (Test-ConfigBytesEqual -Left $recheckBytes -Right $ExpectedBytes)) { return 'changed' }
            if ($null -eq $ExpectedBytes) {
                try { [IO.File]::Move($temporaryPath, $Path, $false) }
                catch [System.IO.IOException] { if ([IO.File]::Exists($Path)) { return 'changed' }; throw }
            }
            else { [IO.File]::Move($temporaryPath, $Path, $true) }
            $temporaryPath = $null
        }
        finally {
            if ($null -ne $temporaryPath -and (Test-Path -LiteralPath $temporaryPath)) { Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue }
        }
    }
    if (-not (Test-ConfigBytesEqual -Left ([IO.File]::ReadAllBytes($Path)) -Right $NewBytes)) { throw '寫入後讀回的內容與預期不同，請以備份還原。' }
    return 'written'
}

function Test-ClaudePluginUserDisabled {
    # settings.json 的 enabledPlugins 內該外掛被使用者設為 false（只有明確的布林 false 才算）。檔案不存在或無法讀取時為 $false。
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SettingsPath,
        [Parameter(Mandatory)][string]$PluginId
    )

    $settings = Read-ClaudeSettingsFile -Path $SettingsPath
    if (-not $settings.Exists -or $null -ne $settings.Error) { return $false }
    $pluginsProperty = $settings.Object.PSObject.Properties['enabledPlugins']
    if ($null -eq $pluginsProperty -or -not (Test-ClaudeUserConfigJsonObject $pluginsProperty.Value)) { return $false }
    $pluginProperty = $pluginsProperty.Value.PSObject.Properties[$PluginId]
    return ($null -ne $pluginProperty -and $pluginProperty.Value -is [bool] -and -not $pluginProperty.Value)
}

function Read-ClaudeSettingsFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $result = [pscustomobject]@{ Exists = $false; Object = $null; Error = $null; Bytes = $null }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $result }
    $result.Exists = $true
    try { $bytes = [IO.File]::ReadAllBytes($Path) }
    catch { $result.Error = 'parse'; return $result }
    $result.Bytes = $bytes
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $result.Error = 'bom'; return $result }
    try { $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes) }
    catch { $result.Error = 'encoding'; return $result }
    try { $document = ConvertFrom-ClaudeUserConfigJson -Text $text }
    catch { $result.Error = 'parse'; return $result }
    if (-not (Test-ClaudeUserConfigJsonObject $document)) { $result.Error = 'not-object'; return $result }
    $result.Object = $document
    return $result
}

function Merge-ClaudeSettingsObject {
    # 把範本物件合併進目標物件（就地修改目標）：只新增、不刪除、不改寫既有值。
    param(
        [Parameter(Mandatory)]$Target,
        [Parameter(Mandatory)]$Template,
        [string]$Path,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Changes
    )

    foreach ($templateProperty in $Template.PSObject.Properties) {
        $name = $templateProperty.Name
        $templateValue = $templateProperty.Value
        $childPath = if ([string]::IsNullOrEmpty($Path)) { $name } else { "$Path.$name" }
        $existingProperty = $Target.PSObject.Properties[$name]

        if ($null -eq $existingProperty) {
            $Target | Add-Member -NotePropertyName $name -NotePropertyValue (Copy-ClaudeUserConfigNode $templateValue)
            $Changes.Add([pscustomobject]@{ Kind = 'add'; Path = $childPath })
            continue
        }
        $existingValue = $existingProperty.Value

        if (Test-ClaudeUserConfigJsonObject $templateValue) {
            if (Test-ClaudeUserConfigJsonObject $existingValue) {
                Merge-ClaudeSettingsObject -Target $existingValue -Template $templateValue -Path $childPath -Changes $Changes
            }
            else { $Changes.Add([pscustomobject]@{ Kind = 'kept-differs'; Path = $childPath }) }
        }
        elseif ($templateValue -is [array]) {
            if ($existingValue -isnot [array]) {
                $Changes.Add([pscustomobject]@{ Kind = 'kept-differs'; Path = $childPath })
            }
            elseif (-not (Test-ClaudeUserConfigJsonEqual $existingValue $templateValue)) {
                $Changes.Add([pscustomobject]@{ Kind = 'kept-differs'; Path = $childPath })
            }
        }
        else {
            if (-not (Test-ClaudeUserConfigJsonEqual $existingValue $templateValue)) {
                $Changes.Add([pscustomobject]@{ Kind = 'kept-differs'; Path = $childPath })
            }
        }
    }
}

function Get-ClaudeSettingsPlan {
    [CmdletBinding()]
    param(
        [AllowNull()]$Existing,
        [Parameter(Mandatory)]$Template
    )

    if (-not (Test-ClaudeUserConfigJsonObject $Template)) { throw 'settings 範本必須是物件。' }
    if ($null -ne $Existing -and -not (Test-ClaudeUserConfigJsonObject $Existing)) { throw '既有 settings 必須是物件或 $null。' }
    $result = if ($null -eq $Existing) { [pscustomobject]@{} } else { Copy-ClaudeUserConfigNode $Existing }
    $changes = New-Object 'System.Collections.Generic.List[object]'
    Merge-ClaudeSettingsObject -Target $result -Template $Template -Path '' -Changes $changes
    return [pscustomobject]@{ Result = $result; Changes = $changes.ToArray() }
}

function Test-ClaudeSettingsPreserved {
    [CmdletBinding()]
    param(
        [AllowNull()]$Before,
        [AllowNull()]$After
    )

    # Before 的每個葉值在 After 同路徑皆存在且相等；陣列時 Before 的元素依序為 After 的前綴。After 可以多出鍵與陣列尾端項目。
    if ($null -eq $Before) { return $true }
    if (Test-ClaudeUserConfigJsonObject $Before) {
        if (-not (Test-ClaudeUserConfigJsonObject $After)) { return $false }
        foreach ($property in $Before.PSObject.Properties) {
            $afterProperty = $After.PSObject.Properties[$property.Name]
            if ($null -eq $afterProperty) { return $false }
            if (-not (Test-ClaudeSettingsPreserved -Before $property.Value -After $afterProperty.Value)) { return $false }
        }
        return $true
    }
    if ($Before -is [array]) {
        if ($After -isnot [array] -or $After.Count -lt $Before.Count) { return $false }
        for ($i = 0; $i -lt $Before.Count; $i++) {
            if (-not (Test-ClaudeUserConfigJsonEqual $Before[$i] $After[$i])) { return $false }
        }
        return $true
    }
    return (Test-ClaudeUserConfigJsonEqual $Before $After)
}

function Invoke-ClaudeSettingsApply {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$SettingsPath,
        [Parameter(Mandatory)][string]$TemplatePath,
        [Parameter(Mandatory)][string]$BackupRoot,
        [string[]]$ExcludePluginId = @()
    )

    # ExcludePluginId：本次不套用的 enabledPlugins 項目（例如該外掛本次安裝失敗），結果的 Skipped 列出實際略過的識別。
    $skippedPlugins = @()
    $outcome = { param($Status, $Changes, $BackupPath, $Message) [pscustomobject]@{ Status = $Status; Changes = @($Changes); BackupPath = $BackupPath; Message = $Message; Skipped = @($skippedPlugins) } }

    $template = Read-ClaudeSettingsFile -Path $TemplatePath
    if (-not $template.Exists -or $null -ne $template.Error) {
        $reason = if (-not $template.Exists) { '不存在' } else { $template.Error }
        return (& $outcome 'failed' @() $null "settings 範本無法使用：$reason")
    }
    $pluginsProperty = $template.Object.PSObject.Properties['enabledPlugins']
    if ($ExcludePluginId.Count -gt 0 -and $null -ne $pluginsProperty -and (Test-ClaudeUserConfigJsonObject $pluginsProperty.Value)) {
        foreach ($excludedId in $ExcludePluginId) {
            if ($null -ne $pluginsProperty.Value.PSObject.Properties[$excludedId]) {
                $pluginsProperty.Value.PSObject.Properties.Remove($excludedId)
                $skippedPlugins += $excludedId
            }
        }
        if (@($pluginsProperty.Value.PSObject.Properties).Count -eq 0) { $template.Object.PSObject.Properties.Remove('enabledPlugins') }
    }
    if (@($template.Object.PSObject.Properties).Count -eq 0) {
        return (& $outcome 'unchanged' @() $null '範本內容已全部略過，沒有要套用的項目')
    }

    $current = Read-ClaudeSettingsFile -Path $SettingsPath
    if ($null -ne $current.Error) {
        return (& $outcome 'refused' @() $null "settings.json 無法安全合併（原因：$($current.Error)），未寫入任何檔案")
    }

    try {
        $plan = Get-ClaudeSettingsPlan -Existing $(if ($current.Exists) { $current.Object } else { $null }) -Template $template.Object
        $changes = @($plan.Changes)
        $additions = @($changes | Where-Object { $_.Kind -eq 'add' })
        if ($current.Exists -and $additions.Count -eq 0) { return (& $outcome 'unchanged' $changes $null '') }

        # 沒有 -DateKind 的版本剖析既有檔案時會把日期樣式的字串轉成 DateTime，序列化時可能改寫格式；只有確定要改寫既有檔案時才拒絕。
        if ($current.Exists -and -not (Test-ClaudeUserConfigDateKindSupported)) {
            return (& $outcome 'refused' @() $null ("目前的 PowerShell {0} 沒有 ConvertFrom-Json 的 -DateKind（PowerShell 7.5 起提供），改寫既有的 settings.json 時無法保證日期樣式的字串不被改變，未寫入任何檔案。請升級到 PowerShell 7.5 以上（winget upgrade Microsoft.PowerShell）後重跑 Setup" -f $PSVersionTable.PSVersion))
        }

        $json = $plan.Result | ConvertTo-Json -Depth 32
        $reparsed = ConvertFrom-ClaudeUserConfigJson -Text $json
        $baseline = if ($current.Exists) { $current.Object } else { $template.Object }
        if (-not (Test-ClaudeSettingsPreserved -Before $baseline -After $reparsed)) {
            return (& $outcome 'failed' $changes $null '序列化後的內容驗證失敗（既有內容未完整保留），未寫入任何檔案')
        }
    }
    catch {
        return (& $outcome 'failed' @() $null ("合併失敗：{0}" -f $_.Exception.Message))
    }

    # 寫入目標：settings.json 是連結時寫入連結指向的實際檔案，不以一般檔案取代連結；解析不到時不寫入。
    $writePath = $SettingsPath
    $inPlace = $false
    if ($current.Exists) {
        $target = Resolve-ConfigWriteTarget -Path $SettingsPath
        if (-not $target.Ok) { return (& $outcome 'unresolved' $changes $null ("settings.json 的寫入目標無法確定，未寫入任何檔案：{0}" -f $target.Message)) }
        $writePath = $target.Path
        $inPlace = $target.InPlace
    }
    elseif ($null -ne (Get-Item -LiteralPath $SettingsPath -Force -ErrorAction SilentlyContinue)) {
        return (& $outcome 'unresolved' $changes $null 'settings.json 的位置已有項目但不是可讀的檔案（例如指向不存在目標的連結），未寫入任何檔案')
    }

    if (-not $PSCmdlet.ShouldProcess($SettingsPath, '套用 settings 範本')) {
        return (& $outcome 'whatif' $changes $null '預演，未寫入任何檔案')
    }

    $backupPath = $null
    try {
        $directory = Split-Path -Parent $writePath
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }

        if ($current.Exists) {
            $backupPath = Save-ConfigFileBackup -Context (New-ConfigBackupContext) -BackupRoot $BackupRoot -RelativePath 'settings.json' -Bytes $current.Bytes -SourcePath $SettingsPath -Operation '套用 settings 範本'
        }
        $newBytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($json)
        $writeStatus = Write-ConfigFileGuarded -Path $writePath -ExpectedBytes $current.Bytes -NewBytes $newBytes -InPlace:$inPlace
        if ($writeStatus -ceq 'changed') {
            return (& $outcome 'changed' $changes $backupPath 'settings.json 在讀取之後被其他程式改動，為避免遺失該次變更，未寫入。請確認沒有其他 Claude Code 程式正在寫入該檔後重跑 Setup')
        }
    }
    catch {
        return (& $outcome 'failed' $changes $backupPath ("寫入失敗：{0}" -f $_.Exception.Message))
    }
    $status = if ($current.Exists) { 'merged' } else { 'created' }
    return (& $outcome $status $changes $backupPath '')
}

function Get-WslStatus {
    [CmdletBinding()]
    param([string]$WslPath)

    # 只用結束碼判定（wsl 輸出為 UTF-16，不解析）；--status 不啟動發行版。
    if ([string]::IsNullOrEmpty($WslPath)) {
        $command = Get-Command -Name 'wsl' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $command) { return 'missing' }
        $WslPath = $command.Source
    }
    if (-not (Test-Path -LiteralPath $WslPath -PathType Leaf)) { return 'missing' }
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $WslPath --status *> $null
        if ($LASTEXITCODE -eq 0) { return 'ok' }
        return 'missing'
    }
    catch { return 'missing' }
    finally { $ErrorActionPreference = $previousPreference }
}

function Get-TcpPortOpenMap {
    # 同時對指定主機（預設 127.0.0.1）的多個連接埠發起連線，再一次等待；不送任何請求內容。回傳 連接埠 → 是否可連線 的 hashtable。
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int[]]$Port,
        [int]$TimeoutMs = 500,
        [string]$HostName = '127.0.0.1'
    )

    $clients = @{}
    $tasks = @{}
    $map = @{}
    try {
        foreach ($item in $Port) {
            $client = New-Object System.Net.Sockets.TcpClient
            $clients[$item] = $client
            $tasks[$item] = $client.ConnectAsync($HostName, $item)
        }
        # 連線被拒的埠會使 WaitAll 擲出 AggregateException；各埠的結果在下方逐一以 Task.Status 判定，這裡的例外不需處理。
        try { [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($tasks.Values), $TimeoutMs) }
        catch { $null = $_ }
        foreach ($item in $Port) {
            $map[$item] = ($tasks[$item].Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) -and $clients[$item].Connected
        }
    }
    finally {
        foreach ($client in $clients.Values) { $client.Dispose() }
    }
    return $map
}

function Test-TcpPortOpen {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Port,
        [int]$TimeoutMs = 500
    )

    return [bool](Get-TcpPortOpenMap -Port @($Port) -TimeoutMs $TimeoutMs)[$Port]
}

# 以下三個函式是步驟的實際內容：Setup 的官方外掛與 settings.json 兩步、Register-McpServer.ps1 的 Claude MCP 登記各自呼叫並以 try/catch 包住，
# 略過條件以例外回報，輸出與判定在此，使邏輯可在不需系統管理員的測試中驗證。

function Invoke-ClaudeOfficialPluginStep {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$SettingsTemplatePath,
        # 使用者的 settings.json；enabledPlugins 內被設為 false 的外掛不安裝也不啟用，只回報。
        [string]$SettingsPath
    )

    if ($null -eq (Get-Command -Name 'claude' -CommandType Application -ErrorAction SilentlyContinue)) { throw '找不到 claude CLI，略過官方外掛安裝。' }
    $pluginIds = @(Get-ClaudeRequiredOfficialPlugin -TemplatePath $SettingsTemplatePath)
    if ($pluginIds.Count -eq 0) {
        Write-Host '  官方外掛：範本不存在或沒有必裝的官方外掛，無動作。' -ForegroundColor DarkGray
        return @()
    }
    $results = New-Object 'System.Collections.Generic.List[object]'
    foreach ($pluginId in $pluginIds) {
        $result = Install-ClaudeOfficialPlugin -PluginId $pluginId -SettingsPath $SettingsPath -WhatIf:$WhatIfPreference
        switch ($result.Status) {
            'failed' { Write-Warning ("官方外掛 {0} 處理失敗：{1}" -f $pluginId, $result.Message) }
            'whatif' { Write-Host ("  官方外掛 {0}：預演，未執行" -f $pluginId) }
            'user-disabled' { Write-Host ("  官方外掛 {0}：你已在 settings.json 的 enabledPlugins 設為 false，Setup 不安裝也不啟用；要使用時自行改回 true" -f $pluginId) -ForegroundColor DarkGray }
            default { Write-Host ("  ✅  官方外掛 {0}：{1}" -f $pluginId, $result.Status) -ForegroundColor DarkGreen }
        }
        $results.Add([pscustomobject]@{ PluginId = $pluginId; Status = $result.Status; Message = $result.Message })
    }
    return $results.ToArray()
}

function Invoke-ClaudeSettingsStep {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$SettingsPath,
        [Parameter(Mandatory)][string]$TemplatePath,
        [Parameter(Mandatory)][string]$BackupRoot
    )

    if ($null -eq (Get-Command -Name 'claude' -CommandType Application -ErrorAction SilentlyContinue)) { throw '找不到 claude CLI，略過 settings.json 合併（避免在外掛未安裝時寫入 enabledPlugins）。' }
    if (-not (Test-Path -LiteralPath $TemplatePath -PathType Leaf)) { throw "找不到 settings 範本 $TemplatePath，略過 settings.json 合併。" }

    # 範本內尚未安裝的外掛（外掛步驟失敗或略過）不寫入 enabledPlugins，避免 settings.json 啟用一個不存在的外掛；重跑 Setup 會在補裝後補上。
    # 預演時外掛本來就尚未安裝，不做這項篩選，讓預演列出完整的將新增項目。
    $excludedPluginIds = @()
    $pluginCheckNote = $null
    if (-not $WhatIfPreference) {
        $templateRead = Read-ClaudeSettingsFile -Path $TemplatePath
        $templatePluginIds = @()
        if ($templateRead.Exists -and $null -eq $templateRead.Error) {
            $templatePluginsProperty = $templateRead.Object.PSObject.Properties['enabledPlugins']
            if ($null -ne $templatePluginsProperty -and (Test-ClaudeUserConfigJsonObject $templatePluginsProperty.Value)) {
                $templatePluginIds = @($templatePluginsProperty.Value.PSObject.Properties | ForEach-Object { $_.Name })
            }
        }
        if ($templatePluginIds.Count -gt 0) {
            try {
                $installedPlugins = Get-ClaudeList @('plugin', 'list', '--json')
                $installedPluginIds = @(foreach ($installedPlugin in $installedPlugins) { Get-ClaudeProperty $installedPlugin 'id' })
                # 使用者在 settings.json 設為 false 的外掛不算安裝失敗：合併不會改它的值，不需要警告。
                $excludedPluginIds = @($templatePluginIds | Where-Object { $installedPluginIds -cnotcontains $_ -and -not (Test-ClaudePluginUserDisabled -SettingsPath $SettingsPath -PluginId $_) })
            }
            catch {
                $excludedPluginIds = @($templatePluginIds | Where-Object { -not (Test-ClaudePluginUserDisabled -SettingsPath $SettingsPath -PluginId $_) })
                $pluginCheckNote ='無法讀取已安裝的外掛清單（' + $_.Exception.Message + '）'
            }
        }
    }
    $result = Invoke-ClaudeSettingsApply -SettingsPath $SettingsPath -TemplatePath $TemplatePath -BackupRoot $BackupRoot -ExcludePluginId $excludedPluginIds -WhatIf:$WhatIfPreference
    foreach ($skippedId in @($result.Skipped)) {
        $reason = if ($null -ne $pluginCheckNote) { $pluginCheckNote } else { '外掛尚未安裝' }
        Write-Warning ("settings.json 略過 enabledPlugins 的 {0}：{1}。請先處理上方外掛安裝的失敗訊息，修正後重跑 Setup。" -f $skippedId, $reason)
    }
    switch ($result.Status) {
        'refused' { Write-Warning $result.Message }
        'failed' { Write-Warning $result.Message }
        'changed' { Write-Warning $result.Message }
        'unresolved' { Write-Warning $result.Message }
        'unchanged' {
            if (@($result.Skipped).Count -gt 0) { Write-Host '  settings.json：範本內沒有可套用的項目（上方略過的外掛尚未安裝），無變更' -ForegroundColor DarkGray }
            else { Write-Host '  settings.json：已含範本的共用設定，無變更' -ForegroundColor DarkGray }
        }
        'whatif' { Write-Host '  settings.json：預演，未寫入任何檔案' }
        'created' { Write-Host '  ✅  settings.json：已依範本建立' -ForegroundColor DarkGreen }
        default { Write-Host '  ✅  settings.json：已合併範本的共用設定（只新增缺少的項目）' -ForegroundColor DarkGreen }
    }
    foreach ($change in @($result.Changes)) {
        if ($change.Kind -eq 'add') { Write-Host ("    新增：{0}" -f $change.Path) }
        else { Write-Host ("    保留使用者值（與範本不同）：{0}" -f $change.Path) -ForegroundColor DarkGray }
    }
    if (-not [string]::IsNullOrEmpty($result.BackupPath)) { Write-Host ("    原檔備份：{0}" -f $result.BackupPath) }
    return $result
}

function Invoke-ClaudeMcpStep {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$McpTemplatePath,
        [Parameter(Mandatory)][string]$UserMcpPath,
        [AllowNull()][AllowEmptyString()][string]$InfraLabDistro,
        [AllowNull()][AllowEmptyString()][string]$InfraLabWslRepo,
        # 只處理指定的群組：mcp-lab（範本中 type 為 http 的 11 個伺服器）與 infra-lab（stdio 的 infra-lab）；省略時處理範本全部。
        [ValidateSet('mcp-lab', 'infra-lab')][string[]]$Group = @(),
        # mcp-lab（http 伺服器）的主機，預設 127.0.0.1。
        [string]$HttpHost = '127.0.0.1',
        # 已登記但與預期不同的項目改用預期內容（先備份到 BackupRoot）。
        [switch]$Replace,
        [string]$BackupRoot
    )

    if ($null -eq (Get-Command -Name 'claude' -CommandType Application -ErrorAction SilentlyContinue)) { throw '找不到 claude CLI，略過 MCP 登記。' }
    $template = @(Read-ClaudeMcpTemplate -Path $McpTemplatePath)
    if ($Group.Count -gt 0) {
        $template = @($template | Where-Object { ($Group -contains 'mcp-lab' -and $_.Type -eq 'http') -or ($Group -contains 'infra-lab' -and $_.Type -eq 'stdio') })
    }
    $registered = Get-ClaudeUserMcpServer -Path $UserMcpPath
    if ($null -ne $registered.Error) { throw ("使用者層登記檔無法讀取（原因：{0}），略過 MCP 登記。" -f $registered.Error) }
    $plan = @(Get-ClaudeMcpPlan -Template $template -Existing $registered.Servers -Distro $InfraLabDistro -WslRepo $InfraLabWslRepo -HttpHost $HttpHost)
    $results = @(Invoke-ClaudeMcpRegister -Plan $plan -Replace:$Replace -BackupRoot $BackupRoot -UserMcpPath $UserMcpPath -WhatIf:$WhatIfPreference)
    foreach ($result in $results) {
        switch ($result.Status) {
            'added' { Write-Host ("  ✅  MCP 登記：{0}" -f $result.Name) -ForegroundColor DarkGreen }
            'whatif' { Write-Host ("  MCP 登記（預演，未執行）：{0}" -f $result.Name) }
            'replaced' { Write-Host ("  ✅  MCP 登記已取代為預期內容：{0}" -f $result.Name) -ForegroundColor DarkGreen }
            'replace-failed' { Write-Warning ("MCP 登記取代失敗：{0}：{1}" -f $result.Name, $result.Message) }
            'failed' { Write-Warning ("MCP 登記失敗：{0}：{1}" -f $result.Name, $result.Message) }
            'differs' { Write-Warning $result.Message }
            'needs-values' { Write-Warning $result.Message }
        }
    }
    $unchangedCount = @($results | Where-Object { $_.Status -eq 'unchanged' }).Count
    if ($unchangedCount -gt 0) { Write-Host ("  MCP 登記：{0} 項已登記且與範本相符" -f $unchangedCount) -ForegroundColor DarkGray }
    if (@($results | Where-Object { $_.Status -eq 'added' }).Count -gt 0) { Write-Host '  新登記的 MCP 需要重新啟動 Claude Code 的 Session 才會載入。' }
    return $results
}
