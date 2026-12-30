---
name: workflow-orchestration
description: 'Use when 執行或回收 Clarify => Design => Implement => Review => Accept Workflow（含 workflow-depth 為 light 的線）、判定其共同收斂循環、發動審查（含 Workflow 以外的審查）、在推送或發佈合併前判定外部審查、執行結案前文件同步（含 bug 線），或規劃 Workflow 驗證與交付時。'
audience: agent
dispatch: inline
policy.allow_implicit_invocation: true
---

# Workflow 推進與收斂

本 Skill 提供 `Clarify => Design => Implement => Review => Accept` Workflow 的需求確認後分派、Design 與 Demo 驗收、逐站推進步驟、審查的發動、Claude 實作路徑、結案前文件同步、`light` 路徑、互動驗證、共同收斂契約的術語定義與驗證分層。有效深度為 `light` 的線依「light 路徑」執行，深度的解析優先序與升級判定見 `references/workflow-depth.md`，兩種深度的共同規定見 `rules/claude/40-workflow.md`「Workflow 深度」。角色權責、授權類停頓與升級停止由 `rules/claude/40-workflow.md`「Workflow 自動推進鏈與共同收斂契約」規定，收斂判定順序見 `references/convergence.md`；交接檢查點的寫入時點依 `rules/claude/20-coordination.md`「Workflow 交接檢查點」，寫入與接手步驟、閘門及欄位見本 Skill「交接檢查點欄位」。執行者由執行者登錄表選出，見 `executor-selection` skill。

## 需求確認後的分派

使用者確認需求摘要後，`Analyst` 依下列順序推進。

1. 尚未登記線時，依 `session-artifacts` skill「線登記與 LineContext」登記 `lineSlug` 並建立同線 `line.json`。既有 `requirement-summary.md` 依同 skill「覆寫前備份」備份後，寫入新的來源 `<work-root>/.local/ai-sessions/handoff/<lineSlug>/requirement-summary.md`，再執行 `check-markdown`。
2. UI 線別為「版面規劃」或「先做 Demo」時，先依 `uiux-baseline` skill「協調者基準準備」完成基準與確認交接；「先做 Demo」先準備基準再交 `Prototyper`。
3. 「無畫面」與「版面規劃」：
   - 有效深度為 `light` 時（「版面規劃」依升級判定一律為 `full`，因此只會是「無畫面」），不派生 `Architect`、不做影響範圍盤點，改依「light 路徑」推進。
   - 有效深度為 `full` 時，需求涉及既有程式碼，且需求摘要未以絕對路徑列舉影響範圍時，先依 `executor-selection` skill 以 `-Type survey` 派生取證者取得影響範圍盤點報告，收下後才派生 `Architect`。需求改變使用者可見的行為、命令、檔名或術語，而需求摘要未列舉使用者文件時，即使影響範圍已列舉，也派生取證者補做使用者文件盤點；盤點報告含「使用者文件引用」節，以本次改動的術語、檔名、命令與被取代的舊名稱為搜尋詞，列出使用者文件中的命中位置。
   - 以 `-Type design` 呼叫選派入口並以輸出的 `dispatchLine` 為本輪判定行，再以 Agent 工具派生 `Architect`（`subagent_type` 為 `Architect`，`model` 取自輸出的 `executor.model`），prompt 帶入 `LineContext`、需求摘要的絕對路徑，以及盤點報告的絕對路徑（若有；未提供時 `Architect` 以需求摘要已列舉的檔案清單為盤點對象）。需求不涉及既有程式碼（全新檔案）時，盤點報告與檔案清單皆可缺。「版面規劃」傳入的需求摘要須含區塊清單與初步層級判斷。等待 `Architect` 產出 `<work-root>/.local/ai-sessions/handoff/<lineSlug>/design.md` 後進入「Design 與 Demo 驗收」。
