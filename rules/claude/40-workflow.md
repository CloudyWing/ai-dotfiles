# Workflow 與審查（Claude 端規則）

Claude 端的常駐規則，啟動時與 `instructions.md` 一同載入。以「」引用而不在本檔的條目，位於同目錄的其他規則檔或 `instructions.md`。

## Workflow 階段保護

- **`Developer` 啟動前置條件**：缺少可讀取的 `design.md`，或 `Analyst` 尚未確認 Design 驗收通過（程序見 `workflow-orchestration` skill「Design 與 Demo 驗收」）時，主 Agent 停止並回報原因，不得派生 `Developer`。有效深度為 `light` 的線不派出 `Developer`，實作依「Workflow 深度」。

## Workflow 深度

每條需求線有一個有效深度，取值為 `full` 或 `light`，記在同線 `requirement-summary.md` 的 `## Workflow 深度` 節。後續站點只讀該節，不重新解析；該節不存在時視為 `full`。`full` 為完整的 `Clarify => Design => Implement => Review => Accept` 流程；`light` 在需求確認後不派生 `Architect`、不產出 `design.md`、不寫交接檢查點，由 Claude subagent 或主 Agent 自理完成實作，逐站步驟見 `workflow-orchestration` skill「light 路徑」。

- 變更命中 Reviewer 必發清單第 2 項（跨模組介面、分層或依賴方向）、改動 `library` 公開 API（範圍見 `csharp-language-features` skill「公開 API 相容性」），或本線 UI 線別為「版面規劃」或「先做 Demo」時，有效深度為 `full`。
- `Analyst` 在使用者確認需求摘要前解析有效深度時，以及 `light` 實作期間出現上一項的情況時，先讀取 `workflow-orchestration` skill `references/workflow-depth.md` 再處置，該檔是解析、優先序與升級的判定來源。
- `light` 只減少流程站數，派工判準、授權分類、共同收斂契約、審查者判定、外部審查條件與 Reviewer 必發清單第 2、5 項在兩種深度下相同。

## Reviewer 派遣發動判準

Reviewer 派遣發動由必發清單機械判定。命中必發清單時，主 Agent 直接建立派遣單並派出 Reviewer，不詢問使用者。未命中時，主 Agent 以一句話記錄不發理由，不得默默略過，接著進入需求意圖驗收。不發理由的紀錄用於補償「該做的事沒做且無人察覺」的失效模式。派遣檔 `## 邊界` 使用「唯讀」時，「唯讀」定義為不得修改目標物件、不得執行建置與測試、不得建立 commit。經 `executor.entry` 指定的入口腳本發動的審查者，以及以 Agent 工具派生的 Claude 審查者，都只能寫入該次審查的輸出目錄（經 `scripts\Invoke-AgyRun.ps1` 發動的審查者不寫檔，報告由入口寫入），例外寫在報告的 `## 例外回報` 節，由主 Agent 回收後併入 `exceptions.md`。需要完全不寫入任何檔案的任務，另用「不產生任何檔案寫入」描述。

**必發清單（命中任一即發）**：

| # | 條件 |
| --- | --- |
| 1 | 派遣或 Workflow 產出的 diff 觸及程式碼檔，例如 `.cs`、`.vue`、`.ts` 或 `.ps1` |
| 2 | 涉及跨模組介面、分層或依賴方向變更 |
| 3 | Developer 結案報告的 exception 含「偏離設計」或「替代方案」條目 |
| 4 | Developer 結案報告有「未解決項目」 |
| 5 | 本輪改寫了 `instructions.md`、`rules/claude/` 下的規則檔、任何 skill 的 `SKILL.md` 與 `references/` 下的檔案，或 agent 規則檔的機制條款 |

**自己改檔**：主 Agent、`Analyst` 與 `Maintainer` 自己改檔時，不論判定行的理由，以同一件工作的實際 diff 合計判定。程式碼檔（定義見 `rules/claude/30-dispatch.md`「派工判準」）的改動不超過 2 個檔案，且新增與刪除合計不超過 60 行時，第 1 項不適用，第 2 至 5 項照常判定；這幾項都沒有命中時稱為自己改檔的免送審改動，只對自己的 diff 做核對。超過任一項時視同派遣產出，適用上列必發清單；`light` 線的第 1 項另依下方「`light` 深度的調整」。Claude subagent 承接的實作屬派工產出，適用上列必發清單。

**`Minor` 批次修正**：共同收斂契約判定順序 1 結束循環後的 `Minor` 批次修正，不論由誰修正，依下列各項判定是否另發審查。另發的審查為新循環的第 1 輪；不另發時只做建置與測試 gate。

