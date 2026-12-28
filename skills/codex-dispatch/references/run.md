# 單次執行入口（Invoke-CodexRun）

選派入口輸出的 `executor.entry` 為 `scripts/Invoke-CodexRun.ps1` 時依本檔執行，適用審查（`Reviewer`、`Frontend Reviewer`、`Contract Auditor`）、事實校閱、影像產生與測試取證（`test`）。

一次發動是一個 `codex exec` 行程，直接在線工作樹執行。命令在 MXC 沙盒內只能讀取工作目錄、`~\.ai-agents` 與線的報告目錄（影像產生另加選定帳號的 `generated_images`），只能寫入該次執行的輸出目錄，讀不到 `.env`、`.env.*`、`*.pem`、`*.key`、`secrets.*` 與 `auth-state.json`。失敗時整筆重跑，沒有續行。

派遣檔、執行紀錄的狀態與回收見 `dispatch-common` skill。

## 發動

派遣檔依 `dispatch-common` skill `references/run.md`「派遣檔」，`profile` 填選派入口輸出的 `executor.profile`。

1. 執行入口。以背景命令執行，完成時會收到通知，不輪詢。

   ```powershell
   pwsh -NoProfile -File scripts/Invoke-CodexRun.ps1 -DispatchFile "<派遣檔絕對路徑>"
   ```

   入口自行選擇派工帳號，不指定 `CODEX_HOME`。帳號登記讀取主 checkout 的 `.local\machine.json`，在線工作樹發動時結果相同。

   單次執行的總時限預設 1800 秒，需要調整時加 `-TimeoutSeconds <秒>`。等待與終止的規則見「等待與終止」。

### 依 task_type 的差異

入口依 `task_type` 決定下表的差異，其餘流程相同；`role_file` 與 `report_name` 見 `dispatch-common` skill `references/run.md`「依 task_type 的差異」。`task_type` 不在表內時以結束碼 2、`RunTaskTypeUnsupported` 停止，不啟動 Codex。

| `task_type` | 入口的差異 |
| --- | --- |
| `review` | 成功後檢查報告的 Finding manifest，結果在 `final.review_report_check`；prompt 以「審查者:」行標明實際執行者 |
| `factcheck` | 在 `exec` 前加 `--search`；不做 manifest 檢查，`final.review_report_check` 為 `null` |
| `generate` | 選定帳號的 `<CODEX_HOME>\generated_images` 列為可讀（不存在時入口先建立）。影像先產在該處，`## 任務` 要求 Codex 複製到輸出目錄，並在報告逐一列出影像檔名；不做 manifest 檢查 |
| `test` | 只接受檔位 `test`；命令沙盒維持唯讀，操作與取證只經檔位設定檔掛上的 MCP 工具；見「測試取證（test）的 Codex 入口」 |

`profile` 與 `task_type` 綁定：`test` 只接受檔位 `test`，其他類型不接受這個專屬檔位，不符時以結束碼 2、`RunTaskProfileMismatch` 停止，不啟動 Codex。

### 測試取證（test）的 Codex 入口

測試取證的分工、派遣檔與回收見 `dispatch-common` skill `references/run.md`「測試取證（test）」。本節只收 Codex 入口的部分。`playwright` 與 `flaui-mcp` 只在檔位 `test` 掛上，其他類型不載入。

