---
name: browser-smoke
description: 瀏覽器煙霧驗證流程。當需要在修改 Web UI、頁面、路由、表單、互動、樣式、響應式版面或前端狀態後使用瀏覽器驗證，或使用者明確要求檢查畫面、console/network error、互動行為與 UI 修正結果時使用。
audience: agent
dispatch: split
policy.allow_implicit_invocation: true
---

# Browser Smoke Verification

此 Skill 用於完成前端或 Web UI 變更後的低成本瀏覽器驗證。它不是完整 E2E 測試框架，不負責新增可重跑的測試案例；若使用者要求建立可重跑的 E2E 或操作手冊，改用 `e2e-manual`；其他正式測試依專案既有 Playwright、Cypress、Vitest 或其他測試架構處理。

## 派遣分界

| 工作 | 執行端 | 標註 |
| --- | --- | --- |
| 建置專案（需要建置命令時依派工判準選派），啟動或沿用本機服務並確認頁面可由瀏覽器開啟 | 建置由選派入口選出的 Claude 執行者承接；啟動由主 Agent 以背景進程執行，沿用前依「驗證流程」第 2 步確認來源，驗證結束後依 `instructions.md` §1.4「背景進程清理」關閉 | 建置 `-Type test -Tags build-test`，啟動不派 |
| 以 Playwright MCP 開啟頁面、執行操作流程（含以測試帳號登入）、擷取截圖與 console、network 證據 | 由外部測試取證執行者承接（順序見 `candidates`）；沒有可用的外部執行者時由選派入口選出的 Claude 執行者承接 | `-Type test -Tags browse`，以選派結果的 `executor.entry` 發動：`scripts/Invoke-AgyRun.ps1` 見 `agy-dispatch` skill `references/run.md`，`scripts/Invoke-CodexRun.ps1` 見 `codex-dispatch` skill `references/run.md`「測試取證（test）的 Codex 入口」。派遣檔與回收依 `dispatch-common` skill `references/run.md`「測試取證（test）」 |
| 判讀截圖與證據是否符合預期、決定是否進入修正迴圈、產出報告 | Claude 端 | 不派 |

主 Agent 可自己操作的情況只限 `rules/claude/30-dispatch.md`「畫面驗證」所列各項。需要使用者本人已登入的瀏覽器 session 時屬 `rules/claude/30-dispatch.md` 不派清單，由 Claude 端操作。Claude 執行者承接時依 `executor-selection` skill「Claude 測試取證者派生契約」的「瀏覽器與桌面操作」，登入流程限於同 skill 的「登入測試邊界」。載入使用者以測試帳號產生的登入狀態檔不屬「帶使用者登入 session 的瀏覽器操作」，不在不派清單內，由選派結果承接，見「登入與測試帳號」。

## 啟動條件

符合任一條件時套用：

- 使用者明確要求「用瀏覽器驗證」、「打開頁面檢查」、「看 console error」、「確認畫面是否正常」。
- 本次修改影響 Web UI、路由、表單、互動、樣式、響應式版面或前端狀態管理。
- SDD、一般直接修改或 Maintainer 線完成前端變更後，需要快速確認主要畫面可用。
- Workflow 自動推進鏈的互動驗證站派出：`design.md` §6 含網頁的互動驗證子節，`light` 的實作驗收契約含網頁的「UI 互動」列，或實作回報的「待選派的畫面驗證」列有網頁項目時，由主 Agent 在實作回收後自動派出，子節格式與流程見 `workflow-orchestration` skill「互動驗證」。

以下情境不強制套用：

- 只修改後端純邏輯、文件、CLI、資料庫 migration 或非 UI 設定。
- 專案已有明確的 CI E2E 測試，且本輪只需執行該測試。

## 驗證流程

1. **確認驗證目標**：
   - 若使用者提供 URL 或頁面路徑，直接使用該目標。
   - 若未提供，從本次 diff、路由設定或 README 找出受影響頁面。
   - 若無法判斷入口頁，回報需要使用者提供 URL 或啟動方式。