4. 「先做 Demo」：先以 `-Type design -Tags uiux` 呼叫選派入口。選出 Claude 執行者時以 Agent 工具派生 `Prototyper`（`subagent_type` 為 `Prototyper`，`model` 取自輸出的 `executor.model`）；選出外部執行者時依其派工 skill 發動（對照見 `executor-selection` skill「承接者用語與入口對照」），`role_file` 填 `Prototyper` 規則檔，`dispatch_slug` 取 Demo 名稱（Demo 寫入 `ui-demo/<dispatch_slug>/`）。兩者都傳入需求摘要、畫面清單、版本、支援裝置、用途，以及 app-name、baseline-path、sample-path、confirmed-choices，版本與支援裝置取自需求摘要 `## Demo 版本` 節，Demo 產出後進入「Design 與 Demo 驗收」。
   - 外部執行者的派遣檔不新增 JSON 鍵，在 `## 任務` 開頭寫入下列六行，其後設 `### 需求摘要` 子節，貼入同線 `requirement-summary.md` 全文並把標題層級下移兩級。外部執行者讀不到其他專案的 `handoff/`，需求摘要因此以全文傳遞。

     ```markdown
     - 版本：<客戶版、開發版、精簡版的子集，以「、」分隔>
     - 支援裝置：<名稱 寬度，以「、」分隔>
     - 用途：<內部候選版、客戶展示版或實作基準版>
     - 畫面清單：<畫面名稱（子頁 A、子頁 B），以「、」分隔；沒有子頁時只寫畫面名稱>
     - 基準：app-name=<值>；baseline-path=<絕對路徑>；sample-path=<絕對路徑>；confirmed-choices=<逐筆或「無」>
     - 需求摘要：見本節 `### 需求摘要` 子節
     ```

   - 客戶版與開發版寫入同一目錄 `ui-demo/<demo-name>/`。精簡版與外框版本同時請求時，精簡版另寫一份派遣檔，`dispatch_slug` 為 `<demo-name>-lite`。已產出的目錄之後要追加版本時，以 `<demo-name>-r<n>`（n 自 2 起）重新產出全部請求版本，不覆寫既有目錄。
   - 外部執行者單次最多寫入 20 檔。外框版本的固定檔為 7 檔（只有客戶版或只有開發版）或 8 檔（兩入口），畫面檔上限分別為 13 與 12；派工前計算，超過時把畫面清單拆成多個 Demo 名稱，各自含全部請求的外框版本。
   - 驗收通過並將訪談結果回填需求摘要後，再依第 3 點派生 `Architect`。

## Design 與 Demo 驗收

`Architect` 或 `Prototyper` 回傳後，`Analyst` 自己驗收產出，確認涵蓋需求摘要後再交給使用者。驗收者是 `Analyst` 本身，因為需求摘要的完整表述由 `Analyst` 產生，執行端只拿得到轉述後的版本。

1. 以 Read 工具實讀 `<work-root>/.local/ai-sessions/handoff/<lineSlug>/design.md`，或 Demo 目錄 `<work-root>/.local/ai-sessions/ui-demo/<demo-name>/`，不依賴 sub-agent 回傳內容自述。
2. 逐項核對檢查清單。Design 依下方「Design 驗收檢查清單」，Demo 依 `uiux` skill「Demo 驗收」。
   - Demo 需要在瀏覽器操作才能判定的項目，以本機 http 服務提供 Demo 目錄後取證，執行者依 `rules/claude/30-dispatch.md`「畫面驗證」判定，服務的啟動與關閉依 `browser-smoke` skill「驗證流程」第 2 步，不以 `file://` 取證。雙擊 `file://` 開啟的情境列為人工確認項目，寫入驗收結果交給使用者操作，不寫成已驗證。
