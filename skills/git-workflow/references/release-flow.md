# git-workflow 模式：release-flow

專案的 `git-workflow` 註記為 `release-flow` 時，與 `git-workflow` SKILL.md 本體一起載入。本檔只寫 `release-flow` 專屬的規則，線分支、整理與改寫邊界的共用規則以本體節名引用。本模式負責 `CHANGELOG.md` 與版號。

## 整合分支與版號

本檔的 `main` 指主分支，判定方式見本體「主分支判定」。

本節與「commit 落點與啟動 Workflow 檢查」「合併前流程」「hotfix 合併後同步」適用於已有版本標籤的 repo。尚無版本標籤時依「初次發佈前」，`release/*` 與 `hotfix/*` 從第一個版本標籤建立後才使用。

- `release/vX.Y.Z` 從 `main` 建立。`hotfix/vX.Y.Z` 從最新版本標籤建立，最新標籤為 `git tag --merged main --list "v*" --sort=-v:refname` 的第一筆。
- 建立分支時向使用者詢問分支種類（`release` 或 `hotfix`）與版號，可附建議值，由使用者決定。
- 確認版號符合 `^v[0-9]+\.[0-9]+\.[0-9]+$`、高於最新標籤，且本機與遠端都沒有同名標籤與分支。遠端查詢失敗時只檢查本機，並在回報註明。任一項不符時重新詢問，不自行修正。
- 尚無版本標籤時不建立 `release` 或 `hotfix` 分支，改依「初次發佈前」。

## commit 落點與啟動 Workflow 檢查

| 目前分支 | commit | 啟動 Workflow |
| --- | --- | --- |
| `release/*`、`hotfix/*` | 允許 | 允許 |
| 本線的線分支（依本體「線分支的判定」），整合分支為 `release/*` 或 `hotfix/*` | 允許 | 允許 |
| `main` | 只允許純文件修改 | 停止並詢問版號（分支種類與版號），依回答建立對應分支並切換後繼續 |
| 其他分支或 detached HEAD | 停止回報 | 停止回報 |

- 純文件修改指變更檔案全部符合 `*.md`、`docs/**`、`LICENSE*`，且不含 `CHANGELOG.md`。
- `main` 上的變更含非純文件檔案時，commit 停止並詢問版號，處置與啟動 Workflow 相同。
- 純文件修改 commit 到 `main` 之後，進行中的 `release/*`、`hotfix/*` 在下一次於其上 commit 前或合併前（先到者為準），以 `git merge-base --is-ancestor main <分支>` 檢查。落後時以本體「整理流程」的整理分支 rebase 到 `main`，走 `history-rewrite.md` 第一層「整合上游變更」路徑；分支已推送時依本體「改寫與 force push 邊界」推送。
- 開發期間（合併前流程以外）的 commit 變更集含 `CHANGELOG.md` 時停止，說明 CHANGELOG 在合併前流程才寫入，詢問是否將該檔排除於本次 commit。

## 線分支落地

依本體「線分支與獨立 worktree」的落地程序，以本線的整合分支（依本體「線分支的判定」，為 `release/*`、`hotfix/*`，尚無版本標籤時為 `main`），用 `git merge --ff-only <線分支>` 落地。符合 `rules/claude/20-coordination.md`「授權分類」的落地條件時落地，不需授權。審查通過不是落地的前提，於「合併前流程」完成。落地前依落地程序第 1 步整理為主題粒度，「初次發佈前」的 `main` 未推送時依該節略過。落地到 release 或 hotfix 分支不等於發佈，發佈依「合併前流程」，推送時由發佈的確認框授權。

## 初次發佈前

### 版本標籤判定

本模式的遠端判定以 `origin` 為準。`git remote` 列出 `origin` 以外的遠端時停止回報，不判定，由使用者決定。`git tag --list "v*"` 沒有輸出，且存在 `origin` 遠端時 `git ls-remote --tags origin "v*"` 也沒有輸出，即為尚無版本標籤。遠端查詢失敗時停止回報，不判定。

尚無版本標籤時，`main` 是整合分支。

### commit 落點與啟動 Workflow 檢查

| 目前分支 | commit | 啟動 Workflow |
| --- | --- | --- |
| `main` | 允許 | 允許，不詢問版號 |
| 本線的線分支（依本體「線分支的判定」），整合分支為 `main` | 允許 | 允許 |
| 其他分支或 detached HEAD | 停止回報 | 停止回報 |

