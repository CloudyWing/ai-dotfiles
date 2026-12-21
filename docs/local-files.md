# 本機檔案與資料夾

`.local/` 下的內容只屬於這台電腦，不進版控，由 Setup 設定的機器層 Git 排除清單排除。分成兩處：各專案自己的 `.local/`，以及本 repo 的 `~/.ai-agents/.local/`。

## 專案的 `.local/`

每個專案根目錄（或線工作樹根目錄）下的 `.local/`。`<lineSlug>` 是一條工作線的識別名稱，同一條線的檔案都放在以它命名的子資料夾。

| 資料夾 | 用途 | 保留與清理 |
| --- | --- | --- |
| `ai-context/` | AI 脈絡索引產物，例如 API 介面、型別繼承、專案參考圖、資料庫 Schema 與程式碼關聯圖，入口為 `ai-context/index.md` | 保留，過期時由 `Ensure-AiContextArtifacts.ps1` 重新產生 |
| `ai-sessions/handoff/<lineSlug>/` | 一條線的交接檔：線登記 `line.json`、需求摘要 `requirement-summary.md`、設計文件 `design.md`、派遣檔 `run-order-*.md` | `line.json`、需求摘要與設計文件保留，其他檔案可清理 |
| `ai-sessions/report/<lineSlug>/` | 一條線的報告：結案報告、審查報告、例外紀錄、未解事項清單（`open-items.md`）、文件同步報告，以及每次派工的執行紀錄（`runs/`） | 保留，刪除與否由你決定 |
| `ai-sessions/history/<lineSlug>/` | 需求摘要、設計文件與報告被覆寫前的舊版 | 保留，刪除與否由你決定 |
| `ai-sessions/backups/` | 改寫 Git 工作樹以外的檔案前所做的備份，以及線落地時歸還資料前的備份，每次一個時間戳資料夾 | 保留，刪除與否由你決定 |
| `ai-sessions/scratch/` | 一次性腳本、終端輸出與暫存下載 | 任務結束時清空 |
| `ai-sessions/inputs/` | 整合任務用的素材 | 保留，刪除與否由你決定 |
| `ai-sessions/screenshots/` | 測試取證後要留存的截圖 | 保留，刪除與否由你決定 |
| `ai-sessions/style-baselines/` | 從專案掃描出的樣式基準與元件樣本頁，供畫面設計與 Demo 引用 | 保留，刪除與否由你決定 |
| `ai-sessions/ui-demo/` | 先做 Demo 時產出的畫面 | 保留，刪除與否由你決定 |
| `ai-sessions/test-context/` | 測試環境資料檔 `test-context.md`：受測程式的啟動方式、測試帳號與測試資料的重置方式。密碼由你自行填入。登入狀態檔不在這裡，`wing-ai login-state` 把它存到 `%USERPROFILE%\.wing-ai\login-state\<key>\auth-state.json`，供 Claude 取證者載入，內容等同登入憑證，不要複製到對話或文件；本目錄若留有舊版的 `auth-state.json`，在同一個專案根目錄執行 `wing-ai login-state` 並存檔成功後會被移除，刪除失敗時只顯示警告 | 保留，不自動清理 |
| `ai-sessions/report/coordination/` | 同時協調多條線時的跨線全貌文件 | 保留，刪除與否由你決定 |

各類產物的落點規則見 [session-artifacts skill](../skills/session-artifacts/SKILL.md)，清理範圍見 `instructions.md` §1.4。

## `~/.ai-agents/.local/`

本 repo 主 checkout 下的 `.local/`，記錄只屬於這台電腦的設定與狀態，其他專案的派工也讀這一份。

| 檔案 | 用途 | 誰寫入 |
| --- | --- | --- |
| `machine.json` | Codex 派工帳號清單與 FlaUI.Mcp 的執行檔路徑 | `New-CodexDispatchAccount.ps1`、`Register-McpServer.ps1 -FlaUI` |
| `machine.json.bak-*` | `machine.json` 被改寫前的備份 | 同上 |
| `codex-account-health.json` | Codex 派工帳號因額度用完或不支援 model 而被暫時略過的記錄，到期後自動失效 | Codex 派工入口；以 `Clear-CodexAccountHealth.ps1` 清除 |
| `codex-account.lock` | 多個派工同時讀寫帳號狀態時使用的鎖定檔 | Codex 派工入口 |
| `agy-health.json` | Antigravity 被暫時略過的記錄，到期後自動失效 | Antigravity 派工入口；以 `Clear-AgyHealth.ps1` 清除 |
| `rule-conflicts.md` | 各專案執行時記錄到的「規則與任務衝突」彙整，維護規則時讀取，處理過的列刪除 | 協調 Agent |
| `cache/ai-tool-discovery.json` | 本機 AI 工具盤點的快取，有效期 7 天 | `ai-tool-discovery` skill |

派工帳號的建立與記錄的清除見 [派工環境](./dispatch-setup.md)。