3. 有任一項不合格時先判定缺漏類型。缺漏清單全部是可機械對照的項目，且已指明修改位置與目標內容（例如同步計數、刪除段落、改寫編號或補上明文句）時，依 `rules/claude/30-dispatch.md` 實作分流，以 `-Type edit -E true -T false` 選派的執行者修改（`design.md` 與 Demo 位於 `.local\`，隔離判定視為無他人項目），完成後自動續行同一驗收循環。只剩 `Minor` 的批次修正不計輪，修正後只核對被修正的項目。缺漏涉及重新設計或需求重新解讀時，再次派生 `Architect` 或 `Prototyper`，將具體缺漏清單作為輸入傳入，計為新一輪。
4. 每輪以完整檢查清單產生結果，保留檢查項目 key、`area-key`（Design 為 `Design/<檢查項目區段>`，Demo 為 `Demo/<檢查項目區段>`）、`problem-key`（檢查清單的完整項目名稱）、嚴重度與證據，依 `references/convergence.md`「收斂判定順序」續行或停止。兩個循環各自保存 `round` 與問題集合。
5. 沒有未閉合的 `Critical` 或 `Major` 且剩餘 `Minor` 已完成批次修正與核對，或使用者明確表示「目前版本可接受」時結束循環。

嚴重度依檢查項目影響映射。

| 循環 | `Critical` 或等級相當 | `Major` 或等級相當 | `Minor` 或等級相當 |
| --- | --- | --- | --- |
| Design | 需求項目、已確定實作約束或必要垂直路徑遺失 | 設計路徑矛盾、必要章節或正負向驗證缺漏、互動驗證子節缺漏、盲點或待確認項缺依據標註 | 路徑、計數、標籤或格式可機械修正，且不改變行為 |
| Demo | 需求涵蓋的畫面或主要互動遺失、真實寫入或外部副作用 | 主要互動、版面層級或基準對應錯誤、誤刪產品提示、畫面含設計註記、主要替身無樣本依據、清單缺失或未揭露、客戶版外框含開發版專屬項目、開發版外框缺必列項目或顯示樣本路徑與固定資料、外框入口未載入 `annotate.js` 或缺「標註」切換或任一分頁、說明文字檔缺漏或無法編輯、兩版畫面不同源、寬度切換與支援裝置不符、能力超範圍、畫面解說或還原錯誤、多個功能收成一筆、子頁未列入清單、子頁共用說明或畫面解說、編號對不到元素、流程與來源相反、錯用 app 或未確認正式流程、待確認業務問題、陳述業務規則的畫面解說或版面理由缺依據標註，或對外資料寫出檔案路徑與行號 | 單一可定位路徑或來源標籤筆誤、已揭露但一欄格式缺漏、畫面解說混入模擬限制或待確認項句式不合、說明表欄位或文案標點缺漏、依據已附但單一欄位格式缺漏，且不改變畫面行為 |

### Design 驗收檢查清單

| 檢查項目 | 判定依據 |
| --- | --- |
| 需求覆蓋 | 需求摘要的每一項需求（程式面、功能面）在 §9 是否都有對應 T-code；若被劃入 §8 刻意排除，必須與對話中的排除共識一致 |
| [REWRITE] 配套 | 每個標 `[REWRITE]` 的 Phase 必須附「移除項目清單」子節，明列哪些既有元素在該 Phase 完成後不應存在 |
| §6 驗證正負向成對 | 每個 Phase 在 §6 的驗證步驟，正向（新功能存在）與負向（舊結構消失）必須同時具備；[REWRITE] Phase 更不得省略負向 |
| §1 需求摘要一致性 | §1 的敘述是否與需求摘要等義，未出現 Architect 擅自加入的新目標 |
| 實作約束承接 | 需求摘要「已確定的實作約束」逐條在 `design.md` 中有對應落點（寫入 §9 的 T-code 描述、§5 影響範圍或技術選型章節）；未承接者必須在 §8 明確列為排除，不接受靜默省略 |
| §6 驗證步驟可判定性 | 每個 Phase 的 §6 驗證步驟是否具體到第三方可據以判斷通過與否（如「呼叫 X 回傳 200 且資料表 Y 有對應紀錄」）；出現「確認功能正常」「檢查畫面無誤」等無法判定的描述即不合格。設計歧義因此能在 Developer 的淺層探針階段就被撞出 |
| 使用者文件盤點 | `design.md` §5 含「使用者文件」子節，列出受影響的使用者文件與段落並對應 T-code，或寫明無影響的理由 |
| 互動驗證標記 | Phase 變更影響 Web UI 互動（`browser-smoke`「啟動條件」第 2 項）或桌面程式的視窗與互動（`desktop-smoke`「啟動條件」第 2 項）時，§6 含欄位齊全的互動驗證子節（格式見「互動驗證」）；不影響時 §6 以一句話寫明不標理由。畫面探針每個 Phase 超過 5 次畫面操作時不合格，超過的步驟移入子節。子節缺漏與探針超過上限為 Major，單一欄位的格式缺漏為 Minor |
| 依據標註 | §7 每條盲點與 §2 以外各處提出的待確認項附依據、性質，提問另附提問原因，格式依 `requirement-context` skill「依據標註」。缺依據或缺性質為 Major；單一欄位格式缺漏為 Minor |

### 循環結束後

驗收結束後（通過或達上限），對 `design.md` §7「已知盲點與未涵蓋情境」或 `Prototyper` 回報的待確認項逐條套用 `rules/claude/20-coordination.md`「升級兩道篩」，純技術可解者自行吸收或退回執行層，僅將命中升級判準的真問題升級給使用者，並依「遇真問題只停相依部分」只停相依的工作。

Design 驗收向使用者呈現下列內容，`design.md` 是給 Developer 的 AI-optimized 交接檔，不貼全文。

1. 設計文件路徑與一句話摘要，並註明已代為驗收、使用者不需讀全文。
2. 驗收檢查結果：通過項目、未解決項目（若有）、循環輪數。
3. 升級過濾結果：需使用者拍板的真問題（若有），以及已自行吸收的項目數。
4. `Architect` 標注為「建議建立 ADR」的選型項目（若有），連同每項的被捨棄選項、維護者可能做出的違反修改與當時的來源，以及建檔須經使用者同意的說明，讓使用者看了就能直接回覆要不要建。
5. 下一步：Design 驗收通過後，主 Agent 依 `executor-selection` skill `references/dispatch-outcomes.md`「Workflow Phase 的實作分流」派生 `Developer`；未通過時不派生。

Demo 驗收向使用者呈現 Demo 目錄路徑、各版本入口檔路徑與開啟方式、版面決策說明表、驗收結果與循環輪數，以及需使用者拍板的項目。Demo 確認後，將訪談結果回填需求摘要，再依「需求確認後的分派」第 3 點派生 `Architect`。

## 自動推進鏈

Design 驗收通過後，主 Agent 依序執行下列自動推進鏈。交接檢查點依 `rules/claude/20-coordination.md`「Workflow 交接檢查點」的時點，以本 Skill「交接檢查點欄位」的步驟與欄位建檔，寫完後原 Session 直接繼續。

1. 分支前置。啟動 Workflow 屬 `git-workflow` 註記的阻擋範圍，先依 `git-workflow` skill「git-workflow 註記與模式載入」確認註記有效。再依該 skill「線分支與獨立 worktree」的適用判定決定直接在整合分支或開線分支；`release-flow` 已有版本標籤且目前位於主分支（`git-workflow` skill「主分支判定」的結果）時停止並詢問版號，尚無版本標籤時主分支即整合分支（見 `references/release-flow.md`「初次發佈前」）。Session 已位於登記本線的外部工作樹時，該工作樹的分支即線分支（該 skill「線分支的判定」），不另開線分支。開線分支時執行該節的建立程序並切換 work-root，之後的 `design-accepted` 交接檢查點、派工與回收都使用新 work-root。
2. 依 `executor-selection` skill `references/dispatch-outcomes.md`「Workflow Phase 的實作分流」逐 Phase 呼叫選派入口，將結果記入 `design-accepted` 交接檢查點「下一站」欄（格式 `Developer 派工：全部 Phase=<執行者>`，見 `references/implement-routing.md`「Workflow Phase 的判定記錄」），再依本 Skill「Claude 實作路徑」（`references/claude-implement.md`）派生 Developer。
3. 派生 Developer 並回收結果。單一 Claude 執行者依宣告順序完成全部 Phase，直接修改來源工作樹，執行者不建立 commit。回收依 `references/claude-implement.md`「主 Agent 核對」。回收「收下」後，主 Agent 立即依同檔「回收後的 commit」建立 commit，不等審查與需求意圖驗收。
4. 完成 Developer 回收後寫入 `developer-collected` 交接檢查點，並更新「下一站」欄的執行者（見 `references/implement-routing.md`「Workflow Phase 的判定記錄」）。回收後仍有殘餘工作時，依 `executor-selection` skill `references/dispatch-outcomes.md`「派工後的殘餘工作」判定處置，紀錄欄位見 `dispatch-common` skill `references/collect.md`「派工後的殘餘工作」。
5. 互動驗證。`design.md` §6 含互動驗證子節，或結案報告的「待選派的畫面驗證」列有項目時，依「互動驗證」節執行，結果寫入 `report/<lineSlug>/interaction-verify.md`；兩者都沒有時記錄「無互動驗證 Phase」後直接進入下一步。需要登入且選出 Claude 執行者時，登入路徑依該節。
6. 文件同步。`design.md` §5「使用者文件」子節列有受影響文件時，依 `references/doc-sync.md` 執行一致性檢查、事實修正、最終編輯與事實核對，結果寫入 `report/<lineSlug>/doc-sync-report.md`；子節為「無」時記錄理由後直接進入下一步。
7. 命中 Reviewer 必發清單時，依 `rules/claude/40-workflow.md`「審查者判定」決定層級與審查者並直接派出，不詢問使用者。發動方式依本 Skill「審查的發動」，各執行者的審查者共用同一份派遣檔。未命中時記錄一句不發理由，直接進入 Analyst 需求意圖驗收。
8. 審查者以純技術原因退回時（存在未閉合的 `Critical` 或 `Major`），依 `references/claude-implement.md`「審查與修正」由同一執行者重新派生修正；執行者需要更換時依 `references/implement-routing.md`「未完成與轉移」處理。修正完成後回到 Developer 回收與審查判定，修正回收並覆核後立即依 `references/claude-implement.md`「回收後的 commit」建立一般 commit；修正改變了行為、術語或檔名時，對受影響段落重跑第 6 步；修正改到互動驗證 Phase 的畫面時重跑第 5 步。審查結果只剩 `Minor` 時不退回，依共同收斂契約順序 1 批次修正或記為候選後進入第 9 步。
9. 審查者收下時進入 Analyst 需求意圖驗收。Analyst 讀取 `implement-closure-report.md`、`interaction-verify.md`（若有）、`doc-sync-report.md`（若有）與審查者的報告（同線 `<report_name>`，檔名見 `dispatch-common` skill `references/run.md`「依 task_type 的差異」）。需求意圖驗收完成後輸出 Workflow 結案報告並依 `rules/claude/20-coordination.md`「結案報告」的結案標記檔存為 `closure-report.md`，報告列出文件同步結果（受影響文件與 `doc-sync-report.md` 路徑，無影響時列理由）。
10. 結案報告完成後，確認本線成果都已成為 commit，完成報告同步。之後依 `git-workflow` 註記模式進入整理與落地。線分支落地前依 `git-workflow` skill「落地程序」第 1 步整理為主題粒度（初次發佈前例外成立時略過），整理與符合 `rules/claude/20-coordination.md`「授權分類」落地條件的落地不需授權；`trunk` 於 push 前完成審查與整理，`release-flow` 於合併前流程整理。推送（`release-flow` 為發佈合併）之前，依 `rules/claude/40-workflow.md`「外部審查條件」逐主題判定並加開外部審查，再完成「外部審查再評估」，判定單位、發動、回收與再評估見 `references/external-review.md`。push 與發佈依 `rules/claude/20-coordination.md`「授權分類」的 push 條與發佈條。Accept 之後對尚未推送 commit 的修正建立一般 commit，於推送前由依主題重整併回所屬主題（初次發佈前例外成立時不併回）。

第 1、2 步是 Design 階段的收尾，第 3 至 6 步屬 Implement，第 7、8 步屬 Review，第 9、10 步屬 Accept。回收後的 commit 在第 3 步收下後建立。Accept 階段涵蓋 Analyst 需求意圖驗收、Workflow 結案報告，以及依註記模式的整理與落地。

## 交接檢查點欄位

寫入時點依 `rules/claude/20-coordination.md`「Workflow 交接檢查點」。寫入與接手依下列步驟，其中第 1 步的補充約束確認與第 4 步的讀取失敗停止為必須通過的閘門。

1. 確認同線 `requirement-summary.md` 已含全部使用者拍板的需求與實作約束，並保留具體措辭。摘要確認後才在對話中出現的補充約束，須向使用者逐條呈現並取得明確確認，或收到協調 Session 附使用者原話的指示，才依 Analyst 的覆寫前備份流程追加落檔；未取得確認者列入未決事項。
2. 寫入同線 `report/<lineSlug>/handoff-checkpoint.md`（覆寫同名舊檔），全部路徑使用絕對路徑，必要欄位依本節下方的欄位清單。
3. 確認沒有待當前 Session 裁決的設計歧義或升級問題；有則先裁決或升級。
4. 由子代理或子 Session 接手某一站，或由新 Session 接手協調時，接手者實讀 `handoff-checkpoint.md` 與其列出的全部檔案，並依角色規則重新載入 Persona 與 skill；任一列出的檔案讀取失敗時停止並回報，不依記憶重建。

`handoff-checkpoint.md` 的必要欄位如下，全部路徑使用絕對路徑。

- `lineSlug`、`work-root`。
- 檢查點類型：`design-accepted` 或 `developer-collected`。
- `requirement-summary.md` 路徑；`design.md` 路徑與 Design 驗收結果。
- 已回收的派遣報告與結案報告路徑，及各自的回收三態。
- 下一站：尚未執行的 Developer 派工、互動驗證、文件同步、Reviewer 或需求意圖驗收。Developer 派工記錄執行者，格式見 `references/implement-routing.md`「Workflow Phase 的判定記錄」。
- 未決事項清單。
- 尚無證據的待解問題：每筆含問題描述與已取得證據的來源位置，無時填「無」。

## 審查的發動

本節適用於所有審查的發動，含 Workflow 以外的單一工作與規則檔改寫。審查者由選派入口以 `type=review` 選出，層級與呼叫方式依 `rules/claude/40-workflow.md`「審查者判定」與 `references/review-procedures.md`「審查者判定的補充」，外部審查依 `rules/claude/40-workflow.md`「外部審查條件」與 `references/external-review.md` 加開。各執行者的審查者使用同一份派遣檔、同一份角色規則檔與同一套回收步驟，報告是同線 `<report_name>`，報告 `## 總覽` 第一行寫明審查者。

