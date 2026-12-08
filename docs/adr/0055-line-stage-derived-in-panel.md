---
status: accepted
date: 2026-12-08
---

# ADR-0055：工作線階段與最後活動時間由面板推導

## Context

工作總覽改版需要依交接檢查點、需求摘要與設計文件是否存在、報告時間、線分支與派工紀錄判定每條線的階段與最後活動時間。線分支、Session 與派工紀錄已在面板端取得，而 `scripts/Get-LineStatus.ps1` 只有一處 git 呼叫且可單獨複製執行，由 `scripts/tests/Test-LineStatus.ps1` 與 `scripts/tests/Test-CodexQuotaWindows.ps1` 鎖定。當時的來源：需求線 `status-board-redesign` 的設計文件技術選型與影響範圍盤點，使用者於設計驗收時同意建立本 ADR。

## Decision

狀態腳本只輸出原始訊號，階段與最後活動時間由面板的工作線模組（`claude-plugins/line-status-board/hooks/board/lines.ts`）推導。這樣腳本不必新增 git 呼叫，也不依賴面板的顯示用語，判定規則以純函式加夾具測試。

- 由腳本輸出階段：需要調整腳本內線資料與派工彙整的先後並新增 git 呼叫，且腳本會與面板用語耦合。
- 由面板自行掃描線目錄：面板沒有目錄列舉能力，每次更新的成本也較高。

## Consequences

維護者不應把階段判定或線分支查詢搬進 `scripts/Get-LineStatus.ps1`，階段規則的調整只改面板的工作線模組與其測試。腳本新增訊號時只加欄位，面板須容許舊腳本輸出缺少這些欄位。
