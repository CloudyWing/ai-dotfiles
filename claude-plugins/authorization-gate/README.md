# authorization-gate

Claude Code plugin，在 Bash 與 PowerShell 工具執行命令之前，對不容易復原的動作跳出確認框。確認框由使用者回答，沒有按下同意時命令不執行。

受檢查的是推送、相依性安裝與刪除三類命令，其他命令照常執行。

## 安裝

`scripts/Setup-AIGlobalConfig.ps1` 會安裝並啟用此 plugin。已開啟的 Session 執行 `/reload-plugins` 後生效。

## 推送

直接執行 `git push`（含 `--force`、`--delete`、`--dry-run` 與 `git subtree push`）一律拒絕。推送改經 `scripts/Invoke-GatedPush.ps1`，分兩步。

1. 檢查。核對分支、標籤與未解事項清單，通過時印出 planId。

   ```powershell
   pwsh -NoProfile -File ~/.ai-agents/scripts/Invoke-GatedPush.ps1 -Check -Ref main
   ```

2. 單獨執行檢查印出的 `-ConfirmPlan` 命令。確認框列出遠端、每個分支與標籤的完整 SHA，以及遠端還沒有的 commit；推送標籤時另列出標籤指向的 commit。每份 commit 清單最多列 30 筆，超過時註明其餘筆數，完整清單看檢查步驟的輸出。同意後推送的是框內 SHA 所代表的內容。

   ```powershell
   pwsh -NoProfile -File ~/.ai-agents/scripts/Invoke-GatedPush.ps1 -ConfirmPlan <planId>
   ```

同一條工作線不能同時列在 `-Line` 與 `-ExcludeLine`。檢查之後遠端的分支或標籤被別人變動、刪除或搶先建立時，推送會失敗。

`-ConfirmPlan` 只接受上面這個寫法，串接其他命令、重新導向或以變數帶入內容都會拒絕。檢查之後分支或遠端有變動時同樣拒絕，需要重新檢查。

一次確認框只能用於一次推送，而且 2 小時內有效。超過時間、已經用過或重新檢查後，需要重新跳框。

另外兩種用法如下。

| 目的 | 參數 |
| --- | --- |
| 刪除遠端分支 | `-Check -DeleteBranch <分支>` |
| 改寫遠端歷史 | `-Check -Ref <分支> -AllowRewrite -Backup <分支或 SHA> -Reason <一句話>` |

刪除已合併的工作分支與有紀錄的臨時分支不跳框。遠端的推送位址與讀取位址不同時一律跳框。刪除完成後會印出還原命令；本機的同名分支指向另一個版本時，命令會先把它改名為 `backup/<名稱>-<SHA>` 再建立分支。

## 相依性安裝

新增、移除與更新套件的命令會跳出確認框，涵蓋 npm、pnpm、yarn、dotnet、pip、uv、winget、choco、scoop、PowerShell Gallery、PackageManagement（`Install-Package` 等）與 Playwright。沒有列出個別套件的整批更新或修復（例如 `dotnet workload repair`、`uv tool upgrade --all`、`pipx upgrade-all`、`choco upgrade all`、`npm dedupe`、`pnpm prune`）與 `playwright uninstall` 也會跳框。套件管理器自身的說明與版本查詢（`--help`、`-h`、`-?`、`/?`、`--version`）不跳框；`--` 之後或交給所執行工具的引數不算，winget 的 `-h` 代表靜默安裝，仍照安裝命令判定。依鎖定檔或專案宣告還原（例如 `npm ci`、`dotnet restore`、`uv sync --frozen`）不跳框；還原時另外指定非本機路徑的來源會跳框，安裝命令指定兩個以上的來源也會跳框。下載範本後執行的 `npm create`、`npm init <名稱>`、`pnpm create`、`yarn create`，以及 `npm audit fix`、`pnpm audit --fix` 同樣跳框。`pipx install` 與 `pipx uninstall` 視同 pip。`npx` 一類的命令在本機 `node_modules` 找不到已安裝的執行檔或 scoped 套件時跳框。`yarn <名稱>` 是 `package.json` 的 `scripts` 時不跳框。

確認框按同意只放行該次命令。同一批套件需要多次安裝時，可以先登記同意清單。登記本身會跳出確認框，列出適用的專案目錄與每一項。

```powershell
pwsh -NoProfile -File ~/.ai-agents/scripts/Register-InstallApproval.ps1 -Items 'nuget|Dapper|2.1.66|default;npm|vue|3.5.13|default' -Line <工作線名稱>
```

