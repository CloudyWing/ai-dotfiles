---
name: dispatch-common
description: 'Use when 撰寫任一執行者的派遣檔、判讀派工執行紀錄的狀態、執行派遣回收判定（報告是否可用、收下後的處理、回收三態），或執行端的共用作業（覆寫前備份、Finding 編號），以及建立派遣前做 AI-PROFILE 前置檢查時。外部執行者的發動命令與平台專屬機制見各派工 skill。'
audience: agent
dispatch: inline
policy.allow_implicit_invocation: true
---

# 派工共用

本 Skill 收錄各執行者共用的派工內容：派遣檔、執行紀錄的狀態、回收與執行端共用作業。外部執行者的發動命令、入口專屬的差異、結果與結束碼、重跑見各派工 skill（對照見 `executor-selection` skill「承接者用語與入口對照」）；是否派工與執行者判定見 `rules/claude/` 與 `executor-selection` skill。

## 階段路由

依目前所在階段讀取對應的 reference，不需要預先讀取其他階段的檔案。

| 階段 | 讀取 | 涵蓋 |
| --- | --- | --- |
| 派遣檔、依 task_type 的共用值、測試取證、執行紀錄的狀態、工作樹盤點檔、回收 | `references/run.md` | 審查、事實校閱、Demo 起草、影像產生與測試取證 |
| 回收三態判定、執行端共用作業、派工後的殘餘工作 | `references/collect.md` | 回收三態、覆寫前備份、共同基準與主張反證比對、Finding 編號與前輪對照、覆核取證助手 |
| 建立派遣前的 AI-PROFILE 前置檢查 | `references/start.md` | 鍵的補齊與停止條件 |

執行端角色依角色規則檔引用的節名讀取該節。