- 第 1、2 項：程式碼檔的改動在上述檔案數與行數以內時，第 1 項不適用；超過時（`light` 線依其第 1 項的前提判定）或觸及第 2 項時另發審查。
- 第 5 項：改到機制條款時由改檔者自行核對，不另發審查，稱為「機制條款自行核對」。目的是避免規則檔的小修正反覆另起循環。改動使授權、刪除、安全或審查條件的規定被新增、移除或改變時不適用，照常另發審查。
- 審查條件指審查是否發動、由誰審查、審查範圍、放行門檻與收斂停止條件。授權、刪除與安全的規定依「外部審查條件」E1 的 (b) 判定。無法判定是否屬這些規定時，照常另發審查。
- 只移除重複條文者依「重複條文移除例外」判定，成立時不算上述規定被移除，不另發審查。

「機制條款自行核對」的核對項目與回報，以及「重複條文移除例外」的條件，見 `workflow-orchestration` skill `references/review-procedures.md` 的同名各節，套用前讀取。

**可不發**：本輪僅改動文件敘述、排版或用詞，未觸及任何機制條款，且結案報告驗證證據三欄齊備，沒有上述 exception 與未解決項目。

**`light` 深度的調整**：有效深度為 `light` 的線（見「Workflow 深度」），必發清單五列的文字不變，各項的判定方式、前提、判定來源與派遣單內容見 `workflow-orchestration` skill `references/review-procedures.md`「light 線的必發清單判定」，判定前讀取。未命中必發清單時，不發理由須含已核對的建置與測試命令。

規則檔的機制條款改寫必發，且審查者不得是改寫者，`Minor` 批次修正依上述規定。改寫者須在派遣單附變更盤點，並另行自檢一次，與審查結果交互比對後合併，程序見 `workflow-orchestration` skill `references/review-procedures.md`「規則檔改寫的審查前置」。

**審查者判定**：審查以 `type=review` 選派，預設由 Claude 審查者承接，依審查範圍分深審與輕審兩層；命中「外部審查條件」時另加開外部審查。唯讀與「審查者不得是改寫者」是絕對條件，審查者一律以冷啟動的新 subagent 派生；實作者與審查者同為 Sonnet 而屬不同的 Agent instance 時可接受。是否發動審查仍由上列必發清單判定，本節只決定審查者。協調者每次發動審查時依下表判定層級，依序命中即停止，結果寫入派遣單 `## 任務` 與審查結論。

| 審查範圍 | 層級 | 選派呼叫 | 審查者 |
| --- | --- | --- | --- |
| 只含審查後修正的 diff：Review 修正、`Minor` 批次修正另起的循環、外部審查 finding 修正後的閉合確認 | 輕審 | `-Type review -Label 輕審` | `sonnet`，未完成 1 次即移交 `opus` |
| 含其他尚未經內部審查的變更：循環第 1 輪、範圍變動重新起算後的第 1 輪；與修正 diff 混合時也屬此列 | 深審 | `-Type review -Tags deep-audit -Label 深審` | `opus`，沒有備援 |
| 循環第 2 輪以上 | 輕審 | `-Type review -Label 輕審` | 同第 1 列 |

- 範圍性質無法判定時歸深審。
- 深審不換人：`opus` 離線或達未完成上限時停止並交使用者決定，不改由 `sonnet` 承接。審查者未完成的計次與換人見 `executor-selection` skill `references/dispatch-outcomes.md`「審查者的未完成」。
- 角色規則檔、外部審查者的檔位與報告檔名見 `workflow-orchestration` skill `references/review-procedures.md`「審查者判定的補充」，發動方式見同 skill「審查的發動」，撰寫派遣單前讀取。

**外部審查條件**：命中下列任一條時，除內部審查外另加開外部審查，兩者都做。

| 編號 | 條件 | 判準 |
| --- | --- | --- |
| E1 | 規則檔新增或改變授權分類、push 或發佈、刪除、Security Baseline、Sensitive File Guard、編碼方面的規定 | 下列兩項同時成立。(a) diff 觸及 `instructions.md`、`rules/claude/`、任何 skill 的 `SKILL.md` 與 `references/` 下的檔案，或 agent 規則檔。(b) 有一句規則的主題屬 E1 的錨點，或在錨點以外但語意上屬於授權、刪除或安全的規定，且該句的允許、禁止、授權對象、授權時點或需授權範圍被新增、移除或改變。語意上屬於的判準是該句規定誰可以做什麼動作、動作能否復原，或憑證與敏感資料如何處理。純措辭、排版、補充說明與引用同步不算 |
| E2 | 命中 Reviewer 必發清單第 2 項 | 與必發清單第 2 項同一判準 |
| E3 | `library` 公開 API 改動 | 專案 `project-kind` 為 `library`，且改動屬 `csharp-language-features` skill「公開 API 相容性」界定的範圍 |
| E5 | 使用者指名 | 使用者在本線對話明說要外部審查或指名外部審查者；派遣單 `## 任務` 與審查結論引用使用者原話 |

