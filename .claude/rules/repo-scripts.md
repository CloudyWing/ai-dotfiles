---
paths:
  - "scripts/**"
  - "bin/**"
  - ".githooks/**"
  - "claude-plugins/**"
  - "templates/*.json"
  - "install.ps1"
---

# 腳本、hook 與設定檔的限制

本檔是維護本 repo 腳本、hook、plugin 與設定範本時的限制，讀取上列路徑的檔案時自動載入。不會自動載入而須自行讀取的情況見 `AGENTS.md` §5。

- `scripts/Setup-AIGlobalConfig.ps1` 是建立所有 symlink 的入口。新增需要散佈的目錄或檔案時，需同步更新此腳本。
- 新增或調整 plugin 內容時，同步確認 Setup 的 8b、8c 與 `README.md`「設定放在哪裡」。
- `agents/codex/*.toml` 為 `.githooks/Update-CodexAgents.ps1` 於 pre-commit 由 `agents/shared/*.md` 產生並暫存的生成檔，該腳本在 `Update-Docs.ps1` 之前執行，pre-commit 加 `-FromIndex` 以暫存區的來源產生，`-Check` 只比對不寫檔，來源沒有對應的 toml 會被刪除。函式在 `scripts/lib/codex-agent-sync.ps1`，測試在 `scripts/tests/Test-CodexAgentSync.ps1`。Setup 把 `~/.codex/agents` 連結到 `agents/codex/`，Codex 讀到的是產生後的 toml。
- `docs/agents.md` 與 `docs/skills.md` 為 `.githooks/Update-Docs.ps1` 於 pre-commit 產生的生成檔，請勿手動編輯，手改會在下次 commit 被覆蓋。
- `Update-Docs.ps1` 在 pre-commit 階段只對 `docs/agents.md` 與 `docs/skills.md` 執行 `git add`。這兩個生成檔不手動編輯，通常不會有未暫存的變更；拆成多筆 commit 時，仍依 `git-workflow` skill 先確認 hook 的暫存目標再安排分組。Agent 的 Persona／sub-agent 分類由該腳本的 `$personaAgents` 清單決定；新增 Persona 時需同步更新此清單。
- `scripts/codex-profiles/<檔位>.config.toml` 為 `.githooks/Update-CodexProfiles.ps1` 於 pre-commit 由 `scripts/dispatch/executor-registry.json` 的 `profileSettings` 產生並暫存的生成檔，請勿手動編輯；要改檔位的 model 或推理強度就改登錄表。該腳本以 pwsh 7 執行（`-Check` 只比對不寫檔，pre-commit 加 `-FromIndex` 以暫存區的登錄表產生），在 `Test-StagedDocPath.ps1` 之後由 `pre-commit` 呼叫。各派工帳號目錄的檔位設定檔由 `scripts\Setup-AIGlobalConfig.ps1` 與 `New-CodexDispatchAccount.ps1` 建成指向這些產生檔的連結。
- 執行者登錄表的讀取與結構驗證只在 `scripts/lib/executor-registry.ps1`。`scripts/codex-run/45-profile-sync.ps1` 也 dot-source 它，產生器、Setup、帳號建立與 `Invoke-CodexRun.ps1` 的派工前比對經由後者使用同一組函式。
- 選派入口與派工入口對 Codex 帳號健康狀態檔的讀取與判定只在 `scripts/lib/codex-account-health.ps1`，寫入只在 `scripts/codex-run/40-accounts.ps1`（後者 dot-source 前者）。線狀態面板的資料端 `scripts/Get-LineStatus.ps1` 經 `scripts/lib/codex-account-health.ps1` 的 `Get-CodexHealthDisplayEntry` 唯讀讀取同一個檔（缺欄位的項目只略過該筆；派工判定用的 `Read-CodexHealthState` 遇缺欄位整份視為無效），改動健康狀態檔的欄位時一併確認它與 `claude-plugins/line-status-board/hooks/board/dispatch.ts`（解析欄位）與 `claude-plugins/line-status-board/hooks/board/quota.ts`（可用性判定與顯示）。`scripts/Select-DispatchExecutor.ps1` 恰好 dot-source `scripts/lib/executor-registry.ps1`、`scripts/lib/codex-account-health.ps1`、`scripts/lib/agy-health.ps1` 與 `scripts/lib/ascii-json.ps1` 四個檔（以自身所在位置為基準），不載入 `40-accounts.ps1` 與 `scripts/agy-run/40-health.ps1`。四個 lib 只定義函式，與選派入口同樣不寫檔、不呼叫網路、不讀取環境變數，`scripts/tests/Test-SelectDispatchExecutor.ps1` 的 S03、S06、S07 會檢查。`scripts/Get-LineStatus.ps1` 另經 `scripts/line-status/70-usage.ps1` 以子腳本呼叫 `scripts/Get-LineCost.ps1` 取得各線派工 token，只供面板顯示，選派入口不載入；`-SkipUsage` 略過這項彙整。
- Antigravity（`agy`）執行者由 `scripts/Invoke-AgyRun.ps1` 與 `scripts/agy-run/` 派工。兩個派工入口共用 `scripts/run-common/` 的執行期模組；`scripts/Invoke-AgyRun.ps1` 不載入 `scripts/codex-run/`，`scripts/codex-run/` 不載入 `scripts/agy-run/`。共用模組不放在 `scripts/dispatch/` 下，`scripts/tests/Test-CodexRunOrder.ps1` 的 `ORDER-NO-LEGACY-REFERENCE` 禁止 `codex-run` 與 `run-common` 的模組含 `scripts/dispatch` 字串。`agy-health.json`（與 `machine.json` 同目錄，記錄 usage-limit 與 model-not-supported）的讀取與判定只在 `scripts/lib/agy-health.ps1`，寫入只在 `scripts/agy-run/40-health.ps1`（後者 dot-source 前者）。`scripts/Clear-AgyHealth.ps1` 手動清除記錄，經 `40-health.ps1` 的清除函式寫檔。agy 全域權限設定（`~\.gemini\antigravity-cli\settings.json` 與 `~\.gemini\config\config.json` 的 `permissions.allow`）的唯讀檢查只在 `scripts/lib/agy-settings.ps1`，派工入口的前置檢查與 Setup 的 `-Check`（`agy-permissions` 項目）共用它；該檔不寫入任何 agy 設定。線狀態面板的資料端 `scripts/Get-LineStatus.ps1` 經 `scripts/lib/agy-health.ps1` 唯讀讀取 `agy-health.json`，改動 `agy-health.json` 的欄位時一併確認它與 `claude-plugins/line-status-board/hooks/board/dispatch.ts`（解析欄位）與 `claude-plugins/line-status-board/hooks/board/quota.ts`（可用性判定與顯示）。`scripts/Get-LineStatus.ps1` 另在函式內以唯讀方式載入 `scripts/lib/agy-settings.ps1`，檢查 allow 規則供面板標示 Antigravity 列的權限狀態，不寫入任何 agy 設定；選派入口的載入範圍不受影響。`scripts/Get-LineStatus.ps1` 在本機已安裝 agy 且未帶 `-SkipQuota` 時執行 `agy usage --json`，把結果輸出為 Antigravity 項目的 `Usage` 與 `UsageError`，只供面板顯示；選派入口與派工入口不讀取 agy 額度。改動這兩個欄位時一併確認 `dispatch.ts` 與 `quota.ts`。呼叫 `Get-LineStatus.ps1` 而不帶 `-SkipQuota` 的測試須讓子行程解析不到本機真的 agy（PATH 排除含 agy 的目錄、`LOCALAPPDATA` 指向暫存目錄，需要時再補入假 agy），否則會執行本機真的 agy。
- `templates/claude-mcp-servers.json` 與 `templates/claude-settings.shared.json` 進版控，不得含機器專屬路徑、金鑰與任何權杖。`settings.json` 範本不含授權（`permissions`）與偏好類的鍵，Setup 不寫入這些項目；MCP 範本只含類型與位址，不含 `headers` 與 `env`。
- `~\.claude.json` 只讀，由 Claude Code 持續改寫且含僅大小寫不同的鍵，讀取一律用 `ConvertFrom-Json -AsHashTable`，寫入只經 `claude mcp add --scope user`，以及只在 `Register-McpServer.ps1 -Replace` 下、先備份該檔再執行的 `claude mcp remove --scope user`。判定登記是否存在時不使用 `claude mcp list` 與 `claude mcp get`，兩者會連線並對 `infra-lab` 啟動 `wsl.exe`。Setup 的官方外掛與 `settings.json` 兩個步驟（8d、8e）的內容在 `scripts/lib/claude-user-config.ps1`，`-Check` 的比對在 `scripts/lib/setup-check.ps1`，後者不得呼叫寫入函式。
- 入口命令 `wing-ai` 的 shim 是 `bin\wing-ai.ps1`，`bin\` 只放這一支 shim，實作在 `scripts\entry\`（分派器 `Invoke-EntryCommand.ps1` 與 `NN-*.ps1` 函式檔）。shim 與分派器不宣告 `param`、不加 `[CmdletBinding()]`，以 `$args` 原樣轉送，宣告參數會吃掉 `-WhatIf` 等共通參數或遺失參數名稱。使用者 PATH 只加入 `<repo>\bin`，寫入只在 `scripts\entry\10-path.ps1`（`scripts\entry\00-common.ps1` 的 `Update-EntryProcessPath` 與 `install.ps1` 只讀取，用來更新目前行程的 PATH），由 Setup 步驟 10b 寫入、`-Check` 以 `entry-path` 檢查；寫回登錄時保留原值與原型別，不用 `[Environment]::SetEnvironmentVariable`，也不寫入 PowerShell profile。新增原樣轉送的子命令時改分派器的子命令表。
- `.githooks\post-merge` 與 `.githooks\post-rewrite`（只處理 `rebase`）是 bash hook（LF、無 BOM），呼叫 `.githooks\Show-SetupReminder.ps1`，只在 `~\.ai-agents` 的主 checkout 執行 `Setup -Check` 並列出不符項目，不提權、不寫檔，結束碼一律為 0。hook 只載入 `scripts\entry\00-common.ps1` 與 `20-setup-run.ps1`，這兩個檔不得加入寫檔或提權的呼叫。`wing-ai update` 在自己的 pull 期間設定 `AI_AGENTS_SKIP_SETUP_REMINDER=1` 抑制提醒。
- MCP 伺服器（mcp-lab、infra-lab、FlaUIMcp、Playwright MCP）的登記由 `scripts/Register-McpServer.ps1` 處理，Setup 與 Setup 的 `-Check` 不登記也不檢查它們，也不檢查 WSL。該腳本只寫設定，不拉 repo、不下載、不安裝、不啟動服務；實際內容在 `scripts/lib/mcp-registration.ps1`，Claude 端登記共用 `claude-user-config.ps1`。Playwright MCP 與 `-FlaUI` 的 Claude 端登記（`flaui-mcp`）不進 `templates/claude-mcp-servers.json`，因為兩者帶機器專屬的路徑或環境變數；登記內容由 `Get-PlaywrightMcpDefinition` 與 `Get-FlaUIClaudeMcpDefinition` 提供。
- Codex 桌面版設定檔（`~\.codex\config.toml`）與 `.local\machine.json` 登記的各派工帳號的 `config.toml`，在 `Register-McpServer.ps1 -FlaUI` 內寫入，且只新增或更新 `[mcp_servers.flaui-mcp]` 的 `command`（派工帳號缺少該表時依 Setup 複製的形式追加整張表，組表內容共用 `45-profile-sync.ps1` 的 `Get-CodexMcpAccountBlock`）。每個檔案寫入前各備份一份，不建立設定檔，其餘位元組、編碼與換行不變，不刪除 `.codex` 目錄下的任何檔案。寫入一律經 `claude-user-config.ps1` 的受保護寫入（`Resolve-ConfigWriteTarget`、`Save-ConfigFileBackup`、`Write-ConfigFileGuarded`，`settings.json` 同用）。這套寫入把連結解析到實際目標，備份取自讀到的位元組，取代前確認原檔未被改動。Setup 本身只在派工帳號目錄缺少 `command` 時從桌面版設定檔複製，帳號目錄已有 `command` 時不更新；更新既有的 `command` 只由 `-FlaUI` 處理。`-FlaUI` 另把同一個路徑寫入 `machine.json` 的 `mcp_commands.flaui-mcp`，只新增或更新這個鍵，經同一套受保護寫入；檔案不存在時建立只含 `schema` 與 `mcp_commands` 的檔案。Antigravity 派工入口只從這個鍵取得 FlaUIMcp 指令，不讀 Claude 或 Codex 的設定檔。測試與子行程呼叫該腳本時必須以 `-MachineConfigPath` 指向暫存的 `machine.json`，預設值是 repo 的 `.local\machine.json`（真實帳號）。
- `.githooks/pre-commit` 在 `Update-Docs.ps1` 之後以 `pwsh` 執行 `.githooks/Test-StagedDocPath.ps1`。staged 的 `.md`、`.toml` 新增行含磁碟機絕對路徑（如使用者目錄）時阻擋 commit，`.local` 目錄與 `*.local.md` 不檢查。偵測規則在 `claude-plugins/ai-agents-hooks/hooks/lib/doc-path-check.ps1`。需要在進版控的文件寫路徑時，改用佔位符（如 `<sourceRoot>`）或相對路徑。
- `ai-agents-hooks` 的 hook 是函式型外掛的 TypeScript 模組，`hooks/hooks.json` 只列 `modules`，不另以命令型 hook 註冊同一事件。事件註冊在 `hooks/register.ts`，判定邏輯在 `hooks/core/`，`tests/run-hook.ts` 讓 `scripts/tests/` 的 PowerShell 測試以命令型 hook 的 stdin 與 stdout 形式執行這些邏輯。`hooks/core/doc-path.ts` 與 `doc-path-check.ps1` 是同一套規則的兩份實作，改其中一份時同步改另一份，`scripts/tests/Test-DocLocalPathCheck.ps1` 會以同一組輸入比對兩者。`hooks/core/mcp-call-record.ts` 在 subagent 對 `playwright` 與 `flaui-mcp` 的每次 MCP 工具呼叫後，於 `%LOCALAPPDATA%\ai-agents\mcp-calls\<agent_id>\` 寫一個紀錄檔，只記歸屬與成敗，不記工具的輸入、輸出與錯誤原文（避免測試帳密進入紀錄）；主執行緒的呼叫沒有 `agent_id`，不記錄。`scripts/Write-ClaudeRunRecord.ps1` 的 End 只刪除本次採用的紀錄檔，刪除後所在 agent 目錄沒有任何項目時一併刪除該目錄；時間窗外、其他 agent 與無法剖析的檔案及其所在目錄保留，因此 End 之後仍有檔案或目錄不代表清理失敗。舊版本 hook 留下的 `_main` 目錄，腳本不讀取也不刪除。測試在 `scripts/tests/Test-McpCallHook.ps1`。
- `authorization-gate` 在 Bash 與 PowerShell 命令執行前判定推送、安裝與刪除，接線在 `hooks/register.ts`，判定在 `hooks/core/`，行為與已知限制見該 plugin 的 `README.md`。出錯時的處理須維持拒絕含關鍵字的命令、放行其他命令，改成放行會使未經確認的動作直接執行。`SUSPECT` 是進入判定的唯一條件，新增判定的命令時同步加入關鍵字。判定案例在 `scripts/tests/Test-AuthorizationGateHook.ps1`，接線與出錯案例在 plugin 的 `tests/register.test.ts`。
- `scripts/Invoke-GatedPush.ps1` 是唯一的推送入口，`-Describe` 的單行 ASCII JSON（`decision`、`text`）由 `push-gate.ts` 解析，`scripts/Register-InstallApproval.ps1` 寫入的清單由 `install-gate.ts` 讀取，改動任一端的格式時同步另一端。兩支腳本的資料存在 `%LOCALAPPDATA%\ai-agents\`，測試須把 `LOCALAPPDATA` 指向暫存目錄，遠端只用本機的 bare repo。

## 執行測試的環境

測試入口見 `AGENTS.md` §8。缺少下列環境時對應的測試檔會判為 `FAIL`，可用 `-Exclude` 排除該檔。

- PATH 上有 Node.js 22.18 以上與 git。
- 本機已安裝 codex，使用者目錄下有 `.ai-agents`，且 codex sandbox 的 MXC 可用，`Test-CodexRunSandbox.ps1` 需要。
- Windows PowerShell 5.1，`Test-QuickInstall.ps1` 需要。

下列環境缺少時，測試檔內相關的案例會標示 `SKIP`，該檔仍可通過。

- 建立 Symbolic Link 的權限。
- 已啟用 Windows 長路徑，`Test-SetupCheck.ps1` 的部分案例需要。

`Invoke-CodexRunLive.ps1` 與 `Invoke-AgyRunLive.ps1` 會呼叫服務端並消耗額度，不屬於測試入口，加上 `-DryRun` 只列出將執行的內容。
