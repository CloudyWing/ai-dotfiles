# 單次執行入口（Invoke-AgyRun）

選派入口輸出的 `executor.entry` 為 `scripts/Invoke-AgyRun.ps1` 時依本檔執行，適用審查（`review`）、事實校閱（`factcheck`）、Demo 起草（`design`，限帶 `uiux` 標籤的任務）、影像產生（`generate`）與測試取證（`test`，瀏覽器與桌面的 MCP 臨場操作）。

一次發動是一個 `agy -p` 行程，不自動重試，失敗時整筆重跑。agy 不寫入任何檔案、不執行任何命令，最終回答由入口存成報告檔；Demo 檔、影像與桌面截圖也由入口取得後寫入，見「依 task_type 的差異」。

派遣檔、執行紀錄的狀態與回收見 `dispatch-common` skill，回收三態見其 `references/collect.md`「回收三態判定」。

## 發動

1. 寫派遣檔。依 `dispatch-common` skill `references/run.md`「派遣檔」，agy 入口的差異如下。
   - `profile` 填選派入口輸出的 `executor.id`（例如 `agy-review`），不填 Codex 檔位名稱。不是登錄表內 antigravity 執行者的 id 時以結束碼 2、`RunDispatchFileInvalid` 停止；該執行者不受理 `task_type` 時以結束碼 2、`RunTaskProfileMismatch` 停止。
   - `task_type` 只能是下表列出的類型，其他類型以結束碼 2、`RunTaskTypeUnsupported` 停止。`test_context_file` 與 `external_urls` 只在 `test` 時選填，寫法見 `dispatch-common` skill `references/run.md`「測試取證（test）」，其他類型出現時以結束碼 2、`RunDispatchFileInvalid` 停止。
2. 執行入口。以背景命令執行，完成時會收到通知，不輪詢。

   ```powershell
   pwsh -NoProfile -File scripts/Invoke-AgyRun.ps1 -DispatchFile "<派遣檔絕對路徑>"
   ```

   單次執行的總時限預設 1800 秒，需要調整時加 `-TimeoutSeconds <秒>`；入口同時以 `--print-timeout` 把時限傳給 agy。

### 依 task_type 的差異

`review` 與 `factcheck` 的 prompt 要求 agy 不寫任何檔案、不執行任何命令，以最終回答作為完整報告，由入口存成 `report_name`。角色規則檔要求執行端自行寫入報告或執行自驗命令的條文（例如 `reviewer.md` 要求以 `scripts/Test-CodexReviewReport.ps1` 自驗報告）改由入口承擔。入口寫入報告檔，`review` 另由入口檢查 Finding manifest。

`role_file` 與 `report_name` 見 `dispatch-common` skill `references/run.md`「依 task_type 的差異」。

| `task_type` | 入口的差異 |
| --- | --- |
| `review` | prompt 要求先以讀檔工具讀完 `~\.ai-agents\instructions.md`；入口在啟動前寫出 `worktree-inventory.md`；成功後檢查報告的 Finding manifest，結果在 `review_report_check` |
| `factcheck` | prompt 要求先讀完 `instructions.md`；agy 以內建的網路搜尋查證，不做 manifest 檢查 |
| `design` | prompt 要求先讀完 `instructions.md`；以 `--json-schema` 取得 `files`（相對 Demo 根目錄的 `path` 與 `content`）與 `summary`。入口驗證路徑與大小（副檔名限 `.html`、`.css`、`.js`、`.json`、`.svg`、`.md`，最多 20 檔、合計 2 MiB）後寫入 `<work-root>/.local/ai-sessions/ui-demo/<dispatch_slug>/`，目錄已存在時先備份到 `backups/`，`summary` 存成報告檔。`## 任務` 開頭的固定行依 `workflow-orchestration` skill「需求確認後的分派」第 4 點 |
| `generate` | agy 以影像子代理產生影像，存在 agy 對話目錄；入口成功後把檔頭與副檔名相符的影像複製到輸出目錄的 `images`，沒有影像時 `failure_reason` 為 `image-missing` |
| `test` | prompt 要求先讀完 `instructions.md`；cwd 為輸出目錄下的 `workspace`。入口依登錄表 `agy-test` 的 `mcpServers` 寫出 `workspace\.agents\mcp_config.json`，伺服器名稱為 `aia-<登錄表名稱>`；`flaui-mcp` 的指令以唯讀方式取自主 checkout `.local\machine.json` 的 `mcp_commands.flaui-mcp`（由 `scripts\Register-McpServer.ps1 -FlaUI` 寫入），取不到時不啟用該伺服器並記在 `attempt.mcp_servers_unavailable`。網頁截圖與快照落在輸出目錄的 `playwright`，桌面截圖由入口依步驟編號從 agy 對話目錄收集到 `screenshots`。MCP 呼叫統計在 `attempt.mcp_tool_calls`，欄位見 `dispatch-common` skill `references/run.md`「測試取證（test）」 |

