# 派工環境

Claude 可以把審查、事實校閱、測試取證等工作交給 Codex 或 Antigravity。兩者都是選用項目，沒有準備時由 Claude 承接，承接順序寫在 `scripts/dispatch/executor-registry.json`。

## Codex 派工環境

需要讓 Claude 把審查、測試取證等工作交給 Codex 時才需要這一步。

**Codex CLI。**

- 先安裝 Node.js（`winget install OpenJS.NodeJS.LTS`），再以 `npm i -g @openai/codex` 安裝，更新使用 `codex update`。桌面版隨附的 `bin\codex.exe` 不會隨桌面版更新，不能用於派工。
- 安裝或更換機器後執行 `codex --version` 與 `codex doctor`，確認 PATH 上的 `codex` 可用。
- 派工需要 Codex 的 MXC 沙盒與 PowerShell 7。

**派工帳號。** 派工使用專用的 Codex 帳號目錄，與 Codex 桌面版的 `~/.codex` 分開，派工不會切換桌面版的登入。桌面版與派工帳號若登入同一個 ChatGPT 帳號，兩邊共用額度。

```powershell
~\.ai-agents\scripts\New-CodexDispatchAccount.ps1 -Name account-a
```

- 腳本建立 `~/.codex-<名稱>` 目錄、最小的 `config.toml` 與檔位設定檔的連結，並登記到 `~/.ai-agents/.local/machine.json`。重跑只補缺少的部分，加上 `-WhatIf` 可預覽。
- 建立連結的權限不足時，改以具備建立 Symbolic Link 權限的 pwsh（例如系統管理員身分）重新執行。
- 有使用 FlaUI.Mcp 時，建立帳號後再執行一次 `Register-McpServer.ps1 -FlaUI`，新帳號才會取得它的設定。
- 腳本不執行登入，最後會印出已帶 `CODEX_HOME` 的登入命令，由你自行執行。
- `-ProjectPath <專案路徑>` 可預先把專案加入該帳號的信任清單。
- 帳號閒置過久時登入會失效。派工回報 401 時，結果會附上該帳號的重新登入命令。
- 帳號額度用完時，派工會暫時略過該帳號，到期後自動恢復。重新訂閱或額度提前恢復時，執行下列命令立即恢復，加上 `-Account <名稱>` 只清指定帳號，加上 `-WhatIf` 可預覽。

```powershell
~\.ai-agents\scripts\Clear-CodexAccountHealth.ps1
```

**檔位設定。** 派工的 model 與推理強度依檔位決定，檔位清單與設定寫在 `scripts/dispatch/executor-registry.json`。

- 查詢現行檔位：`pwsh -NoProfile -File scripts\Select-DispatchExecutor.ps1 -Describe`。
- 要改設定只改登錄表。各帳號目錄的檔位設定檔是指向 repo 產生檔的連結，不能單機覆寫。派工前發現不一致時會停止並列出修正命令。

**Windows 長路徑。** 線工作樹內的 NuGet 套件路徑可能超過 260 字元。Setup 會檢查是否已啟用，以系統管理員身分執行下列命令可啟用，設定後需重新登入或重開機。

```powershell
~\.ai-agents\scripts\Setup-AIGlobalConfig.ps1 -EnableLongPaths
```

## Antigravity 派工環境

需要讓 Claude 把審查、事實校閱、影像產生、UI Demo 起草或瀏覽器與桌面的測試取證交給 Antigravity（Gemini）時才需要這一步。

**agy CLI。**

- 依官方文件 <https://antigravity.google/docs/install/> 安裝，預設位置為 `%LOCALAPPDATA%\agy\bin\agy.exe`。
- 安裝後在互動終端機執行 `agy` 完成登入。派工使用這個登入帳號，沒有多帳號切換。
- Setup 檢查 agy 版本時若逾時，只會印出警告，不影響其他步驟。

**全域規則與 skill。** 安裝 agy 後以系統管理員身分重跑 Setup，Setup 會建立 `~/.gemini/config/AGENTS.md` 連結到 `instructions.md`。agy 另外會讀取 Codex 已在使用的 `~/.agents/skills`，不另建 skill 連結。

舊的 `~/.antigravity-agents` 設定已不再使用。`~/.gemini` 下若還有指向它的連結，Setup 會印出警告、`-Check` 會列為 `agy-legacy-link`，兩者都不會刪除，請確認後自行移除。

**權限設定。** `~/.gemini/antigravity-cli/settings.json` 與 `~/.gemini/config/config.json` 的 `permissions.allow` 只能含 `read_file(...)` 與 `read_url(...)` 兩種規則，含其他規則時派工入口拒絕執行。`-Check` 的 `agy-permissions` 會列出不符的規則，請自行移除。

桌面操作的測試取證需要先執行 `Register-McpServer.ps1 -FlaUI`，見 [MCP 伺服器的安裝與登記](./mcp-servers.md)。

**額度與暫時略過。** Antigravity 回報額度用完或不支援設定的 model 時，派工會暫時略過它，改派其他執行者，到期後自動恢復。額度提前恢復或更換訂閱後，可執行下列命令清除記錄，加 `-WhatIf` 只列出將清除的項目。

```powershell
~\.ai-agents\scripts\Clear-AgyHealth.ps1 -All
```

派工入口、結果判定與健康記錄的細節見 `skills/agy-dispatch/SKILL.md`。
