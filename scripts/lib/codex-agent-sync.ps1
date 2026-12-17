#Requires -Version 7.0
# Codex agent 定義（agents\codex\<name>.toml）的產生器函式庫。
# 來源是 agents\shared\<name>.md（YAML 風格 frontmatter 加 Markdown 本文），輸出是 Codex 讀取的 toml。
# 本檔只定義函式，不寫全域狀態、不呼叫 git、不讀取環境變數。hook 入口在 .githooks\Update-CodexAgents.ps1。

function Get-CodexAgentSourceDirectory {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RepoRoot)

    return (Join-Path $RepoRoot 'agents\shared')
}

function Get-CodexAgentGeneratedDirectory {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RepoRoot)

    return (Join-Path $RepoRoot 'agents\codex')
}

function Read-CodexAgentSource {
    [CmdletBinding(DefaultParameterSetName = 'Path')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path')][string]$Path,
        [Parameter(Mandatory, ParameterSetName = 'Text')][string]$Name,
        [Parameter(Mandatory, ParameterSetName = 'Text')][AllowEmptyString()][string]$Text
    )

    # 讀取來源 .md，回傳 name、description、audience、body。frontmatter 只允許這三個鍵，缺鍵、多鍵、
    # audience 不是 agent 或 human、name 與主檔名不同、本文空白都拋錯，訊息含檔名。
    if ($PSCmdlet.ParameterSetName -ceq 'Path') {
        $label = [IO.Path]::GetFileName($Path)
        $expectedName = [IO.Path]::GetFileNameWithoutExtension($Path)
        $raw = (New-Object System.Text.UTF8Encoding -ArgumentList @($false)).GetString([IO.File]::ReadAllBytes($Path))
    }
    else {
        $label = $Name + '.md'
        $expectedName = $Name
        $raw = $Text
    }
    if ($raw.Length -gt 0 -and $raw[0] -eq [char]0xFEFF) { $raw = $raw.Substring(1) }
    $lines = $raw.Replace("`r`n", "`n").Replace("`r", "`n").Split("`n")
    if ($lines.Count -eq 0 -or $lines[0].Trim() -cne '---') { throw ($label + '：第一行必須是 frontmatter 的開頭 ---') }
    $closeIndex = -1
    for ($i = 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim() -ceq '---') { $closeIndex = $i; break }
    }
    if ($closeIndex -lt 0) { throw ($label + '：frontmatter 沒有結尾的 ---') }

    $allowedKeys = @('name', 'description', 'audience')
    $values = @{}
    for ($i = 1; $i -lt $closeIndex; $i++) {
        $line = $lines[$i]
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $match = [regex]::Match($line, '^([A-Za-z0-9_-]+):\s*(.*?)\s*$')
        if (-not $match.Success) { throw ($label + '：frontmatter 第 ' + ($i + 1) + ' 行不是 key: value 格式') }
        $key = $match.Groups[1].Value
        if ($allowedKeys -cnotcontains $key) { throw ($label + '：frontmatter 只允許 ' + ($allowedKeys -join '、') + '，發現 ' + $key) }
        if ($values.ContainsKey($key)) { throw ($label + '：frontmatter 的 ' + $key + ' 重複') }
        $values[$key] = $match.Groups[2].Value
    }
    foreach ($key in $allowedKeys) {
        if (-not $values.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($values[$key])) { throw ($label + '：frontmatter 缺少 ' + $key) }
    }
    if (@('agent', 'human') -cnotcontains $values['audience']) { throw ($label + '：audience 必須為 agent 或 human') }
    if ($values['name'] -cne $expectedName) { throw ($label + '：name（' + $values['name'] + '）必須等於檔名主檔名（' + $expectedName + '）') }

    # 結尾 --- 是最後一行時沒有本文；不可直接取範圍，PowerShell 會把遞減的範圍反向取回 --- 本身。
    $bodyLines = @()
    if ($closeIndex + 1 -lt $lines.Count) { $bodyLines = @($lines[($closeIndex + 1)..($lines.Count - 1)]) }
    $body = ($bodyLines -join "`n").TrimStart("`n").TrimEnd()
    if ([string]::IsNullOrWhiteSpace($body)) { throw ($label + '：本文空白') }
    return [pscustomobject]@{ name = $values['name']; description = $values['description']; audience = $values['audience']; body = $body }
}