`design` 的目的地由 `report_line_root` 推得，`report_line_root` 結尾不是 `\.local\ai-sessions\report\<line_slug>` 時以結束碼 2、`RunDemoDestinationInvalid` 停止。

## 唯讀策略

入口以三道防線使 agy 不寫入專案、不執行命令。agy 的 `--sandbox` 在 Windows 沒有可觀察的效果，入口不使用；也不傳 `--dangerously-skip-permissions`。

1. 每次固定傳 `--mode plan`。
2. 每次在輸出目錄寫入 `agy-settings.json`（內容 `{"permissions":{"deny":["write_file(*)","command(*)"]}}`），以 `--settings` 注入。注入的 deny 規則優先於全域 allow 規則。`test` 另在同一份檔案加入 `permissions.allow`，內容為 `agy-test` 登錄表 `enabledTools` 逐項展開的 `mcp(aia-<名稱>/<工具>)`；agy 經 MCP 開啟網頁前另檢查 `execute_url(<主機>:<port>)`，headless 執行時沒有放行就拒絕，入口因此從派遣檔全文找出 scheme 為 `http` 或 `https`、主機為 `127.0.0.1` 或 `localhost` 且寫出 port 的網址，逐一加入 `execute_url(<主機>:<port>)`，只放行這些主機與 port 的組合，加入的規則記在執行紀錄的 `url_allow_rules`。派遣檔 `external_urls` 列出的網站另各加一條 `execute_url(<主機>:443)`，填寫條件見 `dispatch-common` skill `references/run.md`「測試取證（test）」。agy 的比對涵蓋該主機的子網域，沒有只限單一主機的寫法；點連結與頁面轉址不經這項檢查。入口在 prompt 要求不開啟子網域與範圍外的連結；內文提到但沒有列入 `external_urls` 的網站不放行。本機網址沒有寫 port 者與 `file:` 網址也不放行，因為只寫主機的規則會放行該主機的所有 port。受測網址因此須以含 scheme 與 port 的完整網址寫在派遣檔，例如 `http://127.0.0.1:8765/`。入口不分段落，引用或排除句中寫出的本機完整網址也會放行，不想放行的本機位址不寫成完整網址；Demo 這類靜態頁面先依 `browser-smoke` skill「驗證流程」第 2 步以本機 http 服務提供，不以 `file://` 派給 agy。派遣檔填 `test_context_file` 時另加該檔的單檔 `read_file(<絕對路徑>)`，不把所在目錄加入 `--add-dir`，同目錄的其他檔案不因此開放。agy 的 `read_file` 拒絕規則無法依檔名樣式比對（只有 `read_file(*)` 生效，且優先於單檔 allow），入口因此不依機密樣式拒讀，登入狀態檔以位置隔離在可讀範圍之外（見 `session-artifacts` skill「測試環境資料檔」）；deny 規則不變，其他 MCP 伺服器與工具仍被拒。`execution_root` 位於連結 worktree 且該類型要求讀 `instructions.md` 時，入口另對主工作樹根目錄下存在的 `AGENTS.local.md` 與 `.local\ai-context\csharp-style-project.md` 各加一條 `read_file(<絕對路徑>)`，使執行端能依 `instructions.md` §2「Config Hierarchy」讀到本機層；加入的規則記在執行紀錄的 `read_allow_rules`。agy 只讀得到 cwd、`--add-dir` 與 allow 規則列出的檔案。
3. 啟動前讀取 `~\.gemini\antigravity-cli\settings.json` 與 `~\.gemini\config\config.json` 的 `permissions.allow`，含寫入類規則（`write_file(`、`command(`、`unsandboxed(`，以及目標不在唯讀已知工具清單的 `mcp(`）或無法辨識的規則時，以結束碼 3、`AgyPermissionRulesUnsafe` 停止，不啟動 agy。`error.details` 列出每一條規則，由使用者移除後重跑；`scripts\Setup-AIGlobalConfig.ps1 -Check` 的 `agy-permissions` 項目也會指出。

