#Requires -Version 7.0
# MCP 登記腳本（Register-McpServer.ps1）的實際內容：mcp-lab、infra-lab 與 Playwright MCP 登記到 Claude Code 使用者層，FlaUI.Mcp 的指令寫入 Codex 桌面版設定檔、登記到 Claude Code 使用者層並寫入 machine.json（agy 入口讀取），以及各項的唯讀檢查。
# 由 Register-McpServer.ps1 在版本判斷之後以 dot-source 載入，只定義函式，不在載入時執行任何動作。
# 本檔使用 lib\claude-user-config.ps1 的函式（範本讀取、登記計畫、Claude CLI 呼叫、WSL 與連接埠探測），
# 以及 codex-run\45-profile-sync.ps1 的 Read-CodexAccountConfigState、Test-CodexMcpServerMentioned（讀取 TOML 設定檔的編碼與行尾、判斷伺服器是否可能已被定義）。
# 寫入邊界：Claude 端只經 claude mcp add，以及只在 -Replace 下執行的 claude mcp remove（Invoke-ClaudeMcpStep 與 Invoke-ClaudeFixedStdioMcpStep，取代前先備份使用者層登記檔）；Codex 設定檔只在 Set-FlaUIMcpCommand（桌面版）與 Set-FlaUIMcpAccountCommand（.local\machine.json 登記的派工帳號）內寫入，
# 兩者都只新增或更新 [mcp_servers.flaui-mcp] 的 command（派工帳號缺少該表時依 Setup 複製的形式追加整張表，含 enabled = false），其餘位元組不變；
# 每個檔案寫入前各備份一份（同一次執行共用一個備份目錄，以相對路徑區分來源），寫入前確認原檔自讀取後未被改動，設定檔是連結時寫入連結指向的實際檔案；
# 不建立設定檔，不刪除 .codex 目錄下的任何檔案（暫存檔只在寫入流程內建立並取代原檔）。
# 另一個寫入點是 Set-FlaUIMachineMcpCommand：只新增或更新 .local\machine.json 的 mcp_commands.flaui-mcp（agy 入口讀取的位置，與 Claude 和 Codex 的設定無關），
# 其餘內容、BOM 與換行不變，同樣經備份與受保護寫入；machine.json 不存在時建立只含 schema 與 mcp_commands 的新檔（僅此一處會建立檔案，沒有原檔可備份）。
# machine.json 以 System.Text.Json.Nodes 剖析與輸出，不經 ConvertFrom-Json（後者會轉換類日期字串、重排數字）。
# 派工帳號的清單取自 dispatch\dispatch-evidence.ps1 的 Read-CodexAccountConfiguration，呼叫端須先載入 dispatch\common-runtime.ps1、git-baseline.ps1 與 dispatch-evidence.ps1。

