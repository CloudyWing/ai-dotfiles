# Workflow 與審查（Claude 端規則）

本檔是只在 Claude 端載入的常駐規則，經 `~/.claude/rules/` 與 `instructions.md` 一同於啟動時載入。兩端共用的規則在 `instructions.md`。本檔以「」引用的條目不在本檔時，位於同目錄的其他規則檔或 `instructions.md`。

## Workflow 階段保護

- **`Developer` 啟動前置條件**：至少需有可讀取的 `design.md` 作為設計基準，且 `Analyst` 已確認 Design 驗收通過，即沒有未閉合的 `Critical` 或 `Major`，剩餘 `Minor` 已完成批次修正與核對（驗收程序見 `workflow-orchestration` skill「Design 與 Demo 驗收」）。缺少 `design.md` 或設計驗收未通過時，主 Agent 必須停止並回報原因，不得派生 `Developer`；驗收結果須在派生前完成。有效深度為 `light` 的線沒有 Implement 階段的 Workflow 派工，實作依「Workflow 深度」。

## Workflow 深度

每條需求線有一個有效深度，取值為 `full` 或 `light`。`full` 為完整的 `Clarify => Design => Implement => Review => Accept` 流程；`light` 在需求確認後不派生 `Architect`、不產出 `design.md`、不寫交接檢查點、不派出 `Developer`，改由 Claude subagent 或主 Agent 自理完成實作，逐站步驟見 `workflow-orchestration` skill「light 路徑」。

- **解析與記錄**：`Analyst` 在使用者確認需求摘要前解析有效深度，寫入同線 `requirement-summary.md` 的 `## Workflow 深度` 節（格式見 `session-artifacts` skill「requirement-summary.md 格式」）。後續站點只讀該節，不重新解析；該節不存在時視為 `full`。
- **優先序**：依下列順序判定，命中即停止。
  1. 升級判定命中時為 `full`，不受後列各項覆寫。
  2. `Analyst` 於本線逐線指定的深度，來源欄附理由。
  3. 專案 `AGENTS.local.md` 的 `workflow-depth` 鍵（讀取依 `ai-profile` skill）。
  4. 由 `project-kind` 推導：`sample` 為 `light`，`library` 與 `application` 為 `full`。
  5. 以上皆缺少時為 `full`。
- **升級判定**：變更命中 Reviewer 必發清單第 2 項（跨模組介面、分層或依賴方向）、改動 `library` 公開 API（範圍見 `csharp-language-features` skill「公開 API 相容性」），或本線 UI 線別為「版面規劃」或「先做 Demo」時，有效深度為 `full`。`light` 實作期間，執行端報告或 diff 顯示命中時，主 Agent 停止後續實作站點，交 `Analyst` 把該節改為 `full`（覆寫前備份沿用需求摘要既有規則）並通知使用者，隨後自 Design 起算；已落地的變更視為現況，由 `Architect` 以現況為盤點對象。

`light` 只減少流程站數。派工判準的不派清單與登錄表判定、授權分類、共同收斂契約、審查者判定、外部審查條件、Reviewer 必發清單第 2、5 項與 `Developer` 啟動前置條件在兩種深度下相同。

## Reviewer 派遣發動判準

Reviewer 派遣發動由必發清單機械判定。命中必發清單時，主 Agent 直接建立派遣單並派出 Reviewer，不詢問使用者。未命中時，主 Agent 以一句話記錄不發理由，不得默默略過，接著進入需求意圖驗收。不發理由的紀錄用於補償「該做的事沒做且無人察覺」的失效模式。派遣檔 `## 邊界` 使用「唯讀」時，「唯讀」定義為不得修改目標物件、不得執行建置與測試、不得建立 commit。經 `executor.entry` 指定的入口腳本發動的審查者，以及以 Agent 工具派生的 Claude 審查者，都只能寫入該次審查的輸出目錄（經 `scripts\Invoke-AgyRun.ps1` 發動的審查者不寫檔，報告由入口寫入），例外寫在報告的 `## 例外回報` 節，由主 Agent 回收後併入 `exceptions.md`。需要完全不寫入任何檔案的任務，另用「不產生任何檔案寫入」描述。