function ConvertTo-CodexTomlBasicString {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Value, [Parameter(Mandatory)][string]$Label)

    # 單行基本字串：\ 轉 \\，" 轉 \"。CR、LF、Tab 以外的 U+0000 至 U+001F 不允許，拋錯。
    if ([regex]::IsMatch($Value, '[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]')) { throw ($Label + ' 含不允許的控制字元') }
    if ($Value.Contains("`r") -or $Value.Contains("`n") -or $Value.Contains("`t")) { throw ($Label + ' 不得含換行或 Tab') }
    return ('"' + $Value.Replace('\', '\\').Replace('"', '\"') + '"')
}

function ConvertTo-CodexAgentToml {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Source)

    # 依固定格式輸出 toml 文字（LF 換行）。頂層鍵恰為 name、description、developer_instructions，不加檔頭註解。
    $nameText = ConvertTo-CodexTomlBasicString -Value $Source.name -Label ($Source.name + ' 的 name')
    $descriptionText = ConvertTo-CodexTomlBasicString -Value $Source.description -Label ($Source.name + ' 的 description')
    $body = ([string]$Source.body).Replace("`r`n", "`n").Replace("`r", "`n").TrimEnd()
    if ([regex]::IsMatch($body, '[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]')) { throw ($Source.name + ' 的本文含不允許的控制字元') }
    # 多行基本字串：先轉反斜線，再逐字跳脫引號，使輸出文字中不出現連續三個引號字元（含跳脫序列的引號），
    # 結尾的 """ 以外沒有可被逐行比對誤判為字串結尾的位置。
    $builder = New-Object System.Text.StringBuilder
    $quoteRun = 0
    foreach ($ch in $body.Replace('\', '\\').ToCharArray()) {
        if ($ch -ne [char]'"') {
            $quoteRun = 0
            [void]$builder.Append($ch)
            continue
        }
        if ($quoteRun -ge 2) {
            [void]$builder.Append('\"')
            $quoteRun = 1
        }
        else {
            [void]$builder.Append('"')
            $quoteRun++
        }
    }
    $escapedBody = $builder.ToString()
    $lines = @(
        ('name = ' + $nameText),
        ('description = ' + $descriptionText),
        ('# doc-meta: audience = "' + $Source.audience + '"'),
        'developer_instructions = """',
        $escapedBody,
        '"""'
    )
    return (($lines -join "`n") + "`n")
}

function ConvertTo-CodexAgentFileBytes {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text)

    # UTF-8 無 BOM、CRLF，與 .gitattributes 的 eol=crlf 檢出結果一致。
    $normalized = $Text.Replace("`r`n", "`n").Replace("`n", "`r`n")
    return (New-Object System.Text.UTF8Encoding -ArgumentList @($false)).GetBytes($normalized)
}

function Read-CodexAgentGeneratedText {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    # 讀不到回傳 $null；CRLF 與 LF 視為相同。
    try {
        if (-not [IO.File]::Exists($Path)) { return $null }
        $text = (New-Object System.Text.UTF8Encoding -ArgumentList @($false)).GetString([IO.File]::ReadAllBytes($Path))
        if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
        return $text.Replace("`r`n", "`n")
    }
    catch { return $null }
}

function Sync-CodexAgentGeneratedFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Sources,
        [Parameter(Mandatory)][string]$OutputDirectory,
        [switch]$CheckOnly
    )

    # 每個來源與 <OutputDirectory>\<name>.toml 比對，不一致時寫檔；刪除輸出目錄內沒有對應來源的 *.toml。
    # 回傳 path 與 action（created、updated、removed）清單。-CheckOnly 只回傳差異不寫檔。
    # Sources 為空時拋錯，不刪除任何檔，避免來源讀取失敗被當成「全部都沒有來源」而清空輸出。
    if (@($Sources).Count -eq 0) { throw '沒有任何 Codex agent 來源，不產生也不刪除任何檔案。' }
    # 先全部轉換，任一來源有問題時整批拋錯，不留下寫到一半的結果。
    $planned = @(foreach ($source in $Sources) { [pscustomobject]@{ name = $source.name; text = (ConvertTo-CodexAgentToml -Source $source) } })
    $duplicates = @($planned | Group-Object -Property name | Where-Object { $_.Count -gt 1 })
    if ($duplicates.Count -gt 0) { throw ('Codex agent 來源的 name 重複：' + (($duplicates | ForEach-Object { $_.Name }) -join '、')) }

    $changes = New-Object 'System.Collections.Generic.List[object]'
    if (-not (Test-Path -LiteralPath $OutputDirectory -PathType Container)) {
        if (-not $CheckOnly) { $null = New-Item -ItemType Directory -Path $OutputDirectory -Force }
    }
    foreach ($item in $planned) {
        $path = Join-Path $OutputDirectory ($item.name + '.toml')
        $existing = Read-CodexAgentGeneratedText -Path $path
        if ($null -ne $existing -and $existing -ceq $item.text) { continue }
        $changes.Add([pscustomobject]@{ path = $path; action = $(if ([IO.File]::Exists($path)) { 'updated' } else { 'created' }) })
        if (-not $CheckOnly) { [IO.File]::WriteAllBytes($path, (ConvertTo-CodexAgentFileBytes -Text $item.text)) }
    }
    if (Test-Path -LiteralPath $OutputDirectory -PathType Container) {
        $expectedNames = @($planned | ForEach-Object { $_.name + '.toml' })
        foreach ($file in @(Get-ChildItem -LiteralPath $OutputDirectory -Filter '*.toml' -File)) {
            if ($expectedNames -ccontains $file.Name) { continue }
            $changes.Add([pscustomobject]@{ path = $file.FullName; action = 'removed' })
            if (-not $CheckOnly) { Remove-Item -LiteralPath $file.FullName -Force }
        }
    }
    return @($changes.ToArray())
}
