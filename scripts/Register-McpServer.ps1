#Requires -Version 7.0
<#
.SYNOPSIS
把 mcp-lab、infra-lab、Playwright MCP 與 FlaUI.Mcp 登記到 Claude Code 與 Codex 桌面版的設定，只寫設定。

.DESCRIPTION
腳本不拉 repo、不下載、不安裝、不啟動服務；這些伺服器的安裝與啟動依 README 手動完成。不需要系統管理員身分。

-McpLab     把範本 templates\claude-mcp-servers.json 的 11 個伺服器登記到 Claude Code 使用者層，名稱不變，已存在者預設不覆寫。主機預設 127.0.0.1，可用 -McpLabHost 指定，埠號依範本。
-McpLabHost mcp-lab 的主機名稱或 IPv4 位址（只接受英數、連字號與句點分隔的標籤）。只能與 -McpLab，或沒有指定項目的 -Check 一起使用；-Check 時省略則取已登記的主機。
-Replace    已登記但內容與預期不同的項目改用預期內容：先把 ~\.claude.json 備份到 -BackupRoot，再以 claude mcp remove 移除舊登記並重新登記。不能與 -Check 一起使用。
            取代失敗時訊息含備份檔路徑；舊登記已移除而新登記失敗時以結束碼 1 回報。沒有 -Replace 時已存在而不同的項目維持保留，只回報。
-InfraLab   把 infra-lab 登記到 Claude Code 使用者層（已存在而不同時，加 -Replace 取代）。首次登記需要 -InfraLabDistro 與 -InfraLabWslRepo，值取自在 WSL 內執行 task mcp:config 印出的命令；登記後存於 ~\.claude.json，重跑不必再提供。
-Playwright 把 Playwright MCP（cmd /c npx -y @playwright/mcp@latest --isolated --caps=storage；套件規格與 Codex test 檔位相同，--isolated 使瀏覽器 profile 只存在記憶體，--caps=storage 啟用載入登入狀態檔的工具）登記到 Claude Code 使用者層，名稱 playwright，已存在者預設不覆寫。
            以環境變數 PLAYWRIGHT_MCP_OUTPUT_DIR 設定輸出目錄，預設為 %LOCALAPPDATA%\ai-agents\playwright-mcp（這台電腦的所有專案共用），可用 -PlaywrightOutputDir 指定（相對路徑會先轉成絕對路徑）。
            預設值與目前的工作目錄、repo 或連結的 worktree 無關，從任何位置執行結果相同。只有未指定 -PlaywrightOutputDir 時才需要 %LOCALAPPDATA%，未設定時不登記並回報，改以 -PlaywrightOutputDir 指定即可登記。腳本不安裝 Node.js、Chrome 或 Playwright 瀏覽器。