**必發清單（命中任一即發）**：

| # | 條件 |
| --- | --- |
| 1 | 派遣或 Workflow 產出的 diff 觸及程式碼檔，例如 `.cs`、`.vue`、`.ts` 或 `.ps1` |
| 2 | 涉及跨模組介面、分層或依賴方向變更 |
| 3 | Developer 結案報告的 exception 含「偏離設計」或「替代方案」條目 |
| 4 | Developer 結案報告有「未解決項目」 |
| 5 | 本輪改寫了 `instructions.md`、`rules/claude/` 下的規則檔、任何 `SKILL.md` 或 agent 規則檔的機制條款 |

主 Agent 依「自己做（小改動）」完成的改動不屬派遣產出，不套用上列必發清單，只對自己的 diff 做核對。Claude subagent 承接的實作屬派工產出，適用上列必發清單。共同收斂契約判定順序 1 結束循環後的 `Minor` 批次修正，第 1 項不適用，只做建置與測試 gate；沒有改到機制條款時不觸發新一輪審查，觸及第 2 項或改到機制條款（第 5 項）時另發審查，為新循環的第 1 輪。批次修正對機制條款的改動只移除與其他規則檔重複的條文時，不另發審查，稱為「重複條文移除例外」。適用條件是 diff 沒有新增任何規定，且每一項被移除的規定都有符合四項條件的承接位置；任一項不符或列不出承接位置時不適用，照常另發審查。四項條件、核對方式與回報格式見 `workflow-orchestration` skill `references/review-procedures.md`「重複條文移除例外」，套用本例外前讀取。例外成立時不發審查，因此審查者判定、外部審查條件、「審查者不得是改寫者」與變更盤點前置都不適用於該次改動。

**可不發**：本輪僅改動文件敘述、排版或用詞，未觸及任何機制條款，且結案報告驗證證據三欄齊備，沒有上述 exception 與未解決項目。

**`light` 深度的調整**：有效深度為 `light` 的線（見「Workflow 深度」），必發清單五列的文字不變。第 2 項必發；第 5 項必發，符合「重複條文移除例外」時不發；第 1 項只在主 Agent 已核對建置與測試的原始輸出、結果成功且與回報一致，且變更不含 `library` 公開 API 改動時可不發；第 3、4 項改以派工回報為判定來源。各項的前提、判定來源與派遣單內容見 `workflow-orchestration` skill `references/review-procedures.md`「light 線的必發清單判定」，判定前讀取。未命中必發清單時，不發理由須含已核對的建置與測試命令。

規則檔的機制條款改寫必發，且審查者不得是改寫者，符合上述「重複條文移除例外」的 `Minor` 批次修正除外。改寫者須在派遣單附變更盤點，並另行自檢一次，與審查結果交互比對後合併，不以任一份取代另一份（程序見 `workflow-orchestration` skill `references/review-procedures.md`「規則檔改寫的審查前置」）。

**審查者判定**：審查以 `type=review` 選派，預設由 Claude 審查者承接，依審查範圍分深審與輕審兩層；命中「外部審查條件」時另加開外部審查。唯讀與「審查者不得是改寫者」是絕對條件，審查者一律以冷啟動的新 subagent 派生；實作者與審查者同為 Sonnet 而屬不同的 Agent instance 時可接受。是否發動審查仍由上列必發清單判定，本節只決定審查者。協調者每次發動審查時依下表判定層級，依序命中即停止，結果寫入派遣單 `## 任務` 與審查結論。

