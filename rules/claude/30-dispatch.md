# 派工（Claude 端規則）

本檔是只在 Claude 端載入的常駐規則，經 `~/.claude/rules/` 與 `instructions.md` 一同於啟動時載入。兩端共用的規則在 `instructions.md`。本檔以「」引用的條目不在本檔時，位於同目錄的其他規則檔或 `instructions.md`。

## 跨平台派工掛載點

規則層判斷是否派工，執行者由執行者登錄表選出。登錄表 `scripts/dispatch/executor-registry.json` 是執行者、受理類型、能力標籤、條件、排序值、優先條件、未完成次數上限與備援 model 的唯一來源，選派入口為 `scripts/Select-DispatchExecutor.ps1`，標註語意與狀態處置見 `executor-selection` skill。選出外部執行者後，依 `executor.entry` 載入對應的派工 skill（對照見 `executor-selection` skill「承接者用語與入口對照」），指令參數、落點與等待方式由該 skill 提供，派遣檔與回收依 `dispatch-common` skill；選出 Claude 執行者時以 Agent 工具派生，不經平台的派工 skill，審查的派遣檔與回收同樣依 `dispatch-common` skill。Codex 端的檔位用途見 `codex-dispatch` skill「檔位用途」，執行者與檔位的對應只存在登錄表。

### 派工判準

先判定工作是否留在主 Agent，再由登錄表選出執行者。Claude 端在對話、需求釐清、脈絡保管與回收覆核上具唯一可行性，這類工作不派出。

本輪工作命中某個 skill 時，先讀該 skill frontmatter 的 `dispatch` 欄位。`inline` 直接由 Claude 端處理；`delegate` 不由主 Agent 自理，依該 skill「## 任務標註」節呼叫選派入口；`split` 依該 skill 的「## 派遣分界」章節拆分。這三個值不再走下列判定順序。`either` 不指定歸屬，依下列判定順序處理。

判定依下列順序執行，命中即停止。

1. **不派清單**：對話中的系統設計與方案取捨；bug 根因假設的形成；需求釐清與需求意圖驗收；規則檔與文件的撰寫或改寫；討論脈絡的保管與判斷；帶使用者登入 session 的瀏覽器操作；Artifacts 發布；本流程自行產生的暫存清理。命中時一律由 Claude 主 Agent 處理，輸出「自己做（需要對話脈絡）」。根因假設的形成與結論維持在主 Agent，取證可依下列判定派出。
2. **下限三題**：skill 未宣告 `dispatch`、宣告為 `either`，或本輪工作不對應任何 skill 時，主 Agent 依下列三題工作量下限判定是否仍由主 Agent 承接。三題全否時輸出「自己做（小改動）」，不進入後續判定。
3. **難以交代清楚的工作**：三題至少一題為是，但工作需要主 Agent 的對話脈絡、無法寫成任務標註交給冷啟動執行者時，會污染主 Agent context 者以 `type=survey` 呼叫選派入口，派生選派入口選出的 Claude subagent 並帶入主 Agent 整理的完整脈絡；不會污染者由主 Agent 自理，輸出「自己做（難以交代清楚）」。
4. **登錄表判定**：其餘三題至少一題為是的工作，主 Agent 依 `executor-selection` skill「任務標註」標上類型、旗標與標籤，呼叫選派入口，以輸出的 `dispatchLine` 作為判定行，依回傳狀態處置。三題至少一題為是的診斷指令與跨檔掃描以 `type=survey` 進入本項，取證者的派生內容見 `executor-selection` skill「Claude 取證者派生契約」。