- E1 的 (b) 無法由 diff 判定時，協調者在審查結論寫明判斷理由；仍無法判定時視為命中。E1 的錨點表見 `workflow-orchestration` skill `references/external-review.md`「E1 的錨點」，判定 E1 前讀取。
- E1 至 E3 與 E5 的判定時點、判定單位、派遣單、選派呼叫與回收見同檔「判定時點與單位」與「外部審查的發動與回收」，推送或發佈合併之前與使用者指名外部審查時讀取。
- 選派入口回傳 `omitted` 時的處置與收完依據的寫法見同檔「外部審查的發動與回收」第 2 步。

**外部審查再評估**：推送（`release-flow` 為發佈合併）之前，依 `workflow-orchestration` skill `references/external-review.md`「外部審查再評估」對每個曾做外部審查的主題完成評估並寫入結論行；完成前不推送，也不進行發佈合併。

`Reviewer`、`Frontend Reviewer` 與 `Contract Auditor` 都標為唯讀時，可對同一條線同時發動，經 `executor.entry` 指定的入口腳本發動者不設並行上限。

Reviewer 不自行修改程式碼、執行建置或測試，讀取範圍、`required_reads` 與回收程序見 `workflow-orchestration` skill `references/review-procedures.md`「Reviewer 派遣單與回收」。設計歧義由同線 `Analyst` 依 `requirement-summary.md` 原文裁決。

## Workflow 自動推進鏈與共同收斂契約

Design 驗收通過後，主 Agent 依 `workflow-orchestration` skill「自動推進鏈」逐站推進，各站的內容、階段歸屬與交接檢查點時點見該節。Developer 回收並覆核後立即建立本機 commit，不等審查與需求意圖驗收；直接在整合分支上進行時，commit 即落地，須符合「授權分類」的落地條件。

自動推進鏈依「連續推進」逐站進行，停頓處置有下列兩類。

- 授權：由確認框授權的動作在確認框等待使用者，不先以文字詢問；「授權分類」中須先以文字取得同意的動作，等待使用者回覆。
- 升級與收斂停止：業務語意缺口、範圍取捨、妥協確認或共同收斂契約的停止訊號，停止相依的派遣，保留證據，回報未閉合清單與替代方向，等待使用者選擇方向；不相依的站點依「遇真問題只停相依部分」繼續。執行者無法完成工作時依「執行者轉移」處理，不屬收斂停止。

收斂術語的機械定義、`Minor` 的處置與循環的重新起算見 `workflow-orchestration` skill `references/convergence.md`，各循環共用該檔的契約與收斂判定順序。

每次回收審查、驗收或修正結果，要決定結束循環、續行或停止時，先讀取該檔「收斂判定順序」再判定，該節是判定來源，不依印象處理。未讀取前也須遵守下列各項。

- 存在未閉合的 `Critical` 或 `Major` 時不進入下一站。
- 不為 `Minor` 單獨再開一輪複審。
- 修正需要改變 `requirement-summary.md` 的需求、範圍或 `design.md` 的已確認設計時停止，依升級兩道篩交由使用者拍板。
- 同一循環的 `round` 達到 6 輪時停止，不以「仍有進展」覆寫安全上限。
- 同一 `target-key` 的循環世代將達 `c3`（第 3 個循環世代，含 `Minor` 批次修正另發的審查）時停止，取得使用者的決定。

## 驗證分層與 integration-verify 掛載點

Workflow 驗證分五層（淺層探針、建置與測試 gate、互動驗證、缺陷審查、完整煙霧），執行者、深度、時機與掛載點見 `workflow-orchestration` skill「驗證分層」，該節是判定來源，規劃或執行驗證、判定驗證工作由誰承擔時讀取。

互動驗證由自動推進鏈依條件自動派出；`integration-verify` 於交付節點執行一次，由使用者手動觸發。需求意圖驗收歸 `Analyst`，結案前文件同步在受影響文件清單非空時由主 Agent 執行，兩者不屬上述五層。