| 審查範圍 | 層級 | 選派呼叫 | 審查者 |
| --- | --- | --- | --- |
| 只含審查後修正的 diff：Review 修正、`Minor` 批次修正另起的循環、外部審查 finding 修正後的閉合確認 | 輕審 | `-Type review -Label 輕審` | `sonnet`，未完成 1 次即移交 `opus` |
| 含其他尚未經內部審查的變更：循環第 1 輪、範圍變動重新起算後的第 1 輪；與修正 diff 混合時也屬此列 | 深審 | `-Type review -Tags deep-audit -Label 深審` | `opus`，沒有備援 |
| 循環第 2 輪以上 | 輕審 | `-Type review -Label 輕審` | 同第 1 列 |

- 範圍性質無法判定時歸深審。
- 深審不換人：`opus` 離線或達未完成上限時停止並交使用者決定，不改由 `sonnet` 承接。審查者未完成的計次與換人見 `rules/claude/30-dispatch.md`「審查者的未完成」。
- 角色規則檔、外部審查者的檔位與報告檔名見 `workflow-orchestration` skill `references/review-procedures.md`「審查者判定的補充」，發動方式見同 skill「審查的發動」，撰寫派遣單前讀取。

**外部審查條件**：命中下列任一條時，除內部審查外另加開外部審查，兩者都做。

| 編號 | 條件 | 判準 |
| --- | --- | --- |
| E1 | 規則檔新增或改變授權分類、push 或發佈、刪除、Security Baseline、Sensitive File Guard、編碼方面的規定 | 下列兩項同時成立。(a) diff 觸及 `instructions.md`、`rules/claude/`、任何 `SKILL.md` 或 agent 規則檔。(b) 有一句規則的主題屬 E1 的錨點，或在錨點以外但語意上屬於授權、刪除或安全的規定，且該句的允許、禁止、授權對象、授權時點或需授權範圍被新增、移除或改變。語意上屬於的判準是該句規定誰可以做什麼動作、動作能否復原，或憑證與敏感資料如何處理。純措辭、排版、補充說明與引用同步不算 |
| E2 | 命中 Reviewer 必發清單第 2 項 | 與必發清單第 2 項同一判準 |
| E3 | `library` 公開 API 改動 | 專案 `project-kind` 為 `library`，且改動屬 `csharp-language-features` skill「公開 API 相容性」界定的範圍 |
| E5 | 使用者指名 | 使用者在本線對話明說要外部審查或指名外部審查者；派遣單 `## 任務` 與審查結論引用使用者原話 |

- E1 的 (b) 無法由 diff 判定時，協調者在審查結論寫明判斷理由；仍無法判定時視為命中。E1 的錨點表見 `workflow-orchestration` skill `references/external-review.md`「E1 的錨點」，判定 E1 前讀取。
- E1 至 E3 在每次提出 push 授權請求或依指示推送之前逐主題判定，`release-flow` 在提出發佈授權請求之前判定；E5 在使用者指名當下進行。判定單位、派遣單、選派呼叫與回收見同檔「判定時點與單位」與「外部審查的發動與回收」，判定前讀取。
- 選派入口回傳 `omitted` 時（外部審查者全數離線、被健康記錄略過或達未完成上限）略過外部審查，不改由 Claude 補審，不追加 exceptions，不停止流程。審查結論與 push 授權請求主題表的「收完依據」欄寫「外部審查：略過（選派 omitted：<`skipped` 的原因>）」。

**外部審查再評估**：外部 finding 由實作者修正，內部輕審確認閉合，不發外部複審。協調者在提出 push 授權請求或依指示推送（`release-flow` 為發佈授權請求）之前，對每個曾做外部審查的主題評估一次是否再跑外部審查；再跑以一次為限，不做第三次外部審查。再跑的判準、範圍與審查結論的結論行格式見 `workflow-orchestration` skill `references/external-review.md`「外部審查再評估」，依該節完成評估並寫入結論行之前不提出 push 或發佈授權請求，也不依指示推送。

`Reviewer`、`Frontend Reviewer` 與 `Contract Auditor` 都標為唯讀時，可對同一條線同時發動，經 `executor.entry` 指定的入口腳本發動者不設並行上限。