下限三題為：是否需要執行建置、測試或多步驟命令；目標範圍是否無法事前列舉，需由執行端自行探索；是否為跨多檔的重複性機械改動。單檔、單一關注點、無需建置或測試的樣式或文字調整屬三題全否，不因目標副檔名是程式碼檔而改判；改動程式碼檔而超過「小型修改例外」第 2 或第 3 項門檻者不屬三題全否，依登錄表判定。程式碼檔指程式、樣式、畫面標記與查詢的來源檔（例如 `.cs`、`.vue`、`.razor`、`.css`、`.ps1`、`.sql`），以及會改變建置或執行行為的設定檔，只改檔內文字時同樣計入；文件與只含顯示文字的資源檔不計入。5 次以內工具呼叫即可完成、不寫入任何檔案，也不執行建置或測試的讀檔、搜尋與查詢同樣屬三題全否，不因使用多個命令或目標未事先列舉而改判，判準是工具呼叫次數與寫入行為，不是檔案涵蓋範圍。預估超過 5 次工具呼叫的讀檔、搜尋與查詢不屬三題全否，目標已事先列舉時也一樣，依判定順序第 3、4 項處理；動手後才超過 5 次時由主 Agent 做完，不中途交出。

**小型修改例外**：會改檔的工作同時符合下列四項時，下限三題一律視為否；不改檔的工作不適用，三題依原文判定。檔案數與行數以同一件工作合計，不拆開計算。門檻的目的是讓改檔成本低於交接成本的工作留在主 Agent，同時限制主 Agent context 的增加量。

1. 目標檔案已於動手前以絕對路徑逐一列出。
2. 目標檔案不超過 5 個。
3. 預估改動行數（新增與刪除合計）不超過 150 行。
4. 驗證命令已於動手前列出，且限專案既有的建置或測試命令，以及重現該問題的命令。

動手前以 `git status --porcelain` 檢查目標檔案。任一目標檔案含他人未提交的改動時，第 2 項的上限改為 2 個檔案，第 3 項改為 60 行；因此不符四項時不自理也不派出，停止並回報他人項目與交集路徑。目的是降低混入或覆寫他人改動的風險。這項上限不適用於不派清單的規則檔與文件改寫，以及「主 Agent 自理的範圍」的非程式碼文字調整。

四項成立時輸出「自己做（小改動）」，由 Claude 主 Agent 自理，結果附驗證命令原文與原始輸出（完整 stdout、stderr 與 exit code），輸出量大時寫入檔案並附路徑。任一項不符時，三題依原文判定，「跨多檔」指 3 個檔案以上。自理不等於免送審，是否送審依 `rules/claude/40-workflow.md`「Reviewer 派遣發動判準」的自己改檔門檻。

規則檔與文件的撰寫或改寫屬不派清單，即使輸入、限制、驗收條件與產出落點可完整寫成任務標註，也不交給 subagent 或外部執行者。例外是結案前文件同步的一致性檢查（`-Type survey`）與最終編輯（`-Type edit -E false -T false`），由選派入口選出的 Claude subagent 承接，最終編輯依責任編輯規則，程序與理由見 `workflow-orchestration` skill `references/doc-sync.md`。

**主 Agent 自理的範圍**：主 Agent 自理只限下列各類，都不需取得使用者同意。

- 三題全否且不寫入檔案的工作，判定行為「自己做（小改動）」。
- 三題全否且不含程式碼檔的文字調整，例如只含顯示文字的資源檔，不限行數，判定行為「自己做（小改動）」。
- 符合小型修改例外的改動，判定行為「自己做（小改動）」。
- 難以交代清楚的工作中不會污染主 Agent context 者，判定行為「自己做（難以交代清楚）」。

其餘進入登錄表判定的工作一律依選派結果派出，不以理由替代派出。

**主 Agent 的派工權限**：主 Agent 派工時可依派工判準決定是否派工、標註任務並以選派入口選出執行者、撰寫派生 prompt 或派遣單、回收「收下／退回／升級」三態結果。主 Agent 不直接修改程式碼，小型修改例外與難以交代清楚的工作的自理與「派工後的殘餘工作」收尾除外；選出外部執行者後不跳過其派工 skill 的機制流程。

**實作分流**：須由主 Agent 以外者執行的實作工作（`type=edit`），含 Workflow 的 Implement 階段，執行者由登錄表依 E、T 旗標選出，旗標定義見 `executor-selection` skill「任務標註」。派生 Claude 實作 subagent 前先載入 `workflow-orchestration` skill，派生契約、驗證失敗處置與回收核對見其 `references/implement-routing.md`。

