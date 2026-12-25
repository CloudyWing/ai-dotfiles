# 派工後的處置

本檔是派工結果處置的判定來源，由 `rules/claude/30-dispatch.md`「派工後的處置」指定。執行方式的補充見 `../SKILL.md`。本檔以「」引用而不在本檔的條目，位於 `rules/claude/30-dispatch.md`。

## Workflow Phase 的實作分流

判定單位為 `design.md` 的 Phase。

1. 主 Agent 於 Design 驗收通過、寫入 `design-accepted` 檢查點時逐 Phase 以 `-Type edit` 呼叫選派入口，各輸出一行 `[派工]` 判定行，結果記入該檢查點「下一站」欄，不新增欄位。
2. Phase 單位的 E、T 判定依 `executor-selection` skill「任務標註」。
3. Phase 目標檔案與他人項目有交集時，停止並回報他人項目與交集路徑。
4. 整個 Workflow 由各 Phase 選派結果中排序值最大的執行者在同一次派生中依序完成全部 Phase，記為 `Developer 派工：全部 Phase=<執行者>`，不把 Phase 拆給不同的冷啟動執行者，理由見 `workflow-orchestration` skill `references/implement-routing.md`「Workflow Phase 的判定記錄」。
5. 執行者無法完成時依「執行者轉移」處理。轉移後的執行者為冷啟動，以 `developer-collected` 檢查點與已完成 Phase 的成果為輸入，承接剩餘的 Phase。

## 執行者轉移

同一任務有多個符合的執行者時，目前的執行者每發生一次下列情況計為一次未完成：驗收條件未通過、回收退回、審查以未閉合的 `Critical` 或 `Major` 退回、執行者自述無法完成。四種情況合併計次，以同一任務為單位，同一次回收或同一輪審查只計一次；自述無法完成同樣只計一次，不單獨觸發轉移。累計達登錄表 `maxIncomplete`（預設三次）時，選派入口略過已達上限者並選出候選清單的下一位，協調者整理交接單後轉給下一位，不需使用者拍板，並追加 exceptions「替代方案」。選派入口回傳 `needs-user-decision` 時停止並回報，由使用者決定；回傳 `omitted` 時依 `executor-selection` skill「狀態處置」不執行該項工作。同一任務全部執行者（含已轉移走的）的未完成次數以 `scripts/Update-ExecutorIncomplete.ps1` 保存在線層產物，換 Session 或轉移後不從 0 起算；計次、取值、重設與交接單依 `executor-selection` skill「執行者轉移與交接單」，計次前讀取。同一執行者不以相同條件反覆重派。執行者自述無法完成只當作一次未完成的回報，不採信其自述的原因。成因是否屬執行環境做不到或執行者缺少該任務所需的硬能力，由協調者依證據判定（原始輸出、錯誤訊息，必要時重現）；判定屬實時不計入未完成次數，依「派工後的殘餘工作」判定順序第 1 項修環境或改派；無法判定或查無證據時，照一般未完成計次。實作者因畫面操作上限而列出的「待選派的畫面驗證」不計入（見 `workflow-orchestration` skill「驗證分層」）。附拒絕訊息原文且經協調者判定類別的工具呼叫拒絕不計入，見「派工後的殘餘工作」。

## 審查者的未完成

審查派工是獨立任務，與實作任務分開計次，內部深審、內部輕審與外部審查各為一個任務（任務識別見 `workflow-orchestration` skill `references/review-procedures.md`「審查者未完成的計次與換人」）。下列情況為審查者計一次未完成。

- 執行紀錄 `result=failed` 且 `failure_reason` 為 `report-missing` 或 `review-report-invalid`，或外部入口以逾時結束（`terminated_by_entry=timeout`）：`-Reason acceptance-failed`。
- 回收退回，含報告缺節、驗收條件缺判定、引用無法定位，以及報告「審查範圍」未涵蓋派遣檔 `targets` 的某個目標：`-Reason collect-returned`。

下列情況不計入審查者。服務端拒絕（`result=rejected`）依「離線改派」處置。`failure_reason` 為 `source-changed`、`dispatch-changed` 或 `unauthorized`，或回收的 `source_changed=true`、`worktree_inventory` 缺少或 sha 不符，屬呼叫端或環境成因，依各派工 skill `references/run.md`「重跑」重跑。報告結論為 `fail`（存在 `Critical` 或 `Major`）時計入實作者，依「執行者轉移」。

計次後以 `-Action Show` 取得 `-Incomplete` 的值重新呼叫選派入口，各層的換人如下。

- 深審：候選只有 `opus`，上限為登錄表 `maxIncomplete`。未達上限時沿用同一份派遣檔重跑；達上限（`needs-user-decision`）或離線（`stopped`）時停止並交使用者決定，不改由 `sonnet` 承接。
- 輕審：`sonnet` 在 `review` 的上限為 1，未完成 1 次即由選派入口改選 `opus`，同一任務之後的輕審一律為 `opus`。`opus` 也達上限時為 `needs-user-decision`，停止並回報。
- 外部審查：依 `candidates` 順序換人；全部離線、被健康記錄略過或達上限時為 `omitted`，依 `rules/claude/40-workflow.md`「外部審查條件」略過。