agy 只寫入自己的狀態目錄 `~\.gemini`，入口不把它視為改動。`test` 的截圖與快照由 MCP 伺服器在 agy 行程之外寫入。prompt 要求網頁截圖不指定檔名，檔案落在輸出目錄的 `playwright`；落到工作區 `workspace\.playwright-mcp` 的檔案記在 `attempt.mcp_stray_output`。

## 結果

入口在 stdout 輸出一份 JSON（schema `ai-agents.agy-run-result.v1`），並以結束碼表示結果，診斷訊息在 stderr。`attempt` 是本次執行的內容，含 `report_path`、`record_path`、`stderr_path`、`output_path`、`model`、`effort`、`result`、`failure_reason`、`permission_skip_signal`、`permission_denied_targets`、`source_changed`、`dispatch_changed` 與 `review_report_check`，依類型另含 `demo` 或 `images`。

| 結束碼 | `status` | 意義 | 處置 |
| --- | --- | --- | --- |
| 0 | `success` | agy 正常結束且報告存在 | 進入「回收」。`attempt.health_error` 非空時表示健康記錄寫入失敗，不影響本次結果，把訊息回報使用者 |
| 1 | `failed` | 執行失敗，原因在 `attempt.failure_reason`（見下表） | 依原因處置後整筆重跑 |
| 1 | `stopped`，或沒有 JSON 輸出 | 執行紀錄或成本列寫入失敗，或入口發生未預期的錯誤 | 讀 stderr；報告若已產生仍保留在輸出目錄，排除原因後重跑 |
| 2 | `stopped` | 派遣檔無效或啟動前檢查不合格 | 依 `error.code` 與 `error.details` 修正派遣檔 |
| 3 | `stopped` | 找不到 agy（`AgyNotInstalled`）、全域設定含寫入類 allow 規則（`AgyPermissionRulesUnsafe`），或 `test` 時全域 `~\.gemini\config\mcp_config.json` 已有同名的 `aia-` 伺服器（`AgyMcpNameConflict`） | 回報使用者，不改用其他設定 |
| 4 | `rejected` | 服務端拒絕（`AgyRejectedByService`，`attempt.rejection_kind` 為 `usage-limit` 或 `model-not-supported`） | 見「健康記錄與改派」 |