1. 撰寫派遣檔 `handoff/<lineSlug>/run-order-<dispatchSlug>.md`，欄位與章節依 `dispatch-common` skill `references/run.md`「派遣檔」，循環標示見 `references/review-procedures.md`「循環標示與第 2 輪以上的 Reviewer 派遣單」。
2. 依選出的執行者發動。
   - `entry` 為 `scripts/Invoke-AgyRun.ps1` 的執行者：依 `agy-dispatch` skill `references/run.md` 以該入口發動，派遣檔的 `profile` 填 `executor.id`。結果的結束碼為 4 時依 `fallback.selection` 改派另一位外部審查者，沿用同一份派遣檔並把 `profile` 改為新執行者對應的值，不等待被拒絕的執行者恢復；`fallback.selection` 為 `omitted` 時略過外部審查，依「外部審查條件」註明。
   - `entry` 為 `scripts/Invoke-CodexRun.ps1` 的執行者：依 `codex-dispatch` skill `references/run.md` 以該入口發動。結果的結束碼為 4 時處置同上一項。
   - Claude 執行者：依 `references/review-procedures.md`「Claude 審查者的發動」以 Agent 工具派生冷啟動 subagent。
3. 回收依 `dispatch-common` skill `references/run.md`「回收」，各執行者相同；經 `scripts/Invoke-AgyRun.ps1` 發動者的結果欄位對應見 `agy-dispatch` skill `references/run.md`「回收」。審查輪次與範圍依 `reviewer.md`「審查輪次與範圍」。審查者未完成時依 `references/review-procedures.md`「審查者未完成的計次與換人」。
4. 同一審查角色在同線同時只發一位審查者，由主 Agent 自律。不同角色的並行依 `rules/claude/40-workflow.md`「外部審查條件」之後的唯讀並行規定。