2. **啟動或沿用本機服務**：
   - 目標 port 已有行程監聽時，先確認該行程屬於當前 work-root 才沿用；沒有監聽者時直接啟動本流程的服務。
   - Windows 的確認方式：
     1. 以 `Get-NetTCPConnection -State Listen -LocalPort <port>` 取得 `OwningProcess`。
     2. 以 `Get-CimInstance Win32_Process -Filter "ProcessId=<pid>"` 取得該行程的 `ExecutablePath`、`CommandLine` 與 `ParentProcessId`，並以同一命令再取父行程一層。
     3. 把 work-root 轉為完整路徑並補上結尾 `\`。兩個行程的 `ExecutablePath` 或 `CommandLine` 內任一路徑以此字串開頭（不分大小寫）時為相符。結尾分隔符號使 `<repo>\` 不會比中 `<repo>.wt\<slug>\` 這類共用字首的線 worktree。
   - macOS 與 Linux 的確認方式：以 `lsof -a -p <pid> -d cwd -Fn` 取得行程的工作目錄，與 work-root 相同或位於其下時為相符。
   - 取不到行程資訊、兩個欄位都不含路徑，或路徑不相符時，一律視為不符。
   - 不符時不沿用，也不關閉既有服務。改用未被占用的 port 啟動本流程專屬的服務，指定 port 的方式依專案既有命令，例如 `dotnet run --urls http://127.0.0.1:<port>`、`npm run dev -- --port <port> --strictPort`；驗證結束依 `instructions.md` §1.4「背景進程清理」關閉。驗證報告的「URL / 頁面」寫實際 port 與「沿用」或「自行啟動」。
   - 需啟動服務時，使用專案既有 script，例如 `npm run dev`、`pnpm dev`、`yarn dev`、`dotnet run`。
   - 設計成雙擊以 `file://` 開啟的靜態頁面（如 Demo 外框 `client.html`、`dev.html`）也以本機 http 服務取證，例如 `python -m http.server <port> --bind 127.0.0.1 --directory <頁面所在目錄>`，port 與關閉方式同上。各執行者的瀏覽器工具都不開 `file://`（Playwright MCP 預設禁止，agy 入口不放行），派給執行者的受測網址寫 `http://127.0.0.1:<port>/...`。雙擊 `file://` 開啟的情境列入驗證報告的「未解決項目」，標明需人工確認，寫出要開啟的檔案與要看的行為，不寫成已驗證。
   - 不新增套件、不改 `.env`，也不讀取 `.env` 內容。若缺少帳號、測試資料或外部服務，明確回報阻塞條件。
3. **使用瀏覽器檢查頁面**：
   - 優先使用當前環境提供的 Browser / browser-use / in-app browser 工具。這一步派給執行者時，工具範圍依「派遣分界」與 `executor-selection` skill「Claude 測試取證者派生契約」。
   - 若無 Browser 工具，但專案已有 Playwright 或 Cypress 指令，可執行既有 smoke / e2e 測試。
   - 若兩者皆不可用，回報無法完成瀏覽器驗證，改提供可手動確認的步驟。
4. **檢查基礎健康狀態**：
   - 頁面可載入，沒有空白畫面、錯誤頁或無限 loading。
   - Console 沒有與本次變更直接相關的 error。
   - Network 沒有與主要功能相關的 4xx / 5xx 或資源載入失敗。
   - 路由切換不會導向錯誤頁或卡住。
5. **操作主要流程**：
   - 走完本次修改相關的完整使用者流程，例如填寫表單 → 送出 → 確認結果畫面顯示正確的資料，而非只點一下按鈕就結束。
   - 涵蓋正常、邊界與錯誤情境：合法輸入預期成功；必填漏填或格式錯誤預期顯示驗證訊息；邊界值能正常處理。
   - 涉及清單、表格或可新增多筆的功能時，資料量也屬邊界情境，依下節「極端條件檢查」執行。
   - 狀態變更後畫面有合理回饋（loading、成功、失敗、停用），且回饋內容與實際結果一致。
