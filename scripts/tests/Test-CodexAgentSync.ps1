#Requires -Version 7.0
<#
.SYNOPSIS
Codex agent 定義產生器的測試（scripts\lib\codex-agent-sync.ps1 與 .githooks\Update-CodexAgents.ps1）。

.DESCRIPTION
轉換與比對的案例在系統暫存目錄的假 repo 內執行；-FromIndex 案例在暫存目錄內建立臨時 git repo。
最後一組案例讀真實 repo 的 agents\shared 與 agents\codex，確認進版控的產生檔與來源一致。
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent $scriptsRoot
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $scriptsRoot 'lib\codex-agent-sync.ps1')
$hookPath = Join-Path $repoRoot '.githooks\Update-CodexAgents.ps1'
$hostPath = [Environment]::ProcessPath

function New-SourceText {
    param([string]$Name = 'alpha', [string]$Description = '測試用角色', [string]$Audience = 'human', [string]$Body = "你是測試角色。`n`n## 區段`n`n內容。")
    return ("---`nname: " + $Name + "`ndescription: " + $Description + "`naudience: " + $Audience + "`n---`n" + $Body + "`n")
}

function New-AgentRepo {
    param([string]$Name, [hashtable]$Sources = @{ alpha = (New-SourceText) })
    # 假 repo 根目錄，agents\shared 內依 Sources 寫入 <name>.md。
    $root = New-TestDirectory -Name $Name
    foreach ($key in $Sources.Keys) { Write-TestUtf8 -Path (Join-Path $root ('agents\shared\' + $key + '.md')) -Text $Sources[$key] }
    return $root
}

function Get-TopLevelKey {
    param([string]$Toml)
    # 與 .githooks\Update-Docs.ps1 的 Assert-CodexTomlTopLevelKey 同規則：多行字串內不參與判定。
    $keys = @()
    $inMultiline = $false
    foreach ($line in $Toml.Replace("`r`n", "`n").Split("`n")) {
        if ($inMultiline) {
            if ($line -match '"""') { $inMultiline = $false }
            continue
        }
        if ($line -match '^\s*([A-Za-z0-9_-]+)\s*=\s*(.*)$') {
            $keys += $matches[1]
            if (($matches[2] -like '"""*') -and ($matches[2] -notmatch '""".*"""')) { $inMultiline = $true }
        }
    }
    return $keys
}

function Read-TomlMultilineBody {
    param([string]$Toml)
    # 只還原本產生器輸出的格式：developer_instructions 多行基本字串，跳脫只有 \\ 與 \"，由左而右逐一還原。
    $text = $Toml.Replace("`r`n", "`n")
    $start = $text.IndexOf("developer_instructions = `"`"`"`n")
    if ($start -lt 0) { throw '找不到 developer_instructions' }
    $content = $text.Substring($start + 'developer_instructions = """'.Length + 1)
    $end = $content.LastIndexOf("`n`"`"`"`n")
    if ($end -lt 0) { throw '找不到結尾的 """' }
    $content = $content.Substring(0, $end)
    return [regex]::Replace($content, '\\(["\\])', '$1')
}

try {
    Test-Case 'SYNC-FORMAT 產生格式：三個頂層鍵、doc-meta 行、CRLF、UTF-8 無 BOM、結尾為本文加換行加三個引號' {
        $root = New-AgentRepo -Name 'format'
        $source = Read-CodexAgentSource -Path (Join-Path $root 'agents\shared\alpha.md')
        $changes = @(Sync-CodexAgentGeneratedFile -Sources @($source) -OutputDirectory (Get-CodexAgentGeneratedDirectory -RepoRoot $root))
        Assert-Equal 1 $changes.Count
        Assert-Equal 'created' $changes[0].action
        $bytes = [IO.File]::ReadAllBytes($changes[0].path)
        Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) '不得有 BOM'
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        Assert-True ($text.EndsWith("內容。`r`n`"`"`"`r`n")) '結尾格式不符'
        Assert-True (-not [regex]::IsMatch($text, '(?<!\r)\n')) '換行必須全為 CRLF'
        Assert-Equal @('name', 'description', 'developer_instructions') @(Get-TopLevelKey -Toml $text)
        Assert-True ($text.Contains('# doc-meta: audience = "human"')) '缺少 doc-meta 行'
        Assert-True ($text.StartsWith('name = "alpha"')) '第一行應為 name'
    }
    Test-Case 'SYNC-ROUNDTRIP 本文含反斜線與三個引號時來回轉換內容不變，頂層鍵仍為三個' {
        $body = "路徑 C:\dir\file 與 `"`"`" 三引號`n    \n 跳脫字樣`n行尾反斜線 \`n`"`"`"`"`n五個 `"`"`"`"`" 引號與反斜線加引號 \`"`"`n結尾"
        $source = [pscustomobject]@{ name = 'alpha'; description = 'd'; audience = 'agent'; body = $body }
        $toml = ConvertTo-CodexAgentToml -Source $source
        Assert-Equal @('name', 'description', 'developer_instructions') @(Get-TopLevelKey -Toml $toml)
        Assert-Equal $body (Read-TomlMultilineBody -Toml $toml)
        $inner = $toml.Substring($toml.IndexOf('developer_instructions = """') + 'developer_instructions = """'.Length)
        $inner = $inner.Substring(0, $inner.LastIndexOf("`n`"`"`""))
        Assert-True (-not $inner.Contains('"""')) '多行字串內不得出現連續三個引號字元'
    }
    Test-Case 'SYNC-DESCRIPTION-ESCAPE description 內的引號與反斜線依基本字串跳脫' {
        $source = [pscustomobject]@{ name = 'alpha'; description = 'say "hi" \ ok'; audience = 'human'; body = 'b' }
        $toml = ConvertTo-CodexAgentToml -Source $source
        Assert-True ($toml.Contains('description = "say \"hi\" \\ ok"')) ('description 跳脫不符：' + $toml)
    }
    Test-Case 'SYNC-CONTROL-CHAR name 或 description 含控制字元時拋錯' {
        $null = Assert-Throws -Script { ConvertTo-CodexAgentToml -Source ([pscustomobject]@{ name = 'alpha'; description = ("a" + [char]1 + "b"); audience = 'human'; body = 'b' }) } -MessageContains '控制字元'
        $null = Assert-Throws -Script { ConvertTo-CodexAgentToml -Source ([pscustomobject]@{ name = 'alpha'; description = "a`nb"; audience = 'human'; body = 'b' }) } -MessageContains '換行'
    }
    Test-Case 'SYNC-IDEMPOTENT 內容一致時不改檔；CRLF 與 LF 視為相同' {
        $root = New-AgentRepo -Name 'idem'
        $output = Get-CodexAgentGeneratedDirectory -RepoRoot $root
        $source = Read-CodexAgentSource -Path (Join-Path $root 'agents\shared\alpha.md')
        $null = Sync-CodexAgentGeneratedFile -Sources @($source) -OutputDirectory $output
        Assert-Equal 0 @(Sync-CodexAgentGeneratedFile -Sources @($source) -OutputDirectory $output).Count
        $path = Join-Path $output 'alpha.toml'
        [IO.File]::WriteAllText($path, [IO.File]::ReadAllText($path).Replace("`r`n", "`n"))
        Assert-Equal 0 @(Sync-CodexAgentGeneratedFile -Sources @($source) -OutputDirectory $output -CheckOnly).Count 'LF 版本應視為相同'
    }
    Test-Case 'SYNC-CHECKONLY -CheckOnly 只回傳差異不寫檔' {
        $root = New-AgentRepo -Name 'checkonly'
        $output = Get-CodexAgentGeneratedDirectory -RepoRoot $root
        $source = Read-CodexAgentSource -Path (Join-Path $root 'agents\shared\alpha.md')
        $changes = @(Sync-CodexAgentGeneratedFile -Sources @($source) -OutputDirectory $output -CheckOnly)
        Assert-Equal 'created' $changes[0].action
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $output 'alpha.toml'))) '-CheckOnly 不得寫檔'
    }
    Test-Case 'SYNC-REMOVE-ORPHAN 輸出目錄內沒有來源的 toml 被刪除，其他副檔名不動' {
        $root = New-AgentRepo -Name 'orphan'
        $output = Get-CodexAgentGeneratedDirectory -RepoRoot $root
        Write-TestUtf8 -Path (Join-Path $output 'stale.toml') -Text 'name = "stale"'
        Write-TestUtf8 -Path (Join-Path $output 'note.txt') -Text 'keep'
        $source = Read-CodexAgentSource -Path (Join-Path $root 'agents\shared\alpha.md')
        $changes = @(Sync-CodexAgentGeneratedFile -Sources @($source) -OutputDirectory $output)
        Assert-True (@($changes | Where-Object { $_.action -ceq 'removed' }).Count -eq 1) '應刪除一個無來源的 toml'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $output 'stale.toml'))) 'stale.toml 應被刪除'
        Assert-True (Test-Path -LiteralPath (Join-Path $output 'note.txt')) '非 toml 不得被刪除'
    }
    Test-Case 'SYNC-EMPTY-SOURCES Sources 為空時拋錯且不刪除任何檔' {
        $root = New-AgentRepo -Name 'emptysrc'
        $output = Get-CodexAgentGeneratedDirectory -RepoRoot $root
        Write-TestUtf8 -Path (Join-Path $output 'keep.toml') -Text 'name = "keep"'
        $null = Assert-Throws -Script { Sync-CodexAgentGeneratedFile -Sources @() -OutputDirectory $output }
        Assert-True (Test-Path -LiteralPath (Join-Path $output 'keep.toml')) 'keep.toml 不得被刪除'
    }
    Test-Case 'SOURCE-INVALID frontmatter 缺鍵、多鍵、audience 非法、name 與檔名不同、本文空白、缺結尾都拋錯且訊息含檔名' {
        $cases = @(
            @{ text = "---`nname: alpha`naudience: human`n---`nbody`n"; contains = '缺少 description' },
            @{ text = "---`nname: alpha`ndescription: d`naudience: human`nextra: x`n---`nbody`n"; contains = '只允許' },
            @{ text = (New-SourceText -Audience 'robot'); contains = 'audience' },
            @{ text = (New-SourceText -Name 'other'); contains = '檔名主檔名' },
            @{ text = "---`nname: alpha`ndescription: d`naudience: human`n---`n`n  `n"; contains = '本文空白' },
            @{ text = "---`nname: alpha`ndescription: d`naudience: human`n---"; contains = '本文空白' },
            @{ text = "---`nname: alpha`ndescription: d`naudience: human`nbody`n"; contains = '結尾' },
            @{ text = "name: alpha`nbody`n"; contains = '開頭' }
        )
        foreach ($case in $cases) {
            $caught = Assert-Throws -Script { Read-CodexAgentSource -Name 'alpha' -Text $case.text } -MessageContains $case.contains
            Assert-True ($caught.Message.Contains('alpha.md')) ('訊息應含檔名：' + $caught.Message)
        }
    }
    Test-Case 'SOURCE-VALID 合法來源讀出三個欄位與本文，本文去除前導空行與尾端空白' {
        $source = Read-CodexAgentSource -Name 'alpha' -Text ("---`r`nname: alpha`r`ndescription: 說明: 含冒號`r`naudience: agent`r`n---`r`n`r`n第一行`r`n第二行  `r`n`r`n")
        Assert-Equal 'alpha' $source.name
        Assert-Equal '說明: 含冒號' $source.description
        Assert-Equal 'agent' $source.audience
        Assert-Equal "第一行`n第二行" $source.body
    }
    Test-Case 'HOOK-CHECK -Check 在來源改動後結束碼 1 並列出差異，重產後結束碼 0' {
        $root = New-AgentRepo -Name 'hookcheck'
        $null = & $hostPath -NoProfile -File $hookPath -RepoRoot $root -NoStage 2>&1
        Assert-Equal 0 $LASTEXITCODE
        $null = & $hostPath -NoProfile -File $hookPath -RepoRoot $root -Check 2>&1
        Assert-Equal 0 $LASTEXITCODE '剛產生完 -Check 應為 0'
        Write-TestUtf8 -Path (Join-Path $root 'agents\shared\alpha.md') -Text (New-SourceText -Body '改過的本文')
        $output = @(& $hostPath -NoProfile -File $hookPath -RepoRoot $root -Check 2>&1) -join "`n"
        Assert-Equal 1 $LASTEXITCODE '來源改動後 -Check 應為 1'
        Assert-True ($output.Contains('[codex-agents] updated')) ('應列出差異：' + $output)
        Assert-True ($output.Contains('Update-CodexAgents.ps1')) '應提示重產命令'
        $before = [IO.File]::ReadAllText((Join-Path $root 'agents\codex\alpha.toml'))
        Assert-True (-not $before.Contains('改過的本文')) '-Check 不得寫檔'
        $null = & $hostPath -NoProfile -File $hookPath -RepoRoot $root -NoStage 2>&1
        Assert-Equal 0 $LASTEXITCODE
        $null = & $hostPath -NoProfile -File $hookPath -RepoRoot $root -Check 2>&1
        Assert-Equal 0 $LASTEXITCODE
    }
    Test-Case 'HOOK-NO-SOURCE agents/shared 不存在或沒有 md 時結束碼 1，不刪除既有 toml' {
        $root = New-TestDirectory -Name 'nosource'
        Write-TestUtf8 -Path (Join-Path $root 'agents\codex\keep.toml') -Text 'name = "keep"'
        $output = @(& $hostPath -NoProfile -File $hookPath -RepoRoot $root -NoStage 2>&1) -join "`n"
        Assert-Equal 1 $LASTEXITCODE
        Assert-True ($output.Contains('[codex-agents]')) ('應輸出原因：' + $output)
        Assert-True (Test-Path -LiteralPath (Join-Path $root 'agents\codex\keep.toml')) 'keep.toml 不得被刪除'
    }
    Test-Case 'HOOK-INVALID-SOURCE 來源無效時結束碼 1 且不寫任何檔' {
        $root = New-AgentRepo -Name 'invalid' -Sources @{ alpha = (New-SourceText); beta = (New-SourceText -Name 'beta' -Audience 'robot') }
        $null = & $hostPath -NoProfile -File $hookPath -RepoRoot $root -NoStage 2>&1
        Assert-Equal 1 $LASTEXITCODE
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'agents\codex\alpha.toml'))) '有任一來源無效時不得寫出其他檔'
    }
    Test-Case 'HOOK-INDEX -FromIndex 以暫存區內容產生：工作樹未暫存的改動不進產生檔，暫存後才進，並暫存 agents/codex' {
        $root = New-AgentRepo -Name 'hookindex'
        $null = & git -C $root init -q
        $null = & git -C $root add -A
        $null = & $hostPath -NoProfile -File $hookPath -RepoRoot $root -FromIndex 2>&1
        Assert-Equal 0 $LASTEXITCODE
        Assert-True (@(& git -C $root diff --cached --name-only) -contains 'agents/codex/alpha.toml') '產生檔應被暫存'
        $null = & git -C $root -c user.name=t -c user.email=t@t.invalid commit -q -m base
        Write-TestUtf8 -Path (Join-Path $root 'agents\shared\alpha.md') -Text (New-SourceText -Body '只在工作樹')
        $null = & $hostPath -NoProfile -File $hookPath -RepoRoot $root -FromIndex 2>&1
        Assert-Equal 0 $LASTEXITCODE
        Assert-Equal 0 @(& git -C $root diff --cached --name-only).Count '來源未暫存時不得有暫存變更'
        Assert-True (-not (@(& git -C $root show ':agents/codex/alpha.toml') -join "`n").Contains('只在工作樹')) '產生檔不得含未暫存的內容'
        $null = & git -C $root add -- agents/shared/alpha.md
        $null = & $hostPath -NoProfile -File $hookPath -RepoRoot $root -FromIndex 2>&1
        Assert-Equal 0 $LASTEXITCODE
        $staged = @(& git -C $root diff --cached --name-only | Sort-Object)
        Assert-Equal @('agents/codex/alpha.toml', 'agents/shared/alpha.md') $staged
        Assert-True ((@(& git -C $root show ':agents/codex/alpha.toml') -join "`n").Contains('只在工作樹')) '暫存的產生檔應含新內容'
    }
    Test-Case 'HOOK-INDEX-REMOVE -FromIndex 時暫存區已移除的來源，其產生檔被刪除並暫存刪除' {
        $root = New-AgentRepo -Name 'hookindexrm' -Sources @{ alpha = (New-SourceText); beta = (New-SourceText -Name 'beta') }
        $null = & git -C $root init -q
        $null = & git -C $root add -A
        $null = & $hostPath -NoProfile -File $hookPath -RepoRoot $root -FromIndex 2>&1
        $null = & git -C $root -c user.name=t -c user.email=t@t.invalid commit -q -m base
        $null = & git -C $root rm -q -- agents/shared/beta.md
        $null = & $hostPath -NoProfile -File $hookPath -RepoRoot $root -FromIndex 2>&1
        Assert-Equal 0 $LASTEXITCODE
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'agents\codex\beta.toml'))) 'beta.toml 應被刪除'
        Assert-True (@(& git -C $root diff --cached --name-status) -contains "D`tagents/codex/beta.toml") '應暫存 beta.toml 的刪除'
    }
    Test-Case 'REPO-CONSISTENT 真實 repo 的 agents/shared 與 agents/codex 一致，且為三個審查角色' {
        $sourceDirectory = Get-CodexAgentSourceDirectory -RepoRoot $repoRoot
        $sources = @(Get-ChildItem -LiteralPath $sourceDirectory -Filter '*.md' -File | Sort-Object -Property Name | ForEach-Object { Read-CodexAgentSource -Path $_.FullName })
        Assert-Equal @('contract-auditor', 'frontend-reviewer', 'reviewer') @($sources | ForEach-Object { $_.name })
        $changes = @(Sync-CodexAgentGeneratedFile -Sources $sources -OutputDirectory (Get-CodexAgentGeneratedDirectory -RepoRoot $repoRoot) -CheckOnly)
        Assert-Equal 0 $changes.Count ('產生檔與來源不一致：' + (($changes | ForEach-Object { $_.action + ' ' + $_.path }) -join '; '))
        foreach ($source in $sources) {
            $toml = [IO.File]::ReadAllText((Join-Path (Get-CodexAgentGeneratedDirectory -RepoRoot $repoRoot) ($source.name + '.toml')))
            Assert-Equal @('name', 'description', 'developer_instructions') @(Get-TopLevelKey -Toml $toml) ($source.name + ' 的頂層鍵')
        }
    }
}
finally {
    $exitCode = Complete-TestRun
}
exit $exitCode
