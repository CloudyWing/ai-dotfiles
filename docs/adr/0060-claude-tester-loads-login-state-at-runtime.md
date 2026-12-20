---
status: accepted
date: 2026-12-20
---

# ADR-0060：Claude 取證者在執行時載入登入狀態檔

## Context

受測程式在本機執行而資料庫位於公司測試機時，Claude 取證者依平台規則拒絕輸入帳密，需要登入的瀏覽器驗證無法自動完成，而 Claude 取證者的登入測試邊界不得放寬。Playwright MCP 登記在使用者層、不分專案，登入狀態檔則按專案存放。當時的來源：2026-12-20 使用者確認的需求摘要、同日設計文件的技術選型章節，以及使用者對 Design 驗收待決事項「全部照建議」的回覆。

## Decision

使用者以 `wing-ai login-state` 親自登入並存下專案的登入狀態檔；Claude 取證者在執行時把狀態檔暫存到 Playwright MCP 的輸出目錄並以工具載入，全程不輸入帳密，Playwright MCP 登記改為記憶體內 profile 並開啟 storage 能力（條文見 `skills/executor-selection/SKILL.md`、`skills/browser-smoke/SKILL.md` 與 `scripts/Use-LoginState.ps1`）。外部執行者維持唯讀，照舊以測試環境資料檔登入，選派結果為 Claude 執行者時才走狀態檔路徑。決定當時評估並排除的做法如下。

- 登記時直接指定狀態檔路徑：使用者層登記不分專案，路徑在 MCP 行程啟動時就固定。
- 每個專案各自登記 MCP：本 repo 沒有專案層登記的機制，且登記後須重開 Session。
- 放寬 Playwright MCP 的檔案存取範圍：會開放取證者讀取任意檔案。
- 新增能力標籤區分需要登入的取證：標籤詞彙已達上限。
- 需要登入時一律改交 Claude 執行者：改變外部執行者優先的既有路由，而問題只出在 Claude 端。

## Consequences

登記引數改變後，使用者須重新登記 Playwright MCP 並重開 Session，Claude 端瀏覽器關閉後不再保留 Cookie。違反本決定的修改例如把載入狀態的工具加進外部執行者的工具範圍、拿掉記憶體內 profile 使載入的 Cookie 寫入磁碟並跨專案殘留，或讓取證者以讀檔工具讀取狀態檔內容；檢查方式是確認外部執行者的 `enabledTools` 不含 storage 類工具，且 Playwright MCP 登記仍帶記憶體內 profile 的引數。
