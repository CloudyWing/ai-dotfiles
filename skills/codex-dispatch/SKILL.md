---
name: codex-dispatch
description: 'Codex 派工機制：以 Invoke-CodexRun.ps1 啟動 codex exec 的發動命令、Codex 入口的任務差異、結果與結束碼、等待、帳號、檔位與額度、重跑。Use when 選派入口選出 executor.entry 為 scripts/Invoke-CodexRun.ps1 的執行者時；派遣檔與回收見 dispatch-common。'
audience: agent
dispatch: inline
policy.allow_implicit_invocation: true
---

# Codex 派工機制

本 Skill 負責 Codex 派工的執行機制，只處理已由執行者登錄表選定的 Codex 執行者（測試、審查、事實校閱、影像產生）。是否派工由 `rules/claude/` 的路由與派工規則判定，執行者判定見 `executor-selection` skill；本 Skill 只處理發動指令、等待與 Codex 入口的結果；派遣檔、執行紀錄的狀態與回收見 `dispatch-common` skill。

## 階段路由

依目前所在階段讀取對應的 reference，不需要預先讀取其他階段的檔案。

| 階段 | 讀取 | 涵蓋 |
| --- | --- | --- |
| 發動、Codex 入口的任務差異、結果與結束碼、等待、沙盒內的 git、帳號、成本列、重跑 | `references/run.md` | 審查、事實校閱、影像產生與測試取證 |
| 檔位用途、額度快照 | `references/start.md` | 三個語意檔位、`Get-CodexQuota.ps1` 輸出 |
| 派遣檔、執行紀錄的狀態、回收、回收三態、AI-PROFILE 前置檢查 | `dispatch-common` skill | 各執行者共用 |