- 檔位設定檔：登錄表 `codex-test` 的 `profileSettings.mcpServers` 產生 `[mcp_servers.*]` 表，核准模式固定 `approve`（`codex exec` 的核准政策為 `never`，未設定時 MCP 工具被拒），以 `enabled_tools` 只開放需要的工具。`flaui-mcp` 的指令路徑因機器而異，不進產生檔，由帳號目錄 `config.toml` 以 `enabled = false` 提供，`Setup-AIGlobalConfig.ps1` 從 Codex Desktop 的 `config.toml` 只讀取單行字串的 `command` 與 `startup_timeout_sec` 後追加；帳號沒有 `config.toml`、讀不到或編碼不明（非 UTF-8、含 NUL）、來源的 `command` 格式無法確定時，Setup 不寫檔並計入阻塞。帳號缺少時入口以結束碼 2、`CodexMcpConfigMissing` 停止，訊息列出重跑 Setup 的命令。
- 輸出落點：入口對 Codex 行程設定 `PLAYWRIGHT_MCP_OUTPUT_DIR` 為該次輸出目錄，自動命名的截圖與頁面快照存入其中。`## 任務` 與 prompt 要求網頁截圖不指定檔名，指定檔名的截圖會寫到工作目錄根，`<execution_root>\.playwright-mcp` 不納入來源雜湊，入口在啟動前後各記一次該目錄的檔案狀態，`mcp_stray_output.exists` 為 `true` 且 `files` 列出檔名時，表示這些檔案是本次新增或變動的殘留；先前就存在且沒變動的檔案不算。列舉失敗（例如子目錄沒有存取權限）時派遣照常完成，`mcp_stray_output.state` 為 `indeterminate`、`exists` 為 `null` 並附 `error`，回收時人工檢查該目錄。
- 桌面截圖：入口在 prompt 要求以 `savePath` 存成輸出目錄下的 `desktop-<序號>.png`，擷取方式與採用條件見 `dispatch-common` skill `references/run.md`「測試取證（test）」。檔案由 MCP 伺服器在命令沙盒外寫入，路徑只由 prompt 約束，回收時依同節「回收」以事件串流核對。
- 網路邊界：命令沙盒內連不到本機服務，API 呼叫與資料回查由 Claude 端執行，不派 `test`。

## 結果

入口在 stdout 輸出一份 JSON，並以結束碼表示結果。人員可讀的診斷訊息在 stderr。

| 結束碼 | `status` | 意義 | 處置 |
| --- | --- | --- | --- |
| 0 | `success` | Codex 正常結束且報告存在 | 進入 `dispatch-common` skill `references/run.md`「回收」。`error` 非空時表示健康狀態檔寫入失敗，不影響本次結果，把訊息回報使用者 |
| 1 | `failed` 或 `rejected` | 執行失敗（含逾時，執行紀錄的 `failure_reason` 為 `timeout`），或服務端拒絕時已有進度且入口不換帳號（見「帳號」） | 讀 `final.stderr_path` 與 `final.events_path` 判斷原因後整筆重跑。`failure_reason` 為 `dispatch-changed` 時依 `dispatch-common` skill `references/run.md`「回收」處置 |
| 1 | `stopped`，或沒有 JSON 輸出 | 執行紀錄或成本列寫入失敗，或入口發生未預期的錯誤 | 讀 stderr 的錯誤訊息；報告若已產生仍保留在輸出目錄，排除原因後重跑 |
| 2 | `stopped` | 派遣檔無效或引用的路徑不合格 | 依 `error.details` 列出的每個路徑與原因修正派遣檔 |
| 2 | `stopped` | `error.code` 為 `CodexProfileDrift`：實際要使用的帳號的檔位設定檔與主 checkout 的產生檔不一致（內容不同或連結指向他處），或產生檔與登錄表不一致 | 逐行貼到 pwsh 執行 `error.message` 列出的修正命令（重跑 `Update-CodexProfiles.ps1`、重跑 Setup 或移走帳號目錄內的一般檔案後重建連結），再重跑。入口沒有啟動 Codex，也沒有改任何檔案 |
| 2 | `stopped` | `error.code` 為 `CodexMcpConfigMissing`（`test`）：帳號目錄 `config.toml` 缺少檔位 `test` 需要的 MCP 伺服器 command | 以 pwsh 執行 `error.message` 列出的 Setup 命令後重跑。入口沒有啟動 Codex，也沒有改任何檔案 |
| 3 | `stopped` | 非 Windows、找不到 codex，或 MXC 不可用 | 回報使用者，不改用其他沙盒 |
| 4 | `stopped` | 沒有登記帳號、全部帳號不可用，或候選帳號都被服務端拒絕 | 見「帳號」 |