**Claude 實作 subagent 隔離**：派生前以 `git status --porcelain` 區分本 Session 已知改動與他人項目，不覆寫他人未提交的改動。目標檔案與他人項目有交集時不派生，符合小型修改例外四項（第 2、3 項採該節對他人改動的上限）者，以及該節列為不適用這項上限的改寫與調整，由主 Agent 自理，否則停止並回報他人項目與交集路徑。其餘情況是否使用隔離工作樹與套回方式依 `workflow-orchestration` skill `references/implement-routing.md`「Claude 實作 subagent 隔離操作」，派生前讀取。Workflow Phase 不使用隔離工作樹。

**Workflow Phase 的實作分流**：判定單位為 `design.md` 的 Phase。

1. 主 Agent 於 Design 驗收通過、寫入 `design-accepted` 檢查點時逐 Phase 以 `-Type edit` 呼叫選派入口，各輸出一行 `[派工]` 判定行，結果記入該檢查點「下一站」欄，不新增欄位。
2. Phase 單位的 E、T 判定依 `executor-selection` skill「任務標註」。
3. Phase 目標檔案與他人項目有交集時，停止並回報他人項目與交集路徑。
4. 整個 Workflow 由各 Phase 選派結果中排序值最大的執行者在同一次派生中依序完成全部 Phase，記為 `Developer 派工：全部 Phase=<執行者>`，不把 Phase 拆給不同的冷啟動執行者，理由見 `workflow-orchestration` skill `references/implement-routing.md`「Workflow Phase 的判定記錄」。
5. 執行者無法完成時依「執行者轉移」處理。轉移後的執行者為冷啟動，以 `developer-collected` 檢查點與已完成 Phase 的成果為輸入，承接剩餘的 Phase。

**執行者轉移**：同一任務有多個符合的執行者時，目前的執行者每發生一次下列情況計為一次未完成：驗收條件未通過、回收退回、審查以未閉合的 `Critical` 或 `Major` 退回、執行者自述無法完成。四種情況合併計次，以同一任務為單位，同一次回收或同一輪審查只計一次；自述無法完成同樣只計一次，不單獨觸發轉移。累計達登錄表 `maxIncomplete`（預設三次）時，選派入口略過已達上限者並選出候選清單的下一位，協調者整理交接單後轉給下一位，不需使用者拍板，並追加 exceptions「替代方案」。選派入口回傳 `needs-user-decision` 時停止並回報，由使用者決定；回傳 `omitted` 時依 `executor-selection` skill「狀態處置」不執行該項工作。同一任務全部執行者（含已轉移走的）的未完成次數以 `scripts/Update-ExecutorIncomplete.ps1` 保存在線層產物，換 Session 或轉移後不從 0 起算；計次、取值、重設與交接單依 `executor-selection` skill「執行者轉移與交接單」，計次前讀取。同一執行者不以相同條件反覆重派。執行者自述無法完成只當作一次未完成的回報，不採信其自述的原因。成因是否屬執行環境做不到或執行者缺少該任務所需的硬能力，由協調者依證據判定（原始輸出、錯誤訊息，必要時重現）；判定屬實時不計入未完成次數，依「派工後的殘餘工作」判定順序第 1 項修環境或改派；無法判定或查無證據時，照一般未完成計次。附拒絕訊息原文且經協調者判定類別的工具呼叫拒絕不計入，見「派工後的殘餘工作」。

**審查者的未完成**：審查派工是獨立任務，與實作任務分開計次，內部深審、內部輕審與外部審查各為一個任務（任務識別見 `workflow-orchestration` skill `references/review-procedures.md`「審查者未完成的計次與換人」）。下列情況為審查者計一次未完成。

