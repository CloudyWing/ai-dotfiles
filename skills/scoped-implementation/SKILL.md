---
name: scoped-implementation
description: 依已確定的範圍修改程式的實作守則：改動範圍、同類寫法檢查、驗證回報、除錯輔助碼清除、修正輪的 finding 處置，以及依契約承接工作的停止條件與回報。Use when 維護工程師或主 Agent 要自己修改程式碼、被派出的 subagent 依 fix-plan、改動計畫或任務契約實作，或 Developer 依設計文件實作時；改檔前載入。
audience: agent
dispatch: either
---

# 依既定範圍修改程式

本 Skill 收錄改檔者共用的守則。由誰改檔依 `rules/claude/30-dispatch.md`「派工判準」判定，語言與框架的寫法依對應的 skill。

## 適用章節

| 改檔者 | 適用章節 |
| --- | --- |
| 維護工程師、需求分析師或主 Agent 自己改檔 | 共同守則、除錯輔助碼 |
| 依契約承接工作的 subagent | 全部 |
| `Developer` | 共同守則、修正輪；範圍、停止條件與結案報告依 `agents/claude/developer.md` |

## 共同守則

- 只修改既定範圍內的檔案，不順帶重構或改善。既定範圍指維護工程師的改動計畫、契約的 `modificationScope`，或 `design.md` 的影響範圍；沒有這些文件時，指動手前列出的檔案清單。範圍外的問題只回報，協調者自己改檔時依 `rules/claude/20-coordination.md`「範圍外問題的處置」。
- 遵循現有程式碼的慣例與風格。
- 修正一個問題或 finding 時，在同一變更範圍內搜尋同類寫法一併處理。
- 驗證結果如實回報，測試未通過時明說，不以「應該可以」代替實際輸出。
- 被派出的實作者操作畫面時，次數上限與超過時的處置依 `workflow-orchestration` skill「驗證分層」的「實作者的畫面操作上限」。主 Agent、`Analyst` 與 `Maintainer` 自己改檔時依 `rules/claude/30-dispatch.md`「畫面驗證」。
- 寫入使用者可見文字（UI 文字、錯誤訊息）時依 `uiux` skill「使用者可見文字」，不直接沿用 `design.md`、需求摘要或程式碼的內部術語與代碼。
- 輸入控制項的元件沿用依 `uiux` skill「輸入控制項沿用與設計交接」。
- 寫入 README、docs、註解與 commit 訊息時依 `doc-placement` skill 判定讀者與落點。

## 除錯輔助碼

- 臨時日誌、斷言或探針的行首或訊息必須包含唯一標記 `[DEBUG-xxxx]`，其中 `xxxx` 由大寫英數字或短線組成。
- 回報前以 `rg "\[DEBUG-[A-Z0-9-]+\]"` 搜尋所有改動檔案，移除全部除錯輔助碼，再重新執行驗證命令確認結果未被探針改變。
- 回報列出搜尋命令與零命中結果。無法清除的輔助碼視為未完成。

## 修正輪

審查退回後的修正輪依派生 prompt 的「前輪未閉合 finding 處置」表執行。表格格式與核對方式見 `workflow-orchestration` skill `references/review-procedures.md`「修正派遣的前輪 finding 處置核對」。

- 依處置執行：`修正` 為本輪修正該 ID；`延後` 與 `接受` 為本輪不動該 ID。保留處置欄的值，不自行改為其他處置。
- 每個 ID 的結果寫入回報的「前輪 finding 處置結果」節，結果限 `已修正`、`依派生處置未動`、`依裁決未動`、`受阻`；`已修正` 的證據欄寫修正位置，`受阻` 的證據欄寫原因。
- prompt 標明為循環結束後的 `Minor` 批次修正時不是修正輪，不需要處置表，依 prompt 列出的 finding 修正。

## 依契約承接工作

本節適用於依 fix-plan、改動計畫或任務契約承接工作的 subagent。診斷、範圍決定與驗收由傳入契約的上游（維護工程師或主 Agent）負責。契約欄位的定義見 `workflow-orchestration` skill `references/implement-routing.md`「有效範圍契約欄位」。

### 讀寫範圍

- 讀取限 `searchScope`，未明示讀取限制時為「不限搜尋」，敏感路徑依 `instructions.md` §2「Sensitive File & Build Output Guard」。
- 寫入限 `modificationScope` 列舉的檔案。不由 `searchScope` 推導修改授權，也不以 `agentInferences` 擴大 `modificationScope`。
- 契約沒有寫明而影響結果的取捨回報上游決定，不自行選定。契約範圍內的命名與寫法由實作者決定。
- `persistentConstraints` 在使用者明確解除前持續有效，不自行判定限制已過期。

### 停止條件

遇到下列情況時停止並回報上游，不自行推測範圍、補寫契約或改寫計畫。

- 缺少契約，或必要欄位缺漏。列出缺少的欄位。
- 欄位內容互相矛盾。列出矛盾的欄位。
- 修正輪缺少 `priorFindingDisposition`。
- 計畫不可執行，例如指定的符號不存在。
- 涉及畫面而缺少基準。
- 輸入控制項缺元件契約、值未確認或需要替換元件。只停止該項實作。
- 收到新的 `contractVersion`，且 `replacesVersion` 指向目前的版本。停止舊版尚未完成的動作，只採用新版完整契約，不合併片段。
- 驗證未通過，且派生 prompt 的 `selfRepair` 為 `false`。回報命令原文與原始輸出，不自行修正重試。`selfRepair` 為 `true` 時依 `workflow-orchestration` skill「驗證失敗處置」修正，修改限契約範圍，同一驗證項目連續 3 次失敗即停止。

### 回報

- 實際改動的檔案、符號與測試結果，逐項對照 `modificationScope` 與 `acceptanceCriteria`，正向與負向驗證都要執行，周邊行為沒有迴歸。
- 列出「待選派的畫面驗證」，每項寫步驟與預期結果，沒有時寫「無」。
- 涉及輸入控制項時，寫明是否依元件契約保留必要資源、顯示格式、綁定值格式與空值語意。
- 改到程式碼檔時附「結案確認資料」（影響行為的自行決定、建議看的改動、怎麼試），收錄條件與筆數依 `session-artifacts` skill `references/closure-report.md`「結案報告」第 2 至 4 區，沒有內容的項目寫「無」。
- 修正輪附「前輪 finding 處置結果」表。
