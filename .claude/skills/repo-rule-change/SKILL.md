---
name: repo-rule-change
description: 'Use when 在 .ai-agents repo 修改 instructions.md、rules/claude/ 下的 Claude 端規則檔、agents/ 下的 Agent 規則檔（agents/claude 與 agents/shared 的 .md；agents/codex 的 .toml 由產生器產生）、skill 的 SKILL.md 或 references/ 下檔案的機制條款，需要判定一條規則該寫在哪一層或哪個檔案，或需要知道改完後要同步哪些位置與 pre-commit 會檢查什麼時。'
audience: agent
policy.allow_implicit_invocation: true
---

# 本 repo 的規則檔改寫

本 Skill 收錄規則落點的判定、改寫規則檔後須同步的位置與格式限制。內容寫法依 `writing-for-agents`，資訊落點依 `doc-placement`，兩者不在此重述。

## 三層責任索引

規範分三層承擔。判定某條規則應寫在哪一層，或應到哪一層尋找執行方式時，依本表定位。本節只定位，不重複各層內容。

| 層 | 主要責任 | 收容內容 | 明確排除 |
| --- | --- | --- | --- |
| 規則層 | 決定角色、權責、放行條件、證據門檻、例外升級與不可變前提 | `instructions.md` 的全域規則、`rules/claude/` 下的 Claude 端規則、`agents/` 下各 Agent 的角色契約 | 命令參數、路徑、進程識別、檔案搬移與逐步操作配方 |
| Skill 層 | 提供可執行的工作路徑與失敗恢復導引 | `skills/` 下各 SKILL.md 的時機、正常路徑、輸入、操作順序、產物、下游與恢復方式 | 重新定義角色權責，或複製規則層的全域政策；「依時機載入的規則」除外 |
| 腳本與範本層 | 提供可機械驗證的入口、資料結構與操作契約 | `scripts/` 的 CLI 與派遣檔入口、欄位驗證、事件流、執行紀錄；`templates/` 的固定結構 | 取代角色判斷、業務語意裁決與需求意圖驗收 |

規則層是判定來源。Skill 層不得以操作步驟重新定義判定來源，Skill 的條文與規則層不一致時以規則層為準，規則層指明以某個 Skill 檔案為準的條文除外。腳本與範本層只保證其可觀測的輸入、輸出與狀態，不保證執行者對業務語意的理解。

上表三層描述責任。判定一條規則的落點時，先判定適用範圍，再判定責任層。在其他專案使用這套規範時仍須遵守者屬全域範圍，依上表寫入 `instructions.md`、`rules/claude/`、`agents/`、`skills/`、`scripts/` 或 `templates/`。全域範圍的規則層條文依載入端分置，Claude 與 Codex 兩端都需要者寫入 `instructions.md`，只有 Claude 端需要的 Persona、協調、授權、派工與 Workflow 審查規則寫入 `rules/claude/`，該目錄只由 Claude 端載入；只有特定檔案類型、技術棧或工作內容會用到的規則寫入對應 skill。只在維護本規範來源 repo（`~/.ai-agents`）的檔案、Hook、生成器或設定散佈時才需要者屬專案範圍，寫入該 repo 根目錄的 `AGENTS.md`；只在修改特定路徑的檔案時才需要者寫入 `.claude/rules/`，以 `paths` 限定路徑，並在 `AGENTS.md` 留須自行讀取的指示，因為 Codex 與部分操作方式不會自動載入。同一段同時包含兩種範圍時拆句分置。專案範圍描述適用對象，不構成第四種責任層。

**依時機載入的規則**：規則層條文只在特定時機用到時，可收在對應 skill 的 `references/`，使每個對話不必載入。常駐檔保留指向，寫明該檔是判定來源、哪些情況要讀取，以及未讀取前也須遵守的事。`references/` 下檔案的機制條款改寫適用與規則檔相同的審查要求。符合下列任一項者留在常駐檔。

- 漏讀的後果無法復原，例如授權分類與安全規定。
- 沒有明確的觸發時機，漏讀也不會被發現，例如 Exceptions 紀錄。
- 用來決定要載入什麼，例如 Persona 觸發表與派工判準。

各 Agent 的角色契約固定包含六項：目的、決策權、必要輸入、必須回答的問題、交付對象、停止條件。共同流程、命令配方、報告欄位與實際路徑不在角色契約內，改由 Skill 層與腳本範本層承擔。

新增或擴充規則時，在同一次改動中指出同時移除或合併的既有段落。找不到可移除的段落時，寫明不加這條規則會發生的具體情況。流程類規則各用一句話寫明它要防止的情況。

## 改完後的同步位置

Agent 規則檔在 `agents/claude/*.md` 與 `agents/shared/*.md`。`agents/codex/*.toml` 是由 `agents/shared/*.md` 產生的檔案，不直接編輯。改完逐項確認，不適用者略過。

