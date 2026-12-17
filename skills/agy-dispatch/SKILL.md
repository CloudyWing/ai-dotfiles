---
name: agy-dispatch
description: 'Antigravity 派工機制：以 Invoke-AgyRun.ps1 啟動 agy -p 的發動命令、唯讀策略、agy 入口的任務差異、結果與結束碼、健康記錄、重跑。Use when 選派入口選出 platform 為 antigravity 的執行者，需要發動 agy 或處理 agy 健康記錄時；派遣檔與回收見 dispatch-common。'
audience: agent
dispatch: inline
policy.allow_implicit_invocation: true
---

# Antigravity 派工機制

本 Skill 負責 Antigravity（agy）派工的執行機制，只處理已由執行者登錄表選定、`executor.platform` 為 `antigravity` 的執行者（審查、事實校閱、Demo 起草、影像產生、瀏覽器與桌面的測試取證）。是否派工由 `rules/claude/` 的路由與派工規則判定，執行者判定見 `executor-selection` skill；本 Skill 只處理發動指令、時限與 agy 入口的結果；派遣檔、執行紀錄的狀態與回收見 `dispatch-common` skill。

## 階段路由

依目前所在階段讀取對應的檔案，不需要預先讀取其他階段的檔案。

| 階段 | 讀取 | 涵蓋 |
| --- | --- | --- |
| 發動、唯讀策略、agy 入口的任務差異、結果與結束碼、agy 入口的回收欄位與 Demo 驗收、健康記錄、成本列、重跑 | `references/run.md` | 審查、事實校閱、Demo 起草、影像產生與測試取證 |
| 派遣檔、執行紀錄的狀態、回收、回收三態、覆寫前備份、Finding 編號與前輪對照、派工後的殘餘工作 | `dispatch-common` skill | 各執行者共用 |

派工前的 AI-PROFILE 前置檢查見 `dispatch-common` skill `references/start.md`「AI-PROFILE 前置檢查」。Codex 的檔位、帳號與額度快照不適用於 agy。
