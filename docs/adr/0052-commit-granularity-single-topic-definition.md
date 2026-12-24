---
status: accepted
partially-superseded-by: 0065
date: 2026-12-08
---

# ADR-0052：commit 粒度以主題為單一定義，Phase 不作為分筆單位

## Context

commit 粒度原本由每批 commit、Phase commit 回收、`fixup!` 目標判定、`generate-commit` 拆分建議與依主題重整五套機制各自決定，Phase 分筆又優先於同主題合併，逐點修補後仍持續產生零碎的 commit。重整的驗證只檢查內容不變，分組錯誤無法被發現。當時的來源：`commit-granularity-rework` 線的需求摘要（使用者要求完整重整，不再逐點修補），以及同線設計文件的技術選型與五套機制去向表。

## Decision

一筆 commit 對應一個主題，定義只寫在 `skills/generate-commit/SKILL.md`「Commit 粒度」，Phase 只決定排列順序；`fixup!` 判定整套移除，同主題的修正由依主題重整併回，推送前另以 `skills/git-workflow/SKILL.md`「commit 粒度檢查」確認分組。捨棄其他做法的原因是它們都讓多個位置各自決定粒度，或只驗證內容不驗證分組。

- 一個 Phase 一筆 commit：同一功能被切成多筆，且優先於依主題重整而無法合併。
- 保留 `fixup!` 並以改動行來源判定目標：新檔與純新增段落沒有來源，例外需要持續補洞。
- 逐點修補五套機制：修好一套，其他機制的例外仍會產生零碎的 commit。
- 推送前只驗證內容不變：零差異檢查偵測不到分組錯誤。

## Consequences

建立 commit、落地前與推送前三個時點都引用同一個定義與同一套重整與檢查程序，推送授權請求附逐筆主題表供使用者核對。日後不在回收流程加回逐 Phase commit、不把推送前檢查縮回只剩內容不變，也不在其他 skill 另寫判斷一筆 commit 的標準。
