---
status: accepted
date: 2026-12-08
---

# ADR-0054：移除 advisor 顧問諮詢機制

## Context

ADR-0003、ADR-0032 與 ADR-0045 建立了經使用者授權、只讀 evidence pack 的 advisor 諮詢，作為高風險決策的另一個模型意見。Claude 端已內建 advisor，外部執行者的訂閱不一定延續，且跨家族審查本身已提供另一個模型的意見，使這個機制與其授權門檻少有用處。當時的來源：需求線 `advisor-removal` 的需求摘要與決定當時的對話，使用者原話為「取消 advisor 顧問機制 直接全部移除」「Claude 現在就有內建顧問機制了」「review 本身有變相算模型第二意見」。

## Decision

移除 advise 類型、advisor 檔位、需要使用者授權的選派狀態與 evidence pack 的派遣欄位，第二意見改由審查配對與 Claude 端內建的 advisor 承擔；事實查核保留為獨立類型，不需授權。本決策取代 ADR-0003、ADR-0032 與 ADR-0045 中關於 advisor 的部分，三者其餘內容不變。

- 保留機制但不再使用：留下沒有觸發來源的授權條文與派工路徑，仍需隨規則改版維護。
- 改由其他外部執行者承接 advise：仍需維護 evidence pack 與逐次授權流程，未解決少有用處的問題。

## Consequences

維護者不應為高風險決策的交叉檢查重新加入需要逐次授權的諮詢類型，需要另一個模型意見時使用審查配對或 Claude 端內建的 advisor。登錄表以 `retiredProfiles` 標記 advisor 檔位為已退役，舊帳號目錄殘留的檔位設定檔由 Setup 提示刪除。
