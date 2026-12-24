# AI 全域設定 (.ai-agents)

本目錄為個人全域 AI 輔助開發設定，適用於 Claude Code、Codex、Antigravity CLI（`agy`）等工具，內容充滿個人習慣與偏好，僅供參考。

**本專案必須位於 `~/.ai-agents/`，setup script 與各工具連結皆依賴此路徑。** 新電腦以「安裝」的一行命令完成 clone 與設定，之後用 `wing-ai update` 更新。

## 核心概念

| 概念 | 定位 | 何時生效 | 用途 |
| --- | --- | --- | --- |
| **Rule** | 規範文件 | 始終生效（自動注入每次對話） | 強制編碼規範、風格約束，AI 無法繞過 |
| **Skill** | 專門能力模組 | 知識型：AI 自動載入；指令型：使用者以 `/` 呼叫 | 封裝知識規範、可執行任務，支援腳本與資源 |
| **Agent** | 獨立代理人設定 | 依設定檔觸發或手動指定 | 定義 AI 角色、行為框架與可用工具 |

---

## 安裝

在新的 Windows 電腦，於 Windows PowerShell 或 pwsh 貼上下列一行命令，不需要系統管理員身分。

```powershell
irm https://raw.githubusercontent.com/CloudyWing/ai-dotfiles/main/install.ps1 | ForEach-Object { $_.TrimStart([char]0xFEFF) } | Invoke-Expression
```

命令依序完成下列工作，缺少的前置軟體才安裝，每一步失敗都會停止並印出原因。

- 以 winget 安裝 git 與 PowerShell 7。沒有 winget 時，請先從 Microsoft Store 安裝「應用程式安裝程式」。
- 將本 repo clone 至 `~/.ai-agents`。目標已存在且是本 repo 的 clone 時略過 clone，已存在但不是本 repo 時停止。
- 以 winget 安裝 Claude Code CLI。
- 執行 `wing-ai install`：以系統管理員身分執行 Setup（會出現 UAC 提示）、把入口命令 `wing-ai` 加入使用者 PATH，最後列出需要手動完成的項目。

完成後依下表處理其餘項目。

| 步驟 | 內容 | 系統管理員 | 手動 |
| --- | --- | --- | --- |
| 1 | 開新的 pwsh 視窗，執行 `claude` 並依畫面指示登入 | 否 | 登入帳號 |
| 2 | 確認結果，見「檢查安裝結果」 | 否 | 否 |
| 3 | 選用：安裝並登記 MCP 伺服器，見「MCP 伺服器的安裝與登記」 | 啟用 WSL 時需要 | 依各項目的說明手動安裝 |
| 4 | 選用：準備 Codex 派工環境，見「Codex 派工環境」 | 建立派工帳號與啟用長路徑時需要 | 登入帳號 |
| 5 | 選用：準備 Antigravity 派工環境，見「Antigravity 派工環境」。安裝 agy 後重跑 Setup，才會建立 agy 的全域規則連結 | 重跑 Setup 時需要 | 安裝 agy、登入帳號 |

### 更新

之後要更新本 repo，執行 `wing-ai update`。它會 `git pull --rebase`，再以 Setup 的 `-Check` 判定是否需要重跑 Setup，需要時才提權執行。只在 `~/.ai-agents` 的 `main` 分支且工作樹沒有未提交的變更時執行。不符合這兩項、沒有 upstream 或 rebase 發生衝突時，命令停止並印出原因。發生衝突時會先還原到 pull 前的狀態，再列出衝突的檔案。

在 `~/.ai-agents` 以 `git pull` 或 `git rebase` 更新後，Git Hook 會執行 `-Check` 並列出需要處理的項目，只提醒，不會自動改動任何東西。設定環境變數 `AI_AGENTS_SKIP_SETUP_REMINDER=1` 可略過這項提醒。

### 執行 Setup

以系統管理員身分開啟 pwsh 執行。加上 `-WhatIf` 可預覽，不寫入任何東西。

```powershell
~\.ai-agents\scripts\Setup-AIGlobalConfig.ps1
```

Setup 完成下列項目，重跑只補缺少的部分。