## Claude 實作路徑

Workflow 的 Phase 由 Claude subagent 承接時的契約見 `references/claude-implement.md`，內含「派生契約」「驗證失敗處置」「主 Agent 核對」「收斂計數」「審查與修正」「回收後的 commit」。派生 Developer 與回收其結果前讀取。

## 文件同步

受影響的使用者文件清單非空時，結案前依 `references/doc-sync.md` 執行一致性檢查、事實修正、最終編輯與事實核對，清單為空時記錄理由。各路徑的站點如下。

- `full`：「自動推進鏈」的文件同步步驟，清單取自 `design.md` §5「使用者文件」子節。
- `light`：「light 路徑」的文件同步步驟，清單取自實作驗收契約的「文件同步」列。
- bug 線：`Maintainer` 驗收通過之後，清單取自 fix-plan 的「文件影響」欄。

單一工作與 bug 線的文件同步不屬 Workflow，執行前同樣先載入本 Skill。

## light 路徑

有效深度為 `light` 的線，在使用者確認需求摘要後依下列步驟推進。有效深度與升級判定見 `references/workflow-depth.md`，Reviewer 放寬的權責條款由 `rules/claude/40-workflow.md`「Reviewer 派遣發動判準」規定。

1. 讀取同線 `requirement-summary.md` 的 `## Workflow 深度` 節取得有效深度，不重新解析。該節不存在時視為 `full`，改依「自動推進鏈」。
2. 確認不派生 `Architect`、不做影響範圍盤點、不寫入 `design-accepted` 與 `developer-collected` 交接檢查點，也不派出 `Developer`。
3. 依 `rules/claude/30-dispatch.md` 派工判準判定實作工作的執行者，照常輸出 `[派工]` 判定行。執行者為主 Agent 小型修改例外，或選派入口選出的 Claude subagent（`references/implement-routing.md`「light 線的實作工作」）。
4. 撰寫實作驗收契約。Claude subagent 的 `acceptanceCriteria` 與主 Agent 自理的驗收列列出目標檔案絕對路徑、`requirement-summary.md` 絕對路徑與相關「已確定的實作約束」所在位置；每列標註〔需求 #n〕，每個需求編號至少被一列涵蓋（或列於需求摘要的排除項目），並含至少一個建置或測試命令與至少一項負向靜態檢查。驗收契約另含一列「文件同步」，列出受影響使用者文件的絕對路徑、段落標題與寫入深度（取值見 `references/doc-sync.md`「盤點」）並標註〔需求 #n〕，無影響時寫「不需要：<理由>」。變更影響 Web UI 互動（`browser-smoke`「啟動條件」第 2 項）或桌面程式的視窗與互動（`desktop-smoke`「啟動條件」第 2 項）時，驗收契約再含一列「UI 互動」，欄位同「互動驗證」節的子節格式（入口、登入、步驟、極端條件、寫入）並標註〔需求 #n〕；網頁與桌面程式都受影響時各寫一列，不影響時不加此列。主 Agent 動手前把驗收列原文寫入同線 `report/<lineSlug>/` 下的檔案，作為回收、審查與需求意圖驗收的比對來源。
5. 回收時檢查執行端報告與 diff。變更命中 Reviewer 必發清單第 2 項、改動 `library` 公開 API，或本線 UI 線別為「版面規劃」或「先做 Demo」時，停止後續實作站點，交 `Analyst` 依 `references/workflow-depth.md` 改為 `full`，自 Design 起算。未命中時，回收並覆核後立即依 `generate-commit` skill「Commit 粒度」建立 commit（線分支上為回收檢查點 commit），不等審查與需求意圖驗收；commit 在線分支上時不需授權，直接在整合分支上進行時 commit 即落地，須符合 `rules/claude/20-coordination.md`「授權分類」的落地條件。其後各步的修正同樣於覆核後立即 commit。
6. 互動驗證。驗收契約有「UI 互動」列，或實作回報的「待選派的畫面驗證」列有項目時，依「互動驗證」節執行；沒有時記錄「無互動驗證 Phase」後進入下一步。
7. 文件同步。驗收契約的「文件同步」列有受影響文件時，依 `references/doc-sync.md` 執行；該列為「不需要」時直接進入下一步。
8. 依 `rules/claude/40-workflow.md`「Reviewer 派遣發動判準」的 `light` 調整判定是否發動審查；發動時派遣單依 `references/review-procedures.md`「light 線的 Reviewer 派遣單與回收」。
9. 交由 `Analyst` 執行需求意圖驗收，逐項比對來源為第 4 步實作驗收契約各列的驗收結果、派工回報（含 Claude subagent 回報、主 Agent 自理時的完成回覆）、`interaction-verify.md`（若有）與 `doc-sync-report.md`（若有）。缺列或缺失時依回收三態退回執行端補齊。驗收完成後輸出結案報告，並依 `rules/claude/20-coordination.md`「結案報告」的結案標記檔存為 `closure-report.md`。
10. 確認本線成果都已成為 commit。之後的整理、落地、push 與發佈同 `full` 的「自動推進鏈」第 10 步；需求摘要「已確定的實作約束」另有授權要求時依需求摘要。

