# git-workflow 模式：trunk

專案的 `git-workflow` 註記為 `trunk` 時，與 `git-workflow` SKILL.md 本體一起載入。本檔只寫 `trunk` 專屬的規則，線分支、整理與改寫邊界的共用規則以本體節名引用。

## 整合分支

整合分支為主分支，判定方式見本體「主分支判定」。本檔的 `main` 與 `origin/main` 皆指判定結果，例如主分支為 `master` 時，`origin/main..main` 即為 `origin/master..master`。

## commit 落點

| 目前分支 | commit |
| --- | --- |
| `main` | 允許，適用本體「線分支與獨立 worktree」判定為直接在整合分支的工作 |
| 本線的線分支（依本體「線分支的判定」） | 允許 |
| 其他分支（`backup/*`、其他線的 `feature/*`）或 detached HEAD | 停止回報，不 commit |

## 啟動 Workflow 檢查

- 確認 Phase 數 = 1 的線目前分支為 `main`，或目前位於登記本線的外部工作樹（本體「線分支的判定」）。
- 確認 Phase 數 >= 2 的線已依本體「線分支與獨立 worktree」的建立程序開出 `feature/<lineSlug>` 並位於該 worktree，或目前位於登記本線的外部工作樹（本體「線分支的判定」）。
- 目前分支不符上列任一情形時停止回報。

## 線分支落地

依本體「線分支與獨立 worktree」的落地程序，以 `main` 為整合分支，用 `git merge --ff-only <線分支>` 落地。符合 `rules/claude/20-coordination.md`「授權分類」的落地條件時落地，不需授權。審查通過不是落地的前提，於 push 前完成。落地前依落地程序第 1 步整理為主題粒度。

## 尚未推送前的修正

修正尚未推送的 commit 時建立一般 commit，訊息依 `generate-commit` skill。修正與原 commit 屬同一主題，於下一個整理時點（落地前或 push 前）由 `history-rewrite.md`「依主題重整」併回。

## push 前整理與檢查

- 確認 `origin/main..main` 中依 Reviewer 必發清單需要審查的變更已審查通過，即沒有未閉合的 `Critical` 或 `Major`，剩餘 `Minor` 已批次修正或記為候選。命中 `rules/claude/40-workflow.md`「外部審查條件」E1 至 E3 的主題另須完成外部審查，或依選派結果略過並註明，並完成「外部審查再評估」。未通過時不請求 push，也不依指示推送。
- 每次 push 前，對 `origin/main..main` 依 `history-rewrite.md`「依主題重整」整理，並執行本體「commit 粒度檢查」。整理不需授權。範圍已符合該節的完成條件時不整理，只產生主題表與主題對比對。
- 在整理後的最終內容上確認測試通過，再依本體「push 授權請求」附主題表與主題對比對推送。使用者已主動指示 push 且「指示即推送」的條件全部成立時直接推送並回報，其餘情況提出請求。
- `origin/main` 不存在（沒有遠端）時本節不適用。

## 改寫已推送的 main

依本體「改寫與 force push 邊界」，改寫已推送的 `main` 每次都需使用者當輪授權，授權涵蓋該次改寫與 force push。

## CHANGELOG 與版號

本模式不處理 `CHANGELOG.md`、版號與標籤。
