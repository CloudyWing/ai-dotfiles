# 外部審查

本檔收錄外部審查的 E1 錨點、判定時點與單位、發動與回收，以及外部審查再評估的判準。判定 E1 至 E3、發動外部審查、提出 push 或發佈授權請求或依指示推送之前讀取。E1 至 E5 的條件由 `rules/claude/40-workflow.md`「外部審查條件」規定，略過時的處置見本檔「外部審查的發動與回收」第 2 步。

## E1 的錨點

E1 的 (b) 所稱錨點如下。

| 主題 | 條文位置 |
| --- | --- |
| 授權分類 | `rules/claude/20-coordination.md`「授權分類」「授權期限」；`session-artifacts` skill `references/relayed-authorization.md` |
| push 或發佈 | `rules/claude/20-coordination.md` 的 push 條與發佈條；`git-workflow` skill「push 授權請求」「改寫與 force push 邊界」；`git-workflow` skill `references/release-flow.md`「合併前流程」 |
| 刪除 | `rules/claude/20-coordination.md`「授權分類」中規定刪除的各列；`instructions.md` §1.4「腳本改寫安全」「環境清理」；`session-artifacts` skill「還原檢查點」的檢查點清理 |
| Security Baseline | `instructions.md` §2 Security Baseline |
| Sensitive File Guard | `instructions.md` §2 Sensitive File & Build Output Guard |
| 編碼 | `instructions.md` §2 Encoding Strategy |

## 判定時點與單位

- E1 至 E3 在每次提出 push 授權請求或依指示推送之前判定，`release-flow` 在提出發佈授權請求之前判定。協調者對待推送範圍（`release-flow` 為本 release 範圍）的各主題逐主題判定，命中的主題歸入其來源線，每條來源線發一份外部審查派遣單，`targets` 為該線命中主題的 commit 範圍。來源線無法確認的主題由協調者登記 `kind` 為 `adhoc` 的線承接。
- E5 在使用者指名當下進行，範圍為使用者指名的變更。使用者指名特定外部審查者時，協調者以 `-Offline` 傳入其餘外部審查者，並在派遣單與審查結論註明來源為使用者指名。
- 內部深審在實作回收後發動，外部審查在 push 或發佈授權請求、依指示推送前發動，兩者不同時進行。

## 外部審查的發動與回收

1. 為每條來源線撰寫一份派遣檔。`task_type` 為 `review`；`targets` 為該線命中主題的 commit 範圍，E5 為使用者指名的變更，再評估後再跑時為成立的 hunk 所在檔案與行範圍；`report_name` 為角色報告名加 `-external`（例如 `review-report-external.md`）；循環標示的 `target-key` 為 `<lineSlug>-ext`，首次為第 1 輪，再跑時世代加一。外部審查循環只有第 1 輪，結束後即關閉，finding 不在外部循環內複審。
2. 以 `-Type review -Tags external-review -Label 外部審查` 呼叫選派入口。`omitted` 時不發動，不改由 Claude 補審，不追加 exceptions，不停止流程，審查結論與 push 授權請求主題表的「收完依據」欄寫「外部審查：略過（選派 omitted：<`skipped` 的原因>）」；`selected` 時依 `../SKILL.md`「審查的發動」第 2 步發動。
3. 回收同內部審查，報告收下後該外部循環即關閉。外部 finding 需要修正時交實作者修正，修正回收後以輕審（`-Type review -Label 輕審`）審查修正 diff，不發外部複審。該輕審派遣檔的 `required_reads` 列外部審查報告的絕對路徑，`## 驗收條件` 要求逐項判定外部 finding 的 `F-<三位數>` 是否閉合。
4. 提出 push 或發佈授權請求或依指示推送前，依「外部審查再評估」評估每個曾做外部審查的主題，並把結論行寫入審查結論。

## 外部審查再評估

每個主題的外部審查為一次完整審查。協調者在提出 push 授權請求或依指示推送（`release-flow` 為發佈授權請求）之前，對每個曾做外部審查的主題評估一次是否再跑外部審查，時點為該主題的修正都已落地且輕審確認閉合之後。下列兩項都成立時再跑。

1. 該主題的外部審查曾提出 `Critical` 或 `Major`，含已修正者。外部報告無法解析嚴重度時視為成立。
2. 外部 finding 的修正 diff 中，有 hunk 落在 finding 指出的位置之外，且該 hunk 命中 E1、E2 或 E3 的判準。位置的單位在規則檔與 skill 為 finding 所指的條目或表格列，在程式為所在的函式或成員。無法取得修正 diff，或無法判定 hunk 是否在該單位內時，視為成立。hunk 已經外部審查時不計入。已經外部審查指下列兩項都成立：本主題某次由外部執行者承接的審查（不論報告檔名），該 hunk 的現行內容在該次審查輸出目錄 `worktree-inventory.md` 記錄的 `head` 已存在且相同；報告列出的行範圍（以該 `head` 的行號計）或審查的 diff 涵蓋該內容在該 `head` 所在的行，第 2 輪以上與只審修正位置的報告只計其修正位置。純刪除的 hunk、報告無法定位到該 hunk、該 `head` 不是可取得的 commit，或其他無法以報告與 git 確認的情況，不適用此排除。

- 再跑的範圍只含第 2 項成立的 hunk，派遣單 `targets` 列出其檔案與行範圍。再跑另起外部審查循環，`target-key` 仍為 `<lineSlug>-ext`，世代加一。
- 再跑後該主題不再評估，也不做第三次外部審查；再跑的 finding 同樣由內部輕審確認閉合。再跑時選派入口回傳 `omitted`，依「外部審查的發動與回收」第 2 步略過。
- 審查結論為每個曾做外部審查的主題寫一行 `外部審查再評估：<再跑|不再跑>；曾有 Critical/Major=<是|否>；位置外命中=<是（檔案:行號）|否|已經外部審查（檔案:行號；報告路徑）>`。主題沒有外部審查紀錄（未命中或已略過）時只寫 `外部審查再評估：不適用`。