## 互動驗證

Implement 回收之後，改動影響 Web UI 互動或桌面程式的視窗與互動時，主 Agent 自動派出 `browser-smoke`（網頁）或 `desktop-smoke`（桌面程式，含以 BlazorWebView 承載的頁面）取證，不等使用者觸發。`full` 在「自動推進鏈」第 5 步執行，`light` 在「light 路徑」第 6 步執行，兩者使用本節同一流程。互動驗證只驗證本次改動涉及的互動；多情境寫入回查與持久化往返仍歸交付節點的 `integration-verify`。

### 子節格式

`design.md` §6 的 Phase 變更影響 Web UI 互動（`browser-smoke`「啟動條件」第 2 項）或桌面程式的視窗與互動（`desktop-smoke`「啟動條件」第 2 項）時，該 Phase 的驗證步驟含下列子節，兩者都受影響時各寫一份。`light` 的實作驗收契約「UI 互動」列含同樣五個欄位，另標註〔需求 #n〕。

```markdown
**互動驗證**
- 入口：<網頁為相對受測服務根網址的路徑；桌面程式為「桌面：<啟動命令>；視窗標題=<標題>」>
- 登入：需要 | 不需要
- 步驟：
  1. <操作> => 預期 <可觀察的畫面、console 或 network 結果>
- 極端條件：<browser-smoke「極端條件檢查」表的列名，以「、」分隔，或「不適用：<理由>」>
- 寫入：無 | <會寫入資料的步驟編號>
```

- 桌面程式的步驟需要重新啟動程式時，該步驟寫「重新啟動」，由主 Agent 執行；需要輸入文字或填值時寫出欄位與輸入內容，由主 Agent 依 `rules/claude/30-dispatch.md`「畫面驗證」第 3 項執行。
- 欄位內容涉及機密值時，依 `instructions.md` §2 Security Baseline「機密值不寫進文件與回報」處理，帳密另依 `executor-selection` skill「登入測試邊界」。取證者或主 Agent 因取不到機密值而沒有執行的步驟，寫入未解事項清單。
- 網頁的入口須是 http 或 https 服務。各執行者的瀏覽器工具都不開啟 `file://`，`file://` 頁面在驗證時依 `browser-smoke` skill「驗證流程」第 2 步以本機 http 服務提供，照常標互動驗證，入口同樣寫相對該服務根網址的路徑（例如 `/client.html`）。
- 步驟寫到可由畫面判定通過與否，網頁另可依 console 與 network 判定。
- 極端條件的列名取自 `browser-smoke`「極端條件檢查」表的「條件」欄。桌面程式另可列「DPI 縮放」。桌面程式的條件需要取證者工具沒有的操作時（例如捲動、調整視窗大小），主 Agent 能在啟動受測程式時以程式既有的設定或測試資料建立該條件，就照常派出；不能建立時依 `rules/claude/30-dispatch.md`「畫面驗證」末段列為未驗證。

### 流程

多個 Phase 的互動驗證合併為一次派工，依 Phase 順序操作，第 1 步要求分段者除外；網頁與桌面程式分開派工，同一時間只派一位取證者。實作者回報的「待選派的畫面驗證」併入同一次派工，沒有子節時依其步驟與預期補成子節格式的欄位，寫入報告。