`attempts` 列出每一次嘗試。換帳號後的每次嘗試各有自己的執行紀錄、輸出目錄與成本列。`final` 指向最後一次嘗試的報告、紀錄、最後訊息、事件流與 stderr。`attempts[].model` 與 `final.model` 是該次嘗試實際使用的 model，`final.model_source` 為 `primary`（檔位的主要 model）或 `fallback`（備援 model）。`fallback` 只在結束碼 4 時有值，內容見「帳號」。

入口在每次嘗試結束時重算派遣檔雜湊，與啟動時讀取派遣檔的雜湊比對，結果寫入執行紀錄的 `dispatch_file.sha256_end` 與結果 JSON 的 `final.dispatch_changed`、`attempts[].dispatch_changed`。派遣檔被改動或已讀不到（`sha256_end` 為 `null`）時 `dispatch_changed` 為 `true`；該次嘗試原本會判為成功時改為 `failed`，`failure_reason` 為 `dispatch-changed`，報告留在輸出目錄，其他結果維持原判定。帳號健康記錄依服務端的回應處理，不受此改判影響。

執行紀錄的 `timeout_seconds` 與 `turn_end_grace_seconds` 是該次實際套用的總時限與回合結束寬限（秒），在 Codex 啟動前寫出的紀錄初稿就有值，執行中即可讀取。

執行紀錄的 `limit_reset_raw` 與 `limit_reset_local` 只在 `rejection_kind` 為 `usage-limit` 且服務端訊息含「try again at <月> <日>, <年> <時:分> AM/PM」時有值，其餘為 `null`。`limit_reset_raw` 是訊息中的原始時間字串，`limit_reset_local` 是解析後的 ISO 8601 時間。訊息不含時區，入口視為執行機器的本地時間，因此 `limit_reset_local` 帶本機時區位移。月名、日期、時間無法依這個格式解析時兩欄皆為 `null`，不影響拒絕判定、換帳號與結束碼。加入這兩個欄位之前產生的紀錄沒有它們，面板讀到時視為沒有重設時間。訊息不指出是哪一種額度視窗，兩欄只記錄服務端給的重設時間。`limit_reset_local` 晚於記錄當下時，入口以它作為該帳號 usage-limit 健康記錄的到期時間，見「帳號」。