- 開發期間 commit 的變更集含 `CHANGELOG.md` 時，處置與已有版本標籤時相同，CHANGELOG 在初次發佈流程才寫入。
- `main` 未推送時，commit 與線分支落地依 `generate-commit` skill「Commit 粒度」的初次發佈前例外，不依主題分組。
- 不發佈而首次推送 `main`（「遠端分支判定」為未推送，且已有 `origin` 遠端）時依下列順序，前一步完成才進入下一步。之後的初次發佈走「初次發佈流程」第 7 步的已推送路徑。
    1. 在壓縮前的歷史上完成 `rules/claude/20-coordination.md`「授權分類」push 條對各主題的收完要求與未解事項處理，含依 `rules/claude/40-workflow.md`「外部審查條件」以各來源線的 commit 範圍發動外部審查與「外部審查再評估」。逐主題記下收完依據，寫入同線報告。目的是壓縮後 `main` 上不再有各主題的 commit 範圍，只留在備份分支，主題表與外部審查都要在壓縮前取得它。
    2. 依「壓縮成初始 commit」第 1 至 6 步把 `main` 整理為單一 commit，不打標籤。
    3. 依本體「commit 粒度檢查」與「推送程序」推送。初始 commit 在主題表的「收完依據」欄列出第 1 步記下的全部主題與其收完依據。
    4. 推送成功後依「壓縮成初始 commit」第 7 步刪除備份分支。使用者在確認框拒絕推送時保留備份分支並列出名稱；之後再次壓縮時，該分支依前置條件列出，由使用者決定刪除。
- 每次 push 前，對 `origin/main..main` 依 `history-rewrite.md`「依主題重整」整理，並執行本體「commit 粒度檢查」，推送前的回覆附主題表與主題對比對。`origin/main` 不存在時本項不適用。

### 遠端分支判定

只看主分支是否已推送，遠端的其他分支不影響判定。依下列順序判定，命中即停止。

1. `git remote` 列出 `origin` 以外的遠端時停止回報，不判定，也不壓縮，由使用者決定。本模式其他步驟的 `origin/main` 都以 `origin` 為唯一遠端。
2. `git remote` 沒有輸出時，判定為未推送。
3. `git ls-remote --heads origin refs/heads/main` 成功且沒有輸出時，判定為未推送。
4. `git ls-remote --heads origin refs/heads/main` 成功且有輸出時，判定為已推送。
5. 命令失敗時停止回報，不判定，也不壓縮。

### 初次發佈流程

使用者要求發佈第一個版本時，依下列順序執行，前一步通過才進入下一步。

