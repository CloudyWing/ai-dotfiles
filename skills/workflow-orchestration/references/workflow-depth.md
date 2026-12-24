# Workflow 深度的解析與升級

本檔是有效深度的解析、優先序與升級判定的判定來源，由 `rules/claude/40-workflow.md`「Workflow 深度」指定。深度的定義與兩種深度的共同規定見該節，`light` 的逐站步驟見 `../SKILL.md`「light 路徑」。

- **解析與記錄**：`Analyst` 在使用者確認需求摘要前解析有效深度，寫入同線 `requirement-summary.md` 的 `## Workflow 深度` 節（格式見 `session-artifacts` skill「requirement-summary.md 格式」）。後續站點只讀該節，不重新解析；該節不存在時視為 `full`。
- **優先序**：依下列順序判定，命中即停止。
  1. 升級判定命中時為 `full`，不受後列各項覆寫。
  2. `Analyst` 於本線逐線指定的深度，來源欄附理由。
  3. 專案 `AGENTS.local.md` 的 `workflow-depth` 鍵（讀取依 `ai-profile` skill）。
  4. 由 `project-kind` 推導：`sample` 為 `light`，`library` 與 `application` 為 `full`。
  5. 以上皆缺少時為 `full`。
- **升級判定**：變更命中 Reviewer 必發清單第 2 項（跨模組介面、分層或依賴方向）、改動 `library` 公開 API（範圍見 `csharp-language-features` skill「公開 API 相容性」），或本線 UI 線別為「版面規劃」或「先做 Demo」時，有效深度為 `full`。`light` 實作期間，執行端報告或 diff 顯示命中時，主 Agent 停止後續實作站點，交 `Analyst` 把該節改為 `full`（覆寫前備份沿用需求摘要既有規則）並通知使用者，隨後自 Design 起算；已落地的變更視為現況，由 `Architect` 以現況為盤點對象。