每次嘗試的檔案位於 `<report_line_root>\runs\`：輸出目錄 `<runKey>\`、`<runKey>.record.json`、`<runKey>.events.jsonl`、`<runKey>.stderr.txt`、`<runKey>.last-message.md`。

## 等待與終止

- 事件流與 stderr 在執行中即時寫入檔案，可以在執行中讀取進度。
- 超過總時限（`-TimeoutSeconds`）時，入口終止整棵 Codex 行程樹，結果為 `failed`，`failure_reason` 為 `timeout`，執行紀錄的 `terminated_by_entry` 為 `timeout`。
- 事件流的最後一個事件為 `turn.completed` 且最後訊息檔非空之後，Codex 行程 60 秒內仍未結束時，入口終止行程樹，執行紀錄的 `terminated_by_entry` 為 `after-turn-end`。結果依報告判定，與正常結束相同，報告存在且格式合格即為成功，不需要重跑。
- 行程由入口終止時，執行紀錄的 `exit_code` 是終止所致的值，不作為判定依據。
- 入口本身被強制終止時，Codex 行程不會隨之結束，紀錄沒有結果。狀態與處置見 `dispatch-common` skill `references/run.md`「執行紀錄的狀態」。

## 沙盒內的 git

入口對 Codex 行程設定 `GIT_CONFIG_GLOBAL=NUL` 與 `GIT_CONFIG_NOSYSTEM=1`，沙盒內的 git 不讀全域與系統設定。沙盒不授權使用者家目錄的 `.gitconfig`，未設定時 git 在讀取設定檔時整個失敗。

沙盒內只使用以 commit 或 tree 為對象的 git 命令。需要工作樹或索引的命令在沙盒內結果不可靠，在主 checkout 與連結 worktree 都會以 `fatal: this operation must be run in a work tree` 失敗。

| 可用 | 不使用 |
| --- | --- |
| `git rev-parse`、`git log`、`git show <rev>:<path>`、`git diff <rev> <rev>`、`git ls-tree` | `git status`、`git diff --cached`、`git diff`（比對工作樹）、`git diff HEAD`、`git ls-files -m`、`git ls-files -o` |

execution root 的 git 資料常位於 execution root 之外：連結 worktree 在主 checkout 的 `.git\worktrees\<name>` 與 `.git`，submodule 在 superproject 的 `.git\modules\<name>`，repository 的子目錄在 repository 根目錄的 `.git`。入口啟動 Codex 前在沙盒外以 `git rev-parse --show-toplevel --git-dir --git-common-dir` 解析這些目錄。`.git` 是指標檔時先確認它們指回 repository 根目錄（連結 worktree 看 git-dir 內的 `gitdir` 檔，submodule 看 `core.worktree`），再把不在 execution root 之下者加入唯讀範圍，執行紀錄的 `permission.read_roots` 會列出它們。部分執行環境的沙盒拒絕 git 切換目錄，沙盒內的 git 也會把 repository 判為他人擁有而拒絕使用，因此入口依型態對 Codex 行程設定下表的環境變數。解析或驗證失敗時入口印出警告，照常啟動。

| execution root | 加入唯讀範圍 | 環境變數 |
| --- | --- | --- |
| 主 checkout 根目錄 | 無 | 無 |
| 連結 worktree 根目錄 | git-dir、common-dir | 無 |
| submodule 根目錄 | `.git\modules\<name>` | `GIT_DIR`、`GIT_WORK_TREE` |
| 主 checkout 的子目錄 | 主 checkout 的 `.git` | `GIT_CONFIG_COUNT`、`GIT_CONFIG_KEY_0`、`GIT_CONFIG_VALUE_0`，把主 checkout 根目錄設為 `safe.directory` |
| 連結 worktree 或 submodule 的子目錄 | 同其根目錄 | `GIT_DIR`、`GIT_WORK_TREE`，`GIT_WORK_TREE` 為其根目錄 |

沙盒是否允許 git 切換目錄依執行環境而定（本機曾實測拒絕，codex-cli 0.179.0 實測允許），拒絕時 execution root 底下的目錄也一樣，`git -C <目錄>` 會失敗。設定 `GIT_DIR` 時，所有 git 命令都作用於 execution root 的 repository，`git -C <目錄>` 即使成功也只改變工作目錄，對其他 repository（含 execution root 內的巢狀 repository）須以 `--git-dir=<git 目錄> --work-tree=<工作樹目錄>` 明確指定，prompt 多一行說明這件事。父行程已設定 `GIT_DIR` 或 `GIT_WORK_TREE` 時，入口印出警告，上表的環境變數一律不設定，唯讀範圍照常加入。已設定 `GIT_CONFIG_COUNT` 時，`safe.directory` 接在既有索引之後；預定使用的索引已有 `GIT_CONFIG_KEY_<n>` 或 `GIT_CONFIG_VALUE_<n>` 時，同樣印出警告且不設定環境變數。

execution root 是子目錄時，沙盒可經由 git 讀到 execution root 以外的已追蹤內容與歷史，機密樣式的拒絕規則不涵蓋 git 物件。

審查（`review`）需要的工作樹盤點檔由入口在沙盒外產生，見 `dispatch-common` skill `references/run.md`「工作樹盤點檔」。

沙盒內的 git 可能於 stderr 印出無法存取使用者層級 git 設定的 warning，結束碼為 0 時不算失敗，以結束碼判定成敗。

## 帳號

- 入口依登記順序選第一個可用帳號。已登入、該檔位的設定檔存在，且檔位的主要 model 或任一備援 model 未被記為該帳號不支援，三項都成立，且該帳號沒有未過期的 usage-limit 記錄，才算可用。全部帳號都不可用、其中有帳號只因 model 被記為不支援時，入口取這些帳號中記錄時間最早者以主要 model 實際嘗試一次；全部帳號都只因 usage-limit 記錄不可用時不嘗試，直接以 `CodexAccountsAllUnavailable` 回報，不啟動 Codex。
- 備援 model 取自登錄表該檔位的 `profileSettings.fallbackModels`。帳號的主要 model 已被記為不支援時，入口以 `-c model=<備援 model>` 改用第一個未被記為不支援的備援 model，其餘設定沿用檔位設定檔。
- 服務端拒絕且尚無任何進度時，拒絕原因為 model not supported 者改試同一帳號的下一個 model，其餘原因改試下一個帳號。同一帳號的同一個 model 不重送。
- 已有進度後才被拒絕、原因為額度用完（`usage-limit`）或未授權（`unauthorized`）時，入口在下一個帳號整筆重跑，不接續前一次的進度。未授權只在終局失敗訊息本身判為未授權（本文含 401、Unauthorized 或 Unauthorised 字樣，stderr 的時間戳與 ERROR 前綴不算）時才換帳號；過程中其他錯誤行出現的未授權字樣（例如連網搜尋被目標網站拒絕）與逾時，以結束碼 1 回報。`test` 已操作過受測對象，不換帳號，以結束碼 1 回報。其餘拒絕原因已有進度時同樣以結束碼 1 回報。
- 拒絕原因為 usage-limit 時，不論是否已有進度、任務類型為何，入口都把該帳號寫入健康狀態檔（`machine.json` 同目錄的 `codex-account-health.json`），記錄有效期間入口與選派入口都略過該帳號的全部檔位。到期時間取拒絕訊息附的重設時間，訊息沒有可解析的重設時間或該時間不晚於記錄當下時為 1 小時後。model not supported 的記錄維持 24 小時，只略過該帳號、檔位與 model 的組合；檔位設定檔讀不到主要 model 時，記錄不含 model，該記錄略過該帳號在該檔位上的全部 model。派工成功時，入口清除該帳號的 usage-limit 記錄與該組合的 model not supported 記錄。寫入失敗不影響派遣結果，每次失敗在 stderr 輸出診斷。最後一次嘗試的寫入失敗、且入口沒有其他錯誤（例如 `CodexAccountsExhausted`）時，結果 JSON 的 `error.code` 為 `CodexAccountHealthWriteFailed`；有其他錯誤時以該錯誤為準。
- 帳號重新訂閱或額度提前恢復時，執行 `pwsh -NoProfile -File scripts\Clear-CodexAccountHealth.ps1` 清除健康記錄，`-Account <名稱,名稱>` 只清指定帳號，`-WhatIf` 只列出將清除的項目。入口與選派入口都接受 `-NowUtc <ISO 8601 時間>`，以指定時間判定記錄是否有效，供測試與診斷使用。
- 拒絕原因為未授權時，PowerShell 版重新登入命令原文轉給使用者。命令在結果 JSON 的 `attempts[].relogin_command`（每次嘗試各一個）與 `final.relogin_command`（最後一次嘗試），其餘嘗試為 `null`，stderr 不輸出。
- 帳號因登入檔缺少或為空而被略過時，分兩種情形。全部帳號都被略過、結束碼為 4 時，含重新登入命令的略過摘要寫在 `error.message`，stderr 輸出同一則訊息，命令原文轉給使用者。仍有可用帳號時，入口只在 stderr 列出被略過帳號的名稱與原因代碼，沒有重新登入命令，結果 JSON 的 `attempts` 與 `final` 也只含實際嘗試的帳號。
- 結束碼 4 且 `error.code` 為 `CodexAccountsAllUnavailable` 或 `CodexAccountsExhausted` 時，入口已以該檔位的執行者離線呼叫選派入口，結果在 `fallback`：`unavailable_executor` 是不可用的執行者 id，`selection` 是選派入口的輸出原文。以 `selection.dispatchLine` 作為判定行，依 `selection.status` 與 `executor-selection` skill「狀態處置」處置；`review` 由入口以 `-Tags external-review` 重新選派，`factcheck` 照常重新選派；選出外部執行者時沿用同一份派遣檔並把 `profile` 改為入口對照表指定的欄位，依其派工 skill 發動（對照見 `executor-selection` skill「承接者用語與入口對照」）；`review` 的 `selection.status` 為 `omitted` 時略過外部審查，依 `rules/claude/40-workflow.md`「外部審查條件」註明。`test` 只做瀏覽器與桌面的 MCP 臨場操作，入口以 `-Tags browse` 重新選派，`selection` 選出外部執行者時依其派工 skill 另寫派遣檔發動，沒有可用的外部執行者時改由 Claude 執行者承接，依 `executor-selection` skill「Claude 測試取證者派生契約」的「瀏覽器與桌面操作」另寫派遣檔發動。`fallback` 只在這兩個錯誤碼有值，`CodexAccountsNotRegistered`、`RunMachineConfigUnresolved` 等其他結束碼 4 的錯誤沒有 `fallback`。`fallback.selection` 的處置不取代重新登入命令的回報：帳號因登入失效被略過時，命令仍依上列各項轉給使用者。`fallback` 為 `null` 時，改以 `-Offline <執行者 id>` 手動呼叫選派入口。下一次新的派工不帶 `-Offline`，由選派入口依健康狀態檔略過記錄有效期間的 Codex 執行者，記錄到期後恢復選 Codex。
- 選定帳號後、啟動 Codex 前，入口只讀比對實際要使用的帳號目錄內該檔位的設定檔與主 checkout（`machine.json` 所在 repo）的產生檔（內容相同，CRLF 與 LF 視為相同；若是連結必須指向該產生檔），並確認產生檔等於登錄表預期內容。不一致時以結束碼 2、`CodexProfileDrift` 停止，不改檔，不跳到下一個帳號。換帳號後對新的候選帳號在使用前同樣比對，未使用的候選帳號不一致不阻擋。檔位設定檔的來源是登錄表 `profileSettings`，產生與連結方式見 README「Codex 派工環境」的檔位設定。
- 入口不做專案信任預檢，也不自動補信任。

## 成本列

入口在每次嘗試結束時對同線 `cost-ledger.md` 追加一列 `事件`，含被服務端拒絕而沒有用量的嘗試。成本列寫入失敗（結束碼 1、`stopped`）時該次嘗試沒有成本列。一條線的成本以 `scripts/Get-LineCost.ps1` 計算。帳號與拒絕種類寫在備註欄，格式為 `exit=…;result=…;task=…;account=…;rejection=…;usage=…`。協調者不需為這些嘗試手寫列。

## 重跑

審查的重跑先依 `dispatch-common` skill `references/run.md`「回收」表與 `executor-selection` skill `references/dispatch-outcomes.md`「審查者的未完成」判定是否為審查者計次，計次與換人的操作見 `workflow-orchestration` skill `references/review-procedures.md`「審查者未完成的計次與換人」。重跑使用同一份派遣檔與同一個 `dispatch_slug`，入口以時間戳與隨機碼區分每次執行，不會覆寫前一次的輸出。逾時的執行已由入口終止並寫入結果，直接重跑。主 Agent 手動終止背景命令時，入口隨之消失而 Codex 行程可能仍在執行，紀錄為 `pending`（待判定），依 `dispatch-common` skill `references/run.md`「執行紀錄的狀態」的處置重跑，子行程結束前不重派。