- 建立各工具指向本 repo 的 Symbolic Link，位置見「設定放在哪裡」。
- 安裝並啟用本 repo 的 plugin（hook 與狀態看板）與必裝的官方外掛 `microsoft-docs`。
- 把 `templates/claude-settings.shared.json` 的共用項目加進 `~/.claude/settings.json`，不覆寫既有值。授權（`permissions`）與個人偏好不在範本內，由你自行設定。
- 設定本 repo 的 Git Hook 與機器層 Git 排除清單。
- 替已登記的 Codex 派工帳號建立檔位設定檔的連結，並刪除指向已移除檔位的失效連結。
- 把 `~/.ai-agents/bin` 加入使用者 PATH，讓 `wing-ai` 可在任意目錄執行。
- 已安裝 agy 時，建立 agy 全域規則的連結。

常見狀況如下。

- 以 Windows PowerShell 5.1 或非系統管理員身分執行時，Setup 印出指引後直接結束。
- 安裝官方外掛出現 `Filename too long` 時，執行 `git config --global core.longpaths true` 後重跑 Setup。
- 連結已存在但指向其他位置（例如 repo 搬移後）時，Setup 印出警告並略過，確認後加 `-Force` 重跑。

### 檢查安裝結果

`-Check` 只讀取現況，不做任何改動，不需要系統管理員身分。全部符合時結束碼為 0，否則為 1。加上 `-AsJson` 改輸出 JSON。

```powershell
~\.ai-agents\scripts\Setup-AIGlobalConfig.ps1 -Check
```

檢查範圍是前置軟體、各工具的連結、plugin 與必裝的官方外掛、`settings.json` 的共用項目、Git Hook 設定、使用者 PATH 是否含入口命令的目錄、派工帳號的檔位設定檔連結與其中失效的連結，以及 agy 的安裝與權限設定。agy 屬選用，未安裝時只列一則備註，不影響結束碼。MCP 登記由 `Register-McpServer.ps1 -Check` 檢查。Claude Code 與 agy 的登入狀態、Codex CLI 不在檢查範圍。

### 選裝的官方外掛

`github` 與 `context7` 不由 Setup 安裝，需要時自行執行。

```powershell
claude plugin install github@claude-plugins-official --scope user
claude plugin install context7@claude-plugins-official --scope user
```

- `github` 需要 GitHub 個人存取權杖。啟動 Claude Code 前把它設定到環境變數 `GITHUB_PERSONAL_ACCESS_TOKEN`。
- `context7` 匿名即可使用。要使用自己的方案時，啟動 Claude Code 前設定環境變數 `CONTEXT7_API_KEY`。

權杖與金鑰的值由你自行保管，不寫進任何進版控的檔案。

---

## 使用方式

清單見 [docs/skills.md](./docs/skills.md) 與 [docs/agents.md](./docs/agents.md)。

Agent 依執行方式分為兩類：

- **Persona**：以語意切換方式執行。適合需要多輪對話、強依賴上下文的需求分析、bug 診斷與文件編輯。
- **sub-agent**：由主 Agent 派生。適合有明確輸入與交接檔案的設計、審查、掃描與清理任務。

### Agent 執行流程

```mermaid
flowchart TD
    Analyst["**Analyst**<br />需求釐清"]
    Prototyper["**Prototyper**<br />Demo 畫面產出"]
    Architect["**Architect**<br />系統設計"]
    Implement["**實作**<br />Claude subagent"]
    Review["**審查**<br />Opus 深審、Sonnet 輕審"]
    Accept["**Analyst**<br />需求意圖驗收"]
    Refactorer["**Refactorer**<br />技術債清理"]
    ArchitectureImprovement["**architecture-improvement**<br />候選分析"]
    Maintainer["**Maintainer**<br />bug 線協調者"]
    BugFix["**較大的修正**<br />Claude subagent"]
    Done(["結案與落地"])

    Analyst -->|先做 Demo| Prototyper
    Prototyper -->|回填需求摘要| Analyst
    Analyst -->|full| Architect
    Analyst -->|light| Implement
    Architect --> Implement
    Implement --> Review
    Review -->|有 Critical 或 Major| Implement
    Review -->|通過| Accept
    Accept --> Done

    ArchitectureImprovement -->|候選報告| Analyst

    Maintainer -->|派出＋fix-plan| BugFix
    BugFix -->|回報| Maintainer
    Maintainer --> Done

    Refactorer -->|驗證後交付| Done
```

流程分為四條路徑。