-FlaUI      把 FlaUI.Mcp 執行檔路徑寫入 Codex 桌面版設定檔（~\.codex\config.toml）的 [mcp_servers.flaui-mcp] 的 command，並同步更新 .local\machine.json 的 codex_accounts 登記的每個派工帳號的 config.toml；
            同一個路徑也登記到 Claude Code 使用者層（名稱 flaui-mcp，已存在者預設不覆寫）。Claude 端的登記只在執行檔存在且路徑為絕對路徑時進行，不受 Codex 桌面版設定檔是否存在影響。
            同一個路徑另外寫入 -MachineConfigPath 指定的 machine.json 的 mcp_commands.flaui-mcp，供 agy 的 test 派工取得 FlaUI.Mcp 的執行檔（agy 入口只讀這個位置，不讀 Claude 或 Codex 的設定）。
            只新增或更新這個鍵，其餘內容（含 codex_accounts 與鍵的順序）不變；值已相同時不寫入；machine.json 不存在時建立只含 schema 與 mcp_commands 的檔案；schema 不是 ai-agents.machine.v1、mcp_commands 不是物件或檔案不是合法 JSON 時不寫入並回報。
            與 Claude 端相同，只依執行檔存在且路徑為絕對路徑進行，不受 Codex 桌面版設定檔是否存在影響；執行檔或路徑無效的問題由桌面版步驟計一次，不重複計數。
            預設路徑為 %LOCALAPPDATA%\Programs\FlaUI-MCP\FlaUI.Mcp.exe，可用 -FlaUIPath 指定其他路徑（相對路徑會先轉成絕對路徑）。只有選了 -FlaUI 且未指定 -FlaUIPath 時才需要 %LOCALAPPDATA%，未設定時回報並以結束碼 1 結束。
            桌面版與帳號的 [mcp_servers.flaui-mcp] 已存在時只改 command 那一行，其餘內容（含帳號的 enabled = false）不變；帳號沒有該表時依 Setup 複製的形式追加整張表（含 enabled = false）。
            執行檔不存在或設定檔不存在時不寫入並回報；單一帳號的設定檔不存在、讀不到或寫法無法確定時略過該帳號並回報，其餘帳號照常處理，最後結束碼為 1。沒有登記帳號或沒有 machine.json 時只處理桌面版，不影響結束碼。
            每個檔案寫入前各備份一份到 .local\ai-sessions\backups\<時間戳>\（桌面版為 desktop\config.toml，帳號為 accounts\<帳號名稱>\config.toml，machine.json 為 machine\machine.json）並附 manifest.txt（備份根目錄可用 -BackupRoot 指定）；machine.json 不存在而建立新檔時沒有原檔可備份。
            取代檔案前會確認原檔自讀取後未被改動，改動過就不寫入並回報；設定檔是符號連結時寫入連結指向的實際檔案。
            -MachineConfigPath 指定 machine.json（帳號登記與 mcp_commands），預設為本腳本所在 checkout 的 .local\machine.json；agy 入口讀的是主 checkout 的那一份，在連結的 worktree 執行時以 -MachineConfigPath 指向主 checkout 的檔案。
-Check      唯讀檢查，回報所選項目是否已登記，不寫入任何檔案；沒有指定項目時檢查全部四項。infra-lab 另檢查 WSL 是否存在，缺少時結束碼非零。
            FlaUI 另檢查每個派工帳號的 command 是否與桌面版相同，不同時指出帳號名稱並使結束碼非零，並檢查 Claude Code 使用者層的 flaui-mcp 與 machine.json 的 mcp_commands.flaui-mcp 是否登記為同一個路徑（缺少或不同時結束碼非零）。
            mcp-lab 服務未啟動與 FlaUI.Mcp 執行檔不存在只在備註提示，不影響結束碼。
-WhatIf     預演，不寫入任何東西。

沒有指定任何項目（且沒有 -Check）時不做任何寫入，印出用法。結束碼：全部完成或符合為 0，否則為 1。

.EXAMPLE
Register-McpServer.ps1 -McpLab

.EXAMPLE
Register-McpServer.ps1 -McpLab -McpLabHost 192.168.1.20 -Replace

.EXAMPLE
Register-McpServer.ps1 -InfraLab -InfraLabDistro Ubuntu -InfraLabWslRepo /opt/infra-lab

.EXAMPLE
Register-McpServer.ps1 -Playwright -PlaywrightOutputDir D:\Tools\playwright-mcp-output

.EXAMPLE
Register-McpServer.ps1 -FlaUI -FlaUIPath D:\Tools\FlaUI-MCP\FlaUI.Mcp.exe -WhatIf

.EXAMPLE
Register-McpServer.ps1 -Check
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$McpLab,
    [switch]$InfraLab,
    [switch]$FlaUI,
    [switch]$Playwright,
    [string]$InfraLabDistro,
    [string]$InfraLabWslRepo,
    [string]$PlaywrightOutputDir,
    [string]$FlaUIPath,
    [string]$CodexConfigPath = (Join-Path $env:USERPROFILE '.codex\config.toml'),
    [string]$MachineConfigPath,
    [string]$BackupRoot,
    [string]$McpLabHost,
    [switch]$Replace,
    [switch]$Check
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'lib\claude-user-config.ps1')
. (Join-Path $PSScriptRoot 'codex-run\45-profile-sync.ps1')
. (Join-Path $PSScriptRoot 'dispatch\common-runtime.ps1')
. (Join-Path $PSScriptRoot 'dispatch\git-baseline.ps1')
. (Join-Path $PSScriptRoot 'dispatch\dispatch-evidence.ps1')
. (Join-Path $PSScriptRoot 'lib\mcp-registration.ps1')

