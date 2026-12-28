# .ai-agents Contributor Guide

本檔提供在 .ai-agents 專案工作時需注意的事實。完整目錄結構與各工具設定路徑請見 `README.md`。

## 1. 修改全域規則

- 全域規則的單一來源是 `instructions.md` 與 `rules/claude/`。`instructions.md` 收 Claude 與 Codex 兩端都需要的規則；`rules/claude/` 收只有 Claude 端需要的 Persona、協調、授權、派工與 Workflow 審查規則，Codex 端讀不到。
- 各家 AI 工具的全域指令檔（如 CLAUDE.md、AGENTS.md、GEMINI.md 等）均為 Windows Symbolic Link，最終都指向 `instructions.md`。`rules/claude/` 由 Setup 連結為 `~/.claude/rules`，不帶 `paths` frontmatter 的 `.md` 在 Claude Code 啟動時依檔名順序載入，檔名的數字前綴決定順序。具體對應關係見 `README.md`「設定放在哪裡」。
- 修改全域規則一律改 `instructions.md` 或 `rules/claude/` 下的檔案，不要去改各工具目錄下的 symlink。新增規則時依 `.claude/skills/repo-rule-change/SKILL.md`「三層責任索引」判定寫入哪一處。
- 修改 `instructions.md`、`rules/claude/` 與 `agents/` 下的規則檔、skill 的 `SKILL.md` 或 `references/` 下檔案的機制條款前，先讀 `.claude/skills/repo-rule-change/SKILL.md`（同步位置與 Codex TOML 格式限制）。
- 上述全域指令檔位於各工具的使用者設定目錄。本檔是 repo 根目錄的專案層 `AGENTS.md`，只記錄維護本 repo 所需的事實，兩者同名但不是同一份檔案。

## 2. 新增 / 修改 Skill

- Skill 寫入 `skills/<name>/SKILL.md` 即可，各家工具會透過各自的 symlink 同時讀到，不需要為各工具各寫一份。
- 只在維護本 repo 時適用的 skill 放 `.claude/skills/`，不放 `skills/`。新增或搬移 skill 前，先讀 `.claude/skills/repo-skill-authoring/SKILL.md`（放置位置、frontmatter 檢查與生成檔）。

## 3. Persona 路由規則

- `rules/claude/10-persona-routing.md` 的 Persona 路由表**只列 Persona**（Analyst / Editor / Maintainer），不列 skill。`Developer` 是派生的執行層 sub-agent，不在 Persona 表。
- Skill 的觸發靠 SKILL.md 內 description 的 `Use when ...` 句子。新增 skill 時不需動 Persona 表。

## 4. Codex Agent 定義格式

- `agents/codex/*.toml` 是由 `agents/shared/*.md` 產生的檔案，請勿手動編輯；要改審查角色就改 `agents/shared/` 下的 `.md`。產生的 toml 頂層 bare key 只有 `name`、`description`、`developer_instructions` 三個，Codex 讀到其他頂層鍵時會丟棄整份 agent 定義，只在 stderr 印一行警告。修改 `agents/shared/*.md` 前先讀 `.claude/skills/repo-rule-change/SKILL.md`（來源 frontmatter 規則與 pre-commit 檢查）。

## 5. 設定散佈與 Hook

- 修改 `.githooks/`、`claude-plugins/`、`agents/`、`rules/`、`.editorconfig` 等基礎設定時，確認 `Setup-AIGlobalConfig.ps1` 與 `README.md`「設定放在哪裡」是否需要對應更新。
- 修改 `scripts/`、`bin/`、`.githooks/`、`claude-plugins/`、`templates/` 的 JSON 範本或 `install.ps1` 前，先讀 `.claude/rules/repo-scripts.md`，其中是各腳本、hook、設定檔與測試的限制。為了測試或驗證而直接執行或以子行程呼叫這些腳本，且腳本會用到派工帳號、使用者設定或外部服務時，沒有改檔也先讀該檔；依 skill 記載的命令正常派工、推送或登記時不需要。Claude Code 以目前工作目錄所在的 checkout 或工作樹操作這些檔案時會自動載入該檔；從主 checkout 操作線工作樹、以 shell 內嵌程式改檔與 Codex 都不會自動載入，須自行讀取。
- 下列檔案由 pre-commit 產生，不手動編輯：`docs/agents.md`、`docs/skills.md`、`agents/codex/*.toml` 與 `scripts/codex-profiles/*.config.toml`。
- 進版控的 `.md` 與 `.toml` 不寫磁碟機絕對路徑，pre-commit 會阻擋；改用佔位符（如 `<sourceRoot>`）或相對路徑。

## 6. README 的範圍