循環結束（共同收斂契約判定順序 1 結束循環，或停止）時，對該循環的審查任務執行 `-Action Reset`。

## 派工後的殘餘工作

派出的工作由執行端完成，執行端泛指 Claude subagent 與外部執行者的執行端。回收覆核時重跑命令不算補做。殘餘工作是執行端回報工具呼叫被拒絕的動作時，不依下列順序判定，依 `instructions.md` §1.2「拒絕不繞過」處理。回報未附拒絕訊息原文時，先退回執行端補附，不進入下列順序；補附後仍未附時，依「執行者轉移」計一次未完成，停止與該動作相依的工作，交使用者決定。協調者依原文判定拒絕屬 §1.2 的防護或環境限制。防護能以修正派遣消除時，修正後重派；不能時停止與該動作相依的工作，交使用者核准。環境限制修正派遣後重派，或依下列第 1 項修環境或改派，改派須符合 §1.2「環境限制」的兩項條件，不成立時依防護處置；不依第 2 項由 Claude 收尾。附拒絕訊息原文且經協調者判定類別的拒絕，不計入「執行者轉移」的未完成次數。其餘殘餘工作依下列順序判定，命中即停止。

1. 成因屬執行環境做不到時，修環境或改派依登錄表選出的其他執行者，同一成因不以相同條件重派。成因由協調者依證據判定（原始輸出、錯誤訊息，必要時重現），不採信執行端自述的原因；無法判定或查無證據時不適用本項。
2. 殘餘工作符合小型修改例外四項（稱為小型門檻）時由 Claude 收尾（範圍已列明且不需建置測試者為 `-Type edit -E true -T false` 選派的 Claude subagent，其餘為主 Agent），協調者在回收覆核後追加 exceptions「派工後補做」。
3. 其餘退回執行端。

「主 Agent 的派工權限」的「不直接修改程式碼」不涵蓋小型修改例外自理與本節收尾。紀錄欄位與環境成因的處置見 `dispatch-common` skill `references/collect.md`「派工後的殘餘工作」。

## 派工的額度查詢與範圍

額度查詢只供顯示與紀錄，不作派工的放行條件，也不參與執行者選擇。主 Agent 不因額度向使用者詢問是否派工或實測。額度由主 Agent 以 `Get-CodexQuota.ps1` 於派工前、結案時與按需手動查詢，查詢失敗、快照過期或視窗重設時記為 unknown，派工照常進行，不推算餘額。低額度或 unknown 都不縮小範圍、不停止執行中的派工。

派工範圍由派遣契約明確宣告，額度不改寫範圍。派遣檔以 `targets` 的目標物件為範圍，執行端不得自行拆分、增加或改變單位。

服務端明確拒絕時依「離線改派」；換 model、換帳號與整筆重跑由各入口依其派工 skill 的 `references/run.md` 處理；入口以結束碼 1 回報的執行記為失敗，依同檔「重跑」整筆重跑。不論由入口換帳號重跑或由協調者重跑，都不以未執行的單位補寫結論。所有派工保存 usage，作為成本紀錄。

## 離線改派

執行者只分在線與離線，判定離線的唯一來源是服務端拒絕（usage-limit、401、model not supported，以及尚無 item 進度即遭服務端拒絕的其他錯誤），額度數值不參與。入口把 usage-limit 與 model not supported 的拒絕（Codex 入口的 model not supported 限尚無 item 進度時）記入健康記錄，記錄有效期間選派入口自動略過不可用的執行者，到期後自動恢復；記錄的範圍與到期時間見 `executor-selection` skill「離線與帳號判定」與各派工 skill 的 `references/run.md`。目的是訂閱狀態改變時不需修改設定，也不在每次額度用完時先派給外部執行者被拒才改派。Codex 帳號由入口腳本依 `machine.json` `codex_accounts` 登記清單動態選擇與更換，主 Agent 不指定 `-CodexHome`。

拒絕依下列步驟處置。

1. 入口回報全數不可用（`Invoke-CodexRun.ps1` 的 `CodexAccountsAllUnavailable` 或 `CodexAccountsExhausted`，`Invoke-AgyRun.ps1` 的結束碼 4）時，直接採用結果 JSON 的 `fallback.selection`，不必重新呼叫選派入口；`fallback` 為 `null` 時，把不可用的執行者以 `-Offline` 傳入重新呼叫。選派入口已因健康記錄略過該執行者時，依其選出的執行者處置，不另行派給它確認。下一次新的派工不帶 `-Offline`。
2. 依選派入口選出的下一位處置，各類型的承接者與各狀態的處置見 `executor-selection` skill「離線與帳號判定」與「狀態處置」，處置前讀取。外部審查沒有可用的外部審查者時為 `omitted`，略過外部審查，不改由 Claude 補審。
3. 依選派結果改由其他執行者承接，是登錄表比對的正常結果，不追加 exceptions；在報告或回報中註明實際執行者與原應承接者。主 Agent 不自行頂替，硬能力（影像產生）沒有替代者時停止並回報使用者。登入測試不論由外部執行者或 Claude 承接，都只在 `executor-selection` skill「登入測試邊界」內進行，超出邊界時停止並回報使用者。