function Get-FlaUIMcpState {
    # 讀取 Codex 桌面版設定檔（只讀），判定 [mcp_servers.flaui-mcp] 的狀態。
    # Kind：config-missing（檔案不存在）、unreadable（讀不到或不是合法 UTF-8）、present（有 command，且為可處理的單行字串）、
    # present-unsupported（有 command 但寫法無法確定語意，例如多行字串或值後面有註解）、no-command（表存在但沒有 command）、
    # ambiguous（可能已用其他寫法定義該伺服器）、absent（沒有定義）。
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ConfigPath)

    $name = 'flaui-mcp'
    $state = Read-CodexAccountConfigState -Path $ConfigPath
    $result = [ordered]@{ Kind = 'absent'; Text = $state.text; HasBom = $state.has_bom; Newline = $state.newline; Error = $state.error; CommandValue = $null; ValueIndex = -1; ValueLength = 0; ValueStyle = 'literal'; HeaderEnd = -1 }
    if (-not $state.exists) { $result.Kind = 'config-missing'; return [pscustomobject]$result }
    if ($null -ne $state.error) { $result.Kind = 'unreadable'; return [pscustomobject]$result }

    $escaped = [regex]::Escape($name)
    $header = '^[ \t]*\[[ \t]*mcp_servers[ \t]*\.[ \t]*(?:"' + $escaped + '"|''' + $escaped + '''|' + $escaped + ')[ \t]*\][ \t]*(?:#[^\r\n]*)?\r?\n'
    $table = [regex]::Match($state.text, '(?ms)(?<header>' + $header + ')(?<body>.*?)(?=^[ \t]*\[|\z)')
    if (-not $table.Success) {
        if (Test-CodexMcpServerMentioned -Text $state.text -Name $name) { $result.Kind = 'ambiguous' }
        return [pscustomobject]$result
    }
    $result.HeaderEnd = $table.Groups['header'].Index + $table.Groups['header'].Length
    $bodyGroup = $table.Groups['body']
    $commandMatch = [regex]::Match($bodyGroup.Value, '(?m)^(?<prefix>[ \t]*command[ \t]*=[ \t]*)(?<value>.+?)[ \t]*\r?$')
    if (-not $commandMatch.Success) { $result.Kind = 'no-command'; return [pscustomobject]$result }

    $valueGroup = $commandMatch.Groups['value']
    $token = $valueGroup.Value
    $parsed = $null
    if ($token -cmatch "^'([^']*)'$") { $parsed = $Matches[1]; $result.ValueStyle = 'literal' }
    elseif ($token -cmatch '^"((?:[^"\\]|\\[\\"])*)"$') { $parsed = ($Matches[1] -replace '\\(["\\])', '$1'); $result.ValueStyle = 'basic' }
    if ($null -eq $parsed) { $result.Kind = 'present-unsupported'; return [pscustomobject]$result }
    $result.Kind = 'present'
    $result.CommandValue = $parsed
    $result.ValueIndex = $bodyGroup.Index + $valueGroup.Index
    $result.ValueLength = $valueGroup.Length
    return [pscustomobject]$result
}

function ConvertTo-FlaUITomlString {
    # 路徑的 TOML 字串：預設為單引號的字面字串（Windows 路徑不需要跳脫）；路徑含單引號或控制字元，或原值為雙引號字串時用基本字串。
    param([Parameter(Mandatory)][string]$Value, [ValidateSet('literal', 'basic')][string]$Style = 'literal')

    if ($Style -eq 'literal' -and -not $Value.Contains("'") -and $Value -notmatch '[\x00-\x1f]') { return "'" + $Value + "'" }
    return '"' + $Value.Replace('\', '\\').Replace('"', '\"') + '"'
}

function Get-FlaUICommandEdit {
    # 依 Get-FlaUIMcpState 的狀態計算 command 的改寫結果，只處理表已存在的兩種情形（保留其餘位元組）：
    # present 只取代值的位置與長度，no-command 在表頭下插入一行。其他狀態回傳 $null（表不存在，由呼叫端決定追加的內容）。
    # 回傳 Status（unchanged 或 updated）與 NewText。
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)][string]$ExecutablePath
    )

    if ($State.Kind -eq 'present') {
        if ([string]::Equals($State.CommandValue, $ExecutablePath, [System.StringComparison]::OrdinalIgnoreCase)) {
            return [pscustomobject]@{ Status = 'unchanged'; NewText = $State.Text }
        }
        $token = ConvertTo-FlaUITomlString -Value $ExecutablePath -Style $State.ValueStyle
        return [pscustomobject]@{ Status = 'updated'; NewText = ($State.Text.Substring(0, $State.ValueIndex) + $token + $State.Text.Substring($State.ValueIndex + $State.ValueLength)) }
    }
    if ($State.Kind -eq 'no-command') {
        return [pscustomobject]@{ Status = 'updated'; NewText = $State.Text.Insert($State.HeaderEnd, ('command = ' + (ConvertTo-FlaUITomlString -Value $ExecutablePath) + $State.Newline)) }
    }
    return $null
}

function Invoke-FlaUIConfigWrite {
    # 寫入流程：備份讀到的原檔位元組、確認原檔未被改動後取代（或原地寫入硬連結）、讀回比對。呼叫端已通過 ShouldProcess，並已決定寫入目標（Resolve-ConfigWriteTarget）。
    # 回傳 Status（written、changed、failed）、Message、BackupPath。
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)]$WriteTarget,
        [Parameter(Mandatory)][string]$NewText,
        [Parameter(Mandatory)][string]$BackupRoot,
        [Parameter(Mandatory)]$BackupContext,
        [Parameter(Mandatory)][string]$BackupRelativePath,
        [Parameter(Mandatory)][string]$Operation,
        # 檔案原本不存在（machine.json 的建立）：沒有原檔可備份，寫入時預期目標仍不存在。
        [switch]$NewFile
    )

    $backupPath = $null
    try {
        $encoding = New-Object System.Text.UTF8Encoding($false)
        $bom = [byte[]](0xEF, 0xBB, 0xBF)
        # 嚴格 UTF-8 解碼的文字重新編碼會得到原檔的位元組（Read-CodexAccountConfigState 對無效位元組與 NUL 不回傳文字）。
        # 以 if 運算式賦值會把空陣列列舉成 $null（0 位元組的檔案），改為逐步賦值，空檔維持空陣列。
        [byte[]]$originalBytes = $encoding.GetBytes($State.Text)
        [byte[]]$newBytes = $encoding.GetBytes($NewText)
        if ($State.HasBom) { $originalBytes = [byte[]]($bom + $originalBytes); $newBytes = [byte[]]($bom + $newBytes) }
        $expectedBytes = $originalBytes
        if ($NewFile) { $expectedBytes = $null }
        else { $backupPath = Save-ConfigFileBackup -Context $BackupContext -BackupRoot $BackupRoot -RelativePath $BackupRelativePath -Bytes $originalBytes -SourcePath $ConfigPath -Operation $Operation }
        $writeStatus = Write-ConfigFileGuarded -Path $WriteTarget.Path -ExpectedBytes $expectedBytes -NewBytes $newBytes -InPlace:$WriteTarget.InPlace
        if ($writeStatus -ceq 'changed') {
            return [pscustomobject]@{ Status = 'changed'; Message = "$ConfigPath 在讀取之後被其他程式改動，為避免遺失該次變更，未寫入。確認沒有程式正在寫入該檔後重新執行"; BackupPath = $backupPath }
        }
    }
    catch {
        return [pscustomobject]@{ Status = 'failed'; Message = ("寫入失敗：{0}" -f $_.Exception.Message); BackupPath = $backupPath }
    }
    return [pscustomobject]@{ Status = 'written'; Message = ''; BackupPath = $backupPath }
}

function Set-FlaUIMcpCommand {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$ExecutablePath,
        [Parameter(Mandatory)][string]$BackupRoot,
        # 同一次執行的備份共用一個目錄；省略時本次呼叫自成一個。
        $BackupContext
    )

    # 回傳 Status：added（新增表）、updated（更新 command）、unchanged、whatif、invalid-path、executable-missing、config-missing、blocked、unresolved、changed、failed；
    # 只有 added 與 updated 寫入檔案。任何無法確定的狀態一律不寫。
    $outcome = { param($Status, $Message, $BackupPath) [pscustomobject]@{ Status = $Status; Message = $Message; BackupPath = $BackupPath } }
    if ($null -eq $BackupContext) { $BackupContext = New-ConfigBackupContext }

    if (-not [IO.Path]::IsPathFullyQualified($ExecutablePath)) {
        return (& $outcome 'invalid-path' "FlaUI.Mcp 的路徑 $ExecutablePath 不是完整的絕對路徑，寫入設定檔會因啟動時的工作目錄不同而找不到，未寫入" $null)
    }
    if (-not (Test-Path -LiteralPath $ExecutablePath -PathType Leaf)) {
        return (& $outcome 'executable-missing' "找不到 FlaUI.Mcp 執行檔 $ExecutablePath，未寫入。依 README 取得並解壓後重新執行，或以 -FlaUIPath 指定實際位置" $null)
    }
    $state = Get-FlaUIMcpState -ConfigPath $ConfigPath
    switch ($state.Kind) {
        'config-missing' { return (& $outcome 'config-missing' "Codex 桌面版設定檔 $ConfigPath 不存在，腳本不建立設定檔，未寫入。先啟動一次 Codex 桌面版讓它建立設定檔，或自行建立後重新執行" $null) }
        'unreadable' { return (& $outcome 'blocked' ("Codex 桌面版設定檔 $ConfigPath 讀取失敗，未寫入：" + $state.Error) $null) }
        'ambiguous' { return (& $outcome 'blocked' "Codex 桌面版設定檔 $ConfigPath 已有或可能已有 flaui-mcp 的定義，但偵測不到標準的 [mcp_servers.flaui-mcp] 表，未寫入。請自行確認並設定 command" $null) }
        'present-unsupported' { return (& $outcome 'blocked' "Codex 桌面版設定檔 $ConfigPath 的 [mcp_servers.flaui-mcp] 已有 command，但寫法不是單行字串或值後面有其他內容，無法確定語意，未寫入。請自行修改 command" $null) }
    }

    $edit = Get-FlaUICommandEdit -State $state -ExecutablePath $ExecutablePath
    if ($null -ne $edit -and $edit.Status -eq 'unchanged') {
        return (& $outcome 'unchanged' 'flaui-mcp 的 command 已是指定的執行檔路徑，未寫入' $null)
    }
    if ($null -ne $edit) { $newText = $edit.NewText; $status = $edit.Status }
    else {
        $newline = $state.Newline
        $append = ''
        if ($state.Text.Length -gt 0 -and -not $state.Text.EndsWith("`n")) { $append += $newline }
        $append += $newline + '[mcp_servers.flaui-mcp]' + $newline + ('command = ' + (ConvertTo-FlaUITomlString -Value $ExecutablePath)) + $newline + 'startup_timeout_sec = 60.0' + $newline
        $newText = $state.Text + $append
        $status = 'added'
    }

    $writeTarget = Resolve-ConfigWriteTarget -Path $ConfigPath
    if (-not $writeTarget.Ok) {
        return (& $outcome 'unresolved' ("Codex 桌面版設定檔 $ConfigPath 的寫入目標無法確定，未寫入：" + $writeTarget.Message) $null)
    }
    if (-not $PSCmdlet.ShouldProcess($ConfigPath, 'Codex 桌面版設定檔的 flaui-mcp：寫入 command')) {
        return (& $outcome 'whatif' ("預演：將在 $ConfigPath 的 [mcp_servers.flaui-mcp] " + $(if ($status -eq 'added') { '新增 command 與 startup_timeout_sec' } else { '更新 command' }) + '，未寫入任何檔案') $null)
    }

    $written = Invoke-FlaUIConfigWrite -State $state -ConfigPath $ConfigPath -WriteTarget $writeTarget -NewText $newText -BackupRoot $BackupRoot -BackupContext $BackupContext -BackupRelativePath 'desktop\config.toml' -Operation '寫入 Codex 桌面版 flaui-mcp 的 command'
    if ($written.Status -ne 'written') { return (& $outcome $written.Status $written.Message $written.BackupPath) }
    $message = if ($status -eq 'added') { "已在 $ConfigPath 新增 [mcp_servers.flaui-mcp]" } else { "已更新 $ConfigPath 的 flaui-mcp command" }
    return (& $outcome $status $message $written.BackupPath)
}

function Set-FlaUIMcpAccountCommand {
    # 派工帳號目錄 config.toml 的 flaui-mcp：表已存在時只改 command（其餘位元組含 enabled = false 與 startup_timeout_sec 不變）；
    # 沒有該表時依 Setup 複製的形式追加整張表（command、startup_timeout_sec 取自來源，並加 enabled = false，由 Get-CodexMcpAccountBlock 組出）。
    # 回傳 AccountName、Status（added、updated、unchanged、whatif、config-missing、blocked、unresolved、changed、failed）、Message、BackupPath。
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$AccountName,
        [Parameter(Mandatory)][string]$AccountHome,
        [Parameter(Mandatory)][string]$ExecutablePath,
        # 追加整張表時 command 與 startup_timeout_sec 的來源（Codex 桌面版 config.toml）。
        [Parameter(Mandatory)][string]$SourceConfigPath,
        [Parameter(Mandatory)][string]$BackupRoot,
        [Parameter(Mandatory)]$BackupContext
    )

    $outcome = { param($Status, $Message, $BackupPath) [pscustomobject]@{ AccountName = $AccountName; Status = $Status; Message = $Message; BackupPath = $BackupPath } }
    $configPath = Join-Path $AccountHome 'config.toml'
    $label = "派工帳號 $AccountName 的設定檔 $configPath"
    $state = Get-FlaUIMcpState -ConfigPath $configPath
    switch ($state.Kind) {
        'config-missing' { return (& $outcome 'config-missing' "$label 不存在，腳本不建立設定檔，已略過此帳號。請以 scripts\New-CodexDispatchAccount.ps1 補齊帳號的 config.toml 後重新執行" $null) }
        'unreadable' { return (& $outcome 'blocked' ("$label 讀取失敗，已略過此帳號：" + $state.Error) $null) }
        'ambiguous' { return (& $outcome 'blocked' "$label 已有或可能已有 flaui-mcp 的定義，但偵測不到標準的 [mcp_servers.flaui-mcp] 表，已略過此帳號。請自行確認並設定 command" $null) }
        'present-unsupported' { return (& $outcome 'blocked' "$label 的 [mcp_servers.flaui-mcp] 已有 command，但寫法不是單行字串或值後面有其他內容，無法確定語意，已略過此帳號。請自行修改 command" $null) }
    }

    $edit = Get-FlaUICommandEdit -State $state -ExecutablePath $ExecutablePath
    if ($null -ne $edit -and $edit.Status -eq 'unchanged') {
        return (& $outcome 'unchanged' "$label 的 flaui-mcp command 已是指定的執行檔路徑，未寫入" $null)
    }
    $newText = $null
    $status = $null
    if ($null -ne $edit) { $newText = $edit.NewText; $status = $edit.Status }
    else { $status = 'added' }

    $writeTarget = Resolve-ConfigWriteTarget -Path $configPath
    if (-not $writeTarget.Ok) {
        return (& $outcome 'unresolved' ("$label 的寫入目標無法確定，已略過此帳號：" + $writeTarget.Message) $null)
    }
    if (-not $PSCmdlet.ShouldProcess($configPath, "派工帳號 $AccountName 的 flaui-mcp：寫入 command")) {
        return (& $outcome 'whatif' ("預演：將在 $label 的 [mcp_servers.flaui-mcp] " + $(if ($status -eq 'added') { '追加整張表（含 enabled = false）' } else { '更新 command' }) + '，未寫入任何檔案') $null)
    }
    if ($status -eq 'added') {
        $sourceState = Read-CodexAccountConfigState -Path $SourceConfigPath
        $sourceText = if ($sourceState.exists -and $null -eq $sourceState.error) { $sourceState.text } else { $null }
        $built = Get-CodexMcpAccountBlock -Name 'flaui-mcp' -SourceText $sourceText -SourceConfigPath $SourceConfigPath -ConfigPath $configPath
        if ($built.action -ceq 'source-missing') { return (& $outcome 'blocked' ($built.detail + '（已略過此帳號）') $null) }
        $newText = $state.Text + (ConvertTo-CodexMcpAccountAppendText -ExistingText $state.Text -Newline $state.Newline -Block @(, $built.lines))
    }

    $written = Invoke-FlaUIConfigWrite -State $state -ConfigPath $configPath -WriteTarget $writeTarget -NewText $newText -BackupRoot $BackupRoot -BackupContext $BackupContext -BackupRelativePath ('accounts\' + $AccountName + '\config.toml') -Operation ("寫入派工帳號 $AccountName 的 flaui-mcp")
    if ($written.Status -ne 'written') { return (& $outcome $written.Status ("$label：" + $written.Message) $written.BackupPath) }
    $message = if ($status -eq 'added') { "已在 $configPath 追加 [mcp_servers.flaui-mcp]（enabled = false）" } else { "已更新 $configPath 的 flaui-mcp command" }
    return (& $outcome $status $message $written.BackupPath)
}

function Get-FlaUIRegisteredAccount {
    # .local\machine.json 登記的派工帳號。檔案不存在或沒有 codex_accounts 時為空；登記內容不合法時 Error 有值（原因取自 Read-CodexAccountConfiguration）。
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$MachineConfigPath)

    $result = [pscustomobject]@{ Accounts = @(); Error = $null }
    if ([string]::IsNullOrWhiteSpace($MachineConfigPath)) { return $result }
    try { $result.Accounts = @(Read-CodexAccountConfiguration -MachineConfigPath $MachineConfigPath) }
    catch { $result.Error = $_.Exception.Message }
    return $result
}

function New-McpCheckItem {
    param([string]$Target, [string]$Name, [string]$Status, [string]$Expected, [string]$Detail = '')
    return [pscustomobject]@{ Target = $Target; Name = $Name; Status = $Status; Expected = $Expected; Detail = $Detail }
}

function Get-FlaUIMcpCheckItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$ExecutablePath,
        [System.Collections.Generic.List[string]]$Note
    )

    $state = Get-FlaUIMcpState -ConfigPath $ConfigPath
    $expected = '[mcp_servers.flaui-mcp] 的 command 為 ' + $ExecutablePath
    $item = switch ($state.Kind) {
        'config-missing' { New-McpCheckItem -Target 'flaui' -Name 'flaui-mcp' -Status 'missing' -Expected $expected -Detail ("Codex 桌面版設定檔 $ConfigPath 不存在；腳本不建立設定檔，先啟動一次 Codex 桌面版") }
        'unreadable' { New-McpCheckItem -Target 'flaui' -Name 'flaui-mcp' -Status 'unknown' -Expected $expected -Detail ('設定檔無法讀取：' + $state.Error) }
        'ambiguous' { New-McpCheckItem -Target 'flaui' -Name 'flaui-mcp' -Status 'unknown' -Expected $expected -Detail '設定檔可能已用其他寫法定義 flaui-mcp，無法判定' }
        'present-unsupported' { New-McpCheckItem -Target 'flaui' -Name 'flaui-mcp' -Status 'unknown' -Expected $expected -Detail 'command 的寫法無法確定語意（不是單行字串或值後面有其他內容）' }
        'absent' { New-McpCheckItem -Target 'flaui' -Name 'flaui-mcp' -Status 'missing' -Expected $expected -Detail '設定檔沒有 [mcp_servers.flaui-mcp]；執行 Register-McpServer.ps1 -FlaUI 寫入' }
        'no-command' { New-McpCheckItem -Target 'flaui' -Name 'flaui-mcp' -Status 'missing' -Expected $expected -Detail '[mcp_servers.flaui-mcp] 沒有 command；執行 Register-McpServer.ps1 -FlaUI 寫入' }
        default {
            if ([string]::Equals($state.CommandValue, $ExecutablePath, [System.StringComparison]::OrdinalIgnoreCase)) { New-McpCheckItem -Target 'flaui' -Name 'flaui-mcp' -Status 'ok' -Expected $expected }
            else { New-McpCheckItem -Target 'flaui' -Name 'flaui-mcp' -Status 'mismatch' -Expected $expected -Detail ('command 為 ' + $state.CommandValue + '，與指定的執行檔路徑不同；以 Register-McpServer.ps1 -FlaUI 更新，或以 -FlaUIPath 指定目前使用的路徑') }
        }
    }
    if ($null -ne $Note -and -not (Test-Path -LiteralPath $ExecutablePath -PathType Leaf)) {
        $Note.Add('FlaUI.Mcp 執行檔不存在於 ' + $ExecutablePath + '；依 README 取得並解壓。執行檔不存在不影響本檢查的結果。')
    }
    return $item
}

function Get-FlaUIAccountCheckItem {
    # 各派工帳號的 flaui-mcp command 是否與 Codex 桌面版設定檔的 command 一致（只讀）。不一致、缺少或無法判定都不是 ok，項目名稱帶帳號名稱。
    # 沒有登記帳號時只在備註說明；登記內容不合法時回傳一個無法判定的項目。
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$MachineConfigPath,
        [Parameter(Mandatory)][string]$DesktopConfigPath,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Note
    )

    $registered = Get-FlaUIRegisteredAccount -MachineConfigPath $MachineConfigPath
    if ($null -ne $registered.Error) {
        return @(New-McpCheckItem -Target 'flaui' -Name 'flaui-mcp（派工帳號）' -Status 'unknown' -Expected '派工帳號登記可讀取' -Detail ('派工帳號登記無法讀取：' + $registered.Error))
    }
    if ($registered.Accounts.Count -eq 0) {
        $Note.Add('沒有登記的派工帳號（.local\machine.json 不存在或沒有 codex_accounts），只檢查桌面版，未檢查帳號目錄的 flaui-mcp。')
        return @()
    }
    $desktop = Get-FlaUIMcpState -ConfigPath $DesktopConfigPath
    $items = New-Object 'System.Collections.Generic.List[object]'
    foreach ($account in $registered.Accounts) {
        $name = 'flaui-mcp（派工帳號 ' + $account.name + '）'
        $expected = '[mcp_servers.flaui-mcp] 的 command 與桌面版相同'
        if ($desktop.Kind -ne 'present') {
            $items.Add((New-McpCheckItem -Target 'flaui' -Name $name -Status 'unknown' -Expected $expected -Detail '桌面版設定檔沒有可比對的 flaui-mcp command，無法判定帳號是否一致'))
            continue
        }
        $accountPath = Join-Path $account.codex_home 'config.toml'
        $state = Get-FlaUIMcpState -ConfigPath $accountPath
        $item = switch ($state.Kind) {
            'config-missing' { New-McpCheckItem -Target 'flaui' -Name $name -Status 'missing' -Expected $expected -Detail ("帳號設定檔 $accountPath 不存在；腳本不建立設定檔，請以 scripts\New-CodexDispatchAccount.ps1 補齊帳號的 config.toml") }
            'unreadable' { New-McpCheckItem -Target 'flaui' -Name $name -Status 'unknown' -Expected $expected -Detail ("帳號設定檔 $accountPath 無法讀取：" + $state.Error) }
            'ambiguous' { New-McpCheckItem -Target 'flaui' -Name $name -Status 'unknown' -Expected $expected -Detail ("帳號設定檔 $accountPath 可能已用其他寫法定義 flaui-mcp，無法判定") }
            'present-unsupported' { New-McpCheckItem -Target 'flaui' -Name $name -Status 'unknown' -Expected $expected -Detail ("帳號設定檔 $accountPath 的 command 寫法無法確定語意") }
            'absent' { New-McpCheckItem -Target 'flaui' -Name $name -Status 'missing' -Expected $expected -Detail ("帳號設定檔 $accountPath 沒有 [mcp_servers.flaui-mcp]；執行 Register-McpServer.ps1 -FlaUI 寫入") }
            'no-command' { New-McpCheckItem -Target 'flaui' -Name $name -Status 'missing' -Expected $expected -Detail ("帳號設定檔 $accountPath 的 [mcp_servers.flaui-mcp] 沒有 command；執行 Register-McpServer.ps1 -FlaUI 寫入") }
            default {
                if ([string]::Equals($state.CommandValue, $desktop.CommandValue, [System.StringComparison]::OrdinalIgnoreCase)) { New-McpCheckItem -Target 'flaui' -Name $name -Status 'ok' -Expected $expected }
                else { New-McpCheckItem -Target 'flaui' -Name $name -Status 'mismatch' -Expected $expected -Detail ('派工帳號 ' + $account.name + ' 的 command 為 ' + $state.CommandValue + '，桌面版為 ' + $desktop.CommandValue + '；執行 Register-McpServer.ps1 -FlaUI 更新帳號') }
            }
        }
        $items.Add($item)
    }
    return @($items.ToArray())
}

function Test-MachineJsonNodesAvailable {
    # System.Text.Json.Nodes 需要 .NET 6（PowerShell 7.2 起）；腳本宣告的最低版本是 7.0，7.0 與 7.1 載入不到這個型別。抽成函式，測試可替換以模擬不可用。
    [CmdletBinding()]
    param()

    return ($null -ne ('System.Text.Json.Nodes.JsonNode' -as [type]))
}

function Test-MachineJsonStringNode {
    # JsonNode 是否為字串值。不用 .NET 8 才有的 API（PowerShell 7.4 起）；
    # JsonValue.ToJsonString() 在 .NET 6 就有，字串值一律以雙引號開頭，數字、布林不會；JsonNode 為 null（JSON null）或非 JsonValue（物件、陣列）時為否。
    [CmdletBinding()]
    param($Node)

    if ($Node -isnot [System.Text.Json.Nodes.JsonValue]) { return $false }
    return $Node.ToJsonString().StartsWith('"', [System.StringComparison]::Ordinal)
}

function Get-MachineJsonStringValue {
    # 取出字串型 JsonValue 的字串值（跳脫已還原，不含引號）。呼叫前須先以 Test-MachineJsonStringNode 確認為字串。
    # 以反射呼叫 JsonNode.GetValue<T>()：PowerShell 方法呼叫上明確指定泛型型別參數的語法從 7.3 才支援，7.0 至 7.2 是解析錯誤。
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Node)

    $method = [System.Text.Json.Nodes.JsonNode].GetMethod('GetValue', [type[]]@())
    return [string]$method.MakeGenericMethod([string]).Invoke($Node, $null)
}

function ConvertFrom-MachineConfigText {
    # machine.json 的文字剖析（System.Text.Json.Nodes，不經 ConvertFrom-Json：後者會把類日期字串轉成 DateTime、重排數字格式）。
    # 回傳 Kind 與 Root（JsonObject；包在屬性內以免被管線列舉）。Kind：ok、unparseable（不是合法 JSON、不是物件、有重複的鍵）、
    # invalid-schema（schema 不是 ai-agents.machine.v1）、invalid-commands（mcp_commands 存在但不是物件）、
    # nodes-unavailable（PowerShell 7.0 或 7.1 沒有 System.Text.Json.Nodes，無法處理；不是 machine.json 的內容問題）。
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $result = [pscustomobject]@{ Kind = 'ok'; Root = $null }
    if (-not (Test-MachineJsonNodesAvailable)) { $result.Kind = 'nodes-unavailable'; return $result }
    try {
        $root = [System.Text.Json.Nodes.JsonNode]::Parse($Text)
        if ($root -isnot [System.Text.Json.Nodes.JsonObject]) { $result.Kind = 'unparseable'; return $result }
        $schema = $null
        if (-not $root.TryGetPropertyValue('schema', [ref]$schema) -or -not (Test-MachineJsonStringNode -Node $schema) -or (Get-MachineJsonStringValue -Node $schema) -cne 'ai-agents.machine.v1') {
            $result.Kind = 'invalid-schema'
            return $result
        }
        $commands = $null
        if ($root.TryGetPropertyValue('mcp_commands', [ref]$commands) -and $commands -isnot [System.Text.Json.Nodes.JsonObject]) { $result.Kind = 'invalid-commands'; return $result }
        $result.Root = $root
    }
    catch { $result.Kind = 'unparseable' }
    return $result
}

function Get-FlaUIMachineMcpState {
    # 讀取 .local\machine.json（只讀），判定 mcp_commands.flaui-mcp 的狀態。
    # Kind：nodes-unavailable（PowerShell 7.0 或 7.1 沒有 System.Text.Json.Nodes，本機 machine.json 的 mcp_commands 處理需要 7.2 以上）、file-missing、unreadable（讀不到或不是合法 UTF-8）、unparseable、invalid-schema、invalid-commands、absent（沒有 flaui-mcp 鍵）、
    # invalid-value（flaui-mcp 的值不是非空字串）、present（CommandValue 為字串）。
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$MachineConfigPath)

    if (-not (Test-MachineJsonNodesAvailable)) {
        return [pscustomobject][ordered]@{ Kind = 'nodes-unavailable'; Text = $null; HasBom = $false; Newline = "`n"; Error = $null; CommandValue = $null }
    }
    $state = Read-CodexAccountConfigState -Path $MachineConfigPath
    $result = [ordered]@{ Kind = 'absent'; Text = $state.text; HasBom = $state.has_bom; Newline = $state.newline; Error = $state.error; CommandValue = $null }
    if (-not $state.exists) { $result.Kind = 'file-missing'; return [pscustomobject]$result }
    if ($null -ne $state.error) { $result.Kind = 'unreadable'; return [pscustomobject]$result }
    $parsed = ConvertFrom-MachineConfigText -Text $state.text
    if ($parsed.Kind -cne 'ok') { $result.Kind = $parsed.Kind; return [pscustomobject]$result }
    $commands = $null
    if (-not $parsed.Root.TryGetPropertyValue('mcp_commands', [ref]$commands)) { return [pscustomobject]$result }
    $value = $null
    if (-not $commands.TryGetPropertyValue('flaui-mcp', [ref]$value)) { return [pscustomobject]$result }
    if (-not (Test-MachineJsonStringNode -Node $value)) {
        $result.Kind = 'invalid-value'
        return [pscustomobject]$result
    }
    $commandValue = Get-MachineJsonStringValue -Node $value
    if ([string]::IsNullOrWhiteSpace($commandValue)) {
        $result.Kind = 'invalid-value'
        return [pscustomobject]$result
    }
    $result.Kind = 'present'
    $result.CommandValue = $commandValue
    return [pscustomobject]$result
}

function Test-MachineJsonNewlineConsistent {
    # machine.json 全文的換行是否一致：全部是 CRLF，或全部是單獨的 LF，或完全沒有換行。含單獨的 CR，或同時有 CRLF 與單獨的 LF 時為 $false。
    # 重新序列化只能輸出一種換行，換行不一致的原檔無法在改寫後保持原樣，呼叫端據此不寫入。
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    if ([regex]::IsMatch($Text, "`r(?!`n)")) { return $false }
    if ($Text.Contains("`r`n") -and [regex]::IsMatch($Text, "(?<!`r)`n")) { return $false }
    return $true
}

function Get-FlaUIMachineCommandEdit {
    # 依 machine.json 的狀態算出寫入 mcp_commands.flaui-mcp 後的全文。只新增或更新該鍵，其餘鍵與鍵的順序、原檔的 BOM、換行與檔尾換行都保留。
    # 保留的前提是原檔的換行一致（全部 CRLF 或全部 LF）；換行不一致的原檔無法保留原樣，由呼叫端（Set-FlaUIMachineMcpCommand）在本函式回傳的 Status 不是 unchanged 時阻擋寫入，本函式不判定。
    # 檔案不存在（file-missing）時建立只含 schema 與 mcp_commands 的內容。回傳 Status（added、updated、unchanged）與 NewText；狀態無法處理時回傳 $null。
    [CmdletBinding()]
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$ExecutablePath)

    if ($State.Kind -ceq 'present' -and [string]::Equals($State.CommandValue, $ExecutablePath, [System.StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Status = 'unchanged'; NewText = $State.Text }
    }
    $status = 'updated'
    if ($State.Kind -ceq 'file-missing') {
        $root = [System.Text.Json.Nodes.JsonObject]::new()
        $root.Add('schema', [System.Text.Json.Nodes.JsonValue]::Create('ai-agents.machine.v1'))
        $root.Add('mcp_commands', [System.Text.Json.Nodes.JsonObject]::new())
        $status = 'added'
    }
    elseif ($State.Kind -cin @('present', 'absent', 'invalid-value')) {
        $root = (ConvertFrom-MachineConfigText -Text $State.Text).Root
        if ($State.Kind -ceq 'absent') { $status = 'added' }
    }
    else { return $null }
    $commands = $null
    if (-not $root.TryGetPropertyValue('mcp_commands', [ref]$commands)) {
        $commands = [System.Text.Json.Nodes.JsonObject]::new()
        $root.Add('mcp_commands', $commands)
    }
    $commands['flaui-mcp'] = [System.Text.Json.Nodes.JsonValue]::Create($ExecutablePath)
    $options = [System.Text.Json.JsonSerializerOptions]::new()
    $options.WriteIndented = $true
    $options.Encoder = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
    $json = $root.ToJsonString($options).Replace("`r`n", "`n")
    if ($State.Kind -cne 'file-missing' -and $State.Text.EndsWith("`n")) { $json += "`n" }
    if ($State.Newline -ceq "`r`n") { $json = $json.Replace("`n", "`r`n") }
    return [pscustomobject]@{ Status = $status; NewText = $json }
}

function Set-FlaUIMachineMcpCommand {
    # 把 FlaUI.Mcp 的絕對路徑寫入 .local\machine.json 的 mcp_commands.flaui-mcp（agy 入口讀這個位置，與 Claude、Codex 的設定無關）。
    # 只新增或更新這個鍵；寫入前備份原檔（檔案不存在時沒有可備份的內容，建立新檔），經受保護寫入（寫入前確認原檔未被改動）；值已相同時不寫。
    # 回傳 Status：added、updated、unchanged、whatif、invalid-path、executable-missing、blocked、unresolved、changed、failed；只有 added 與 updated 寫入檔案。
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$MachineConfigPath,
        [Parameter(Mandatory)][string]$ExecutablePath,
        [Parameter(Mandatory)][string]$BackupRoot,
        $BackupContext
    )

    $outcome = { param($Status, $Message, $BackupPath) [pscustomobject]@{ Status = $Status; Message = $Message; BackupPath = $BackupPath } }
    if ($null -eq $BackupContext) { $BackupContext = New-ConfigBackupContext }
    if (-not [IO.Path]::IsPathFullyQualified($ExecutablePath)) {
        return (& $outcome 'invalid-path' "FlaUI.Mcp 的路徑 $ExecutablePath 不是完整的絕對路徑，寫入 machine.json 會因啟動時的工作目錄不同而找不到，未寫入" $null)
    }
    if (-not (Test-Path -LiteralPath $ExecutablePath -PathType Leaf)) {
        return (& $outcome 'executable-missing' "找不到 FlaUI.Mcp 執行檔 $ExecutablePath，未寫入 machine.json。依 README 取得並解壓後重新執行，或以 -FlaUIPath 指定實際位置" $null)
    }
    $state = Get-FlaUIMachineMcpState -MachineConfigPath $MachineConfigPath
    switch ($state.Kind) {
        'nodes-unavailable' { return (& $outcome 'blocked' 'machine.json 的 mcp_commands 處理需要 PowerShell 7.2 以上（目前的版本沒有 System.Text.Json.Nodes），未寫入。請改用 PowerShell 7.2 以上重新執行' $null) }
        'unreadable' { return (& $outcome 'blocked' ("machine.json $MachineConfigPath 讀取失敗，未寫入：" + $state.Error) $null) }
        'unparseable' { return (& $outcome 'blocked' "machine.json $MachineConfigPath 不是合法的 JSON 物件，未寫入。請自行修正該檔" $null) }
        'invalid-schema' { return (& $outcome 'blocked' "machine.json $MachineConfigPath 的 schema 不是 ai-agents.machine.v1，未寫入。請自行修正該檔" $null) }
        'invalid-commands' { return (& $outcome 'blocked' "machine.json $MachineConfigPath 的 mcp_commands 不是物件，未寫入。請自行修正該檔" $null) }
    }
    $edit = Get-FlaUIMachineCommandEdit -State $state -ExecutablePath $ExecutablePath
    if ($edit.Status -ceq 'unchanged') {
        return (& $outcome 'unchanged' 'machine.json 的 mcp_commands.flaui-mcp 已是指定的執行檔路徑，未寫入' $null)
    }
    if ($state.Kind -cne 'file-missing' -and -not (Test-MachineJsonNewlineConsistent -Text $state.Text)) {
        return (& $outcome 'blocked' "machine.json $MachineConfigPath 的換行不一致（混合 CRLF 與 LF，或含單獨的 CR），改寫後無法保留原本的換行，未寫入。請自行統一換行（全部 CRLF 或全部 LF）後重新執行" $null)
    }

    $newFile = ($state.Kind -ceq 'file-missing')
    $writeTarget = [pscustomobject]@{ Ok = $true; Path = $MachineConfigPath; InPlace = $false; Message = '' }
    if (-not $newFile) {
        $writeTarget = Resolve-ConfigWriteTarget -Path $MachineConfigPath
        if (-not $writeTarget.Ok) { return (& $outcome 'unresolved' ("machine.json $MachineConfigPath 的寫入目標無法確定，未寫入：" + $writeTarget.Message) $null) }
    }
    if (-not $PSCmdlet.ShouldProcess($MachineConfigPath, 'machine.json 的 mcp_commands.flaui-mcp：寫入執行檔路徑')) {
        return (& $outcome 'whatif' ("預演：將在 $MachineConfigPath 的 mcp_commands " + $(if ($newFile) { '建立檔案並新增 flaui-mcp' } elseif ($edit.Status -ceq 'added') { '新增 flaui-mcp' } else { '更新 flaui-mcp' }) + '，未寫入任何檔案') $null)
    }

    if ($newFile) {
        try { [IO.Directory]::CreateDirectory((Split-Path -Parent $MachineConfigPath)) | Out-Null }
        catch { return (& $outcome 'failed' ("無法建立 machine.json 的所在目錄：" + $_.Exception.Message) $null) }
    }
    $written = Invoke-FlaUIConfigWrite -State $state -ConfigPath $MachineConfigPath -WriteTarget $writeTarget -NewText $edit.NewText -BackupRoot $BackupRoot -BackupContext $BackupContext -BackupRelativePath 'machine\machine.json' -Operation '寫入 machine.json 的 mcp_commands.flaui-mcp' -NewFile:$newFile
    if ($written.Status -ne 'written') { return (& $outcome $written.Status ("machine.json：" + $written.Message) $written.BackupPath) }
    $message = if ($newFile) { "已建立 $MachineConfigPath 並寫入 mcp_commands.flaui-mcp" } elseif ($edit.Status -ceq 'added') { "已在 $MachineConfigPath 新增 mcp_commands.flaui-mcp" } else { "已更新 $MachineConfigPath 的 mcp_commands.flaui-mcp" }
    return (& $outcome $edit.Status $message $written.BackupPath)
}

function Get-FlaUIMachineCheckItem {
    # machine.json 的 mcp_commands.flaui-mcp 是否為指定的執行檔路徑（只讀）。agy 入口只讀這個位置，這一項為 ok 代表入口取得的是同一個路徑。
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$MachineConfigPath, [Parameter(Mandatory)][string]$ExecutablePath)

    $name = 'flaui-mcp（machine.json）'
    $expected = 'machine.json 的 mcp_commands.flaui-mcp 為 ' + $ExecutablePath
    $state = Get-FlaUIMachineMcpState -MachineConfigPath $MachineConfigPath
    switch ($state.Kind) {
        'nodes-unavailable' { return (New-McpCheckItem -Target 'flaui' -Name $name -Status 'unknown' -Expected $expected -Detail 'machine.json 的 mcp_commands 處理需要 PowerShell 7.2 以上（目前的版本沒有 System.Text.Json.Nodes），無法判定；請改用 PowerShell 7.2 以上重新執行') }
        'file-missing' { return (New-McpCheckItem -Target 'flaui' -Name $name -Status 'missing' -Expected $expected -Detail ("machine.json $MachineConfigPath 不存在；執行 Register-McpServer.ps1 -FlaUI 建立")) }
        'unreadable' { return (New-McpCheckItem -Target 'flaui' -Name $name -Status 'unknown' -Expected $expected -Detail ('machine.json 無法讀取：' + $state.Error)) }
        'unparseable' { return (New-McpCheckItem -Target 'flaui' -Name $name -Status 'unknown' -Expected $expected -Detail 'machine.json 不是合法的 JSON 物件，無法判定') }
        'invalid-schema' { return (New-McpCheckItem -Target 'flaui' -Name $name -Status 'unknown' -Expected $expected -Detail 'machine.json 的 schema 不是 ai-agents.machine.v1，無法判定') }
        'invalid-commands' { return (New-McpCheckItem -Target 'flaui' -Name $name -Status 'unknown' -Expected $expected -Detail 'machine.json 的 mcp_commands 不是物件，無法判定') }
        'invalid-value' { return (New-McpCheckItem -Target 'flaui' -Name $name -Status 'mismatch' -Expected $expected -Detail 'mcp_commands.flaui-mcp 不是非空字串；執行 Register-McpServer.ps1 -FlaUI 更新') }
        'absent' { return (New-McpCheckItem -Target 'flaui' -Name $name -Status 'missing' -Expected $expected -Detail 'machine.json 沒有 mcp_commands.flaui-mcp；執行 Register-McpServer.ps1 -FlaUI 寫入') }
    }
    if ([string]::Equals($state.CommandValue, $ExecutablePath, [System.StringComparison]::OrdinalIgnoreCase)) { return (New-McpCheckItem -Target 'flaui' -Name $name -Status 'ok' -Expected $expected) }
    return (New-McpCheckItem -Target 'flaui' -Name $name -Status 'mismatch' -Expected $expected -Detail ('mcp_commands.flaui-mcp 為 ' + $state.CommandValue + '，與指定的執行檔路徑不同；以 Register-McpServer.ps1 -FlaUI 更新，或以 -FlaUIPath 指定目前使用的路徑'))
}

function Get-PlaywrightMcpDefinition {
    # Playwright MCP 在 Claude Code 使用者層的登記內容（單一常數來源）。套件規格與 --isolated 和 Codex test 檔位（登錄表 codex-test 的 playwright）相同，沿用 @playwright/mcp@latest，另加 --caps=storage：
    # --isolated 使瀏覽器 profile 只存在記憶體，登入狀態檔載入的 Cookie 不寫入磁碟，瀏覽器關閉後即消失，同時執行的瀏覽器也不互相占用；--caps=storage 啟用 browser_set_storage_state，供 Claude 取證者載入 wing-ai login-state 產生的狀態檔；
    # 原生 Windows 的 npx 是批次檔，以 cmd /c 啟動使 CLI 不論是否直接啟動批次檔都能執行。輸出目錄以環境變數 PLAYWRIGHT_MCP_OUTPUT_DIR 設定，避免自動命名的檔案落在受測專案的根目錄。
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$OutputDir)

    return [pscustomobject]@{
        Name         = 'playwright'
        Command      = 'cmd'
        Args         = @('/c', 'npx', '-y', '@playwright/mcp@latest', '--isolated', '--caps=storage')
        Env          = [ordered]@{ PLAYWRIGHT_MCP_OUTPUT_DIR = $OutputDir }
        CommandMatch = 'cmd-leaf'
        PathValues   = @($OutputDir)
    }
}

function Get-FlaUIClaudeMcpDefinition {
    # FlaUI.Mcp 在 Claude Code 使用者層的登記內容：命令為 -FlaUIPath 解析後的絕對路徑（與 Codex 設定檔同一個路徑），無引數、無環境變數（已安裝的 FlaUI.Mcp 為 stdio）。
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ExecutablePath)

    return [pscustomobject]@{
        Name         = 'flaui-mcp'
        Command      = $ExecutablePath
        Args         = @()
        Env          = $null
        CommandMatch = 'path'
        PathValues   = @($ExecutablePath)
    }
}

function Resolve-PlaywrightOutputDir {
    # 決定 PLAYWRIGHT_MCP_OUTPUT_DIR。OutputDir 有值時以它為準；省略時預設為 <LocalAppData>\ai-agents\playwright-mcp（LocalAppData 省略時讀 %LOCALAPPDATA%）。
    # mcp-lab 與 Playwright MCP 是給這台電腦所有專案共用的工具，產物放機器層級，與 %LOCALAPPDATA%\ai-agents\mcp-calls\ 同一慣例；
    # 專案的 .local 是給 Agent 自身使用的，不放這兩個 MCP 的產物，也因此預設值不隨 repo 或連結的 worktree 變動。
    # LocalAppData 未設定或空白且未指定 OutputDir 時回傳錯誤。路徑須通過 Test-ClaudeMcpLocalPath。回傳 Ok、Path、Message。
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$OutputDir,
        [AllowNull()][AllowEmptyString()][string]$LocalAppData = $env:LOCALAPPDATA
    )

    $result = [pscustomobject]@{ Ok = $false; Path = $null; Message = '' }
    if ([string]::IsNullOrWhiteSpace($OutputDir)) {
        if ([string]::IsNullOrWhiteSpace($LocalAppData)) {
            $result.Message = '環境變數 LOCALAPPDATA 未設定或為空白，無法決定預設輸出目錄。以 -PlaywrightOutputDir 明示完整的絕對路徑後重新執行'
            return $result
        }
        # 以 Combine 組路徑，不經 PowerShell provider 解析；LocalAppData 指向目前工作階段沒有的磁碟機時，也由下方的路徑驗證判定。
        $OutputDir = [IO.Path]::Combine($LocalAppData, 'ai-agents\playwright-mcp')
    }
    if (-not (Test-ClaudeMcpLocalPath -Path $OutputDir)) {
        $result.Message = 'Playwright MCP 的輸出目錄不是完整的絕對路徑或含有不允許的字元（引號、& | < > ^ % ! ;、反引號、控制字元）；改用不含這些字元的完整路徑'
        return $result
    }
    $result.Ok = $true
    $result.Path = $OutputDir
    return $result
}
function Get-ClaudeFixedStdioCheckItem {
    # 固定形狀 stdio 登記（playwright、flaui-mcp）在 Claude Code 使用者層的唯讀檢查項目。Registered 為 Get-ClaudeUserMcpServer 的回傳值。
    # 狀態：ok、missing（未登記，或要寫入的路徑無效）、mismatch（已登記但內容與預期不同，不印出現有值）、unknown（登記檔無法讀取）。
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Definition,
        [Parameter(Mandatory)]$Registered,
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][string]$ItemName,
        [Parameter(Mandatory)][string]$Expected,
        [Parameter(Mandatory)][string]$RegisterHint
    )

    if ($null -ne $Registered.Error) {
        return (New-McpCheckItem -Target $Target -Name $ItemName -Status 'unknown' -Expected $Expected -Detail ('使用者層登記檔無法讀取（原因：' + $Registered.Error + '）'))
    }
    $planItem = Get-ClaudeFixedStdioMcpPlan -Definition $Definition -Existing $Registered.Servers
    switch ($planItem.Action) {
        'unchanged' { return (New-McpCheckItem -Target $Target -Name $ItemName -Status 'ok' -Expected $Expected) }
        'differs' { return (New-McpCheckItem -Target $Target -Name $ItemName -Status 'mismatch' -Expected $Expected -Detail (Get-ClaudeMcpPlanMessage -Item $planItem)) }
        'invalid-path' { return (New-McpCheckItem -Target $Target -Name $ItemName -Status 'missing' -Expected $Expected -Detail ('未登記；' + (Get-ClaudeMcpPlanMessage -Item $planItem))) }
        default { return (New-McpCheckItem -Target $Target -Name $ItemName -Status 'missing' -Expected $Expected -Detail ('未登記；' + $RegisterHint)) }
    }
}

function Invoke-ClaudeFixedStdioMcpStep {
    # 固定形狀 stdio 登記（Playwright MCP、FlaUI.Mcp）到 Claude Code 使用者層：只經 Invoke-ClaudeMcpRegister，已存在且不同時預設保留；加 -Replace 時改用預期內容（先備份到 BackupRoot）。
    # 前置失敗（找不到 claude CLI、登記檔無法讀取）以例外回報，由呼叫端計為問題；各項結果的 Status 為 added、whatif、unchanged、differs、invalid-path、failed、replaced、replace-failed、needs-values。
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][object[]]$Definition,
        [Parameter(Mandatory)][string]$UserMcpPath,
        [switch]$Replace,
        [string]$BackupRoot
    )

    if ($null -eq (Get-Command -Name 'claude' -CommandType Application -ErrorAction SilentlyContinue)) { throw '找不到 claude CLI，略過 MCP 登記。' }
    $registered = Get-ClaudeUserMcpServer -Path $UserMcpPath
    if ($null -ne $registered.Error) { throw ("使用者層登記檔無法讀取（原因：{0}），略過 MCP 登記。" -f $registered.Error) }
    $plan = @(foreach ($item in $Definition) { Get-ClaudeFixedStdioMcpPlan -Definition $item -Existing $registered.Servers })
    $results = @(Invoke-ClaudeMcpRegister -Plan $plan -Replace:$Replace -BackupRoot $BackupRoot -UserMcpPath $UserMcpPath -WhatIf:$WhatIfPreference)
    foreach ($result in $results) {
        switch ($result.Status) {
            'added' { Write-Host ("  ✅  MCP 登記：{0}" -f $result.Name) -ForegroundColor DarkGreen }
            'replaced' { Write-Host ("  ✅  MCP 登記已取代為預期內容：{0}" -f $result.Name) -ForegroundColor DarkGreen }
            'whatif' { Write-Host ("  MCP 登記（預演，未執行）：{0}" -f $result.Name) }
            'failed' { Write-Warning ("MCP 登記失敗：{0}：{1}" -f $result.Name, $result.Message) }
            'replace-failed' { Write-Warning ("MCP 登記取代失敗：{0}：{1}" -f $result.Name, $result.Message) }
            'needs-values' { Write-Warning $result.Message }
            'differs' { Write-Warning $result.Message }
            'invalid-path' { Write-Warning $result.Message }
        }
    }
    $unchangedNames = @($results | Where-Object { $_.Status -eq 'unchanged' } | ForEach-Object { $_.Name })
    if ($unchangedNames.Count -gt 0) { Write-Host ("  MCP 登記：{0} 已登記且與預期相符" -f ($unchangedNames -join '、')) -ForegroundColor DarkGray }
    if (@($results | Where-Object { $_.Status -in @('added', 'replaced') }).Count -gt 0) { Write-Host '  新登記的 MCP 需要重新啟動 Claude Code 的 Session 才會載入。' }
    return $results
}

function Get-ClaudeMcpCheckItem {
    # Claude Code 使用者層的 MCP 登記（只讀）。Group 為 mcp-lab 與 infra-lab 的子集。
    # mcp-lab 的預期主機依序取 -McpLabHost、已登記 http 伺服器一致的主機、127.0.0.1；服務是否啟動只對該主機的埠做連線探測，不送請求內容，結果只寫入備註；infra-lab 選取時另檢查 WSL 是否存在。
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('mcp-lab', 'infra-lab')][string[]]$Group,
        [Parameter(Mandatory)][string]$McpTemplatePath,
        [Parameter(Mandatory)][string]$UserMcpPath,
        [AllowNull()][AllowEmptyString()][string]$InfraLabDistro,
        [AllowNull()][AllowEmptyString()][string]$InfraLabWslRepo,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Note,
        [AllowNull()][AllowEmptyString()][string]$McpLabHost
    )

    $target =if ($Group.Count -eq 1) { $Group[0] } else { 'claude' }
    try { $template = @(Read-ClaudeMcpTemplate -Path $McpTemplatePath) }
    catch { return @(New-McpCheckItem -Target $target -Name 'MCP 範本' -Status 'unknown' -Expected 'MCP 範本可讀取' -Detail $_.Exception.Message) }
    $template = @($template | Where-Object { ($Group -contains 'mcp-lab' -and $_.Type -eq 'http') -or ($Group -contains 'infra-lab' -and $_.Type -eq 'stdio') })

    $items = New-Object 'System.Collections.Generic.List[object]'
    $registered = Get-ClaudeUserMcpServer -Path $UserMcpPath
    # 預期主機：有 -McpLabHost 用它；否則已登記 http 伺服器一致的主機；再否則 127.0.0.1。
    $expectedHost = '127.0.0.1'
    if (-not [string]::IsNullOrEmpty($McpLabHost)) { $expectedHost = $McpLabHost }
    elseif ($null -eq $registered.Error) {
        $registeredHost = Get-ClaudeMcpRegisteredHttpHost -Template $template -Existing $registered.Servers
        if (-not [string]::IsNullOrEmpty($registeredHost)) { $expectedHost = $registeredHost }
    }
    if ($null -ne $registered.Error) {
        $items.Add((New-McpCheckItem -Target $target -Name '使用者層登記' -Status 'unknown' -Expected '使用者層登記可讀取' -Detail ('使用者層登記檔無法讀取（原因：' + $registered.Error + '）')))
    }
    else {
        $plan = @(Get-ClaudeMcpPlan -Template $template -Existing $registered.Servers -Distro $InfraLabDistro -WslRepo $InfraLabWslRepo -HttpHost $expectedHost)
        foreach ($server in $template) {
            $planItem = @($plan | Where-Object { $_.Name -ceq $server.Name })[0]
            $targetName = if ($server.Type -eq 'http') { 'mcp-lab' } else { 'infra-lab' }
            $expectedText = if ($server.Type -eq 'http') { ConvertTo-ClaudeMcpHttpUrl -TemplateUrl $server.Url -HostName $expectedHost } else { 'stdio，經 ' + $server.Command + ' 啟動' }
            switch ($planItem.Action) {
                'unchanged' { $items.Add((New-McpCheckItem -Target $targetName -Name $server.Name -Status 'ok' -Expected $expectedText)) }
                'differs' { $items.Add((New-McpCheckItem -Target $targetName -Name $server.Name -Status 'mismatch' -Expected $expectedText -Detail (Get-ClaudeMcpPlanMessage -Item $planItem))) }
                default {
                    $detail = if ($server.Type -eq 'http') { '未登記；執行 Register-McpServer.ps1 -McpLab 登記' } else { '未登記；執行 Register-McpServer.ps1 -InfraLab -InfraLabDistro <發行版> -InfraLabWslRepo <WSL 內路徑> 登記（值取自 WSL 內 task mcp:config 印出的命令）' }
                    $items.Add((New-McpCheckItem -Target $targetName -Name $server.Name -Status 'missing' -Expected $expectedText -Detail $detail))
                }
            }
        }
    }

    if ($Group -contains 'mcp-lab') {
        try {
            $httpServers = @($template | Where-Object { $_.Type -eq 'http' })
            $ports = @($httpServers | ForEach-Object { ([uri]$_.Url).Port } | Sort-Object -Unique)
            if ($ports.Count -gt 0) {
                $openMap = Get-TcpPortOpenMap -Port $ports -TimeoutMs 500 -HostName $expectedHost
                $closedNames = @($httpServers | Where-Object { -not $openMap[([uri]$_.Url).Port] } | ForEach-Object { $_.Name })
                if ($closedNames.Count -gt 0) {
                    $Note.Add(('mcp-lab（' + $expectedHost + '）的 ' + $closedNames.Count + ' 個埠無回應（' + ($closedNames -join '、') + '）；依 mcp-lab repo 的 README 啟動服務。服務未啟動不影響本檢查的結果。'))
                }
            }
        }
        catch { $Note.Add('mcp-lab 服務的連接埠探測失敗：' + $_.Exception.Message) }
    }
    if ($Group -contains 'infra-lab') {
        if ((Get-WslStatus) -ceq 'ok') { $items.Add((New-McpCheckItem -Target 'infra-lab' -Name 'wsl' -Status 'ok' -Expected 'wsl --status 結束碼 0')) }
        else { $items.Add((New-McpCheckItem -Target 'infra-lab' -Name 'wsl' -Status 'missing' -Expected 'wsl --status 結束碼 0' -Detail '找不到可用的 WSL（找不到 wsl 命令，或 wsl --status 的結束碼非零）；以系統管理員身分執行 wsl --install 並重新開機，詳見 https://learn.microsoft.com/windows/wsl/install')) }
    }
    return @($items.ToArray())
}

function Invoke-McpRegistrationCheck {
    # 唯讀檢查：回報所選項目是否已登記，不寫入任何檔案。全部符合回傳 0，否則回傳 1；備註（服務未啟動、執行檔不存在）不影響結果。
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('mcp-lab', 'infra-lab', 'flaui', 'playwright')][string[]]$Target,
        [Parameter(Mandatory)][string]$McpTemplatePath,
        [Parameter(Mandatory)][string]$UserMcpPath,
        [Parameter(Mandatory)][string]$CodexConfigPath,
        # 只在 Target 含 flaui 時使用；沒有選 flaui 時呼叫端可傳空字串。
        [Parameter(Mandatory)][AllowEmptyString()][string]$FlaUIPath,
        [AllowNull()][AllowEmptyString()][string]$InfraLabDistro,
        [AllowNull()][AllowEmptyString()][string]$InfraLabWslRepo,
        # .local\machine.json 的路徑；FlaUI 檢查時一併檢查其 codex_accounts 登記的派工帳號與 mcp_commands.flaui-mcp（agy 入口讀取的位置）。省略時不檢查這兩項；檔案不存在時帳號部分只檢查桌面版，mcp_commands.flaui-mcp 為缺少。
        [AllowNull()][AllowEmptyString()][string]$MachineConfigPath,
        # Playwright MCP 的輸出目錄（絕對路徑）；省略時依 Resolve-PlaywrightOutputDir 取預設值 <LocalAppData>\ai-agents\playwright-mcp。LocalAppData 供測試注入，省略時讀 %LOCALAPPDATA%。
        [AllowNull()][AllowEmptyString()][string]$PlaywrightOutputDir,
        [AllowNull()][AllowEmptyString()][string]$LocalAppData = $env:LOCALAPPDATA,
        # mcp-lab 的預期主機；省略時取已登記 http 伺服器一致的主機，再否則 127.0.0.1。
        [AllowNull()][AllowEmptyString()][string]$McpLabHost
    )

    $notes = New-Object 'System.Collections.Generic.List[string]'
    $items = New-Object 'System.Collections.Generic.List[object]'
    $claudeGroups = @($Target | Where-Object { $_ -notin @('flaui', 'playwright') })
    if ($claudeGroups.Count -gt 0) {
        foreach ($item in @(Get-ClaudeMcpCheckItem -Group $claudeGroups -McpTemplatePath $McpTemplatePath -UserMcpPath $UserMcpPath -InfraLabDistro $InfraLabDistro -InfraLabWslRepo $InfraLabWslRepo -Note $notes -McpLabHost $McpLabHost)) { $items.Add($item) }
    }
    $registeredFixed = $null
    if ($Target -contains 'flaui' -or $Target -contains 'playwright') { $registeredFixed = Get-ClaudeUserMcpServer -Path $UserMcpPath }
    if ($Target -contains 'flaui') {
        # 沒有 Codex 桌面版設定檔且沒有登記派工帳號時視為不使用 Codex，Codex 端不列為缺少，只在備註說明。
        $registeredForCheck = Get-FlaUIRegisteredAccount -MachineConfigPath $MachineConfigPath
        if (-not (Test-Path -LiteralPath $CodexConfigPath) -and $null -eq $registeredForCheck.Error -and $registeredForCheck.Accounts.Count -eq 0) {
            $notes.Add("沒有 Codex 桌面版設定檔 $CodexConfigPath，也沒有登記的派工帳號，未檢查 Codex 端的 flaui-mcp。")
        }
        else {
            $items.Add((Get-FlaUIMcpCheckItem -ConfigPath $CodexConfigPath -ExecutablePath $FlaUIPath -Note $notes))
            foreach ($accountItem in @(Get-FlaUIAccountCheckItem -MachineConfigPath $MachineConfigPath -DesktopConfigPath $CodexConfigPath -Note $notes)) { $items.Add($accountItem) }
        }
        $items.Add((Get-ClaudeFixedStdioCheckItem -Definition (Get-FlaUIClaudeMcpDefinition -ExecutablePath $FlaUIPath) -Registered $registeredFixed -Target 'flaui' -ItemName 'flaui-mcp（Claude Code）' `
                    -Expected ('stdio，command 為 ' + $FlaUIPath) -RegisterHint '執行 Register-McpServer.ps1 -FlaUI 登記（Claude Code 使用者層）'))
        if (-not [string]::IsNullOrWhiteSpace($MachineConfigPath)) { $items.Add((Get-FlaUIMachineCheckItem -MachineConfigPath $MachineConfigPath -ExecutablePath $FlaUIPath)) }
    }
    if ($Target -contains 'playwright') {
        $playwrightName = 'playwright（Claude Code）'
        $resolved = Resolve-PlaywrightOutputDir -OutputDir $PlaywrightOutputDir -LocalAppData $LocalAppData
        if (-not $resolved.Ok) {
            $items.Add((New-McpCheckItem -Target 'playwright' -Name $playwrightName -Status 'unknown' -Expected '輸出目錄可決定' -Detail $resolved.Message))
        }
        else {
            $definition = Get-PlaywrightMcpDefinition -OutputDir $resolved.Path
            $items.Add((Get-ClaudeFixedStdioCheckItem -Definition $definition -Registered $registeredFixed -Target 'playwright' -ItemName $playwrightName `
                        -Expected ('stdio，經 cmd /c npx -y @playwright/mcp@latest --isolated --caps=storage 啟動，輸出目錄為 ' + $resolved.Path) -RegisterHint '執行 Register-McpServer.ps1 -Playwright 登記'))
        }
        if ($null -eq (Get-Command -Name 'npx' -ErrorAction SilentlyContinue)) {
            $notes.Add('找不到 npx；Playwright MCP 啟動時會失敗。腳本不安裝 Node.js')
        }
    }

    $label = @{ ok = '符合'; missing = '缺少'; mismatch = '內容不符'; unknown = '無法判定' }
    Write-Host "`n>>> MCP 登記唯讀檢查：只讀取現況，不寫入任何檔案。" -ForegroundColor Cyan
    foreach ($group in @('mcp-lab', 'infra-lab', 'flaui', 'playwright', 'claude')) {
        $groupItems = @($items | Where-Object { $_.Target -ceq $group })
        if ($groupItems.Count -eq 0) { continue }
        Write-Host ("`n" + $(switch ($group) { 'mcp-lab' { 'mcp-lab（Claude Code）' } 'infra-lab' { 'infra-lab（Claude Code）' } 'flaui' { 'FlaUI.Mcp（Codex 桌面版、派工帳號、machine.json 與 Claude Code）' } 'playwright' { 'Playwright MCP（Claude Code）' } default { 'Claude Code' } })) -ForegroundColor Cyan
        foreach ($item in $groupItems) {
            $color = switch ($item.Status) { 'ok' { 'DarkGreen' } 'unknown' { 'Yellow' } default { 'Red' } }
            $line = '  [' + $label[$item.Status] + '] ' + $item.Name
            if ($item.Status -cne 'ok') {
                if (-not [string]::IsNullOrEmpty($item.Expected)) { $line += '；預期：' + $item.Expected }
                if (-not [string]::IsNullOrEmpty($item.Detail)) { $line += '；' + $item.Detail }
            }
            Write-Host $line -ForegroundColor $color
        }
    }
    foreach ($noteText in $notes) { Write-Host ("`n備註：" + $noteText) -ForegroundColor DarkGray }
    $notOk = @($items | Where-Object { $_.Status -cne 'ok' }).Count
    Write-Host ''
    Write-Host ('統計：共 {0} 項，符合 {1}、其他 {2}。' -f $items.Count, ($items.Count - $notOk), $notOk) -ForegroundColor $(if ($notOk -eq 0) { 'Green' } else { 'Yellow' })
    if ($notOk -gt 0) { return 1 }
    return 0
}

function Invoke-McpRegistration {
    # 登記所選項目，只寫設定。回傳 Problems（沒有完成的項目數，腳本以此決定結束碼）與各項結果。
    # differs（已登記但與預期不同）在沒有 -Replace 時只回報、保留現有登記，不算問題；失敗、缺值、FlaUI 執行檔或設定檔不存在、設定檔寫法無法確定算問題。
    # -Replace 時 differs 的項目改用預期內容（先備份使用者層登記檔）；replace-failed 與缺值（needs-values）算問題。
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][ValidateSet('mcp-lab', 'infra-lab', 'flaui', 'playwright')][string[]]$Target,
        [Parameter(Mandatory)][string]$McpTemplatePath,
        [Parameter(Mandatory)][string]$UserMcpPath,
        [Parameter(Mandatory)][string]$CodexConfigPath,
        # 只在 Target 含 flaui 時使用；沒有選 flaui 時呼叫端可傳空字串。
        [Parameter(Mandatory)][AllowEmptyString()][string]$FlaUIPath,
        [Parameter(Mandatory)][string]$BackupRoot,
        [AllowNull()][AllowEmptyString()][string]$InfraLabDistro,
        [AllowNull()][AllowEmptyString()][string]$InfraLabWslRepo,
        # .local\machine.json 的路徑；FlaUI 寫入完成後一併處理其 codex_accounts 登記的派工帳號，並把同一個路徑寫入 mcp_commands.flaui-mcp（agy 入口讀取的位置）。省略時不寫 machine.json；檔案不存在時帳號部分只處理桌面版，machine.json 建立新檔。
        [AllowNull()][AllowEmptyString()][string]$MachineConfigPath,
        # Playwright MCP 的輸出目錄（絕對路徑）；省略時依 Resolve-PlaywrightOutputDir 取預設值 <LocalAppData>\ai-agents\playwright-mcp。LocalAppData 供測試注入，省略時讀 %LOCALAPPDATA%。
        [AllowNull()][AllowEmptyString()][string]$PlaywrightOutputDir,
        [AllowNull()][AllowEmptyString()][string]$LocalAppData = $env:LOCALAPPDATA,
        # mcp-lab（http 伺服器）的主機，預設 127.0.0.1；埠號依範本。
        [AllowNull()][AllowEmptyString()][string]$McpLabHost,
        [switch]$Replace
    )

    $problems = 0
    $claudeResults = @()
    $fixedStdioResults = @()
    $flauiResult = $null
    $accountResults = @()
    $machineResult = $null
    $backupContext = New-ConfigBackupContext
    # Claude 端的前置失敗（找不到 claude CLI、登記檔無法讀取）整個 Claude 端只計一個問題，之後的 Claude 步驟略過。
    $claudeFailed = $false
    $claudeGroups = @($Target | Where-Object { $_ -notin @('flaui', 'playwright') })
    if ($claudeGroups.Count -gt 0) {
        Write-Host "`n>>> 正在登記 Claude Code 的 MCP 伺服器（$($claudeGroups -join '、')）..." -ForegroundColor Cyan
        try {
            if ($claudeGroups -contains 'infra-lab' -and (Get-WslStatus) -cne 'ok') {
                Write-Warning '找不到可用的 WSL（找不到 wsl 命令，或 wsl --status 的結束碼非零）。登記只寫設定，仍會繼續；infra-lab 要等 WSL 可用才能啟動。'
            }
            $httpHost = if ([string]::IsNullOrEmpty($McpLabHost)) { '127.0.0.1' } else { $McpLabHost }
            $claudeResults = @(Invoke-ClaudeMcpStep -McpTemplatePath $McpTemplatePath -UserMcpPath $UserMcpPath -InfraLabDistro $InfraLabDistro -InfraLabWslRepo $InfraLabWslRepo -Group $claudeGroups -HttpHost $httpHost -Replace:$Replace -BackupRoot $BackupRoot -WhatIf:$WhatIfPreference)
            $problems += @($claudeResults | Where-Object { $_.Status -in @('failed', 'needs-values', 'replace-failed') }).Count
        }
        catch {
            Write-Warning $_.Exception.Message
            $problems++
            $claudeFailed = $true
        }
    }

    if ($Target -contains 'flaui') {
        Write-Host "`n>>> 正在寫入 Codex 桌面版的 flaui-mcp 指令..." -ForegroundColor Cyan
        $flauiResult = Set-FlaUIMcpCommand -ConfigPath $CodexConfigPath -ExecutablePath $FlaUIPath -BackupRoot $BackupRoot -BackupContext $backupContext -WhatIf:$WhatIfPreference
        # 沒有 Codex 桌面版設定檔且沒有登記派工帳號時視為不使用 Codex：略過 Codex 端，不計為問題。有登記派工帳號時仍需要桌面版設定檔。
        $codexUnused = $false
        if ($flauiResult.Status -ceq 'config-missing') {
            $registeredForSkip = Get-FlaUIRegisteredAccount -MachineConfigPath $MachineConfigPath
            $codexUnused = ($null -eq $registeredForSkip.Error -and $registeredForSkip.Accounts.Count -eq 0)
        }
        if ($codexUnused) { Write-Host "  沒有 Codex 桌面版設定檔 $CodexConfigPath，也沒有登記的派工帳號，略過 Codex 端。" -ForegroundColor DarkGray }
        else {
            switch ($flauiResult.Status) {
                { $_ -in @('added', 'updated') } { Write-Host ('  ✅  ' + $flauiResult.Message) -ForegroundColor DarkGreen; if ($flauiResult.BackupPath) { Write-Host ('    原檔備份：' + $flauiResult.BackupPath) } }
                'unchanged' { Write-Host ('  ' + $flauiResult.Message) -ForegroundColor DarkGray }
                'whatif' { Write-Host ('  ' + $flauiResult.Message) }
                default { Write-Warning $flauiResult.Message; $problems++ }
            }
        }

        # 摘要的內容：桌面版的結果與派工帳號的件數。訊息只含路徑、帳號名稱與原因，不印出設定檔的其他內容。
        $desktopLabel = if ($codexUnused) { '略過（未使用 Codex）' } else { switch ($flauiResult.Status) { 'added' { '新增' } 'updated' { '更新' } 'unchanged' { '未變更' } 'whatif' { '預覽（未寫入）' } default { '未完成' } } }
        $accountSummary = if ($codexUnused) { '派工帳號 沒有登記' } else { '派工帳號 未處理' }
        $accountUpdated = 0
        $accountUnchanged = 0
        $accountSkipped = 0
        $accountPreview = 0

        # 派工帳號：桌面版已是指定路徑（寫入、已相符或預演）時才處理，讓帳號與桌面版一致；桌面版沒有完成時不動帳號，避免兩邊分歧。
        if ($flauiResult.Status -in @('added', 'updated', 'unchanged', 'whatif')) {
            $registered = Get-FlaUIRegisteredAccount -MachineConfigPath $MachineConfigPath
            if ($null -ne $registered.Error) {
                Write-Warning ('派工帳號登記無法讀取，桌面版已處理完成，但全部派工帳號都沒有更新。原因：' + $registered.Error + "。請修正登記檔 ${MachineConfigPath}（主 checkout 的 .local\machine.json）的登記，或補回該帳號目錄，之後重新執行同一個命令。")
                $accountSummary = '派工帳號 全部略過（登記無法讀取）'
                $problems++
            }
            elseif ($registered.Accounts.Count -eq 0) {
                Write-Host '  沒有登記的派工帳號（.local\machine.json 不存在或沒有 codex_accounts），只處理桌面版。' -ForegroundColor DarkGray
                $accountSummary = '派工帳號 沒有登記'
            }
            else {
                Write-Host "`n>>> 正在處理派工帳號的 flaui-mcp 指令..." -ForegroundColor Cyan
                $accountList = New-Object 'System.Collections.Generic.List[object]'
                foreach ($account in $registered.Accounts) {
                    $accountResult = Set-FlaUIMcpAccountCommand -AccountName $account.name -AccountHome $account.codex_home -ExecutablePath $FlaUIPath -SourceConfigPath $CodexConfigPath -BackupRoot $BackupRoot -BackupContext $backupContext -WhatIf:$WhatIfPreference
                    $accountList.Add($accountResult)
                    switch ($accountResult.Status) {
                        { $_ -in @('added', 'updated') } { $accountUpdated++; Write-Host ('  ✅  ' + $accountResult.Message) -ForegroundColor DarkGreen; if ($accountResult.BackupPath) { Write-Host ('    原檔備份：' + $accountResult.BackupPath) } }
                        'unchanged' { $accountUnchanged++; Write-Host ('  ' + $accountResult.Message) -ForegroundColor DarkGray }
                        'whatif' { $accountPreview++; Write-Host ('  ' + $accountResult.Message) }
                        default {
                            $accountSkipped++
                            Write-Warning ("派工帳號 $($account.name) 被略過，其他帳號照常處理。原因：" + $accountResult.Message)
                            $problems++
                        }
                    }
                }
                $accountResults = @($accountList.ToArray())
                $accountSummary = if ($WhatIfPreference) { "派工帳號 預覽將更新 $accountPreview、未變更 $accountUnchanged、略過 $accountSkipped" } else { "派工帳號 已更新 $accountUpdated、未變更 $accountUnchanged、略過 $accountSkipped" }
            }
        }
        elseif (-not $codexUnused) {
            Write-Warning '桌面版的 flaui-mcp 沒有完成，派工帳號沒有被更動。請排除上面桌面版的問題後，重新執行同一個命令。'
        }

        # machine.json 的 mcp_commands.flaui-mcp（agy 入口讀取的位置）：只依執行檔存在且路徑為完整的絕對路徑判定，與 Codex 桌面版是否完成無關（不使用 Codex 的人仍可使用 agy）。
        # 執行檔不存在或路徑無效已由上方桌面版步驟計一個問題，這裡略過並說明，不重複計數。
        $machineSummary = 'machine.json 未處理'
        if (-not [string]::IsNullOrWhiteSpace($MachineConfigPath)) {
            Write-Host "`n>>> 正在寫入 machine.json 的 flaui-mcp 指令（agy 取證使用）..." -ForegroundColor Cyan
            $machineResult = Set-FlaUIMachineMcpCommand -MachineConfigPath $MachineConfigPath -ExecutablePath $FlaUIPath -BackupRoot $BackupRoot -BackupContext $backupContext -WhatIf:$WhatIfPreference
            switch ($machineResult.Status) {
                { $_ -in @('added', 'updated') } { Write-Host ('  ✅  ' + $machineResult.Message) -ForegroundColor DarkGreen; if ($machineResult.BackupPath) { Write-Host ('    原檔備份：' + $machineResult.BackupPath) }; $machineSummary = 'machine.json ' + $(if ($machineResult.Status -ceq 'added') { '新增' } else { '更新' }) }
                'unchanged' { Write-Host ('  ' + $machineResult.Message) -ForegroundColor DarkGray; $machineSummary = 'machine.json 未變更' }
                'whatif' { Write-Host ('  ' + $machineResult.Message); $machineSummary = 'machine.json 預覽（未寫入）' }
                { $_ -in @('invalid-path', 'executable-missing') } { Write-Host ('  ' + $machineResult.Message) -ForegroundColor Yellow; $machineSummary = 'machine.json 未寫入（執行檔無效）' }
                default { Write-Warning ('machine.json 沒有寫入：' + $machineResult.Message); $problems++; $machineSummary = 'machine.json 未完成' }
            }
        }
        $summaryPrefix = if ($WhatIfPreference) { 'FlaUI 摘要（預覽，沒有寫入任何檔案）' } else { 'FlaUI 摘要' }
        Write-Host ("`n${summaryPrefix}：桌面版 $desktopLabel；$accountSummary；$machineSummary。") -ForegroundColor $(if ($problems -eq 0) { 'Green' } else { 'Yellow' })
    }
    # Playwright MCP 與 FlaUI.Mcp 的 Claude 使用者層登記，在 mcp-lab、infra-lab 與 Codex 端的 FlaUI 步驟之後執行。
    $fixedDefinitions = New-Object 'System.Collections.Generic.List[object]'
    if ($Target -contains 'playwright') {
        $resolvedOutput = Resolve-PlaywrightOutputDir -OutputDir $PlaywrightOutputDir -LocalAppData $LocalAppData
        if ($resolvedOutput.Ok) { $fixedDefinitions.Add((Get-PlaywrightMcpDefinition -OutputDir $resolvedOutput.Path)) }
        else {
            Write-Warning ('Playwright MCP 未登記：' + $resolvedOutput.Message)
            $problems++
        }
    }
    if ($Target -contains 'flaui') {
        # 執行檔存在且路徑為完整的絕對路徑時才登記；缺失或路徑無效已由下方 Codex 步驟計一個問題，這裡略過並說明，不重複計數。
        # Codex 桌面版設定檔不存在不阻擋這個步驟（只使用 Claude 的人仍可登記）。
        if ([IO.Path]::IsPathFullyQualified($FlaUIPath) -and (Test-Path -LiteralPath $FlaUIPath -PathType Leaf)) { $fixedDefinitions.Add((Get-FlaUIClaudeMcpDefinition -ExecutablePath $FlaUIPath)) }
        else { Write-Host "`n>>> FlaUI.Mcp 的執行檔不存在或路徑不是完整的絕對路徑，略過 Claude Code 使用者層的 flaui-mcp 登記（問題由上方的 Codex 步驟回報）。" -ForegroundColor Yellow }
    }
    if ($fixedDefinitions.Count -gt 0) {
        if ($claudeFailed) {
            Write-Host "`n>>> Claude Code 的 MCP 前置步驟已失敗（上方警告），略過 Playwright MCP 與 FlaUI.Mcp 的 Claude 端登記。" -ForegroundColor Yellow
        }
        else {
            Write-Host "`n>>> 正在登記 Claude Code 的 MCP 伺服器（$((@($fixedDefinitions | ForEach-Object { $_.Name })) -join '、')）..." -ForegroundColor Cyan
            try {
                $fixedStdioResults = @(Invoke-ClaudeFixedStdioMcpStep -Definition $fixedDefinitions.ToArray() -UserMcpPath $UserMcpPath -Replace:$Replace -BackupRoot $BackupRoot -WhatIf:$WhatIfPreference)
                $problems += @($fixedStdioResults | Where-Object { $_.Status -in @('failed', 'invalid-path', 'replace-failed', 'needs-values') }).Count
            }
            catch {
                Write-Warning $_.Exception.Message
                $problems++
                $claudeFailed = $true
            }
        }
    }
    return [pscustomobject]@{ Problems = $problems; ClaudeResults = $claudeResults; ClaudeFixedStdioResults = $fixedStdioResults; FlaUIResult = $flauiResult; AccountResults = $accountResults; MachineResult = $machineResult }
}