$targets = @()
if ($McpLab) { $targets += 'mcp-lab' }
if ($InfraLab) { $targets += 'infra-lab' }
if ($FlaUI) { $targets += 'flaui' }
if ($Playwright) { $targets += 'playwright' }

if ($targets.Count -eq 0) {
    if (-not $Check) {
        Write-Host @'
用法：Register-McpServer.ps1 [-McpLab [-McpLabHost <主機>]] [-InfraLab] [-FlaUI] [-Playwright] [-Replace] [-Check] [-WhatIf]

  -McpLab      登記 mcp-lab 的 11 個伺服器到 Claude Code 使用者層（主機預設 127.0.0.1，可用 -McpLabHost 指定，埠號依範本）
  -Replace     已登記但與預期不同的項目改用預期內容（先備份 ~\.claude.json）；不能與 -Check 一起使用
  -InfraLab    登記 infra-lab 到 Claude Code 使用者層（首次需要 -InfraLabDistro 與 -InfraLabWslRepo）
  -FlaUI       把 FlaUI.Mcp 的執行檔路徑寫入 Codex 桌面版設定檔與各派工帳號的設定檔，登記到 Claude Code 使用者層，並寫入 machine.json 的 mcp_commands.flaui-mcp 供 agy 使用（預設 %LOCALAPPDATA%\Programs\FlaUI-MCP\FlaUI.Mcp.exe，可用 -FlaUIPath 指定）
  -Playwright  登記 Playwright MCP 到 Claude Code 使用者層（輸出目錄預設為 %LOCALAPPDATA%\ai-agents\playwright-mcp，可用 -PlaywrightOutputDir 指定）
  -Check       唯讀檢查所選項目是否已登記；沒有指定項目時檢查全部四項
  -WhatIf      預演，不寫入任何東西

沒有指定任何項目，未做任何事。腳本只寫設定，不拉 repo、不下載、不安裝、不啟動服務；安裝方式見 README.md。
'@
        exit 1
    }
    $targets = @('mcp-lab', 'infra-lab', 'flaui', 'playwright')
}

if (($InfraLabDistro -or $InfraLabWslRepo) -and $targets -notcontains 'infra-lab') {
    Write-Error '-InfraLabDistro 與 -InfraLabWslRepo 只用於 infra-lab，請一併指定 -InfraLab。' -ErrorAction Continue
    exit 1
}
if ($PSBoundParameters.ContainsKey('McpLabHost')) {
    if ($targets -notcontains 'mcp-lab') {
        Write-Error '-McpLabHost 只用於 mcp-lab，請一併指定 -McpLab（或不指定項目只做 -Check）。' -ErrorAction Continue
        exit 1
    }
    if (-not (Test-ClaudeMcpHostName -HostName $McpLabHost)) {
        Write-Error '-McpLabHost 不是有效的主機名稱或 IPv4 位址（只接受英數、連字號與句點分隔的標籤，總長不超過 253）。' -ErrorAction Continue
        exit 1
    }
}
if ($Replace -and $Check) {
    Write-Error '-Replace 不能與 -Check 一起使用；-Check 是唯讀檢查。' -ErrorAction Continue
    exit 1
}
if ($PSBoundParameters.ContainsKey('FlaUIPath') -and $targets -notcontains 'flaui') {
    Write-Error '-FlaUIPath 只用於 FlaUI.Mcp，請一併指定 -FlaUI。' -ErrorAction Continue
    exit 1
}
if ($PSBoundParameters.ContainsKey('PlaywrightOutputDir') -and $targets -notcontains 'playwright') {
    Write-Error '-PlaywrightOutputDir 只用於 Playwright MCP，請一併指定 -Playwright。' -ErrorAction Continue
    exit 1
}