6. **驗證寫入與持久化**（操作會寫入資料時）：
   - 操作後查詢資料來源，確認資料確實寫入且關鍵欄位值正確。
   - 重新整理頁面或重新進入該頁，確認寫入的資料正確載回，篩選、分頁等前端狀態行為正常。
7. **檢查版面與響應式**：
   - 文字不重疊、不被截斷，按鈕與卡片內容不溢出。
   - 本次修改影響響應式版面時，至少檢查一個桌面 viewport 與一個手機 viewport。
   - 調整 viewport 後，先等待預期的內容出現（例如 `browser_wait_for`）再讀取或截圖。頁面以 `resize` 事件更新的內容可能晚於版面切換，立即讀取會得到舊值。
   - 若畫面問題難以文字描述，截圖並用具體位置說明。
   - 涉及清單、表格、Dialog、iframe 內嵌或表單時，依下節「極端條件檢查」執行。

## 極端條件檢查

開發環境通常只有少量資料、單一視窗大小與正常長度的文字，下列問題在這些條件下不會出現。涉及清單、表格、Dialog、iframe 內嵌、表單，或可重複觸發的送出或切換操作的變更，逐項在極端條件下檢查實際行為。

不論預期由框架處理，例如共用 Layout、Dialog 元件或 iframe 宿主，一律以實際行為驗證，不以「應由框架負責」略過。老舊專案的框架不一定已處理這些情況。

| 條件 | 檢查 |
| --- | --- |
| 資料量 | 空、單筆、足以超過一屏的多筆各驗證一次。最後一筆可捲動到達，其後的操作區（分頁、新增、送出）可見可點。極多筆時未分頁的清單不卡頓 |
| 捲動 | 沒有雙捲軸。Dialog 與 iframe 內嵌頁的內容超過可視高度時，內容區可捲動，Dialog 的標題與動作列維持可見可點 |
| 文字長度 | 長名稱與無空白長字串不撐破版面，被截斷的文字可看到完整內容 |
| 視窗 | 矮視窗（高度 600 px 以下）與瀏覽器縮放 150% 下，固定高度與固定定位的元素不切掉內容。工具不能調整縮放比例時，以 viewport 寬高各除以 1.5 代替 150% 縮放（例如 1280 x 800 改為 853 x 533），報告寫明是替代作法，文字與圖片的清晰度，以及依 `resolution` media query 或 `devicePixelRatio` 切換的樣式與行為列為未驗證 |
| 遮擋 | sticky 表頭與固定頁尾不蓋住最後一列與按鈕 |
| Dialog 行為 | 背景捲動、焦點與關閉方式（點背景、Esc）和同專案其他 Dialog 一致，已填資料不會非預期遺失 |
| 高頻連續操作與狀態中斷恢復 | 對可重複觸發的送出或切換按鈕，1 秒內連續觸發 5 次，network 只出現預期次數的請求（送出類為 1 筆，其餘觸發被擋下或合併），畫面沒有重複項目、錯誤狀態或停不下來的 loading。操作進行中重新整理頁面，頁面可重新載入並回到可操作的狀態，沒有殘留的 loading 或半完成的資料 |

造出多筆資料與連續觸發的送出屬寫入操作，依 `integration-verify` 的資料異動安全規範處理。

## 登入與測試帳號

需要登入才能進入受影響頁面時，依選派入口選出的執行者分兩條路徑。

**外部執行者承接**：

- 先讀測試環境資料檔 `<work-root>/.local/ai-sessions/test-context/test-context.md`。檔案不存在時依 `session-artifacts` skill「測試環境資料檔」建立並等使用者填妥密碼；派 `test` 時把它填入派遣檔 `test_context_file`。此項只適用外部執行者。
- 派工前依 `executor-selection` skill「登入測試邊界」核對受測網址的主機。外部執行者只在該節的主機條件與外部執行者三項都成立時輸入帳密，入口已把這些規定寫入 prompt；不成立時回報 `blocked: login-boundary`。
- 登入成功後沿用該 session 繼續後續檢查，不重複登入。

**Claude 執行者承接**：