| `failure_reason` | 意義 | 處置 |
| --- | --- | --- |
| `timeout` | 超過總時限，入口已終止行程樹；或 agy 自身的 `--print-timeout` 到期（`finished_reason` 為 `print_timeout`） | 直接重跑，或加大 `-TimeoutSeconds` |
| `launch-failed` | 入口無法啟動 agy 行程 | 讀 `<runKey>.stderr.txt`，排除原因後重跑 |
| `agent-error` | agy 回報的 `status` 不是成功，且錯誤不屬服務端拒絕或未登入 | 讀 `<runKey>.stderr.txt` 與 agy 原始輸出 `<runKey>.output.json`，排除原因後重跑 |
| `nonzero-exit` | agy 以非零結束碼結束，且沒有命中前列各項 | 同 `agent-error` |
| `permission-skipped` | agy 嘗試的動作被權限規則拒絕而沒有完成（結束碼為 0 也判為失敗），訊號在 `attempt.permission_skip_signal`，被拒的目標在 `attempt.permission_denied_targets`（格式 `<工具>(<目標>)`，stderr 也逐行列出；目標取自工具步驟的錯誤訊息，只命中其他訊號時為空陣列，改讀 `<runKey>.output.json`） | 依被拒的工具處置後重跑。寫檔、執行命令，或 `test` 放行清單以外的 MCP 工具：修正 `## 任務`，不要求這些動作。`read_file`：目標在 cwd 與 `--add-dir` 以外，把執行端需要的內容改放進 `required_reads` 可讀到的位置，或在 `## 任務` 寫明不讀該檔。`execute_url`：受測網址沒有以含 port 的完整網址（`http://` 或 `https://` 加 `127.0.0.1` 或 `localhost` 與 port）寫在派遣檔時補上；目標為使用者指定的網站時，補填 `external_urls` 後重跑，不能填入該鍵的網站（`http`、含 port 或 IP）交給下一位執行者；目標為 `file:` 時改以本機 http 服務提供受測頁面；目標為其他網站時修正 `## 任務`，不要求開啟 |
| `response-empty`、`output-invalid` | 沒有可用的回答或結構化輸出 | 重跑 |
| `unauthorized` | agy 未登入或登入失效 | 把 `attempt.relogin_hint` 轉給使用者，登入後重跑 |
| `source-changed` | 執行期間目標物件被改動 | 處置見 `dispatch-common` skill `references/run.md`「回收」 |
| `dispatch-changed` | 執行期間派遣檔被改動：入口結束時重算的雜湊與啟動時不同，或派遣檔已讀不到（`attempt.dispatch_changed` 為 `true`，執行紀錄 `dispatch_file.sha256_end` 為重算值或 `null`）。只在原本會判為成功時記為此值，報告留在輸出目錄，`design` 的 Demo 檔與 `generate` 的影像不寫出 | 處置見 `dispatch-common` skill `references/run.md`「回收」 |
| `demo-empty`、`demo-path-invalid`、`demo-locked` | `design` 沒有 Demo 檔、路徑或大小不合格，或目的地正被另一次執行寫入 | 前兩者修正 `## 任務` 後重跑；`demo-locked` 等另一次執行結束後重跑 |
| `image-missing`、`image-copy-failed` | `generate` 沒有取得影像，常見於影像模型暫時沒有容量 | 重跑；連續發生時依「健康記錄與改派」改派 |

每次執行的檔案位於 `<report_line_root>\runs\`：輸出目錄 `<runKey>\`（含報告與 `agy-settings.json`）、agy 的原始輸出 `<runKey>.output.json`（stream-json，每行一個事件，工具步驟的參數與錯誤訊息都在其中）、`<runKey>.record.json`、`<runKey>.stderr.txt`。執行紀錄沿用 schema `ai-agents.codex-run-record.v1`，`executor_platform` 為 `antigravity`。紀錄的 `processes` 以入口本身為 `owner`、agy 行程為 `child`，狀態值、取得狀態的命令與 `pending`（待判定）的處置見 `dispatch-common` skill `references/run.md`「執行紀錄的狀態」。

## 回收

審查與事實校閱的回收依 `dispatch-common` skill `references/run.md`「回收」，結果欄位讀 `attempt.*`。報告 `## 總覽` 第一行的審查者或執行者必須與 prompt 標明的一致，即登錄表的 `display` 加該次的 model 與 effort（格式為 `<display> <model> <effort>`）。

- `design`：讀報告與 `attempt.demo`，以本機 http 服務提供 Demo 目錄後在瀏覽器開啟（依 `browser-smoke` skill「驗證流程」第 2 步），雙擊 `file://` 開啟的情境列為人工確認項目，依 `uiux` skill「Demo 驗收」與 `workflow-orchestration` skill「Design 與 Demo 驗收」驗收。agy 只寫入 `ui-demo/<dispatch_slug>/`，其他位置的改動視為越界。
- `generate`：確認 `attempt.images` 列出的影像都在輸出目錄的 `images` 內且非空，影像品質由人判斷，收下後把影像複製到派遣要求的落點。
- `test`：依 `dispatch-common` skill `references/run.md`「測試取證（test）」的回收項，結果欄位讀 `attempt.*`。`mcp_tool_calls.attribution` 為 `stream`（取自 agy 的事件串流）時視同有紀錄。`mcp_tool_calls.failed` 不為 0 時報告須逐筆說明，報告沒有說明時以輸出檔的事件串流確認失敗的工具與錯誤訊息。`attempt.mcp_servers_unavailable` 非空時，該伺服器負責的驗收條件屬環境成因，依 `executor-selection` skill `references/dispatch-outcomes.md`「派工後的殘餘工作」第 1 項處理。