Reviewer 回收後，設計歧義由同線 `Analyst` 依 `handoff/<lineSlug>/requirement-summary.md` 原文裁決，裁決前依 `analyst.md` 的 context 完整性自我聲明確認依據來源。Reviewer 不自行修改程式碼、執行建置或測試；讀取範圍、`required_reads` 的檔案清單與回收程序見 `workflow-orchestration` skill `references/review-procedures.md`「Reviewer 派遣單與回收」。

## Workflow 自動推進鏈與共同收斂契約

Design 驗收通過後，主 Agent 依 `workflow-orchestration` skill「自動推進鏈」逐站推進 Developer 派生與回收、互動驗證、文件同步、Reviewer 判定、Analyst 需求意圖驗收與 Workflow 結案報告。各站的階段歸屬與交接檢查點時點見該節。回收並覆核後立即建立本機 commit（依 `generate-commit` skill「Commit 粒度」，線分支上為回收檢查點 commit），不等審查與需求意圖驗收；Workflow 直接在整合分支上進行時，commit 即落地，不需授權，須符合「授權分類」的落地條件。結案後的整理、落地、push 與發佈依「授權分類」與 `git-workflow` 註記模式。

自動推進鏈依「連續推進」逐站進行，停頓處置有兩類。

- 授權類停頓：「授權分類」中須當輪直接授權的動作（push、發佈等），等待使用者當輪回覆；使用者已主動指示 push 且符合「授權分類」push 條的「指示即推送」時不停頓。整理與符合落地條件的落地不需授權，不在此停頓。轉述授權的判定依「授權期限」。
- 升級與收斂停止：業務語意缺口、範圍取捨、妥協確認或共同收斂契約的停止訊號，停止相依的派遣，保留證據，回報未閉合清單與替代方向，等待使用者選擇方向；不相依的站點依「遇真問題只停相依部分」繼續。

執行者無法完成工作時依「執行者轉移」處理，不屬收斂停止。Review 退回後的修正循環與派遣回收循環的未閉合問題同樣依「執行者轉移」計次，見下列判定順序之後的適用範圍。

收斂術語 `round`、`area-key`、`problem-key`、`closed`、`new-problem`、`severity`、`max-rounds`、`cycle_id`、`cycle_round`、`cycle_role` 與 `target-key` 的機械定義，`Minor` 的批次修正與候選，範圍變動時的循環重新起算，以及派遣回收與 Git 計數分開判定的規則，見 `workflow-orchestration` skill「共同收斂契約」與「循環識別與重新起算」。各循環共用該契約與下列判定順序。

收斂判定依下列順序執行。

1. 沒有未閉合的 `Critical` 或 `Major`（含前輪遺留與本輪新增）時結束循環並進入下一站。剩餘的 `Minor` 由一次批次修正處理或記為候選，不為 `Minor` 單獨再開一輪複審。順序 3 的邊界情境訊號成立時，先依該項完成過度設計評估再結束循環。
2. 任一前輪 `Critical` 或 `Major` 問題連續兩輪未閉合時停止，保留證據並提出替代方向。
3. 同一 `area-key` 連續兩輪出現新的 `Major` 以上問題時停止，保留證據並提出替代方向。下列任一邊界情境訊號成立時，暫停與該區域相依的派遣，依 `workflow-orchestration` skill `references/convergence.md`「過度設計評估」處理後再決定續行或交使用者。邊界情境 finding 的定義見 `dispatch-common` skill `references/collect.md`「邊界情境 finding 的判定」。兩項訊號以 `target-key` 計，另起循環時不歸零，目的是在邊界情境逐層被挖出時及早評估全貌，不等循環上限或使用者提出。
   - 同一 `area-key` 連續兩輪出現新的邊界情境 finding 或邊界候選，不分嚴重度。
   - 某個 finding 的修正方式是在列舉中加項，之後又被指出同一份列舉漏項，不要求連續兩輪。