- 載入前先符合 `executor-selection` skill「登入測試邊界」。
- 取證者只載入登入狀態檔（位置見 `session-artifacts` skill「測試環境資料檔」），全程不輸入帳密，派遣檔不填 `test_context_file`。載入方式見 `executor-selection` skill「瀏覽器與桌面操作」的登入狀態路徑。
- 登入狀態檔由使用者以測試帳號登入後產生，產生命令為 `wing-ai login-state`。檔案內容等同登入憑證，不讀取，也不輸出到對話與報告。
- 狀態檔不存在或過期（`Use-LoginState.ps1 -Action Status` 的 `status` 不是 `valid`），或載入後仍被導向登入頁時，取證者回報 `blocked: login-state`。Claude 以 Terminal 面板的終端工具在使用者的 Terminal 面板發動 `wing-ai login-state`，工作目錄為 work-root，並請使用者登入後關閉瀏覽器視窗。`Use-LoginState.ps1 -Action Status` 回報 `valid` 後接續驗證。等待期間只暫停相依的驗證，與該登入無關的驗證照常進行。

**測試帳號的取得順序**（供外部執行者讀取的 `test-context.md`、`wing-ai login-state` 登入與 `e2e-manual` 使用）：

- 使用者已提供測試帳號：直接使用。
- 未提供帳號：依序嘗試專案既有的測試資料來源，例如 seed data、開發環境固定測試帳號、`README` 或文件記載的測試帳號。
- 都無法取得時：回報缺少測試帳號為阻塞條件，請使用者提供，不自行猜測或建立帳號。

## 共用規範

**以 `integration-verify` 為單一來源的共用規範**（行為基準、結果驗證原則、主動詢問規範、步驟二判定執行環境、步驟六寫入回查 gate、資料異動安全規範、修正迴圈）：由 `integration-verify` 路由進入時已套用；獨立執行本 skill 時，先讀取上述各節並套用。由互動驗證站自動派出時，執行環境判定與寫入確認依 `workflow-orchestration` skill「互動驗證」的處置。

## 修正迴圈

修正迴圈規範以 `integration-verify` §修正迴圈 為單一來源，由 `integration-verify` 路由進入時已套用；獨立執行本 skill 時，先讀取並套用。本 skill 重跑驗證時的標的為「同一組瀏覽器驗證」。

停止時回報（本 skill 領域專屬延伸）：

- 失敗頁面或操作。
- 觀察到的 console / network / 畫面現象。
- 已修正的項目。
- 尚未解決的原因或需要使用者補充的條件。

## 收尾清理

驗證結束後（成功或中止皆適用）：

- 關閉本流程自行開啟的瀏覽器分頁或實例。沿用的既有瀏覽器工作階段不關閉。
- 刪除驗證過程產生的臨時檔案。用於說明問題的截圖除外，存入 `<work-root>/.local/ai-sessions/screenshots/` 保留並於報告中引用。

## 驗證報告格式

完成後用精簡格式回報：

```text
瀏覽器驗證：
- URL / 頁面（含 port 與「沿用」或「自行啟動」）：
- 檢查項目：
- 結果：
- 修正迴圈：
- 未解決項目：
```

若沒有問題，`未解決項目` 可省略。若未能執行瀏覽器驗證，必須說明缺少的工具、服務或資料條件。

獨立執行且需要寫入或刪除固定報告時，先從呼叫端取得 `LineContext`，驗證 `lineSlug` 符合 `^[a-z0-9]+(?:-[a-z0-9]+)*$`，並確認 `<work-root>/.local/ai-sessions/handoff/<lineSlug>/line.json` 的 `line-slug` 欄位相符。缺少有效 `LineContext` 或 manifest 時停止固定報告的寫入或刪除操作，不得改用預設值。

有未解項目或阻塞條件時的檔案輸出：

- 本流程由 `integration-verify` 呼叫時，未解項目交回由其統一輸出，不自行寫檔。
- 本流程為獨立執行時，將未解項目與阻塞條件寫入 `<work-root>/.local/ai-sessions/report/<lineSlug>/verify-unresolved.md`（覆寫模式）。
- 全部通過時不寫檔；若該檔先前已存在，刪除它。
