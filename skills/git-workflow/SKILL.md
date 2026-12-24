---
name: git-workflow
description: 'Git 分支策略與協作規範：依專案 AGENTS.local.md 的 git-workflow 註記載入 trunk 或 release-flow 模式，涵蓋分支命名、線分支 worktree、commit 整理、合併與標籤、改寫與 force push 邊界、PR 模板與 Git Hooks 慣例。討論或執行分支管理、commit 整理、合併、push 與版本發布時套用。'
audience: agent
dispatch: inline
policy.allow_implicit_invocation: true
---

# Git 分支策略與協作規範

rebase 改寫歷史風險、衝突解決步驟等通用知識不在此複述，本文件只收專案慣例。

## git-workflow 註記與模式載入

專案的 git 流程依專案根目錄 `AGENTS.local.md` 的 `AI-PROFILE` 區塊中 `git-workflow` 鍵決定。區塊格式、解析、詢問與寫入由 `ai-profile` skill 的共用機制承擔，鍵登錄表也位於該 skill，本節只規定 `git-workflow` 鍵的值與載入行為。

| 欄位 | 內容 |
| --- | --- |
| 適用條件 | Git repo，即 `git rev-parse --is-inside-work-tree` 輸出 `true`。非 Git 專案不適用，不詢問、不阻擋 |

### 模式載入

| 註記值 | 載入的檔案 |
| --- | --- |
| `trunk` | 本文件，加上 `references/trunk.md` |
| `release-flow` | 本文件，加上 `references/release-flow.md` |
| 缺少 | 阻擋範圍內的動作依共用機制詢問；阻擋範圍以外的討論不載入模式檔 |
| 未知值 | 依共用機制視為無效註記，停止阻擋範圍內的動作並指出錯誤位置，不載入模式檔，不猜測，不修改檔案 |

### 阻擋動作的檢查位置

| 阻擋動作 | 檢查位置 | 通過後 |
| --- | --- | --- |
| commit | `generate-commit` 步驟 0 | 依模式檔「commit 落點」檢查 |
| 啟動 Workflow | `workflow-orchestration`「自動推進鏈」第 1 步「分支前置」 | 依「線分支與獨立 worktree」決定直接在整合分支或開線分支 |
| 建立分支 | 本節 | 執行 `git branch <新分支>`、`git switch -c`、`git worktree add -b` 等建立分支的命令前先確認註記有效，再依「分支策略」命名 |

缺少註記時，阻擋範圍以外的工作照常進行。整理、rebase、push 與 force push 不屬阻擋範圍，缺少註記時只套用本文件的通用規則（備份、零差異 gate、`--force-with-lease`、「當輪授權」節的授權方式），不套用任一模式檔；「改寫與 force push 邊界」中 `main` 的處置視同 `release-flow`。

### 推薦值推導

共用機制詢問時，依下列順序產生推薦答案。推薦值須經使用者確認才寫入註記。

1. `project-kind` 為 `library` 時推薦 `release-flow`，為 `sample` 時推薦 `trunk`。
2. `project-kind` 為 `application` 或缺少時，讀取現有分支與最近 20 個合併記錄。

    ```powershell
    git branch --all --format="%(refname:short)"
    git log --merges -n 20 --pretty=format:"%h %s"
    ```

3. 存在 `release/*` 或 `hotfix/*` 分支，或合併記錄含 `Merge branch 'release/` 或 `Merge branch 'hotfix/` 時推薦 `release-flow`，其餘推薦 `trunk`。

### 主分支判定

本文件與模式檔中的 `main` 一律指 repo 的主分支，`origin/main` 指主分支的遠端追蹤分支。主分支依下列順序判定，命中即停止：

1. `git rev-parse --verify -q HEAD` 沒有輸出時，repo 還沒有任何 commit，主分支為 `git symbolic-ref --short HEAD` 的輸出。
2. 讀取 `git symbolic-ref --short refs/remotes/origin/HEAD`。命令成功時，去掉 `origin/` 前綴的分支名稱即為主分支。
3. 本機存在 `main` 分支時，主分支為 `main`。
4. 本機存在 `master` 分支時，主分支為 `master`。
5. 以上皆未命中時，停止 commit、啟動 Workflow 與建立分支，回報分支清單並請使用者指定。

第 2 步判定出的分支在本機不存在時，同樣停止上述動作，回報判定結果與 `git branch --list` 的輸出，請使用者決定是否建立對應的本機追蹤分支。

判定結果只用於當次操作，不寫入 `AGENTS.local.md`。執行命令時，以判定出的分支名稱取代命令範例中的 `main`。

## 分支策略

分支決策依 `git-workflow` 註記與已載入的模式檔。分支分類如下。