1. 啟動服務與來源確認。主 Agent 依 `browser-smoke`「驗證流程」第 2 步啟動或沿用受測服務，沿用前確認行程來源屬於當前 work-root，驗證結束依 `instructions.md` §1.4「背景進程清理」關閉自行啟動的服務。桌面程式由主 Agent 以背景進程啟動並記錄行程識別碼，執行檔須位於當前 work-root。已有同一程式在執行且不是本流程啟動時，不附加也不關閉它；無法另外啟動時依第 5 步處置。步驟含由主 Agent 執行的「重新啟動」或輸入文字時，以該步驟為界分段依序派出。前一段的取證者結束後，主 Agent 執行該步驟並確認畫面狀態，再派出下一段，下一段的派遣檔寫明接手時的畫面狀態與新的行程識別碼。
2. 執行環境判定與寫入確認。依 `integration-verify`「步驟二：判定執行環境」判定，每條線每個 Session 判定一次，依據與結論寫入報告。判定為本機環境才繼續；落入「主動詢問」分流（含團隊共用的 dev 或 staging、下游目標不明）時向使用者詢問，只暫停互動驗證，文件同步與審查照常推進，使用者的回覆只在該 Session 有效。子節的「寫入」欄不是「無」時，把全部寫入步驟彙整為一次確認，依 `integration-verify`「資料異動安全規範」取得使用者確認；未確認的步驟不執行，記為未驗證項目。
3. 選派與登入。網頁以 `-Type test -Tags browse`、桌面程式以 `-Type test -Tags desktop-control` 呼叫選派入口，輸出的 `dispatchLine` 為判定行。桌面程式的登入依 `executor-selection` skill「登入測試邊界」的桌面程式規定，由使用者在視窗內登入後才派出。網頁的子節「登入」為「需要」時，先依 `executor-selection` skill「登入測試邊界」核對入口網址的主機，不成立時依第 5 步處置；成立時依選派結果處理。
   - 選出外部執行者：派遣檔填 `test_context_file`，登入方式依 `browser-smoke`「登入與測試帳號」。
   - 選出 Claude 執行者：先執行 `pwsh -NoProfile -File scripts/Use-LoginState.ps1 -Action Status -WorkRoot <work-root>`。`status` 不是 `valid` 時，依 `browser-smoke`「登入與測試帳號」以 Terminal 面板發動 `wing-ai login-state` 並等使用者完成，再依 `executor-selection` skill「瀏覽器與桌面操作」的登入狀態路徑派生取證者。
4. 回收與判讀。回收核對依 `executor-selection` skill「瀏覽器與桌面操作」，回收三態依 `dispatch-common` skill `references/collect.md`。網頁的判讀依 `browser-smoke`「驗證流程」第 4、5、7 步，桌面程式依 `desktop-smoke`「層級 A」，兩者都加上子節列出的極端條件，並逐條核對子節各步驟的預期。每個 finding 判定與本次改動的關聯：相關者為缺陷，進入第 6 步；與本次改動無關的既有問題寫入未解事項清單，依 `rules/claude/20-coordination.md`「範圍外問題的處置」處理，不進修正循環。嚴重度以主要流程無法完成、寫入非預期資料為 `Critical`，與本次改動相關的 console error、主要功能的 4xx 或 5xx、步驟預期不符為 `Major`，局部的版面或回饋問題為 `Minor`。
5. `blocked` 處置。取證者回報 `blocked: login-state`、`blocked: login-boundary`、`blocked: login-desktop`、`blocked: tool-unavailable`，或受測服務或桌面程式啟動失敗、選派結果為 `stopped` 時，屬環境成因，不計未完成次數。暫停互動驗證，把項目寫入未解事項清單與報告的「未驗證項目」，文件同步與審查照常推進。取證者回報 `blocked: tool-denied` 時同樣暫停並記錄，該拒絕屬 `instructions.md` §1.2「拒絕不繞過」的防護，不計未完成次數，處置依 `executor-selection` skill `references/dispatch-outcomes.md`「派工後的殘餘工作」開頭的拒絕規定，能以修正派遣避開該工具時修正後重跑第 3 步，否則未經使用者核准不重派、不改派，也不以其他工具補足。`blocked: login-state` 時請使用者重新執行 `wing-ai login-state`，`Status` 為 `valid` 後重跑第 3 步。
6. 修正循環。缺陷由同一個 Developer 執行者依 `references/claude-implement.md`「審查與修正」的路徑修正（含小型修改例外重判），修正回收並覆核後立即 commit，再回到第 1 步重跑。計數比照 Review 修正與派遣回收循環，適用 `references/convergence.md`「收斂判定順序」的順序 1、3 至 6 與 `executor-selection` skill `references/dispatch-outcomes.md`「執行者轉移」；`area-key` 為 `Verify/Phase <n>`，`problem-key` 為 `<lineSlug>-iv-<Phase 編號>-<序號>`。同一問題另受 `integration-verify`「修正迴圈」的 3 次上限，先到者停止並回報。
7. 報告。結果寫入 `<work-root>/.local/ai-sessions/report/<lineSlug>/interaction-verify.md`，覆寫前依 `session-artifacts` skill「覆寫前備份」。欄位為輪次、執行環境判定（依據至少 3 種與結論）、每個 Phase 的入口、執行者、逐步判定、console 與 network 摘要（桌面程式寫「不適用」）、截圖路徑、finding（`problem-key`、嚴重度、與本次改動的關聯判定）與未驗證項目。截圖收下後複製到 `<work-root>/.local/ai-sessions/screenshots/<lineSlug>-iv-<Phase 編號>-<序號>.png`，審查派遣單的 `required_reads` 含本報告（見 `references/review-procedures.md`）。沒有互動驗證 Phase 時，報告只寫「無互動驗證 Phase」。
## 共同收斂契約