每一項是「工具|名稱|版本|來源」。版本寫確切版本，移除套件寫 `remove`；來源 `default` 表示專案或工具的既有設定。工具可用的值為 `npm`、`nuget`、`dotnet-tool`、`dotnet-template`、`dotnet-workload`、`pip`、`winget`、`choco`、`scoop`、`psgallery`、`playwright`。pnpm 與 yarn 的套件登記為 `npm`。

帶帳號密碼或查詢字串的來源網址不能登記，認證放在套件管理器既有的設定。確認框中的網址會遮住帳號密碼與查詢字串。來源網址比對時只有協定與主機不分大小寫。

清單由同一個 repo 的所有工作樹共用，依命令實際執行的目錄（含 `--prefix`、`--dir`、`--cwd`、`--directory`、`--project` 與 `dotnet add <專案>` 指定的位置）判定屬於哪一個 repo，看不出目錄時不套用清單。指定 `-Line` 時，清單在該工作線結案或移除後失效；沒有指定時 24 小時後失效。版本沒有寫明的安裝命令一律跳框。

## 刪除

下表的情況會跳出確認框。

| 命令 | 跳框條件 |
| --- | --- |
| `rm`、`rmdir`、`unlink`、`Remove-Item` 與其別名 | 目標是直接寫出的絕對路徑，而且不在暫存目錄內，清單與 `@('…','…')` 陣列逐項判定。PowerShell 由管線傳入目標時，看管線前段寫出的絕對路徑 |
| `git tag -d` | 一律 |
| `git branch -D` | 分支名稱不是 `backup/` 或 `refactor/tidy-` 開頭 |
| `git stash drop`、`git stash clear` | 一律 |
| `git reset --hard` | 有未提交的已追蹤改動、會覆寫未追蹤的檔案、目標版本是變數，或無法確認（含要比對的路徑超過 500 個） |
| `git worktree remove --force` | 工作樹有未提交或未追蹤的檔案，或無法確認 |

暫存目錄指系統暫存目錄、Bash 的 `/tmp/` 與任何 `.local/ai-sessions/scratch/` 之下的內容。

## 已知限制

- 只看 Bash 與 PowerShell 工具的命令文字。腳本檔內部、git alias、`gh`、GitHub MCP 工具與 `git send-pack` 的動作看不到。
- 間接執行的命令不判定，例如 `eval`、`xargs`、`git submodule foreach`、`find -delete`、執行檔寫成變數，以及經管線傳給 shell 的內容。
- `uvx`、`uv tool run` 與 `pipx run` 在隔離環境執行工具，不跳框。`yarn workspaces foreach` 與 `yarn workspaces run` 之後的命令不判定。
- 刪除的目標是變數或相對路徑時不跳框。`git reset --hard` 與強制移除工作樹的目錄寫成變數時也不跳框；目錄因為 `popd`、`pushd +1`、`pushd -n`、`cd -` 或 `cd +` 而推算不出來時跳框。
- 網址的密碼含未編碼的 `/`、`?` 或 `#` 時，密碼可能顯示在確認框，登記安裝清單時也可能不被拒絕而寫入清單檔，因為依網址語法那不是帳號密碼。
- `popd +1` 或 `popd -n` 之後再 `popd`，以及 `pushd -n` 之後的 `cd -`，推算的目錄可能與實際不同，`git reset --hard` 會檢查到別的目錄。
- 強制移除工作樹時，被 Git 忽略的檔案（例如 `.local/`）不列入檢查。
- 目標版本只改了檔名大小寫時，Windows 上的 `git reset --hard` 可能多跳一次框。
- 同一個命令中前段才產生的改動，`git reset --hard` 與移除工作樹的檢查看不到。
- `claude -p` 等無法顯示確認框的執行方式，需要確認的命令會直接被拒絕。

## 停用與恢復

在自己的終端機執行，已開啟的 Session 再執行 `/reload-plugins`。

```powershell
claude plugin disable authorization-gate@ai-agents-local
claude plugin enable authorization-gate@ai-agents-local
```

停用期間推送入口因為沒有確認框而不會執行推送，可自行在終端機使用 `git push`，或以文字同意後由 Agent 執行。例外是停用前 2 小時內跳出確認框但沒有執行的那一份通過紀錄，它仍可推送一次；重新檢查會讓它失效。重新執行 Setup 會再啟用此 plugin，`Setup-AIGlobalConfig.ps1 -Check` 會把停用列為不符。

攔截程式出錯時，含上述三類關鍵字的命令會被拒絕，其他命令照常執行。`%LOCALAPPDATA%\ai-agents\` 下的推送紀錄與安裝清單可以直接刪除，影響只有需要重新檢查或再確認一次。