| 類別 | 命名 | 說明 |
| --- | --- | --- |
| 整合分支 | `trunk` 為主分支（見「主分支判定」）；`release-flow` 為 `release/vX.Y.Z` 或 `hotfix/vX.Y.Z`，尚無版本標籤時為主分支（見 `references/release-flow.md`「初次發佈前」） | 版號符合 `^v[0-9]+\.[0-9]+\.[0-9]+$` |
| 線分支 | 建立程序形態為 `feature/<lineSlug>`；外部工作樹形態由建立工作樹的工具命名 | 判定見「線分支的判定」，規則見「線分支與獨立 worktree」 |
| 整理分支 | `refactor/tidy-<來源分支名，斜線改為連字號>` | 即 `references/history-rewrite.md` 第一層的拋棄式 `<rewrite-branch>` |
| 備份分支 | `backup/<來源分支名，斜線改為連字號>-before-tidy-<beforeSha 前 7 碼>` | 規則見「整理流程」 |

### 分支 type whitelist

一般功能分支的 `type` 白名單如下。

- `feature`
- `fix`
- `refactor`
- `hotfix`
- `release`

分支 `type` 與 commit type 分別依各自白名單判定；`feature` 對應 `feat`，其餘分支名稱依語意對應 commit type。

`backup` 是白名單以外的特殊類別，不建立 PR，也不推送。整理分支使用白名單內的 `refactor`，符合 `references/history-rewrite.md` 第一層對 `<rewrite-branch>` 的 type 要求。

### 功能分支命名

**Pattern**: `<type>/<short-description>`

- `short-description` 使用 kebab-case（小寫字母，連字號分隔）。
- 一般功能分支以用途型 `type` 與 kebab-case 描述命名；個人名稱與日期不作為一般功能分支的唯一識別。
- 建立程序形態的線分支命名為 `feature/<lineSlug>`，`lineSlug` 本身為 kebab-case，符合本規則。外部工作樹形態的分支名稱不依本節，也不改名。

## 線分支與獨立 worktree

### 適用判定

| 工作 | 落點 |
| --- | --- |
| Workflow 線，`design.md` 的 Phase 數 >= 2 | 線分支 `feature/<lineSlug>` 加獨立 worktree |
| Workflow 線，Phase 數 = 1；資源派遣；Maintainer 單筆修正；使用者明確要求的單筆小改 | 直接在整合分支 commit |
| 使用者明確指定另一種做法 | 依使用者指定，並記錄於回報 |

Phase 數 >= 2 的 Workflow 線一律視為跨 Session 的線，因為工作可能中斷，由其他 Session 依交接檢查點接手。

Session 已位於 Claude 桌面 app 或其他工具建立的連結工作樹，並在該工作樹登記線時，不依上表另開線分支，該工作樹的分支即線分支（外部工作樹形態）。

### 線分支的判定

線分支一律以工作樹內的線登記判定，不以分支名稱判定。目的是讓分支名稱與 `lineSlug` 不同的工作樹也能被正確辨識，不誤判成未落地或已落地。

| 形態 | 工作樹 | 分支 | 整合分支 | 落地程序第 5 步 |
| --- | --- | --- | --- | --- |
| 建立程序形態 | 「建立程序」建立的 `<repo 根目錄的上一層>\<repo 目錄名>.wt\<lineSlug>` | `feature/<lineSlug>`，upstream 為整合分支 | 線分支的 upstream | 移除工作樹並刪除線分支 |
| 外部工作樹形態 | 其他連結工作樹，例如 Claude 桌面 app 建立的 `.claude\worktrees\<名稱>` | 由建立工作樹的工具命名，通常沒有 upstream | upstream 為本機分支時為 upstream；沒有 upstream 或 upstream 為遠端追蹤分支時，`trunk` 為主分支；`release-flow` 尚無版本標籤時為主分支（見 `references/release-flow.md`「初次發佈前」），其餘停止回報，由使用者指定 | 不移除工作樹、不刪分支 |

1. 以 `git worktree list --porcelain` 列出連結工作樹，主工作樹（第一筆）除外。
2. 某個連結工作樹內 `.local\ai-sessions\handoff\<lineSlug>\line.json` 存在，且其 `line-slug` 欄位等於 `<lineSlug>` 時，該工作樹是本線的線工作樹，其 `branch refs/heads/<名稱>` 列的分支是本線的線分支。工作樹路徑與分支名稱符合上表建立程序形態者為建立程序形態，其餘為外部工作樹形態。
3. upstream 是否為本機分支，以 `git for-each-ref --format="%(upstream)" refs/heads/<線分支>` 判定，輸出以 `refs/heads/` 開頭時為本機分支。`release-flow` 由使用者指定的整合分支，原話記入本線需求摘要「已確定的實作約束」，之後的判定讀回該處；本線沒有需求摘要時，每次需要整合分支時重新請使用者指定。
4. 下列情況停止回報，不擇一使用：同一 `<lineSlug>` 出現在兩個以上連結工作樹；同一工作樹內有兩個以上 `kind` 為 `workflow`（缺少時視同）的 `line.json`；線工作樹為 detached HEAD；線分支是主分支，或名稱以 `release/`、`hotfix/`、`backup/`、`refactor/tidy-` 開頭。最後一項使整合分支、整理分支與備份分支上的 commit 不被當成線分支的 commit，整合分支仍依「當輪授權」表的整合分支規定，整理分支與備份分支依 `references/history-rewrite.md`。
5. 沒有任何連結工作樹登記本線時，本線沒有線分支，依「適用判定」直接在整合分支進行或依「建立程序」建立。