各循環共用的收斂術語機械定義表、「收斂判定順序」「Minor 的批次修正與候選」與「過度設計評估」見 `references/convergence.md`，判定循環收斂、處理 `Minor`、標示循環或收斂判定順序 3 的邊界情境訊號成立時讀取。

### 循環識別與重新起算

Review 與實作修正循環另起新循環的規則（變動類型、6 步程序、世代將達 `c3` 時的「世代上限的整體檢視」）見 `references/convergence.md`。

## 驗證分層

Workflow 的驗證職責按深度分五層，各層不重複執行他層的驗證：

| 層 | 執行者 | 深度 | 時機 |
| --- | --- | --- | --- |
| 淺層探針 | Claude 實作者（Developer） | 對改動的端點或畫面單發確認路徑通，畫面操作依下方「實作者的畫面操作上限」 | 每階段完成後，依 `design.md` §6 |
| 建置與測試 gate | Claude 實作者（Developer） | 建置與既有測試各執行一次 | 結案時一次 |
| 互動驗證 | `browser-smoke` 或 `desktop-smoke` 取證由選派入口以 `type=test` 選出（順序見 `candidates`，沒有可用的外部執行者時為 Claude 執行者），判讀在 Claude 端 | 子節列出的步驟與指定的極端條件 | `full` 為 Developer 回收後，`light` 為實作回收後，由自動推進鏈依「互動驗證」自動派出 |
| 缺陷審查 | 選派入口依「審查者判定」的層級選出的 Claude 審查者（深審與輕審的執行者見 `rules/claude/40-workflow.md`「審查者判定」），命中外部審查條件時另加外部審查者 | diff-scoped 靜態審查，不執行測試 | 主 Agent 依 Reviewer 派遣判準與審查者判定以派遣單發動 |
| 完整煙霧 | `integration-verify` skill，瀏覽器與桌面的臨場取證由選派入口以 `type=test` 選出的外部執行者以 MCP 工具執行（順序見 `candidates`），沒有可用的外部執行者時由 Claude 執行者以 Claude 端登記的 MCP 承接，建置、啟動與 API 取證由 Claude 端執行，判讀在 Claude 端 | 多情境、寫入回查、持久化往返 | 交付節點 |

**實作者的畫面操作上限**：適用被派出的實作者，含 Developer 與承接單一工作的 subagent。

- 每個 Phase（單一工作為整件工作）至多 5 次畫面操作，修正後重跑合計計次。計次方式依 `rules/claude/30-dispatch.md`「畫面驗證」第 2 項，使用的工具不影響計次。
- 預估會超過時，先在上限內完成確認路徑可通的步驟。達到上限後不再操作畫面，把沒有執行的步驟與預期結果列入回報的「待選派的畫面驗證」，不寫成已驗證。這不屬驗證失敗，不列入「未解決項目」，也不計未完成，其餘 Phase 照常進行。
- 協調者回收時，把這些項目併入「互動驗證」派出；沒有互動驗證站的單一工作依 `rules/claude/30-dispatch.md`「畫面驗證」選派。
- 派生 prompt 與 `design.md` 不放寬這個上限。目的是防止多步驟的畫面驗證由實作者自己做完，而略過選派。

掛載點與不屬於五層的工作如下。本節是判定來源，由 `rules/claude/40-workflow.md`「驗證分層與 integration-verify 掛載點」指定。

- 互動驗證掛載點：實作回收後，由自動推進鏈依條件自動派出 `browser-smoke` 或 `desktop-smoke`，不等使用者觸發，條件與程序見「互動驗證」。
- `integration-verify` 掛載點：於交付節點（feature 整體完成、交付前）執行一次，由使用者手動觸發，不納入 Developer 結案自動流程。各項取證的執行者與受測程式的啟動與關閉見本節，判讀與修正迴圈決策留在 Claude 端。
- Reviewer 不執行測試與動態驗證；Maintainer 自己改檔時執行計畫的正負向驗證，此外不承擔常規驗證，依契約承接單一工作的實作者只執行計畫指定的驗證步驟。

**需求意圖驗收不屬於上述五層。** 五層驗證比對程式碼是否正確、是否符合 `design.md`；需求意圖驗收比對交付結果是否仍是當初談定的那件事，兩者互不取代。此職責歸 `Analyst`，因為需求摘要與對話中達成的實作約束由 `Analyst` 產生並保管，其他 Agent 只拿得到轉述後的版本。執行方式見 `~/.ai-agents/agents/claude/analyst.md`。

**結案前文件同步也不屬於上述五層。** 它比對使用者文件是否與改動後的行為一致、是否以讀者角度定稿，不取代 Reviewer 審查。受影響文件清單非空時，主 Agent 依 `references/doc-sync.md` 執行，`Analyst` 於需求意圖驗收核對其完成。

完整煙霧的分工如下。

- 瀏覽器與桌面臨場取證由選派入口以 `type=test` 選出的外部執行者以 MCP 工具操作（順序見 `candidates`），沒有可用的外部執行者時由選派入口選出的 Claude 執行者以 Claude 端登記的 MCP 工具承接。
- 建置、可重跑測試專案與 API 取證依派工判準選派，由選派入口選出的 Claude 執行者在沙盒外執行。
- 受測程式由主 Agent 以背景進程啟動，驗證結束後依 `instructions.md` §1.4「背景進程清理」關閉。
- Reviewer 的正常路徑是讀取 Developer 結案報告附帶的原始輸出並做靜態核對；重跑唯讀命令的條件見 `agents/shared/reviewer.md`「動態證據複核」。