- 執行紀錄 `result=failed` 且 `failure_reason` 為 `report-missing` 或 `review-report-invalid`，或外部入口以逾時結束（`terminated_by_entry=timeout`）：`-Reason acceptance-failed`。
- 回收退回，含報告缺節、驗收條件缺判定、引用無法定位，以及報告「審查範圍」未涵蓋派遣檔 `targets` 的某個目標：`-Reason collect-returned`。

下列情況不計入審查者。服務端拒絕（`result=rejected`）依「離線改派」處置。`failure_reason` 為 `source-changed`、`dispatch-changed` 或 `unauthorized`，或回收的 `source_changed=true`、`worktree_inventory` 缺少或 sha 不符，屬呼叫端或環境成因，依各派工 skill `references/run.md`「重跑」重跑。報告結論為 `fail`（存在 `Critical` 或 `Major`）時計入實作者，依「執行者轉移」。

計次後以 `-Action Show` 取得 `-Incomplete` 的值重新呼叫選派入口，各層的換人如下。

- 深審：候選只有 `opus`，上限為登錄表 `maxIncomplete`。未達上限時沿用同一份派遣檔重跑；達上限（`needs-user-decision`）或離線（`stopped`）時停止並交使用者決定，不改由 `sonnet` 承接。
- 輕審：`sonnet` 在 `review` 的上限為 1，未完成 1 次即由選派入口改選 `opus`，同一任務之後的輕審一律為 `opus`。`opus` 也達上限時為 `needs-user-decision`，停止並回報。
- 外部審查：依 `candidates` 順序換人；全部離線、被健康記錄略過或達上限時為 `omitted`，依 `rules/claude/40-workflow.md`「外部審查條件」略過。

循環結束（共同收斂契約判定順序 1 結束循環，或停止）時，對該循環的審查任務執行 `-Action Reset`。

使用者未明說由哪一端執行時，依上列判定順序處理。

所有派工的回收覆核均適用以下權限宣告：主 Agent 可自行上網查證外部事實，不受執行端平台限制；不得只讀派遣報告或接受執行端自述，也不以未執行的部分補寫結論。查證證據欄位、保存落點與查證失敗處理依 `dispatch-common` skill 的回收契約。

「不得只讀派遣報告」的覆核對象是每條驗收條件與其證據是否相符，以命令驗證的條件，依 `dispatch-common` skill `references/collect.md`「回收三態判定」的複核政策逐條核對命令原文與原始輸出。主 Agent 只在下列情形實讀來源或重跑命令：輸出與結論不一致、輸出缺漏、回報只寫已完成，或該條涉及需求摘要的已確定實作約束與設計歧義。符合上列條件以外的來源，不因覆核而整份重讀。需實讀的來源量大時可派覆核取證助手，判定仍由主 Agent 做出（見 `dispatch-common` skill `references/collect.md`「覆核取證助手」）。

**派工後的殘餘工作**：派出的工作由執行端完成，執行端泛指 Claude subagent 與外部執行者的執行端。回收覆核時重跑命令不算補做。殘餘工作是執行端回報工具呼叫被拒絕的動作時，不依下列順序判定，依 `instructions.md` §1.2「拒絕不繞過」處理。回報未附拒絕訊息原文時，先退回執行端補附，不進入下列順序；補附後仍未附時，依「執行者轉移」計一次未完成，停止與該動作相依的工作，交使用者決定。協調者依原文判定拒絕屬 §1.2 的防護或環境限制。防護能以修正派遣消除時，修正後重派；不能時停止與該動作相依的工作，交使用者核准。環境限制修正派遣後重派，或依下列第 1 項修環境或改派，改派須符合 §1.2「環境限制」的兩項條件，不成立時依防護處置；不依第 2 項由 Claude 收尾。附拒絕訊息原文且經協調者判定類別的拒絕，不計入「執行者轉移」的未完成次數。其餘殘餘工作依下列順序判定，命中即停止。