1. 詢問版號，可附建議值，由使用者決定。確認版號符合 `^v[0-9]+\.[0-9]+\.[0-9]+$`，且本機與遠端都沒有同名標籤與分支。
2. 確認沒有未決的未解問題，做法同「合併前流程」第 1 步。範圍是 `.local\ai-sessions\report\` 下的全部 `lineSlug` 目錄，交使用者確認。
3. 更新版號檔，做法同「合併前流程」第 3 步。
4. 寫入 CHANGELOG。在 `main` 加入最後一筆獨立 commit，只含 `CHANGELOG.md`，type 為 `docs`，內容記錄第一個版本。打標籤前以 `git log -1 --name-only --format=` 確認末筆只列出 `CHANGELOG.md`。未推送路徑的這筆 commit 會在第 7 步併入初始 commit。
5. 依「遠端分支判定」分流，決定第 7 步的處理方式。
6. 在回覆列出發佈內容，同「合併前流程」第 6 步，但不含第 2 步的整理結果，另寫第 5 步的判定結果。第 7 步的整理結果在第 9 步推送前的回覆呈現。
7. 整理歷史。
    - 未推送：依「壓縮成初始 commit」把 `main` 整理為單一 commit。
    - 已推送：不壓縮。對 `origin/main..main` 依 `history-rewrite.md`「依主題重整」整理，並執行本體「commit 粒度檢查」。
8. 打標籤：`git tag -a vX.Y.Z -m "vX.Y.Z" <SHA>`。未推送時 `<SHA>` 是初始 commit，已推送時 `<SHA>` 是 `main` 的 HEAD。
9. 依本體「推送程序」一次推送 `main` 與標籤，由發佈的確認框授權。未推送路徑是首次推送，不使用 force push。沒有遠端時略過本步。
10. 清理：依「壓縮成初始 commit」第 7 步處理備份分支。

第一個版本標籤建立後，之後的版本依「合併前流程」。

### 壓縮成初始 commit

只在「遠端分支判定」為未推送時執行。

前置條件如下，任一項不符時停止回報。

- `git status --porcelain --untracked-files=all` 沒有輸出。
- 本機分支只有 `main`，且 `git worktree list --porcelain` 只列出主 checkout。其他分支與 worktree 以壓縮前的歷史為基底，壓縮後會與 `main` 失去共同祖先，所以有其他分支或 worktree 時列出清單，由使用者決定先落地或刪除。
- 「遠端分支判定」為未推送。
- 以 `git ls-remote --heads origin` 列出遠端的其他分支（沒有遠端時略過），查詢失敗時停止回報。有任何分支時列出清單並停止，由使用者決定先刪除、落地或接受它們與新 `main` 失去共同祖先。這項只影響能否壓縮，不改變「遠端分支判定」的結果。

1. 記錄 `beforeSha` 為 `git rev-parse main` 的輸出。
2. 建立備份：`git branch backup/main-before-initial-squash-<beforeSha 前 7 碼> <beforeSha>`。同名分支已存在時停止，不覆蓋。
3. 建立整理分支並提交。執行 `git checkout --orphan refactor/tidy-main` 保留目前的 index 與工作樹，再以 `git commit -F <訊息檔>` 建立無父 commit，記錄 `afterSha`。訊息依 `generate-commit` skill「初始 commit」的固定格式。hook 照常執行，不使用 `--no-verify`。
4. 驗證。以 `history-rewrite.md` 第一層「純歷史重排」的完整 tree 比對確認 `beforeSha` 與 `afterSha` 沒有檔案內容差異，`git rev-list --count <afterSha>` 輸出 `1`，且 `git status --porcelain --untracked-files=all` 沒有輸出。hook 已暫存的改動會讓完整 tree 比對失敗；hook 留下未暫存或未追蹤的改動時，`git status --porcelain --untracked-files=all` 會有輸出，同樣判定失敗。
5. 執行本體「重整後驗證」。
6. 更新 `main`：在整理分支上依 `history-rewrite.md` 第一層「更新來源分支指標」切回 `main` 並更新，不使用 `git reset --hard`。再依第一層「刪除重整建立的分支」刪除整理分支，預期 SHA 為 `afterSha`。第 4、5 步任一失敗時不更新、不切換、不刪除，保留 `main`、備份分支、整理分支與證據。
7. 首次推送成功，且 `git rev-parse origin/main` 等於 `afterSha` 後，才依 `history-rewrite.md` 第一層「刪除重整建立的分支」刪除備份分支，預期 SHA 為 `beforeSha`。尚未推送時保留備份分支，在回報中列出名稱。

## 合併前流程

使用者要求發佈時依下列順序執行，前一步通過才進入下一步。

1. 確認沒有未決的未解問題。先讀本 release 範圍各線的未解事項清單 `open-items.md`（`session-artifacts` skill「未解事項清單」），再以各線的審查報告（`review-report*.md`、`frontend-reviewer-report*.md`、`contract-auditor-report*.md`，含外部審查的 `-external` 報告）finding（含 `Minor`）、Developer 結案報告「未解決項目」、`exceptions.md` 中類型為「範圍外既有問題」且未處理的條目、測試中看到的異常（含偶發失敗）、做到一半的項目，以及自己標過待確認的地方核對清單有無漏列，漏列者先補入該線的未解事項清單，以補入後的清單為準。審查中記為候選、或已被接受而未修正的 finding（含 `Minor`）都算未解問題。列出前，依 `rules/claude/40-workflow.md`「外部審查條件」對本 release 範圍逐主題判定，命中 E1 至 E3 的主題完成外部審查或依選派結果略過並註明，並完成「外部審查再評估」；外部審查的 finding 一併列入本清單，使第 2 步的主題表已含外部審查與再評估的收完依據。清單中狀態不是「已處理」的項目依 `open-items-before-push.md` 逐項處理，再依該檔分已決與未決並依「呈現的分組」在同一次回報中全部列出，不在使用者回覆後才補列先前已知的項目，使用者只需回覆尚未決定的項目。發佈的處置依 `rules/claude/20-coordination.md`「授權分類」的發佈條。處理中直接修正的項目，其所屬主題命中 E1 至 E3 或曾做外部審查時，依本步重做該主題的外部審查判定與「外部審查再評估」，finding 列入本清單後重新判定已決與未決。有未決項目時停止，不提出發佈，只回報現況與清單，不代使用者列舉或建議可接受的未決項目；使用者對未決項目的接受可在本 Session 任一輪講，未決清空後才續行。已決的各筆不記入 `exceptions.md`，改列於第 6 步的回覆與該次發佈的結案報告。本 release 範圍的線，以 `.local\ai-sessions\report\` 下最後寫入時間晚於該分支第一筆獨有 commit 時間的 `lineSlug` 目錄列出，交使用者確認。
2. 對 `main..<release 分支>` 依 `history-rewrite.md`「依主題重整」整理，並執行本體「commit 粒度檢查」。
3. 更新版號檔。專案在檔案內宣告版號（例如 `<Version>`、`package.json`）時，更新後成為一筆獨立 commit；以 MinVer 或標籤推導版號的專案略過。無法判定版號宣告位置時詢問使用者。
4. 寫入 CHANGELOG。在 release 分支加入最後一筆獨立 commit，只含 `CHANGELOG.md`，type 為 `docs`，主題記錄該版本的變更。
5. 確認末筆。`git log -1 --name-only --format=` 只列出 `CHANGELOG.md`，且 `git diff --name-only <第 2 步的 afterSha，第 2 步沒有改寫時為當時的 HEAD> HEAD` 只含 `CHANGELOG.md` 與第 3 步的版號檔。第 4 步之後若出現修正，先把變更分成兩組，`CHANGELOG.md` 一組，其餘檔案一組，各自建立一般 commit（訊息依 `generate-commit` skill）。其餘檔案的修正所屬主題命中 `rules/claude/40-workflow.md`「外部審查條件」的 E1 至 E3，或曾做外部審查時，先依第 1 步對該主題完成外部審查判定與「外部審查再評估」，finding 列入第 1 步清單，再重做第 2 步；未命中時直接重做第 2 步。已完成「外部審查再評估」的主題不重做再評估，也不再做外部審查。分組後其餘檔案的修正與 CHANGELOG commit 沒有共同的檔案，排到它之前不會衝突。
    - 其餘檔案的一組由第 2 步歸入所屬主題，CHANGELOG commit 維持在末筆，被越過的只有僅含 `CHANGELOG.md` 的 commit。使用者在整理流程第 1 步決定不整理時，依 `history-rewrite.md`「依主題重整」停止並回報主題表、主題對比對與未重整的原因，不進行合併，由使用者決定。
    - `CHANGELOG.md` 一組由第 2 步併入 CHANGELOG commit。使用者在整理流程第 1 步決定不整理時，處置同上一項。
6. 在回覆列出發佈內容，不等使用者回覆即進行第 7、8 步。內容含第 1 步的清單、變更摘要、審查結論（含第 1 步的外部審查結果與再評估行）、驗證結果與第 2 步的整理結果（本體「commit 粒度檢查」的主題表、主題對比對與各 commit 的去向；範圍已符合完成條件而未改寫時註明）。清單各筆皆為已修或已決；已決的未修項目依第 1 步分兩種逐筆列出並附各自要求的原話、出處或證據，同一內容寫入該次發佈的結案報告。
7. 合併：執行 `git switch main` 後，以 `git merge --no-ff -m "Merge branch '<分支>'" <分支>` 合併。`main` 已前進而分支尚未 rebase 時，先依「commit 落點與啟動 Workflow 檢查」的規則 rebase 再合併。
8. 打標籤：`git tag -a vX.Y.Z -m "vX.Y.Z" <merge commit SHA>`，標籤只打在 merge commit。
9. 依本體「推送程序」一次推送 `main` 與標籤，由發佈的確認框授權。沒有遠端時略過本步。使用者按拒絕時保留本機的合併與標籤並停止，由使用者決定是否撤回。
10. 清理：標籤推送成功後，先處理備份分支。第 2 步整理的範圍不含已推送的 commit 時，備份分支已在整理驗證通過後刪除；含已推送的 commit 時，執行 `git switch <release 或 hotfix 分支>`，依 `history-rewrite.md` 第一層「刪除重整建立的分支」刪除備份分支，再執行 `git switch main`。整理後又因 rebase 或重做第 2 步改寫該分支時，該節的判定會保留備份分支，在回報列出名稱與 SHA，由使用者決定是否刪除。之後依本體「刪除已合併與臨時分支」刪除 release 或 hotfix 分支。遠端有同名分支時先刪除遠端分支，再依「已合併分支」刪除本機分支，因為改寫過已推送的 commit 而遠端分支仍在時，`git branch -d` 會拒絕刪除本機分支。

## hotfix 合併後同步

hotfix 合併到 `main` 後，偵測進行中的 release 分支，即本機 `refs/heads/release/*` 與遠端 `refs/remotes/origin/release/*` 中尚未併入 `main`（`--no-merged main`）者。

| 偵測結果 | 處置 |
| --- | --- |
| 沒有 | 回報「無進行中的 release 分支，略過同步」，不建立分支 |
| 一個 | 將該分支 rebase 到 `main`，以本體「整理流程」的整理分支執行並走 `history-rewrite.md` 第一層「整合上游變更」路徑；已推送時依本體「改寫與 force push 邊界」推送；衝突時停止回報 |
| 多個 | 列出並詢問使用者，不自行選擇 |

## 改寫與 force push

- 未合併的 `release/*`、`hotfix/*` 推送後仍可改寫，條件見本體「改寫與 force push 邊界」。
- `main` 不改寫。已發佈內容的修正以 `hotfix/vX.Y.Z` 的新 commit 處理。唯一的例外是尚無版本標籤且未推送的 `main`，初次發佈或不發佈而首次推送 `main` 時依「壓縮成初始 commit」整理（見「初次發佈前」）。
- 已合併的 `release/*`、`hotfix/*` 不改寫。
