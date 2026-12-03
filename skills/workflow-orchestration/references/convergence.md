# 共同收斂契約與循環識別

本檔收錄各循環共用的收斂術語機械定義、`Minor` 的批次修正與候選，以及 Review 與實作修正循環的重新起算規則。判定循環是否收斂、處理 `Minor`、標示或重啟 `cycle_id` 時讀取。收斂判定的執行順序見 `rules/claude/40-workflow.md`「Workflow 自動推進鏈與共同收斂契約」。

## 共同收斂契約

各循環共用下列收斂契約。下游規則檔只補充自身循環的識別來源與驗收方式。

| 名稱 | 機械定義 | 來源 |
| --- | --- | --- |
| `round` | 一次修正連同其驗收或回歸判定為一輪，初次執行為第 1 輪。後續每次修正各增加 1 輪。Review 與實作修正循環以同一 `cycle_id` 的 `cycle_round` 計；其餘循環以各自保存的計數計 | 交接 prompt、回報或回歸紀錄 |
| `target-key` | 審查或修正對象的短識別，小寫英數與連字號，例如 `c16-move` | 協調者於循環建立時指定 |
| `cycle_id` | `<target-key>-c<n>`，`c<n>` 為同一 `target-key` 的循環世代，自 `c1` 起算 | 協調者寫入派遣檔或派生 prompt 的循環標示 |
| `cycle_round` | 循環內輪次，語意同 `round` | 同 `cycle_id` |
| `cycle_role` | `review` 為審查，`fix` 為實作或修正 | 同 `cycle_id` |
| `area-key` | 同一函式或同一節規則的穩定識別。規則文件使用檔案絕對路徑加最近的 Markdown 標題；檢查清單使用所屬循環與檢查項目區段 | 原始檔案標題、函式位置或驗收清單區段 |
| `problem-key` | 同一問題跨輪次不變的識別。Review 使用 `F-<三位數>`；Design 與 Demo 使用驗收檢查項目 key；派遣回收使用 `dispatchSlug` 加派遣檔 `## 驗收條件` 的列序號；Git 使用既有 finding ID 或建立時指定的固定 key | Reviewer 報告、驗收清單、派遣檔 `## 驗收條件` 或 Git 修正紀錄 |
| `closed` | 前輪仍未解決的問題，在本輪相同 key 的驗收結果通過，且本輪沒有該 key 的反證 | 本輪完整驗收輸出與證據 |
| `new-problem` | 本輪問題 key 不在前輪未解決問題集合，且沒有同一 key 的改寫或重新命名 | 前後輪問題集合比對 |
| `severity` | `Critical`、`Major`、`Minor`。Review 沿用 `reviewer.toml`；其他循環依檢查項目影響映射 | Reviewer 規則或各循環的嚴重度映射 |
| `max-rounds` | 6 輪，以每個循環為單位；Review 與實作修正循環以 `cycle_id` 計。只防止失控，不取代問題閉合與方向變更判定 | 需求摘要與設計文件 |

### Minor 的批次修正與候選

收斂判定順序 1 結束循環時，協調者對每個剩餘 `Minor` 擇一處理，不為 `Minor` 單獨再開一輪複審。

- 批次修正：在同一站內以一次修正處理全部剩餘 `Minor`。下一輪已因 `Critical` 或 `Major` 需要修正時，把 `Minor` 併入該輪的處置表，處置為修正。循環已結束時，協調者依 `rules/claude/30-dispatch.md`「派工後的殘餘工作」小型門檻自理，或派生同一執行者做一次修正，派生 prompt 標明為 `Minor` 批次修正並列出 finding，不附處置表；修正後只做建置與測試 gate，不增加輪次，不重新判定問題集合。
- 記為候選：協調者在同線 `cost-ledger.md` 追加 `候選` 列，格式見 `session-artifacts` skill「需求級成本累計」。
- Design 與 Demo 驗收循環的 `Minor` 一律批次修正，不記為候選，因為設計文件與 Demo 是下游直接使用的輸入。
- 批次修正的 diff 不適用 `rules/claude/40-workflow.md` Reviewer 必發清單第 1 項。只改措辭、標點、格式，或補寫既有規則的說明文字，沒有改到機制條款時，不觸發新一輪審查；觸及第 2 項，或改到規則檔的機制條款（第 5 項）時，依必發清單另發審查，該審查是新循環的第 1 輪，不是原循環的複審。不另發審查的唯一例外見 `rules/claude/40-workflow.md`「Reviewer 派遣發動判準」的「重複條文移除例外」。
- 派遣回收的驗收列與 Git 回歸矩陣仍是放行門檻，全部成立才進入下一站。驗收列的 `Minor` 補件由協調者依小型門檻收尾，超過門檻時退回執行端補件。Git 回歸矩陣只剩 `Minor` 列失敗時，以一次批次修正處理後重跑同一份矩陣，不增加 `round`，細節見 `git-workflow` skill 第三層。

### 過度設計評估

`rules/claude/40-workflow.md` 收斂判定順序 3 的邊界情境訊號成立時，協調者在派出下一輪修正或依順序 1 結束循環前執行本節，判斷繼續修正是否仍在縮小實際風險。邊界情境 finding 的三軸與判定順序見 `codex-dispatch` skill `references/collect.md`「邊界情境 finding 的判定」。