1. 成因屬執行環境做不到時，修環境或改派依登錄表選出的其他執行者，同一成因不以相同條件重派。成因由協調者依證據判定（原始輸出、錯誤訊息，必要時重現），不採信執行端自述的原因；無法判定或查無證據時不適用本項。
2. 殘餘工作符合小型修改例外四項（稱為小型門檻）時由 Claude 收尾（範圍已列明且不需建置測試者為 `-Type edit -E true -T false` 選派的 Claude subagent，其餘為主 Agent），協調者在回收覆核後追加 exceptions「派工後補做」。
3. 其餘退回執行端。

「主 Agent 的派工權限」的「不直接修改程式碼」不涵蓋小型修改例外自理與本節收尾。紀錄欄位與環境成因的處置見 `dispatch-common` skill `references/collect.md`「派工後的殘餘工作」。

### 派工的額度查詢與範圍

額度查詢只供顯示與紀錄，不作派工的放行條件，也不參與執行者選擇。主 Agent 不因額度向使用者詢問是否派工或實測。額度由主 Agent 以 `Get-CodexQuota.ps1` 於派工前、結案時與按需手動查詢，查詢失敗、快照過期或視窗重設時記為 unknown，派工照常進行，不推算餘額。低額度或 unknown 都不縮小範圍、不停止執行中的派工。

派工範圍由派遣契約明確宣告，額度不改寫範圍。派遣檔以 `targets` 的目標物件為範圍，執行端不得自行拆分、增加或改變單位。

服務端明確拒絕時依「離線改派」；換 model、換帳號與整筆重跑由各入口依其派工 skill 的 `references/run.md` 處理；入口以結束碼 1 回報的執行記為失敗，依同檔「重跑」整筆重跑。不論由入口換帳號重跑或由協調者重跑，都不以未執行的單位補寫結論。所有派工保存 usage，作為成本紀錄。

**離線改派**：執行者只分在線與離線，判定離線的唯一來源是服務端拒絕（usage-limit、401、model not supported，以及尚無 item 進度即遭服務端拒絕的其他錯誤），額度數值不參與。入口把 usage-limit 與 model not supported 的拒絕（Codex 入口的 model not supported 限尚無 item 進度時）記入健康記錄，記錄有效期間選派入口自動略過不可用的執行者，到期後自動恢復；記錄的範圍與到期時間見 `executor-selection` skill「離線與帳號判定」與各派工 skill 的 `references/run.md`。目的是訂閱狀態改變時不需修改設定，也不在每次額度用完時先派給外部執行者被拒才改派。Codex 帳號由入口腳本依 `machine.json` `codex_accounts` 登記清單動態選擇與更換，主 Agent 不指定 `-CodexHome`。

拒絕依下列步驟處置。

1. 入口回報全數不可用（`Invoke-CodexRun.ps1` 的 `CodexAccountsAllUnavailable` 或 `CodexAccountsExhausted`，`Invoke-AgyRun.ps1` 的結束碼 4）時，直接採用結果 JSON 的 `fallback.selection`，不必重新呼叫選派入口；`fallback` 為 `null` 時，把不可用的執行者以 `-Offline` 傳入重新呼叫。選派入口已因健康記錄略過該執行者時，依其選出的執行者處置，不另行派給它確認。下一次新的派工不帶 `-Offline`。
2. 依選派入口選出的下一位處置，各類型的承接者與各狀態的處置見 `executor-selection` skill「離線與帳號判定」與「狀態處置」，處置前讀取。外部審查沒有可用的外部審查者時為 `omitted`，略過外部審查，不改由 Claude 補審。
3. 依選派結果改由其他執行者承接，是登錄表比對的正常結果，不追加 exceptions；在報告或回報中註明實際執行者與原應承接者。主 Agent 不自行頂替，硬能力（影像產生）沒有替代者時停止並回報使用者。登入測試不論由外部執行者或 Claude 承接，都只在 `executor-selection` skill「登入測試邊界」內進行，超出邊界時停止並回報使用者。

### 事實查核

版本、API 行為、外部規格等須上網查證的事實，以 `type=factcheck` 呼叫選派入口，由選出的執行者查證（順序見 `candidates`）；沒有可用的外部執行者時改由選派入口選出的 Claude subagent 承接。事實查核不需使用者授權。
