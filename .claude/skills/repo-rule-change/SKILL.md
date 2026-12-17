---
name: repo-rule-change
description: 'Use when 在 .ai-agents repo 修改 instructions.md、rules/claude/ 下的 Claude 端規則檔、agents/ 下的 Agent 規則檔（agents/claude 與 agents/shared 的 .md；agents/codex 的 .toml 由產生器產生）或 SKILL.md 的機制條款，需要知道改完後要同步哪些位置與 pre-commit 會檢查什麼時。'
audience: agent
policy.allow_implicit_invocation: true
---

# 本 repo 的規則檔改寫

本 Skill 只收改寫規則檔後須同步的位置與格式限制。條文該寫在哪一層依 `instructions.md` §0，內容寫法依 `writing-for-agents`，資訊落點依 `doc-placement`，三者不在此重述。

## 改完後的同步位置

Agent 規則檔在 `agents/claude/*.md` 與 `agents/shared/*.md`。`agents/codex/*.toml` 是由 `agents/shared/*.md` 產生的檔案，不直接編輯。改完逐項確認，不適用者略過。

1. 引用清查，被改的章節標題、條目名稱或檔名，可能被其他規則檔以「」或 `§` 引用。以 `rg -n "<被改的字串>" instructions.md rules agents skills README.md docs/adr` 搜尋，逐處確認引用仍成立。
2. Persona 增減、Agent 檔增減或改名、symlink、目錄、腳本清單或 plugin 的改動，依 `AGENTS.md` §5 同步 `$personaAgents`、`README.md` 與 `scripts/Setup-AIGlobalConfig.ps1`。
3. 機制條款改寫必須審查，審查者不得是改寫者，符合「重複條文移除例外」的 `Minor` 批次修正除外。發動判準與派遣單前置見 `rules/claude/40-workflow.md`「Reviewer 派遣發動判準」與 `workflow-orchestration` skill `references/review-procedures.md`，不在此重述。
4. 改動 commit 粒度、整理、push 或回收 commit 的條文時，確認粒度只在 `skills/generate-commit/SKILL.md`「Commit 粒度」定義，檢查程序只在 `skills/git-workflow/SKILL.md`「commit 粒度檢查」，其他位置引用，不重述。同步位置為 `skills/git-workflow/SKILL.md` 與其 `references/history-rewrite.md`、`references/trunk.md`、`references/release-flow.md`，`rules/claude/20-coordination.md`「主 Session 協調」與「授權分類」，`rules/claude/40-workflow.md`「Workflow 自動推進鏈與共同收斂契約」，`skills/workflow-orchestration/SKILL.md`「自動推進鏈」與「light 路徑」，`skills/workflow-orchestration/references/claude-implement.md`「回收後的 commit」，`skills/workflow-orchestration/references/doc-sync.md`，`agents/claude/developer.md` 與 `skills/requirement-context/SKILL.md`。改完在 repo 根目錄執行下列清查，命令中的方括號使清查不命中本節自己。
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