1. 列出同一 `target-key` 至今全部的邊界情境 finding 與邊界候選，含已閉合者與舊循環世代的項目。finding ID 在各世代重複，候選 ID 在各輪重複，因此每個 `cycle_id`、`cycle_round` 與 ID 的組合一列，ID 欄寫成 `<cycle_id>/r<cycle_round>/<ID>`。
2. 每列填寫 ID、`area-key`、三軸取值、歷次修正方式（列舉加項、縮小宣稱或其他）與建議處置。建議處置取「修正」「縮小宣稱並寫成已知限制」「記為殘餘風險」「不處理」之一，依 `collect.md` 該節的判定順序決定。
3. 檢查派遣檔 `## 驗收條件` 與目標條文中對開放集合使用「所有」「全部」等字樣的宣稱，依 `writing-for-agents` skill「Completion Criterion」的有界性質改寫。驗收條件出自 `requirement-summary.md` 或已確認的 `design.md` 時屬需求或設計改動，改寫只作為提案，依收斂判定順序 5 升級。
4. 建議處置含接受 `Critical` 或 `Major` 殘餘風險，或含需求改動時，向使用者呈現評估表並等待決定。其餘由協調者依評估表續行，處置列入結案報告「已自行處理」。
5. 有下一輪派遣時，派遣檔的 `## 任務` 寫入評估表與改寫後的驗收條件，作為該輪審查者與日後翻查的依據。循環依順序 1 結束時，評估表寫入同線 `report/<lineSlug>/overdesign-assessment.md`，結案報告以連結列出。

### 循環識別與重新起算

適用對象為有 `cycle_id` 的 Review 與實作修正循環。Design、Demo、派遣回收與 Git 修正循環的範圍變動依判定順序 5 停止並升級，不套用本節。

協調者在循環建立時指定 `cycle_id`，每一輪在派遣檔或派生 prompt 標示 `cycle_id`、`cycle_round` 與 `cycle_role`。原循環尚未以判定順序 1 結束，且下列任一變動成立時，原循環停止累計，改以新循環從第 1 輪重新起算。

| 變動類型 | 判定 |
| --- | --- |
| 目標 | 下一輪派遣檔 `targets` 出現上一輪 `targets` 沒有的路徑。縮小目標不觸發，原循環繼續，被移出目標的 finding 在下一輪標「撤回（目標已移出）」 |
| 需求 | `requirement-summary.md` 的程式面或功能面項目，或「已確定的實作約束」被改動 |
| 方案 | `design.md` 的已確認設計（技術選型、Phase 內容）被改動，或審查裁決改採與原循環不同的方案 |

「需求」與「方案」兩類依判定順序 5 先停止並升級，使用者拍板後才重新起算；「目標」類由協調者自行判定。重新起算依下列程序執行。

1. 追加 `循環重啟` 列到同線 `cost-ledger.md`：`cycle_id` 欄填新 ID，`cycle_round` 填 `1`，備註寫「舊循環=<舊 cycle_id>；變動類型=目標|需求|方案；原因=<一句話>；舊循環結束輪次=<n>；舊循環未結 ID 與處置=<F-nnn:延後|撤回|由新循環第 1 輪重新審查,…>」。變動原因只記在這一列。
2. 建立新 `cycle_id`，世代為同一 `target-key` 加 1，例如 `c16-move-c1` 變為 `c16-move-c2`。
3. 執行新循環第 1 輪的完整審查（`reviewer.toml`「審查輪次與範圍」），不傳前輪報告，舊循環的未閉合 ID 不帶入新循環，仍存在的缺陷由第 1 輪重新發現。
4. 重設三個計數：`max-rounds`、「連續兩輪未閉合」與「同一 `area-key` 連續兩輪新 `Major`」都以 `cycle_id` 為單位，新循環從零起算。順序 3 的兩項邊界情境訊號以 `target-key` 計，不重設。
5. 保留舊循環已發生的 run 與成本在原 `cycle_id` 之下，舊循環的 `cycle_round` 不再增加。
6. 同一 `target-key` 的世代將達 `c3` 時停止。協調者在追加 `循環重啟` 列之前停止，向使用者說明前兩個循環的結束輪次與變動原因，取得使用者確認後才建立 `c3`，防止以重新起算繞過 `max-rounds`。

Claude 審查者的執行紀錄由 `scripts/Write-ClaudeRunRecord.ps1` 寫出，循環標示取自派遣檔的 `cycle`。Claude 實作路徑沒有執行紀錄，協調者在派生 prompt 標示循環。`循環重啟` 列在各路徑都由協調者手寫追加。

收斂判定的執行順序與停止門檻見 `rules/claude/40-workflow.md`「Workflow 自動推進鏈與共同收斂契約」。

純技術的報告欄位缺漏、驗收輸出缺漏與格式錯誤直接進入自動補件路徑，不形成使用者詢問站點。`dispatch-return-count` 與 Git 的 `return-count` 分開保存、分開增加、分開判定，任一循環的成功或續行都不重設另一循環的計數。