1. 引用清查，被改的章節標題、條目名稱或檔名，可能被其他規則檔以「」或 `§` 引用。以 `rg -n --hidden "<被改的字串>" instructions.md AGENTS.md rules agents skills .claude/skills .claude/rules templates scripts README.md docs/adr` 搜尋，逐處確認引用仍成立。
2. Persona 增減、Agent 檔增減或改名、symlink、目錄、腳本清單或 plugin 的改動，依 `AGENTS.md` §5 與 `.claude/rules/repo-scripts.md` 同步 `$personaAgents`、`README.md` 與 `scripts/Setup-AIGlobalConfig.ps1`。
3. 機制條款改寫必須審查，審查者不得是改寫者，`Minor` 批次修正依「`Minor` 批次修正」的規定判定。發動判準與派遣單前置見 `rules/claude/40-workflow.md`「Reviewer 派遣發動判準」與 `workflow-orchestration` skill `references/review-procedures.md`，不在此重述。審查通過後才落地，見 `AGENTS.md` §8。
4. 改動 commit 粒度、整理、push 或回收 commit 的條文時，確認粒度只在 `skills/generate-commit/SKILL.md`「Commit 粒度」定義，檢查程序只在 `skills/git-workflow/SKILL.md`「commit 粒度檢查」，其他位置引用，不重述。同步位置為 `skills/git-workflow/SKILL.md` 與其 `references/open-items-before-push.md`、`references/history-rewrite.md`、`references/trunk.md`、`references/release-flow.md`，`rules/claude/20-coordination.md`「主 Session 協調」與「授權分類」，`rules/claude/40-workflow.md`「Workflow 自動推進鏈與共同收斂契約」，`skills/workflow-orchestration/SKILL.md`「自動推進鏈」與「light 路徑」，`skills/workflow-orchestration/references/claude-implement.md`「回收後的 commit」，`skills/workflow-orchestration/references/doc-sync.md`，`agents/claude/developer.md` 與 `skills/requirement-context/SKILL.md`。改完在 repo 根目錄執行下列清查，命令中的方括號使清查不命中本節自己。
    - `rg -n "fixup[!]|squash[!]|amend[!]" instructions.md rules agents skills .claude/skills README.md templates` 只命中 `history-rewrite.md` 的兩處殘留前綴處置（「整理流程」第 5 步與「依主題重整」的作法）。
    - `rg -n "Phase[ ]commit|每個 [P]hase 一筆|一個 [P]hase 一筆|分屬不同 [P]hase|同一功能跨 [P]hase|每批工作[回]收|每批 [c]ommit|拆分[建]議|殘留[修]正|fixup [目判]|判定 [f]ixup" instructions.md rules agents skills .claude/skills README.md` 沒有命中。
    - `rg -n "一筆 commit 只含一個[主]題" instructions.md rules agents skills` 只命中 `generate-commit`。
    - `rg -n "不同主題不在同一[筆]|同一主題的程[式]、測試" instructions.md rules agents skills` 只命中 `generate-commit`。
    - `rg -n "(commit|Commit).{0,40}(一筆|拆分|主題|分筆|分組)|(一筆|拆分|主題|分筆|分組).{0,40}(commit|Commit)" instructions.md rules agents skills README.md templates` 逐筆確認是引用上述兩節、主題表的操作敘述，或與分筆無關的敘述，沒有第二個獨立的分筆判準。
    - `rg -n "generate-commit.*步驟|落地程序」第|整理流程」第" instructions.md rules agents skills README.md .claude/skills` 逐處確認步驟編號指到存在且內容相符的步驟。`docs/adr` 採追加式，其中過時的步驟編號不修改。

## 跨平台審查角色的來源與產生的 toml

- 來源 `agents/shared/<name>.md` 的 frontmatter 只允許 `name`、`description`、`audience` 三個鍵，每鍵一行 `key: value`，三鍵都必填。`name` 等於主檔名，`audience` 為 `agent` 或 `human`，`name` 與 `description` 不得含換行或 Tab。本文是 Codex 的 `developer_instructions`，不得空白。
- `.githooks/Update-CodexAgents.ps1` 依來源產生 `agents/codex/<name>.toml`。產生檔的頂層鍵恰為 `name`、`description`、`developer_instructions`，`audience` 寫成 `description` 之後的 `# doc-meta: audience = "<值>"` 單行註解，本文的反斜線與 `"""` 由產生器轉成合法的 TOML 跳脫。Codex 讀到其他頂層鍵或不合法的跳脫序列時會丟棄整份 agent 定義，只在 stderr 印一行警告，因此不手改產生檔。
- Claude agent `.md` 的 frontmatter 同樣必須有合法的 `audience`。
- pre-commit 先執行 `Update-CodexAgents.ps1 -FromIndex`，來源不合格時中止 commit；再由 `.githooks/Update-Docs.ps1` 以 `Assert-CodexTomlTopLevelKey` 與 `Assert-CodexTomlEscapeSequence` 檢查產生結果。

## 驗證

- 改了 `agents/shared/*.md` 時執行 `pwsh -NoProfile -File .githooks\Update-CodexAgents.ps1 -NoStage` 重產，再以 `-Check` 確認結束碼為 0。
- 改完執行 `pwsh -NoProfile -File .githooks\Update-Docs.ps1`，確認正常結束，且 `docs/` 只出現預期的生成變動。