$mcpTemplatePath = Join-Path $repoRoot 'templates\claude-mcp-servers.json'
$userMcpPath = Join-Path $env:USERPROFILE '.claude.json'
if ([string]::IsNullOrEmpty($BackupRoot)) { $BackupRoot = Join-Path $repoRoot '.local\ai-sessions\backups' }
if ([string]::IsNullOrEmpty($MachineConfigPath)) { $MachineConfigPath = Join-Path $repoRoot '.local\machine.json' }

# 路徑參數一律轉成絕對路徑：相對路徑以目前的工作目錄為基準（含 ~），避免把相對路徑寫進設定檔，
# 之後 Codex 桌面版以不同的工作目錄啟動時找不到執行檔。
function ConvertTo-AbsoluteParameterPath {
    param([string]$Name, [string]$Value)
    try { return [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Value)) }
    catch {
        Write-Error ("-{0} 不是有效的路徑：{1}" -f $Name, $Value) -ErrorAction Continue
        exit 1
    }
}
# FlaUI 的預設路徑只在選了 -FlaUI 且未指定 -FlaUIPath 時才計算，沒有選 -FlaUI 的執行不受 %LOCALAPPDATA% 是否設定影響。
if ($targets -contains 'flaui') {
    if (-not $PSBoundParameters.ContainsKey('FlaUIPath')) {
        if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
            Write-Error '環境變數 LOCALAPPDATA 未設定或為空白，無法決定 FlaUI.Mcp 的預設路徑。以 -FlaUIPath 明示執行檔的完整路徑後重新執行。' -ErrorAction Continue
            exit 1
        }
        $FlaUIPath = [IO.Path]::Combine($env:LOCALAPPDATA, 'Programs\FlaUI-MCP\FlaUI.Mcp.exe')
    }
    $FlaUIPath = ConvertTo-AbsoluteParameterPath -Name 'FlaUIPath' -Value $FlaUIPath
}
else { $FlaUIPath = '' }
$CodexConfigPath = ConvertTo-AbsoluteParameterPath -Name 'CodexConfigPath' -Value $CodexConfigPath
$MachineConfigPath = ConvertTo-AbsoluteParameterPath -Name 'MachineConfigPath' -Value $MachineConfigPath
$BackupRoot = ConvertTo-AbsoluteParameterPath -Name 'BackupRoot' -Value $BackupRoot
if ($PSBoundParameters.ContainsKey('PlaywrightOutputDir')) { $PlaywrightOutputDir = ConvertTo-AbsoluteParameterPath -Name 'PlaywrightOutputDir' -Value $PlaywrightOutputDir }

if ($Check) {
    $checkExitCode = Invoke-McpRegistrationCheck -Target $targets -McpTemplatePath $mcpTemplatePath -UserMcpPath $userMcpPath -CodexConfigPath $CodexConfigPath -FlaUIPath $FlaUIPath -InfraLabDistro $InfraLabDistro -InfraLabWslRepo $InfraLabWslRepo -MachineConfigPath $MachineConfigPath `
        -PlaywrightOutputDir $PlaywrightOutputDir -McpLabHost $McpLabHost
    exit $checkExitCode
}

$registration = Invoke-McpRegistration -Target $targets -McpTemplatePath $mcpTemplatePath -UserMcpPath $userMcpPath -CodexConfigPath $CodexConfigPath -FlaUIPath $FlaUIPath `
    -BackupRoot $BackupRoot -InfraLabDistro $InfraLabDistro -InfraLabWslRepo $InfraLabWslRepo -MachineConfigPath $MachineConfigPath -PlaywrightOutputDir $PlaywrightOutputDir -McpLabHost $McpLabHost -Replace:$Replace -WhatIf:$WhatIfPreference
if ($registration.Problems -gt 0) { exit 1 }
exit 0