4. 存在未閉合的 `Critical` 或 `Major`，這些問題均屬純技術可解，且未命中前兩項停止訊號時自動續行下一輪。新出現的 `Major` 在尚未形成兩輪同區域或同問題停止訊號前，依純技術路徑續行修正。
5. 修正需要改變 `requirement-summary.md` 的需求、範圍或 `design.md` 的已確認設計時停止，依升級兩道篩交由使用者拍板。
6. 同一循環的 `round` 達到 6 輪時停止，不以「仍有進展」覆寫安全上限；回報未閉合問題、證據與替代方向，取得使用者確認後才繼續。同一 `target-key` 的循環世代將達 `c3`（第 3 個循環世代，即第二次另起循環，含 `Minor` 批次修正另發的審查）時停止，依 `workflow-orchestration` skill `references/convergence.md`「世代上限的整體檢視」取得使用者的決定；決定範圍內的後續世代不再停止；超出範圍，或修正需要改變需求或已確認設計時再次停止，後者與順序 5 合併為一次停止。Review 與實作修正循環的 `round` 以同一 `cycle_id` 的 `cycle_round` 計；Design、Demo、派遣回收與 Git 修正循環以各自循環保存的 `round` 計。

**Review 修正與派遣回收循環的適用範圍**：這兩種循環與互動驗證修正循環（`workflow-orchestration` skill「互動驗證」第 6 步）不適用順序 2，改依「執行者轉移」。存在未閉合的 `Critical` 或 `Major` 而退回時，為目前的執行者計一次未完成並續行下一輪；累計達上限時轉給候選清單的下一位，選派入口回傳 `needs-user-decision` 時才停止並回報。審查派遣本身未完成（報告缺漏或未涵蓋範圍）時不計入實作者，依 `rules/claude/30-dispatch.md`「審查者的未完成」計入審查者。順序 1 與順序 3 至順序 6 照常適用。Design、Demo、文件同步與 Git 修正循環照常適用全部順序。目的是讓可由其他執行者解決的純技術問題不提早交給使用者；同區域反覆出現的問題與循環輪數不會因更換執行者而停止，因此順序 3 與 6 輪上限照常適用。

## 驗證分層與 integration-verify 掛載點

Workflow 驗證五層（淺層探針、建置與測試 gate、互動驗證、缺陷審查、完整煙霧）的執行者、深度與時機見 `workflow-orchestration` skill「驗證分層」。

- 互動驗證掛載點：實作回收後，由自動推進鏈依條件自動派出 `browser-smoke`，不等使用者觸發，條件與程序見 `workflow-orchestration` skill「互動驗證」。
- `integration-verify` 掛載點：於交付節點（feature 整體完成、交付前）執行一次，由使用者手動觸發，不納入 Developer 結案自動流程。各項取證的執行者與受測程式的啟動與關閉見 `workflow-orchestration` skill「驗證分層」，判讀與修正迴圈決策留在 Claude 端。
- Reviewer 不執行測試與動態驗證；Maintainer 不承擔常規驗證，`Support Engineer` 只執行計畫指定的驗證步驟。

**需求意圖驗收不屬於上述五層。** 五層驗證比對程式碼是否正確、是否符合 `design.md`；需求意圖驗收比對交付結果是否仍是當初談定的那件事，兩者互不取代。此職責歸 `Analyst`，因為需求摘要與對話中達成的實作約束由 `Analyst` 產生並保管，其他 Agent 只拿得到轉述後的版本。執行方式見 `~/.ai-agents/agents/claude/analyst.md`。

**結案前文件同步也不屬於上述五層。** 它比對使用者文件是否與改動後的行為一致、是否以讀者角度定稿，不取代 Reviewer 審查。受影響文件清單非空時，主 Agent 依 `workflow-orchestration` skill `references/doc-sync.md` 執行，`Analyst` 於需求意圖驗收核對其完成。