- **功能線**：Analyst 確認需求後，依 Workflow 深度推進。`full` 先由 Architect 設計再實作，`light` 不經設計直接實作。實作由主 Agent 派出，第一次審查由 Opus 深審，修正後的審查由 Sonnet 輕審，最後由 Analyst 確認交付結果符合需求。需要先看畫面時，先由 Prototyper 產出 Demo；產出前 Analyst 會詢問要產出客戶版、開發版或精簡版（可複選），以及產品支援的裝置寬度，Demo 只顯示這些寬度的切換。客戶版給需求訪談時對客戶展示，開發版給系統設計師確認版面與技術細節，精簡版只含畫面，供 Architect 設計時參考。
- **bug 線**：Maintainer 診斷後自己完成小型修正，較大的修正派出 subagent，最後由 Maintainer 驗收。
- **技術債清理**：由 Refactorer 處理，每批修改後執行測試。
- **架構改善**：`architecture-improvement` skill 由人員觸發，先產出候選報告，確認範圍後才進入設計。

### 平台分工

| 工作 | 執行端 |
| --- | --- |
| 需求釐清、設計、實作、bug 診斷與修正 | Claude（Persona，或由主 Agent 派生的 subagent） |
| 審查 | Claude subagent。特定條件下另加開外部審查，條件見 `rules/claude/40-workflow.md`「外部審查條件」 |
| 事實校閱 | 外部執行者；沒有可用的外部執行者時由 Claude subagent 承接 |
| 影像產生 | 外部執行者 |
| UI Demo 起草 | 受理帶 `uiux` 標籤任務的外部執行者；沒有可用者時由 Claude subagent 承接。其他設計起草由 Claude 承接 |
| 測試取證的瀏覽器與桌面操作 | 外部執行者；沒有可用的外部執行者時由 Claude subagent 以 Playwright MCP 與 FlaUI.Mcp 承接。需要登入時，外部執行者讀取測試環境資料檔的測試帳號；由 Claude subagent 承接時改為載入以 `wing-ai login-state` 產生的登入狀態檔 |

功能線在 Claude Code 與 Analyst 討論需求即可，後續的設計、實作與審查由主 Agent 發動，不需手動切換平台。執行者的名單與順序由 `scripts/dispatch/executor-registry.json` 決定，規則見 `rules/claude/30-dispatch.md`。

### 狀態看板

plugin `line-status-board@ai-agents-local` 在 Claude Desktop 側邊 Pane 顯示「工作總覽」，主畫面顯示需要你處理的事項、執行者狀態、Session 與派工、進行中的工作線與停擺的線，派工歷史、已結束的線、工作目錄與各帳號額度在子畫面查看，工作總覽的更新不耗用模型 token。摘要條另顯示目前 Session 的快取命中率，進行中與停擺的工作線顯示各線的派工 token。Setup 會安裝並啟用它，各區塊的行為、更新頻率與設定項見 [claude-plugins/line-status-board/README.md](./claude-plugins/line-status-board/README.md)。

---

## 選用環境

### MCP 伺服器的安裝與登記

mcp-lab、infra-lab、FlaUI.Mcp 與 Playwright MCP 都是選用項目，先手動安裝，再執行 `wing-ai mcp` 以問答方式登記，Playwright MCP 缺少 Node.js 或 Chrome 時會詢問後以 winget 安裝。要直接指定參數時使用 `wing-ai Register-McpServer`。各項的安裝步驟與登記參數見 [docs/mcp-servers.md](./docs/mcp-servers.md)。

### Codex 派工環境