外部工作樹形態不替分支設定 upstream，也不改名。

### 建立程序

由 `workflow-orchestration`「自動推進鏈」第 1 步執行。本程序只建立建立程序形態；外部工作樹形態不執行本程序，同線交接物的複製依 `session-artifacts` skill「work-root 判定細則」的「連結工作樹的交接物」。

1. 確認前置條件：註記有效；目前分支是整合分支（整合分支名稱見模式檔）；`git rev-parse --verify -q refs/heads/feature/<lineSlug>` 沒有輸出；目標路徑不存在。線分支已存在且 `git worktree list --porcelain` 列出對應 worktree 時沿用，視為續行；線分支存在但沒有 worktree 時停止回報。
2. 決定 worktree 路徑為 `<repo 根目錄的上一層>\<repo 目錄名>.wt\<lineSlug>`。放在 repo 之外，也縮短路徑。
3. 建立分支與 worktree。

    ```powershell
    git worktree add --track -b feature/<lineSlug> "<路徑>" <整合分支>
    ```

    `--track` 讓線分支的 upstream 指向整合分支，`git rev-parse --abbrev-ref feature/<lineSlug>@{upstream}` 可讀回整合分支名稱。
4. 確認本機排除：在新 worktree 執行 `git check-ignore -q .local/ai-sessions`，失敗時停止回報，不寫入任何 `.local` 內容。
5. 複製本機資料到新 worktree：`AGENTS.local.md`、`.local\machine.json`（存在時，派工腳本與其測試讀取帳號登記）、`.local\ai-context\`（存在時）、`.local\ai-sessions\handoff\<lineSlug>\`、`.local\ai-sessions\report\<lineSlug>\`。複製後逐檔比對 SHA-256，不一致時停止，以 `git worktree remove "<路徑>"`（不加 `--force`）移除本次建立的 worktree 並回報。`AI-PROFILE` 的讀寫位置依 `ai-profile` skill「區塊格式」判定。該位置是主工作樹那一份時，`AGENTS.local.md` 的複本只供 `AI-PROFILE` 區塊以外的內容使用，線進行中不讀寫複本的區塊。
6. 切換 work-root：該 worktree 根目錄成為本線的 work-root，之後的 `LineContext`、交接檢查點與派遣 `sourceRoot` 都使用新 work-root。主 checkout 的同線目錄保留原樣，不再寫入。
7. 保持線分支不推送。遠端已有同名分支（`git ls-remote --heads origin feature/<lineSlug>` 有輸出）且需要改寫其歷史時，停止並詢問使用者。

### 落地程序

線的這一段工作符合 `rules/claude/20-coordination.md`「授權分類」的落地條件時執行，不需授權。線還有後續工作（例如審查尚未完成）時可留在線分支繼續，待該段完成再落地。落地後的修正，建立程序形態直接在整合分支進行，同樣適用落地條件；外部工作樹形態在同一個線分支繼續，修正完成後再執行一次本程序。線分支、線工作樹、形態與整合分支依「線分支的判定」，由負責落地的協調者執行。第 1、2 步在線工作樹內執行，第 3 步在主 checkout 執行。

1. 對 `<整合分支>..<線分支>` 依 `references/history-rewrite.md`「依主題重整」整理，並通過「commit 粒度檢查」。範圍已符合時不整理，只產生主題表與主題對比對。`generate-commit` skill「Commit 粒度」的初次發佈前例外成立時略過本步，不整理也不執行粒度檢查。是否需要授權依「整理流程」第 1 步的判定，線分支範圍全部尚未推送時不需授權。整理以線分支與整合分支的 merge-base 為基準（該流程的 `rangeBase`），整合分支已前進時不在本步納入上游變更。本步須在第 2 步的 rebase 之前完成。
2. `git merge-base --is-ancestor <整合分支> <線分支>` 的 exit code 為 `0` 時，線分支已包含整合分支，略過本步，直接執行第 3 步。exit code 不是 `0` 時，從整理後的線分支建立整理分支，在整理分支執行 `git -c rebase.updateRefs=false rebase <整合分支>`，以 `references/history-rewrite.md` 第一層「整合上游變更」路徑驗證，通過後依該檔第一層「更新來源分支指標」更新線分支，再依「刪除重整建立的分支」刪除本步建立的分支。發生衝突時依該檔第一層「解衝突路徑」處理。
3. 在主 checkout 先確認 `git branch --show-current` 是整合分支，不是時停止回報，不切換分支，此時主 checkout 可能有進行中的整理。確認後執行 `git merge --ff-only <線分支>`。整合分支已前進而被拒時，重做第 2 步一次；仍被拒時停止回報。主 checkout 含其他線未 commit 的改動時不 stash、不還原，git 因檔案重疊拒絕時停止回報。
4. 歸還本機資料：將 worktree 的 `.local\ai-sessions\handoff\<lineSlug>\`、`.local\ai-sessions\report\<lineSlug>\` 與 `.local\ai-sessions\history\<lineSlug>\` 複製回主 checkout 同路徑，`.local\ai-sessions\backups\` 下的各時間戳目錄複製到主 checkout 的 `backups\` 下（存在者才複製）。這些目錄屬保留性質，第 5 步移除 worktree 時會一併刪除；外部工作樹形態的工作樹在 Session 封存時移除，被 Git 忽略的 `.local` 一併刪除，本步須在線工作樹的 Session 封存前完成。覆蓋前先將主 checkout 的原目錄移到 `.local\ai-sessions\backups\<時間戳>\` 並附一行 `manifest.txt`；`backups\` 下已有同名時間戳目錄時，兩邊逐檔 SHA-256 相同者（外部工作樹形態前次落地已歸還）略過，不同時停止回報，不覆蓋。複製後逐檔比對 SHA-256。檢查點 ref 為 repo 共用，不需歸還。另比對兩邊的 `AGENTS.local.md` 在 `AI-PROFILE` 區塊以外的內容，有差異時列出差異，由使用者決定是否帶回。`AI-PROFILE` 的讀寫位置是主工作樹那一份時，區塊以主工作樹為準，不比對也不帶回；讀寫位置是線工作樹那一份時（repo 沒有主工作樹），區塊一併比對，有差異時同樣列出差異，由使用者決定是否帶回。
5. 建立程序形態執行 `git worktree remove "<路徑>"`（不加 `--force`，有未提交內容時 git 會拒絕，此時停止回報），再執行 `git branch -d feature/<lineSlug>`。外部工作樹形態不移除工作樹，也不刪分支，工作樹屬建立它的 Session，由該工具封存時處理；在回報與跨線全貌文件記為「待封存」。封存後線分支依「刪除已合併與臨時分支」處理。
6. 依 `session-artifacts` skill「還原檢查點」的「檢查點清理」清理本線的檢查點，保留者列入結案報告第 7 區。

## 刪除已合併與臨時分支

符合本節條件的分支，刪除不需授權（`rules/claude/20-coordination.md`「授權分類」第三列）。條件不符的分支、需要 `git branch -D` 的刪除與標籤，仍須使用者當輪授權。整理分支與備份分支依 `references/history-rewrite.md` 第一層「刪除重整建立的分支」，建立程序形態的線分支（依「線分支的判定」）依「落地程序」第 5 步，三者不適用本節。外部工作樹形態的線分支在工作樹封存後，名稱符合「已合併分支」的限制者依本節刪除，其餘刪除須使用者當輪授權。

本節只在 `git-workflow` 註記為 `trunk` 或 `release-flow`，且「主分支判定」得出主分支時適用。註記缺少或無效、專案以 PR 協作，或主分支無法判定時，刪除須當輪授權。

遠端的預設分支以 `git symbolic-ref --short refs/remotes/origin/HEAD` 取得並去掉 `origin/` 前綴，命令失敗時以主分支為預設分支。遠端的核對一律先執行 `git fetch --prune --no-prune-tags origin`，失敗時停止回報；`--no-prune-tags` 使 `fetch.pruneTags` 設定不會刪除尚未推送的本機標籤。

### 已合併分支

可刪的分支限名稱以「分支 type whitelist」的 `feature/`、`fix/`、`refactor/`、`hotfix/` 或 `release/` 開頭者。`release/*` 與 `hotfix/*` 另須 `git rev-parse --verify -q refs/tags/<版號>` 有輸出，版號取自分支名稱；剛建立、尚無 commit 的 release 分支同樣是主分支的祖先，以標籤區分。其他名稱（例如 `staging`、`production`）不適用本節。

本機分支在下列條件全部成立時刪除。

1. 確認名稱符合上列限制、不是主分支，且 `git worktree list --porcelain` 沒有列出 `branch refs/heads/<名稱>`。
2. 確認 `git merge-base --is-ancestor refs/heads/<名稱> refs/heads/<基準>` 的 exit code 為 `0`。基準為主分支；`release-flow` 另含本機尚未打版本標籤的 release 與 hotfix 分支，即線分支落地的目標。
3. 以 `git rev-parse refs/heads/<名稱>` 記下刪除前的 SHA，再執行 `git branch -d <名稱>`。git 拒絕時保留該分支並回報，不改用 `git branch -D`。

遠端分支在下列條件全部成立時刪除。

1. 確認名稱符合上列限制，不是主分支，也不是遠端的預設分支。
2. 確認 `git merge-base --is-ancestor refs/remotes/origin/<名稱> refs/remotes/origin/<主分支>` 的 exit code 為 `0`。遠端沒有主分支時不刪除。
3. 以 `git rev-parse refs/remotes/origin/<名稱>` 記下刪除前的 SHA，依「遠端刪除命令」刪除。

### 臨時遠端分支

本流程為暫時用途推送的遠端分支（例如驗證、交接或備份用）不要求已合併，下列條件全部成立時刪除。

1. 確認來源與用途：同線交接檔或報告記有該分支是臨時分支、它的用途與本流程最後推送的完整 SHA，本 Session 推送臨時分支時當下記入。沒有這筆紀錄的分支不刪除，本 Session 推送的分支也一樣。
2. 確認不是主分支、遠端的預設分支或模式檔的整合分支。
3. 確認 `git rev-parse refs/remotes/origin/<名稱>` 等於紀錄中的 SHA。不相等表示有人另外推送，不刪除。
4. 確認 `git for-each-ref --contains <SHA> refs/heads refs/tags` 有輸出，即本機有分支或標籤包含該 SHA，刪除後不會被 gc 清除，可以推回。
5. 依「遠端刪除命令」刪除。

### 遠端刪除命令

執行 `git push --no-follow-tags --recurse-submodules=check --force-with-lease=refs/heads/<名稱>:<SHA> origin --delete refs/heads/<名稱>`，`<SHA>` 為核對時記下的值。目標寫完整的 `refs/heads/<名稱>`，避免簡稱解析到遠端同名的標籤。遠端已被更新而被拒時停止回報，不重試，也不改用 `--force`。這項 push 只刪除分支，不改寫歷史，不屬「改寫與 force push 邊界」，也不需「push 授權請求」。

### 回報

每個被刪的分支列出名稱、本機或遠端、刪除前的 SHA 與還原命令。本機的還原命令為 `git branch <名稱> <SHA>`，遠端為 `git push --no-follow-tags --recurse-submodules=check origin <SHA>:refs/heads/<名稱>`；遠端的還原屬 push，依「push 授權請求」取得授權。

## Pull Request 規範

本節為使用 PR 協作的專案適用的通用章節。`trunk` 與 `release-flow` 不使用 PR。

- PR 標題與 commit message 的 Header 格式一致：`<type>([scope]): <subject>`。
- **一個 PR 一個目的**：不在同一個 PR 中混合功能新增與重構；變更檔案數建議不超過 20 個，過大應拆分。
- 進行中的工作使用 Draft PR 標示。

### PR 描述模板

```markdown
## Summary
- 變更摘要（1-3 個重點）

## Test Plan
- [ ] 測試項目 1
- [ ] 測試項目 2
```

## Merge 策略

| 策略 | 適用情境 |
| --- | --- |
| 線分支落地（`--ff-only`） | 線分支依「落地程序」落地到整合分支，兩種模式共用 |
| Merge Commit（`--no-ff`） | `release-flow` 的 `release/vX.Y.Z`、`hotfix/vX.Y.Z` 併入 `main`，訊息固定為 `Merge branch '<分支>'` |
| Rebase | 線分支或 release 分支同步整合分支或 `main`；已推送的分支依「改寫與 force push 邊界」 |
| Squash Merge | 僅限 PR 協作專案 |

- 已推送分支的 rebase 與 force push 依「改寫與 force push 邊界」。
- PR 協作專案 Squash 後的 commit message 使用 PR 標題，不使用自動產生的 commit 清單，且須符合 `generate-commit` skill 的規範。

### 分組 commit 與 pre-commit hook 的先後順序

pre-commit hook 會重新產生索引或格式化產物並自行 `git add`。分組 commit 時，被 hook 自動暫存的檔案若仍帶有未暫存的變更，會被掃進當下這一筆 commit，破壞分組邊界。

先確認本 repo 的 pre-commit hook 會自動暫存哪些檔案。含這些檔案的那一組最先 commit。無法把它們集中在同一組時，改為先單獨 commit hook 產物，再依序建立其餘分組。

判定方式為讀取 hook 腳本中的 `git add` 目標，或於第一筆 commit 後以 `git show --stat` 確認實際納入的檔案與預期分組一致。

### 重整後驗證

Rebase 或解衝突完成後，先確認重整後的 commit 數量與專案可用的建置命令。

- 重整後 commit 數不超過 10 且存在可執行建置命令時，逐 commit 執行建置並記錄每筆結果。
- 重整後 commit 數超過 10 時，只驗證最終 commit，並在回報中說明未逐個驗證與原因。
- 沒有建置命令時，改用既有驗證手段；專案也沒有既有驗證手段時，在回報中明寫略過與原因。

## commit 粒度檢查

本節檢查一段歷史的分組是否符合 `generate-commit` skill「Commit 粒度」，產出主題表與主題對比對。零差異 gate 回答內容有沒有遺失，本檢查回答分組是否正確，兩者各自必須通過。

| 時點 | 範圍 |
| --- | --- |
| `references/history-rewrite.md`「整理流程」第 1 步（判定範圍是否已符合） | `<參照>..<S>`，參照依該檔 `rangeBase` 對照表 |
| `references/history-rewrite.md`「整理流程」第 6 步（任何依主題重整之後） | `<rangeBase>..<afterSha>` |
| 「落地程序」第 1 步（線分支落地前；初次發佈前例外成立時略過） | `<整合分支>..<線分支>` |
| 提出 push 授權請求或依指示推送前（各模式，含 `release-flow` 合併後推送 `main`） | 每個待推送分支的 `<遠端追蹤分支>..<分支>`；遠端沒有對應分支時為該分支將推送的全部 commit |
| `release-flow`「合併前流程」第 2 步 | `main..<release 分支>` |

範圍沒有 commit 時略過。範圍含 merge commit 時（例如 `release-flow` 合併後推送 `main`），步驟 1 改用 `git rev-list --reverse --no-merges <範圍>`，merge commit 不列入步驟 2 至 5，另列於主題表下方並寫明合併的分支。沒有 parent 的 commit（初始 commit，或遠端沒有對應分支時的根 commit）沒有較早的 commit 可配對，略過該筆的步驟 2。程序如下。

1. 列出範圍：`git rev-list --reverse <範圍>`，逐筆執行 `git show --name-only --format="%h %s" <SHA>`。
2. 核對行來源：逐筆對 `git diff -U0 -M <SHA>^ <SHA>` 的每個 hunk，舊範圍寫作 `-a,b`（省略 `,b` 時 b 為 1），b 大於 0 時執行 `git blame -l -s -L a,+b <SHA>^ -- <舊路徑>`。來源 commit 位於範圍內且不是該筆時，記錄一對「該筆改寫來源」。blame 命令失敗時判為不通過，回報命令與錯誤，不以略過代替。
3. 核對共用檔案：步驟 1 輸出中被兩筆以上 commit 修改的檔案，逐檔列出是哪幾筆。
4. 產生主題表，每筆 commit 一列。

    | 欄位 | 寫法 |
    | --- | --- |
    | 短 SHA、標題 | 取自步驟 1 |
    | 主題 | 一句話，寫這筆要達成的結果，即功能、修正、重構或整理的目的。commit 標題描述做法時不照抄標題，依 diff 寫出目的。一句話寫不出單一主題時判為含多個主題 |
    | 來源線或 Session | `lineSlug` 或 Session 識別，無法確認時寫「無法確認」 |
    | 對應需求項 | 來源線同線 `requirement-summary.md` 的項目編號，沒有需求摘要時寫「無」 |
    | 與較早 commit 的關係 | 步驟 2 的配對與步驟 3 的共用檔案，各寫一句為何屬不同主題，沒有時寫「無」 |
    | 收完依據 | 僅 push 與發佈時點填寫：審查報告路徑與結論、需求意圖驗收位置（有需求摘要者）；依 Reviewer 必發清單不需審查者寫不發理由；依 `rules/claude/20-coordination.md`「未解事項清單」判定為使用者已接受的未收完主題，寫「使用者接受」並附該節要求的原話與出處。另寫外部審查一項，取下列之一：`外部審查：未命中`、`外部審查：已審（E<編號>，<審查者>，<報告路徑與結論>）`、`外部審查：略過（選派 omitted：<原因>）`；已審的主題再附 `外部審查再評估：` 一行，格式見 `workflow-orchestration` skill `references/external-review.md`「外部審查再評估」 |

    主題表之後列出主題對比對，範圍內每兩筆 commit 都列一對，不依 type 或檔案篩選。每一對寫一行 `<短 SHA> 與 <短 SHA>：<依「Commit 粒度」屬不同主題的理由>`。理由依 `generate-commit` skill「Commit 粒度」的歸屬判定寫出：修正寫兩個缺陷為何不同根因，功能寫兩項功能各自的結果，整理寫兩筆的目的為何無法寫成同一句，ADR 與功能寫 ADR 建立時點早於該功能的實作回收，其他組合寫兩筆各自屬於「Commit 粒度」主題清單的哪一項，以及兩者為何不是同一個主題。只寫改了不同檔案、不同位置或不同做法不算理由。寫不出理由的一對判為主題相同。範圍只有一筆時寫「無」。目的是讓沒有共用檔案、標題措辭或 type 不同的同主題 commit 被逐對比出來。

5. 判定。任一項成立即不通過。
    - 兩筆以上的主題相同。
    - 主題對比對缺少範圍內的某一對，或某對的理由只寫了不同檔案、不同位置或不同做法。
    - 兩筆的對應需求項有交集，而「與較早 commit 的關係」欄沒有寫出兩筆為何屬不同主題，例如在實作回收前已建立的 ADR 與它記錄的功能。
    - 一筆含兩個以上主題。已依「Commit 粒度」標註「例外合併」並附該例外要求的證據者，以及依 `generate-commit` skill「初始 commit」產生的初始 commit 不在此列。
    - 步驟 2 的配對或步驟 3 的共用檔案沒有寫出屬不同主題的說明，或說明沒有指出被改寫的行為何與較早 commit 的主題無關。
    - 僅 push 與發佈時點：某主題的收完依據缺少（含外部審查項與已審主題的再評估行），或最後一輪審查有未閉合的 `Critical` 或 `Major`。依 `rules/claude/20-coordination.md`「未解事項清單」判定為使用者已接受的主題與 finding 不在此列。
6. 不通過時不提出推送，落地前時點不落地。範圍內全部是尚未推送的 commit 時，依 `references/history-rewrite.md`「依主題重整」處理後重做本檢查；範圍含已推送的 commit 時依「改寫與 force push 邊界」。`release-flow` 尚無版本標籤時 `main` 的首次推送，依 `references/release-flow.md`「初次發佈前」壓縮成初始 commit 後重做本檢查；此時才發現某主題的收完依據缺漏時不提出推送，以壓縮保留的備份分支上該主題的 commit 範圍補齊後重做本檢查。其他 `main` 的首次推送（`origin/main` 不存在）在 `references/history-rewrite.md` 的 `rangeBase` 對照表沒有可用的基準，不重整，停止並回報主題表與主題對比對，由使用者決定；其他分支依對照表的 `rangeBase` 重整。通過後把主題表與主題對比對原樣放入 push 授權請求、依指示推送後的回報或發佈授權請求。

步驟 1 至 3 的輸出由 git 計算，步驟 4 須比對的主題對是範圍內的每兩筆。步驟 4 的主題、主題對比對與說明由 Agent 填寫，使用者在授權請求中直接核對。

## 整理流程

整理（歸併、拆分、刪除或重排 commit）的 `rangeBase` 對照表與 8 步程序見 `references/history-rewrite.md`，整理、rebase 與 squash 前讀取。

## 當輪授權

當輪授權指使用者在執行端當輪的直接回覆，或符合 `rules/claude/20-coordination.md`「授權期限」的協調 Session 轉述。轉述授權的判定依 `session-artifacts` skill `references/relayed-authorization.md`。

| 動作 | 可否轉述 | 條件 |
| --- | --- | --- |
| 線分支本機 commit | 可 | 限本線線分支（依「線分支的判定」）的本機 commit。本身不需授權，需求摘要另有授權要求時才需轉述 |
| 線分支 rebase | 可 | 須先建備份分支，一遇衝突就停下；解衝突須新的當輪授權，使用者直接回覆或新的轉述皆可，rebase 的轉述授權不涵蓋解衝突 |
| 線分支的整理、整合分支上整理範圍全部尚未推送時的整理、整合分支落地（含 `merge --ff-only` 與直接在整合分支的 commit） | 不適用 | 本身不需授權。整理範圍是否全部尚未推送，依 `references/history-rewrite.md`「整理流程」第 1 步判定；`release-flow` 尚無版本標籤時 `main` 的壓縮改依 `references/release-flow.md`「遠端分支判定」。含已推送的 commit 時依「改寫與 force push 邊界」。落地須符合 `rules/claude/20-coordination.md`「授權分類」的落地條件。需求摘要另有授權要求時，使用者須在執行端當輪直接授權 |
| 發佈（`release/*`、`hotfix/*` 合併進 `main` 與打標籤，含初次發佈）、force push | 不可 | 使用者須在執行端當輪直接授權 |
| push | 不可 | 使用者須在執行端直接指示，依「push 授權請求」；依「刪除已合併與臨時分支」刪除遠端分支的 push 不需授權 |

「commit 類」授權中，只有線分支本機 commit 適用轉述。

### push 授權請求

- 每次 push 都要有使用者在本 Session 的直接指示，授權不跨分支。依「刪除已合併與臨時分支」刪除遠端分支的 push 除外。使用者主動指示 push 時依 `rules/claude/20-coordination.md`「授權分類」push 條的「指示即推送」，條件全部成立時不提出請求，推送後回報本節請求所附的內容；其餘情況提出授權請求。
- 請求附變更摘要（待推送範圍的「commit 粒度檢查」主題表，每筆 commit 一列，下方附主題對比對；一併推送標籤時另列每個標籤的名稱與 `git rev-parse --verify refs/tags/<標籤>` 取得的物件 ID）、審查結論（審查者、輪數、結論與報告路徑；依 Reviewer 必發清單不需審查時附不發理由；命中 `rules/claude/40-workflow.md`「外部審查條件」的主題另列條件編號、外部審查者與結論或略過原因，以及外部審查再評估一行）、驗證結果（建置與測試命令及其結果；專案沒有可執行的測試或驗證手段時明寫「無可執行測試」）、整理結果（各 commit 的去向；沒有整理時註明），以及未解事項（範圍與重複時的處置依 `rules/claude/20-coordination.md`「授權分類」的 push 條；沒有時寫「無」）。
- 「commit 粒度檢查」不通過時不提出請求，也不依指示推送，依該節第 6 步處置。主題收完才提出請求與推送後修正的處置依 `rules/claude/20-coordination.md`「授權分類」的 push 條。
- 提出請求前須完成的審查與整理依模式檔。
- 執行 push 前重新取得待推送範圍。經授權請求的推送，與請求列出的內容逐筆相同才推送，不同時不推送，重新提出請求；依指示推送時，改以「指示即推送」第 3 項的 (b)、(c)、(d) 與第 5 項核對 tree、標籤物件 ID、尖端與涵蓋範圍（第 3 項的 (a) 已於第一次整理之前核對，範圍已符合而不整理時一併於此時核對），推送來源取自本次核對的整理後尖端 SHA。
  - 分支先以 `git rev-parse --verify refs/heads/<分支>` 取得分支尖端的完整 SHA，再以 `git log <遠端追蹤分支>..<尖端 SHA>` 取得 commit 清單。遠端沒有對應分支時，以該尖端 SHA 將推送的全部 commit 為範圍。
  - 標籤以 `git rev-parse --verify refs/tags/<標籤>` 取得物件 ID，與請求列出的物件 ID 比對；依指示推送時與指示當下記下的物件 ID 比對。標籤一律寫完整的 `refs/tags/<標籤>`，避免簡稱解析到同名的其他 ref。
- 推送分支時以上一步取得的分支尖端 SHA 指定來源，寫成 `git push --no-follow-tags --recurse-submodules=check origin <尖端 SHA>:refs/heads/<分支>`，不寫成 `git push origin <分支>`。commit 清單與推送來源取自同一次取得的尖端 SHA。分支名稱在推送當下才解析，核對之後落地的 commit 會隨同推出；指定 SHA 則只推到核對過的那一筆。推送後以 `git rev-parse <遠端追蹤分支>` 確認遠端位置等於該 SHA。
- 推送標籤時以核對過的物件 ID 指定來源，寫成 `git push --no-follow-tags --recurse-submodules=check origin <物件 ID>:refs/tags/<標籤>`，每個標籤各推一次。
- 上列命令都加 `--no-follow-tags`，使 `push.followTags` 設定不會附帶推出請求沒有列出的標籤。
- 上列命令都加 `--recurse-submodules=check`，使 `push.recurseSubmodules` 設定不會另外推送 submodule 的 commit，同時保留 Git 既有的檢查。Git 因 submodule 的 commit 尚未推送而中止時停止，先在該 submodule 的 repo 另外提出授權請求並完成推送，再重新提出本次請求。這項檢查依本機的 submodule 物件與遠端追蹤 ref 判斷，本機缺少兩者之一時 Git 不檢查，推送成功不代表 submodule 的 commit 已在遠端。

## 改寫與 force push 邊界

| 分支 | 已推送後可否改寫 | 條件 |
| --- | --- | --- |
| 未合併的 `release/*`、`hotfix/*` | 可 | `--force-with-lease`，每次取得當輪授權 |
| `trunk` 的 `main` | 需使用者當輪授權 | 授權涵蓋該次改寫與 force push，每次單獨取得 |
| `release-flow` 的 `main` | 不改寫 | 修正已發佈內容以新 commit 處理 |
| 尚無版本標籤且未推送的 `release-flow` 的 `main` | 不適用（未推送） | 初次發佈時依 `references/release-flow.md`「壓縮成初始 commit」整理為單一 commit，隨初次發佈的當輪授權執行；不發佈而首次推送 `main` 時同樣壓縮，壓縮屬整合分支上尚未推送範圍的整理而不需授權，推送依「push 授權請求」。兩者都不涉及 force push |
| 已合併的 `release/*`、`hotfix/*` | 不改寫 | 版本由標籤保存 |
| 線分支、整理分支、備份分支 | 不推送 | 已被推送時停止並詢問使用者 |
| 缺少或無效註記時的 `main` | 不改寫 | 視同 `release-flow` |

- 每次 force push 都需使用者在執行端當輪直接授權，協調 Session 轉述不適用。一般 push 的授權不涵蓋 force push，授權不跨輪、不跨分支。
- 一律使用 `git push --no-follow-tags --recurse-submodules=check --force-with-lease=<ref>:<遠端預期 SHA> origin <改寫後 SHA>:refs/heads/<branch>`，不使用 `--force`。推送來源以授權請求列出的改寫後 SHA 指定，理由同「push 授權請求」。
- 授權請求固定格式為 `[force push 授權] 分支=<名稱>；遠端目前=<sha>；改寫後=<sha>；備份=<備份分支或 SHA>；理由=<一句話>`。
- lease 失敗（遠端已被更新）時停止回報，不重試，也不改用 `--force`。

## 歷史重整與修正循環三層防護

歷史重整的第一層（重整不變量驗證，含「解衝突路徑」）、第二層（修正回歸驗證）與第三層（固定 `problem-key` 與共同收斂判定）見 `references/history-rewrite.md`，rebase、squash、解衝突與修正循環前讀取。

## 版本標籤

- 使用 Semantic Versioning：`vMAJOR.MINOR.PATCH`（如 `v1.2.3`）。
- 若專案使用 MinVer 或其他自動版本工具，遵循該工具的標籤格式。
- `trunk` 不打標籤。`release-flow` 使用 annotated tag，打在 `main` 的 merge commit；第一個版本標籤打在初次發佈的 commit，細節見 `references/release-flow.md`「初次發佈前」與「合併前流程」。

## Git Hooks 慣例

- Hook 腳本納入版控（放在 `scripts/` 或 `.githooks/` 目錄），透過 `git config core.hooksPath` 或 Husky 等工具統一。
- **不跳過 Hook**：禁止在一般開發流程中使用 `--no-verify`。

## .gitignore 維護

專案初始化時以 `generate-gitignore-by-techstack` skill 產生對應技術棧的 `.gitignore`，新增工具或框架時及時補充排除規則。

範本取不到時，先告知使用者，再使用最小內建清單 `bin/`、`obj/`、`node_modules/`、`.env` 與 `.local/`。
Fallback 完成後不停止派工。