## 健康記錄與改派

- 服務端以額度用完（`usage-limit`）或 model 不支援（`model-not-supported`）拒絕時，入口把該執行者寫入 `machine.json` 同目錄的 `agy-health.json`。usage-limit 記錄的到期時間取拒絕訊息附的重設時間，沒有時為 1 小時後；model-not-supported 為 24 小時後。記錄有效期間，選派入口以略過理由 `agy-health` 略過執行者，到期後自動恢復：usage-limit 略過全部 antigravity 執行者（agy 只有一個登入帳號），model-not-supported 只略過 model 相同的執行者。派工成功時入口清除 usage-limit 記錄與同 model 的 model-not-supported 記錄；派遣檔在執行中被改動而改判為 `dispatch-changed` 時，服務端已正常回應，同樣清除。
- 結束碼 4 時入口已以該執行者離線呼叫選派入口，結果在 `fallback.selection`。以 `selection.dispatchLine` 作為判定行，依 `selection.status` 與 `executor-selection` skill「狀態處置」處置；選出有 `executor.profile` 的外部執行者時改依其派工 skill 發動（對照見 `executor-selection` skill「承接者用語與入口對照」），沿用同一份派遣檔並把 `profile` 改為 `selection.executor.profile`；`review` 的改選以 `-Tags external-review` 呼叫選派入口，`selection.status` 為 `omitted` 時略過外部審查，依 `rules/claude/40-workflow.md`「外部審查條件」註明，不改由 Claude 補審；`test` 的選派結果為 Claude 執行者時沿用同一份派遣檔，把 `profile` 改為 `test` 並刪除 `test_context_file` 鍵（Claude 取證者不使用帳密，登入依 `executor-selection` skill「登入測試邊界」），`scripts/Write-ClaudeRunRecord.ps1` 只接受 Codex 檔位，依 `executor-selection` skill「Claude 測試取證者派生契約」派出。`test` 的改選以 `-Tags browse` 呼叫選派入口，依輸出的 `candidates` 順序，沒有可用的外部執行者時為 Claude 執行者。
- 額度提前恢復或已更換訂閱時，執行 `pwsh -NoProfile -File scripts\Clear-AgyHealth.ps1 -All` 清除全部記錄，`-ExecutorId <id,id>` 只清指定執行者，`-WhatIf` 只列出將清除的項目。
- `agy usage` 可查詢 agy 的額度，入口與選派入口不讀取它；額度數值不參與派工判定。

## 成本列

入口在每次執行結束時對同線 `cost-ledger.md` 追加一列 `事件`，備註欄的 `account` 為 `agy`。一條線的成本以 `scripts/Get-LineCost.ps1` 計算，協調者不需手寫列。

## 重跑

審查的重跑先依 `dispatch-common` skill `references/run.md`「回收」表與 `executor-selection` skill `references/dispatch-outcomes.md`「審查者的未完成」判定是否為審查者計次，計次與換人的操作見 `workflow-orchestration` skill `references/review-procedures.md`「審查者未完成的計次與換人」；結束碼 1 的 `timeout` 與報告無效同樣先判定再重跑。重跑使用同一份派遣檔與同一個 `dispatch_slug`，入口以時間戳與隨機碼區分每次執行，不會覆寫前一次的輸出。`design` 重跑會覆寫同一個 Demo 目錄，覆寫前入口先備份。入口被強制終止時 agy 行程不會隨之結束，紀錄為 `pending`（待判定），依 `dispatch-common` skill `references/run.md`「執行紀錄的狀態」的處置重跑，子行程結束前不重派。