- `README.md` 的讀者是要安裝與使用這套設定的人。內容限於用途、安裝步驟、核心概念、本機檔案慣例、設定放在哪裡、目錄結構、腳本一覽、日常維護會遇到的事，以及 Skill 與 Agent 的索引。
- 內部機制依 `doc-placement` 不寫入 README。本 repo 的落點是腳本本身、對應的 skill 或本檔，plugin 的行為細節寫在該 plugin 目錄的 `README.md`。
- `README.md`「設定放在哪裡」是各工具設定路徑的權威對照表，「目錄結構」是目錄總覽。不確定某項設定該放哪裡時優先查它。
- 引用 README 時寫章節名稱，不寫章節編號。

## 7. PowerShell 版本

- 派工腳本（`scripts\Invoke-CodexRun.ps1` 與 `scripts\codex-run\`、`scripts\Invoke-AgyRun.ps1` 與 `scripts\agy-run\`、`scripts\run-common\`、`scripts\dispatch\`）、`scripts\line-status\`、`.githooks\Update-Docs.ps1`、`scripts\lib\agy-health.ps1`、`scripts\lib\agy-settings.ps1`、`scripts\Register-McpServer.ps1`、`scripts\Invoke-GatedPush.ps1`、`scripts\Register-InstallApproval.ps1`、`scripts\lib\claude-user-config.ps1`、`scripts\lib\mcp-registration.ps1` 與 `scripts\lib\setup-check.ps1`、`bin\wing-ai.ps1`、`scripts\entry\`、`.githooks\Show-SetupReminder.ps1`、`scripts\` 下其他由 Claude 端呼叫的腳本、`claude-plugins\ai-agents-hooks\hooks\lib\` 的 PowerShell 函式庫與派工測試只支援 pwsh 7，檔首宣告 `#Requires -Version 7.0`。
- `scripts\Setup-AIGlobalConfig.ps1` 同樣只支援 pwsh 7，但檔首維持 `#Requires -Version 5.1`，本體語法維持 5.1 可解析。它在 Windows PowerShell 5.1 啟動時印出 `winget install Microsoft.PowerShell` 安裝指引後以非零結束碼結束，判斷通過後才 dot-source 宣告 `#Requires -Version 7.0` 的模組。寫法見 `powershell` skill「編碼與版本目標」。
- repo 根目錄的 `install.ps1` 由新電腦以 `irm ... | iex` 在 Windows PowerShell 5.1 執行，檔首為 `#Requires -Version 5.1`，本體須維持 5.1 可解析，且不使用 `exit`（`Invoke-Expression` 執行時會關閉使用者的視窗），停止一律 `return`。

## 8. 主 checkout 即執行環境

- 本 repo 的主 checkout 是各工具全域設定 symlink 的目標，其他專案也直接執行這裡的派工腳本與 hook。改動落地到 `main` 即對所有專案與 Session 生效，不需等 push。
- 需要使用者重跑 `scripts/Setup-AIGlobalConfig.ps1`、改連結或實測後才能運作的改動不落地，留在線分支，並在回報列出落地前使用者須完成的操作。這是 `rules/claude/20-coordination.md`「授權分類」落地條件第 3 項（落地後整合分支的狀態不會壞掉）在本 repo 的判定方式。
- 改動規則檔（`instructions.md`、`rules/`、`agents/`）、skill 的機制條款、hook 或派工腳本，且依 Reviewer 必發清單需要審查者，審查通過後才落地，因為落地即影響其他專案。審查通過指內部審查沒有未閉合的 `Critical` 或 `Major`，外部審查仍於推送前完成。使用者不需先看過差異。這項規定同樣是落地條件第 3 項在本 repo 的判定方式，適用範圍內取代 `rules/claude/20-coordination.md`「授權分類」落地條件與 `git-workflow` skill `references/trunk.md`「線分支落地」中審查不是落地前提的規定；這類改動因此在線分支或線工作樹進行，不直接在 `main` commit。
- Setup 的 8d、8e 只補缺少的項目，在已設定好的電腦重跑不會變動。`-Check` 讀取的範本與模組落地後立即生效。這類改動落地前，建議在主 checkout 以系統管理員 pwsh 執行一次 `Setup-AIGlobalConfig.ps1 -WhatIf` 確認輸出；不要從線工作樹執行，否則 marketplace 會指向工作樹。
- 本 repo 的測試以 `pwsh -NoProfile -File scripts\tests\Invoke-TestSuite.ps1` 一次執行 `scripts/tests/` 的全部非 live 測試，落地前的測試以此入口執行；plugin 的測試另以 `claude plugin test <plugin 目錄>` 執行。