需要讓 Claude 把審查、測試取證等工作交給 Codex 時才需要這一步。Codex CLI 的安裝、派工帳號、檔位設定與 Windows 長路徑見 [docs/dispatch-setup.md](./docs/dispatch-setup.md#codex-派工環境)。

### Antigravity 派工環境

需要讓 Claude 把審查、事實校閱、影像產生、UI Demo 起草或瀏覽器與桌面的測試取證交給 Antigravity（Gemini）時才需要這一步。agy CLI 的安裝、全域規則、權限設定與額度見 [docs/dispatch-setup.md](./docs/dispatch-setup.md#antigravity-派工環境)。

---

## 本機檔案慣例

`.local/` 與 `.local.` 後綴表示「本機私有、不進版控」，前者收納 AI 工作產物，後者保存本機覆寫設定。兩者由 Setup 設定的機器層 Git 排除清單排除，不需寫進專案的 `.gitignore`。

| 檔案 | 用途 | 說明 |
| --- | --- | --- |
| `AGENTS.md` | 專案共享規範 | 專案層規則與 `AI-DECLARATIONS` 宣告，依專案版控策略管理 |
| `AGENTS.local.md` | 個人對此專案的偏好覆寫與本機環境事實 | 僅影響目前專案，不取代專案共享規範；也記錄跨工作線都成立的環境前置作業與已知陷阱 |
| `GLOSSARY.md` | 專案專屬業務術語 | 由 `glossary` skill 依使用者確認維護 |
| `docs/adr/` | Architecture Decision Record | 依 `adr` skill 的決策門檻，經使用者同意後追加 |

`.local/ai-context/` 存放 AI 脈絡索引產物，`.local/ai-sessions/` 存放交接檔、報告與其他工作產物，`~/.ai-agents/.local/` 記錄派工帳號等只屬於這台電腦的設定與狀態。各資料夾與檔案的用途見 [docs/local-files.md](./docs/local-files.md)。

---

## 設定放在哪裡

本專案使用 Symbolic Link 讓各工具共用同一份設定，建立時需要系統管理員權限。

### Claude Code — `~/.claude/`

| 路徑 | 用途 |
| --- | --- |
| `CLAUDE.md` | 全域記憶與指令（Claude Code 會自動讀取），連結到 `instructions.md` |
| `rules/*.md` | 只在 Claude 端載入的常駐規則，連結到 `rules/claude/`。連結缺失時 Claude Code 不會提示，Persona、授權與派工規則會整組失效，重跑 Setup 即可恢復 |
| `skills/<name>/SKILL.md` | Skills（知識型自動載入；指令型以 `/skill-name` 呼叫） |
| `agents/*.md` | 全域自訂 Persona 與 Claude 端 sub-agent |
| `~/.claude.json`（家目錄） | Claude Code 的使用者層 MCP 登記，由 `Register-McpServer.ps1` 寫入 |
| `settings.json` | 使用者設定。Setup 只新增 `templates/claude-settings.shared.json` 內缺少的共用項目，你已設定的值（含設為 `false` 的外掛）一律保留 |

### Codex — `~/.codex/`（或 `$CODEX_HOME`）

| 路徑 | 用途 |
| --- | --- |
| `AGENTS.md` | 全域指令檔（Codex 會載入） |
| `AGENTS.override.md` | 全域覆蓋檔（若存在且非空會優先套用） |
| `agents/<name>.toml` | 自訂 Agent（執行型，以 `/agent <name>` 切換），由 `agents/shared/*.md` 產生 |
| `~/.agents/skills/<name>/SKILL.md` | 使用者技能（Codex 會掃描） |

### Antigravity — `~/.gemini/`

| 路徑 | 用途 |
| --- | --- |
| `config/AGENTS.md` | 全域規則，連結到 `instructions.md`（已安裝 agy 時由 Setup 建立）。agy 只載入前約 24 KB |
| `~/.agents/skills/<name>/SKILL.md` | 使用者技能，與 Codex 共用同一個連結，agy 也會載入 |
| `antigravity-cli/settings.json`、`config/config.json` | agy 的使用者設定，Setup 不寫入。`permissions.allow` 只能含唯讀規則，見「Antigravity 派工環境」 |

### 入口命令（使用者 PATH）

| 路徑 | 用途 |
| --- | --- |
| `~/.ai-agents/bin` | 加入使用者 PATH，內含 `wing-ai` 命令。由 Setup 加入，`-Check` 會檢查 |

### Claude Code Hook

hook 由下列兩個 plugin 提供，原始碼位於 `claude-plugins/`，由 Setup 安裝並啟用。已開啟的 Session 執行 `/reload-plugins` 後生效。

| Plugin | 用途 |
| --- | --- |
| `ai-agents-hooks@ai-agents-local` | 命令與檔案編輯的提醒與檢查，見 [claude-plugins/ai-agents-hooks/README.md](./claude-plugins/ai-agents-hooks/README.md) |
| `authorization-gate@ai-agents-local` | 推送、安裝相依性與明確危險的刪除執行前跳出確認框，按同意才執行，見 [claude-plugins/authorization-gate/README.md](./claude-plugins/authorization-gate/README.md) |

需要暫時停用確認框時，在自己的終端機執行下列命令，恢復時把 `disable` 改成 `enable`。停用期間推送入口不會執行推送，可自行使用 `git push`，或以文字同意後由 Agent 執行；停用前剛跳出過確認框的推送是例外，見該 plugin 說明的「停用與恢復」。

```powershell
claude plugin disable authorization-gate@ai-agents-local
```

---

## 目錄結構

```plaintext
~/.ai-agents/
├── install.ps1                         # 新電腦的一行安裝腳本
├── bin/                                # 入口命令 wing-ai（加入使用者 PATH）
├── instructions.md                     # 核心開發規範（主 Rule，Claude、Codex 與 Antigravity 共用）
├── rules/
│   └── claude/                         # 只在 Claude 端載入的常駐規則
├── agents/
│   ├── claude/                         # Persona 與 sub-agent 規則檔（.md）
│   ├── shared/                         # 跨平台審查角色規則檔（.md）
│   └── codex/                          # 由 shared 產生的 Codex agent 定義（.toml）
├── skills/                             # 技能模組（Skill）
├── templates/                          # 專案初始化、Demo 外框、派工與 Claude 設定的範本
├── scripts/                            # 安裝、派工、查詢與索引腳本
├── claude-plugins/                     # 本機 marketplace、hook 與狀態看板 plugin
├── docs/                               # 選用環境與本機檔案的說明、Agent／Skill 索引（生成檔）與 ADR（adr/）
├── .githooks/                          # Git 原生 Hook
├── AGENTS.md                           # 維護本 repo 的專案層規則
├── README.md                           # 本文件
├── LICENSE.md                          # 授權條款
├── git-global-excludes                 # 機器層 Git 排除清單
├── .editorconfig                       # 編輯器格式設定（最高優先）
├── .gitattributes                      # 行尾格式與二進位標記
└── .gitignore                          # 版控排除清單
```

---

## 腳本一覽

`scripts/` 根目錄只放可直接執行的 Verb-Noun `.ps1` 與 `.csx`，內部模組、產生檔與測試放在子目錄。`.ps1` 以 pwsh 7 執行。

**入口命令**

`wing-ai <子命令>` 是 `~/.ai-agents/bin` 提供的統一入口，Setup 把它加入使用者 PATH 後，在新開的 pwsh 視窗可用。`wing-ai help` 列出全部子命令。

| 子命令 | 用途 |
| --- | --- |
| `install` | 新電腦安裝的最後一步，提權執行 Setup 並把 `wing-ai` 加入使用者 PATH |
| `update` | `git pull --rebase`，需要時提權重跑 Setup |
| `mcp` | 以問答登記 MCP 伺服器，可加 `-Replace` 改用預期內容重新登記 |
| `login-state` | 在受測程式以測試帳號登入並存下登入狀態檔（`%USERPROFILE%\.wing-ai\login-state\<key>\auth-state.json`，`<key>` 由專案根目錄路徑產生，不放在專案內），供 Claude 取證者載入。網址優先取自專案的 `launchSettings.json`，可用 `-Url` 指定，`-WorkRoot` 指定專案根目錄。前置為 Node.js 20 以上、Playwright 與 Google Chrome，缺少時只列出安裝命令 |
| `Register-McpServer`、`New-CodexDispatchAccount`、`Clear-CodexAccountHealth`、`Clear-AgyHealth`、`Get-LineCost`、`Get-ClaudeSessionUsage`、`Invoke-WorkOverviewCleanup`、`Get-MemoryInventory` | 原樣轉送到 `scripts/` 下同名腳本，參數與直接執行相同 |

**安裝與設定**

| 腳本 | 用途 |
| --- | --- |
| `Setup-AIGlobalConfig.ps1` | 建立各工具的連結、安裝 plugin、套用 `settings.json` 共用範本、設定 Git Hook；`-Check` 唯讀檢查 |
| `Register-McpServer.ps1` | 登記 mcp-lab、infra-lab、FlaUI.Mcp 與 Playwright MCP；`-McpLabHost` 指定 mcp-lab 主機，`-Replace` 改用預期內容重新登記，`-Check` 唯讀檢查 |
| `New-CodexDispatchAccount.ps1` | 建立並登記 Codex 派工帳號 |

**派工**

| 腳本 | 用途 |
| --- | --- |
| `Clear-CodexAccountHealth.ps1` | 清除派工帳號被暫時略過的記錄，重新訂閱後執行 |
| `Clear-AgyHealth.ps1` | 清除 Antigravity 被暫時略過的記錄，額度提前恢復後執行 |
| `Use-LoginState.ps1` | 供 Claude 取證者檢查、暫存與清除登入狀態檔，不輸出檔案內容 |

其餘派工腳本（選派、執行、紀錄、額度查詢）供 Agent 使用，用法見 `dispatch-common`、`codex-dispatch`、`agy-dispatch` 與 `executor-selection` skill。

**推送與安裝的確認**

| 腳本 | 用途 |
| --- | --- |
| `Invoke-GatedPush.ps1` | 檢查待推送的 commit、標籤與未解事項，通過後才能推送；由 Agent 執行時會跳出確認框 |
| `Register-InstallApproval.ps1` | 登記同意安裝的套件清單，清單內的項目之後不再跳出確認框 |

兩支腳本供 Agent 使用，用法見 [claude-plugins/authorization-gate/README.md](./claude-plugins/authorization-gate/README.md)。

**狀態與成本**

| 腳本 | 用途 |
| --- | --- |
| `Get-LineStatus.ps1` | 彙整工作線、Git 狀態、額度與派工紀錄，供狀態看板使用 |
| `Get-LineCost.ps1` | 彙整一條線的派工成本 |
| `Get-ClaudeSessionUsage.ps1` | 彙總 Claude session 與子代理的用量 |
| `Invoke-WorkOverviewCleanup.ps1` | 列出可清理的工作樹、分支與備份，確認後才刪除 |
| `Invoke-AICheckpoint.ps1` | 以隱藏 Git ref 建立、比對、還原與清理改檔前的檢查點 |
| `Get-MemoryInventory.ps1` | 列出各專案的 Claude Code 自動記憶條目，供整理時分類 |

**專案脈絡**

`Ensure-AiContextArtifacts.ps1` 視需要重新產生 `.local/ai-context/` 的索引產物，其餘 `Export-*.csx` 由它或 `database-comment-generator` skill 呼叫。

---

## 維護這個 repo

維護規則寫在 [AGENTS.md](./AGENTS.md)，這裡只列日常會遇到的四件事。

**Git Hook。** Setup 會把本 repo 的 `core.hooksPath` 設為 `.githooks`。之後每次 `git commit` 會執行下列檢查。

- 由 `agents/shared/*.md` 重新產生 `agents/codex/*.toml` 並納入該次 commit。
- 重新產生 `docs/agents.md` 與 `docs/skills.md` 並納入該次 commit。
- 檢查 staged 的 `.md`、`.toml` 新增行是否含磁碟機絕對路徑，違規時阻止 commit。
- 依登錄表重新產生 `scripts/codex-profiles/` 的檔位設定檔並納入該次 commit。

在主 checkout 以 `git pull` 或 `git rebase` 更新後，另會執行 Setup 的 `-Check` 並列出需要處理的項目，見「安裝」的「更新」。

**生成檔。** `agents/codex/*.toml`、`docs/agents.md`、`docs/skills.md` 與 `scripts/codex-profiles/*.config.toml` 由上述 Hook 產生，不要手動編輯。

**推送。** Agent 推送時由確認框徵求同意，框內列出遠端、分支與 commit。自己在終端機推送時照常使用 `git push`，不受影響。

**測試。** 測試位於 `scripts/tests/`，以單一入口一次執行全部非 live 測試。

```powershell
pwsh -NoProfile -File scripts\tests\Invoke-TestSuite.ps1
```

入口會逐檔循序執行，每檔輸出一行 `PASS`、`FAIL` 或 `TIMEOUT`，全部通過時最後一行為 `ALL PASSED` 且結束碼為 0，其餘結束碼為 1。`-Filter` 只執行檔名符合樣式的測試（例如 `-Filter 'Test-CodexRun*.ps1'`），`-Exclude` 排除指定檔名，`-TimeLimitSeconds` 設定總時限，預設 3600 秒。

執行前需要具備下列環境。缺少時對應的測試檔會判為 `FAIL`，可用 `-Exclude` 排除該檔。

- PATH 上有 Node.js 22.18 以上與 git。
- 本機已安裝 codex，使用者目錄下有 `.ai-agents`，且 codex sandbox 的 MXC 可用，`Test-CodexRunSandbox.ps1` 需要。
- Windows PowerShell 5.1，`Test-QuickInstall.ps1` 需要。

下列環境缺少時，測試檔內相關的案例會標示 `SKIP`，該檔仍可通過。

- 建立 Symbolic Link 的權限。
- 已啟用 Windows 長路徑，`Test-SetupCheck.ps1` 的部分案例需要。

plugin 的測試不在入口內，以 `claude plugin test <plugin 目錄>` 另外執行。`Invoke-CodexRunLive.ps1` 與 `Invoke-AgyRunLive.ps1` 會呼叫服務端並消耗額度，不屬於上述入口，加上 `-DryRun` 只列出將執行的內容。

---

## License

This project is licensed under the [MIT License](./LICENSE.md).
