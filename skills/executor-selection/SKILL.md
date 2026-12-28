---
name: executor-selection
description: '派工執行者選派：替任務標註類型、旗標與標籤，呼叫 Select-DispatchExecutor.ps1 依執行者登錄表選出執行者，並處理離線改派、執行者轉移與交接單。Use when 需要判定派工執行者、標註任務、發動選派入口、處理外部執行者離線或執行者轉移時。'
audience: agent
dispatch: inline
policy.allow_implicit_invocation: true
---

# 派工執行者選派

本 Skill 把「這份工作交給誰」交給資料與腳本判定。執行者清單、受理類型、能力標籤、條件、排序值、優先條件、未完成次數上限與備援 model 只存在登錄表 `scripts/dispatch/executor-registry.json`，選派由 `scripts/Select-DispatchExecutor.ps1` 執行。本 Skill 定義標註語意、入口用法、各狀態的處置與執行者轉移的交接單。是否進入登錄表判定、不派清單、下限三題與小型修改例外由 `rules/claude/30-dispatch.md`「派工判準」規定。

## 使用時機

- 讀取本 Skill 的時點為工作已通過 `rules/claude/30-dispatch.md` 的不派清單與下限三題，需要由主 Agent 以外的執行者處理時。
- 確認選出外部執行者後，依「承接者用語與入口對照」的入口對照表載入其派工 skill 走資源派遣；選出 Claude 執行者時不經派工 skill。
- 修改登錄表或選派入口時，依「擴充登錄表」執行。

## 任務標註

主 Agent 依工作內容標上下列項目，再呼叫選派入口。標註錯誤由入口以結束碼 2 拒絕，不自動修正。

### 類型

| `type` | 內容 |
| --- | --- |
| `edit` | 修改專案原始檔（含測試碼）與批次改檔；文件最終編輯（結案前文件同步）以 `E=否`、`T=否` 標註（見 `workflow-orchestration` skill `references/doc-sync.md`） |
| `survey` | 盤點、跨檔取證、診斷指令、單元測試與建置的執行及回報、文件一致性檢查（結案前文件同步）。不修改專案原始檔 |
| `design` | 設計起草：`Architect` 起草 `design.md`、`Prototyper` 起草 Demo 畫面。不修改專案原始檔。畫面設計評估與 Demo 起草加標籤 `uiux`，由 Demo 起草執行者承接（順序見 `candidates`，沒有可用者時由 Claude 執行者承接）；不帶 `uiux` 的 `design` 由 Claude 執行者承接。Claude 執行者在 `design` 的先後以 `-Describe` 的 `orderByType` 為準 |
| `test` | 煙霧驗證的取證，例如 `integration-verify`、`browser-smoke`、`desktop-smoke`、`api-smoke` 的操作與擷取 |
| `generate` | 影像產生 |
| `factcheck` | 事實校閱、事實查核與上網查證 |
| `review` | 審查，含 `Reviewer`、`Frontend Reviewer`、`Contract Auditor`。三者依選派結果與「承接者用語與入口對照」發動。預設由 Claude 審查者承接，深審帶 `deep-audit`，外部審查帶 `external-review`，見「審查的標註」 |

### 旗標

旗標只決定執行者是否受理，不描述能力。各類型必填的旗標由登錄表 `types.<type>.requiredFlags` 決定，類型未要求的旗標不得提供。

| 旗標 | 為真的條件 |
| --- | --- |
| `E`（範圍已列舉） | 全部目標檔案與修改位置可於派工前以絕對路徑與符號逐一列出 |
| `T`（需要測試循環） | 符合任一項即為真。修改行為邏輯或修 bug；新增或調整測試；預期驗證命令需執行超過 1 次。純機械展開（重新命名、搬移、格式、樣板、對映表套用、註解補齊）且驗證至多 1 次者為假 |

Workflow 的判定單位為 `design.md` 的 Phase。E=是代表該 Phase 的每條 T-code 皆含動詞、完整檔案路徑與修改位置；T 另計 Checkpoint 需執行建置或測試命令超過 1 次的情形（靜態 Grep、檔案比對與結案 gate 的建置與測試各一次不計）。

### 標籤與優先條件

任務的條件分兩種。必要條件不符合的執行者直接排除；優先條件只影響候選的先後，未滿足的執行者仍可被選中。

- 必要條件：受理該類型、旗標符合執行者的 `when`，以及硬能力。硬能力以 `-Tags` 傳入，與該類型的 `impliedTags` 取聯集後，必須是執行者能力的子集。
- 優先條件：該類型在登錄表宣告的 `preferred`，任務可用 `-Prefer` 依重要性追加。值為硬能力標籤。
- 類型特徵 `skippable`：登錄表在類型上宣告，表示這類工作沒有可選候選時可以不做。沒有候選時入口回傳 `omitted`，不回傳 `stopped` 或 `needs-user-decision`。未宣告視為否。
- 類型特徵 `skippableWhenTags`：登錄表在類型上宣告的硬能力標籤陣列。任務的有效標籤與它有交集時，該次任務視同 `skippable`。`review` 宣告 `external-review`，使外部審查在沒有可選候選時為 `omitted`，內部審查仍為 `needs-user-decision` 或 `stopped`。
- 執行者的 `maxIncompleteByType`：依類型覆寫該執行者的未完成次數上限，未宣告的類型用頂層 `maxIncomplete`。`sonnet` 在 `review` 為 1，使輕審未完成 1 次即改選 `opus`。
- 執行者的 `orderByType`：依類型覆寫該執行者的排序值，只用於該類型的候選排序。`opus` 在 `design` 排在 `sonnet` 之前。

| 標籤 | 種類 | 意義 |
| --- | --- | --- |
| `write` | 硬能力 | 修改專案原始檔。`.local/ai-sessions/` 下的報告與暫存不算。只允許 `edit` 使用 |
| `build-test` | 硬能力 | 執行建置與測試命令 |
| `web` | 硬能力 | 上網查證 |
| `browse` | 硬能力 | 操作瀏覽器，含登入流程。只允許 `test` 使用 |
| `desktop-control` | 硬能力 | 控制 Windows 桌面程式、擷取桌面截圖。只允許 `test` 使用 |
| `image-gen` | 硬能力 | 產生影像 |
| `uiux` | 硬能力 | 畫面設計評估與 Demo 起草，用於 `design`。登錄表以 `onlyForTags` 宣告的執行者只在任務帶這個標籤時入選 |
| `external-review` | 硬能力 | 外部審查，只允許 `review` 使用。外部審查者以 `onlyForTags` 宣告，只在任務帶這個標籤時入選 |
| `deep-audit` | 硬能力 | 深審，只允許 `review` 使用。只有 `opus` 帶這個標籤 |

標籤詞彙合計 9 個，已達上限。

### 審查的標註

層級的判定依 `rules/claude/40-workflow.md`「審查者判定」與「外部審查條件」，標註如下。

| 層級 | 標註 | 出貨登錄表的候選 |
| --- | --- | --- |
| 深審 | `-Type review -Tags deep-audit -Label 深審` | `opus` |
| 輕審 | `-Type review -Label 輕審` | `sonnet`、`opus` |
| 外部審查 | `-Type review -Tags external-review -Label 外部審查` | 外部審查者，沒有可選候選時為 `omitted` |

## 選派入口

```powershell
pwsh -NoProfile -File scripts/Select-DispatchExecutor.ps1 -Type <type> `
  [-E <true|false>] [-T <true|false>] [-Tags <標籤,標籤>] [-Prefer <條件,條件>] `
  [-Offline <執行者 id,執行者 id>] `
  [-Incomplete <執行者 id:次數,執行者 id:次數>] [-Label <說明>] [-RegistryPath <路徑>] `
  [-MachineConfigPath <machine.json 路徑>] [-NowUtc <ISO 8601 時間>] [-Describe]
```

- 以逗號連接 `-Tags`、`-Prefer`、`-Offline` 與 `-Incomplete` 的多個值，不含空白，例如 `-Offline <執行者 id>,<執行者 id>`。`pwsh -File` 與同一行程 `&` 呼叫都適用這個寫法。以空白分隔時，多餘的值會成為位置參數，入口以結束碼 2、錯誤碼 `SelectorParameterBinding` 拒絕。
- 傳入 `-Incomplete` 的次數為 0 至 999 的整數，同一 id 只能出現一次（重複時即使次數相同也以 `SelectorIncompleteInvalid` 拒絕）。上限 999 與登錄表 `maxIncomplete` 的上限相同。
- 輸出 stdout 單一 JSON 物件（schema `ai-agents.executor-selection.v1`），欄位含 `status`、`executor`、`unmetPreferences`、`candidates`、`skipped`、`requiresUserDecision`、`reason`、`considered`、`dispatchLine` 與 `handlingReference`（派工未完成、被拒絕或離線時要讀取的處置規則，路徑相對於 `~/.ai-agents`）。Claude 執行者的 `executor` 含 `model` 與 `selfRepair`（驗證失敗時可否自行修正重跑）；Codex 執行者的 `executor` 含 `profile` 與 `entry`，`entry` 的值為該執行者使用的入口腳本；Antigravity 執行者的 `executor` 含 `model`、`effort` 與 `entry`（`scripts/Invoke-AgyRun.ps1`），派遣檔的 `profile` 填 `executor.id`。
- 輸出 `dispatchLine` 原文作為本輪的 `[派工]` 判定行，不自行改寫。該行格式為 `[派工] 交給 <執行者顯示名>：<做什麼>，<條件的白話說明>`，選中者未滿足優先條件或有執行者被略過時，於行尾以分號附白話說明，對照見「判定行的白話對照」。`type`、`E`、`T` 只用於標註與 JSON 欄位，不出現在判定行。
- 查詢 `-Describe` 取得登錄表目前的類型、旗標需求、優先條件、未完成次數上限與執行者，不做選擇。
- 選派入口無副作用，讀取登錄表、Codex 帳號健康狀態檔與 agy 健康狀態檔，不寫檔、不呼叫網路、不查額度。前者由 `Invoke-CodexRun.ps1` 寫入，後者（`agy-health.json`）由 `Invoke-AgyRun.ps1` 寫入，選派入口只讀；未完成次數由呼叫端傳入，入口不保存。
- 健康狀態檔位於 `machine.json` 同目錄。未指定 `-MachineConfigPath` 時，入口解析主 checkout 的 `.local\machine.json`，從線工作樹呼叫也讀主 checkout 那一份；解析不到、檔案不存在或內容無效時視為沒有記錄。輸出的 `labels.health` 記錄實際讀取的路徑與狀態。`-MachineConfigPath` 與 `-NowUtc` 供測試與診斷指定。

選擇演算法如下，結果由輸入、登錄表、帳號健康狀態檔與現在時間決定。

1. 過濾出候選：受理該類型、能力涵蓋有效標籤、`when` 全部符合的執行者。
2. 排序候選：依有效優先條件逐項比較，滿足者在前；第一項相同再比下一項，全部相同時排序值小者在前，排序值取執行者在該類型的 `orderByType`，未宣告時為 `order`。結果輸出為 `candidates`。
3. 依序略過 `-Offline` 列出者（理由 `offline`）、檔位在全部登記帳號上都不可用的 Codex 執行者（理由 `account-health`，附 `kinds` 與 `until_utc`；帳號有未過期的 usage-limit 記錄，或檔位的主要 model 與全部備援 model 都有未過期的 model not supported 記錄，該帳號才算不可用）、agy 健康記錄有效期間內的 Antigravity 執行者（理由 `agy-health`，附 `kinds` 與 `until_utc`；usage-limit 記錄略過全部 Antigravity 執行者，model-not-supported 記錄只略過 model 相同者），以及 `-Incomplete` 次數達該執行者在該類型的上限者（`maxIncompleteByType` 的值，未宣告時為登錄表 `maxIncomplete`；理由 `incomplete-limit`），第一位未被略過者為選中者。被略過者輸出為 `skipped`。
4. 有選中者時為 `selected`。選中者未滿足的優先條件輸出為 `unmetPreferences`。
5. 沒有選中者時：沒有候選為 `stopped`（`no-eligible-executor`）；候選全部被略過且至少一位是因未完成次數達上限為 `needs-user-decision`，其餘被略過者可以是離線；全部只因離線被略過為 `stopped`（`offline`）；至少一位因帳號健康記錄被略過、且沒有因未完成次數被略過者為 `stopped`（`account-health`），其餘被略過者可以是離線；沒有因帳號健康記錄被略過、而至少一位因 agy 健康記錄被略過者為 `stopped`（`agy-health`）。因未完成次數被略過者與因帳號健康記錄被略過者並存時，依未完成次數判定為 `needs-user-decision`。類型宣告 `skippable`，或任務的有效標籤與類型的 `skippableWhenTags` 有交集時，上述五種情形一律為 `omitted`，`reason` 不變。

### 判定行的白話對照

`dispatchLine` 由選派入口依下表組出，登錄表未列的類型與旗標以原名顯示。

| 項目 | 判定行寫法 |
| --- | --- |
| `edit` | 改檔 |
| `survey` | 盤點取證 |
| `design` | 設計起草 |
| `test` | 測試取證 |
| `generate` | 產生影像 |
| `factcheck` | 事實查核 |
| `review` | 審查 |
| `E` 為真、`T` 為假 | 範圍已列明、不需建置測試 |
| `E` 為真、`T` 為真 | 範圍已列明、需要建置測試 |
| `E` 為假、`T` 為假 | 範圍需自行探索、不需建置測試 |
| `E` 為假、`T` 為真 | 範圍需自行探索、需要建置測試 |
| 狀態 `selected` | `交給 <執行者顯示名>` |
| 狀態 `needs-user-decision` | `需你決定，目前沒有可交付的執行者` |
| 狀態 `omitted` | `不執行，沒有可用的執行者，這項工作可以不做` |
| 狀態 `stopped` | `停止，沒有可用的執行者` |
| 略過理由 `offline`、`incomplete-limit` | `已略過 <id>（離線）`、`已略過 <id>（未完成次數已達上限）` |
| 略過理由 `account-health` | `已略過 <id>（帳號額度用完，記錄至 MM/dd HH:mm 到期）`；只有 model-not-supported 時寫「帳號不支援檔位 model」，兩者皆有時寫「帳號額度用完或不支援檔位 model」 |
| 略過理由 `agy-health` | `已略過 <id>（Antigravity 額度用完，記錄至 MM/dd HH:mm 到期）`；只有 model-not-supported 時寫「Antigravity 不支援該 model」，兩者皆有時寫「Antigravity 額度用完或不支援該 model」 |

範例：`[派工] 交給 <執行者顯示名>：改檔，範圍已列明、不需建置測試`。有 `-Label` 時，說明置於動詞之前，例如 `[派工] 交給 <執行者顯示名>：P3 重構，改檔，範圍需自行探索、需要建置測試`。

主 Agent 自己做時不呼叫入口，判定行為 `[派工] 自己做（<原因>）：<一句話理由>`，原因為下列三種之一。

| 原因 | 適用 |
| --- | --- |
| `需要對話脈絡` | 命中 `rules/claude/30-dispatch.md` 的不派清單 |
| `小改動` | 三題全否、符合小型修改例外，或符合 `rules/claude/30-dispatch.md`「畫面驗證」第 2 項 |
| `難以交代清楚` | 工作需要對話脈絡、無法寫成任務標註，且不會污染主 Agent context；或符合同檔「畫面驗證」第 3 項 |

### 狀態處置

| 狀態 | 結束碼 | 主 Agent 處置 |
| --- | --- | --- |
| `selected` | 0 | Claude 執行者以 Agent 工具派生，`model` 取自 `executor.model`；外部執行者依「承接者用語與入口對照」的入口對照表載入其派工 skill，讀取 `references/run.md` 並以派遣檔發動，`profile` 取自該表指定的欄位。`skipped` 非空時在報告或回報註明原應承接者 |
| `needs-user-decision` | 10 | 類型未宣告 `skippable` 且任務標籤未命中 `skippableWhenTags`，候選全部不可選，且至少一位是因未完成次數達上限被略過；其餘候選可能是離線，不代表也達到上限。停止該任務，依 `skipped` 的理由分開回報：`incomplete-limit` 者附未完成紀錄與證據，`offline` 者附服務端拒絕的證據，由使用者決定 |
| `omitted` | 21 | 類型宣告 `skippable` 或任務標籤命中 `skippableWhenTags`（外部審查），且沒有可選候選（全部離線、未完成次數達上限，或沒有執行者受理）。這項工作不執行，協調者依自己的判斷續行，不向使用者提問，也不改由其他執行者頂替；回報註明未執行與 `skipped` 的原因 |
| `stopped` | 22 | 回報使用者，附 `reason` 與已查範圍，不以其他執行者頂替硬能力 |
| 標註無效 | 2 | 依 stderr 錯誤碼修正標註後重新呼叫 |
| 登錄表無效 | 3 | 停止派工，回報錯誤碼與登錄表路徑 |

## 承接者用語與入口對照

條文描述誰來承接時只使用下表用語。讀者只讀條文即可知道承接者的判定條件，具體人選由選派入口輸出的 `candidates`、`executor` 與 `-Describe` 得知。

| 用語 | 判定條件（登錄表欄位） |
| --- | --- |
| Claude 執行者 | `platform` 為 `claude`，沒有 `entry`，以 Agent 工具派生 |
| 外部執行者 | `platform` 不為 `claude`，有 `entry`，經入口腳本發動 |
| Claude 審查者 | Claude 執行者，且 `accepts` 含 `review`；內部審查的承接者 |
| 外部審查者 | 外部執行者，且 `accepts` 含 `review`；只承接帶 `external-review` 的外部審查 |
| 外部測試取證執行者 | 外部執行者，`accepts` 含 `test`，`tags` 含 `browse` 或 `desktop-control`，只以 MCP 工具臨場操作 |
| Demo 起草執行者 | `accepts` 含 `design`，且 `onlyForTags` 含 `uiux` |
| 候選順序 | 選派入口輸出的 `candidates`。優先條件滿足者在前，其餘依排序值（`orderByType`，未宣告時為 `order`）由小到大 |
| 下一位 | 略過離線、健康記錄與未完成次數達上限者之後，`candidates` 中的下一位 |

選出的執行者依下表載入派工 skill，這是兩者對應的唯一來源。

| `executor.entry` | 載入的派工 skill | 派遣檔 `profile` 填的值 |
| --- | --- | --- |
| `scripts/Invoke-CodexRun.ps1` | `codex-dispatch` | `executor.profile` |
| `scripts/Invoke-AgyRun.ps1` | `agy-dispatch` | `executor.id` |
| 無（Claude 執行者） | 不載入，以 Agent 工具派生，`model` 取自 `executor.model` | 不適用 |

寫法規則如下。

- 條文以上表用語說明承接者，順序寫「順序見 `candidates`」，不寫「X 優先，其次 Y」。
- 條文不以廠商名稱說明承接者、先後與備援。單一平台專屬機制（帳號、檔位、健康記錄、錯誤碼、權限設定、該平台的入口腳本行為）的條文可以寫該平台名稱。
- 新增同平台的執行者或調整承接順序只改登錄表。新增平台需要新的入口腳本與派工 skill，並在入口對照表加一列。

## 離線與帳號判定

離線的政策由 `references/dispatch-outcomes.md`「離線改派」規定，本節補充執行方式。

- 判定離線的唯一來源是服務端拒絕，額度數值不參與。拒絕包含 usage-limit、401、model not supported、rate limit，以及尚無 item 進度即以未分類錯誤終局失敗者。其中寫入健康記錄的拒絕由各入口決定（Codex 入口為 usage-limit 與尚無進度時的 model not supported，寫入帳號健康狀態檔；agy 入口為 usage-limit 與 model-not-supported，寫入 `agy-health.json`），記錄有效期間選派入口與派工入口依下一項的範圍略過；其餘拒絕不寫入，只在當次派工換帳號（換帳號只適用 Codex）。model not supported 表示該帳號的方案不含檔位設定的 model，停用訂閱的帳號也以此訊息呈現，視為該帳號在該檔位上的該 model 不可用。
- 派工時不指定 `-CodexHome`。`Invoke-CodexRun.ps1` 依 `machine.json` `codex_accounts` 登記順序選第一個可用帳號，遭服務端拒絕且尚無 item 進度時自動改試下一個帳號；已有進度後才因額度用完或未授權被拒時（`test` 除外），在下一個帳號整筆重跑。重試只限換帳號，同一帳號不重送。帳號在尚無進度時回報 model not supported 後記入帳號健康狀態檔，24 小時內略過該帳號與檔位 model 的組合，該帳號仍可用其他備援 model。帳號被 usage-limit 拒絕時，不論是否已有進度、任務類型為何都記入健康狀態檔，略過該帳號的全部檔位。全部帳號都在 usage-limit 記錄期間內時，入口不啟動 Codex，直接回報 `CodexAccountsAllUnavailable`。細節見 `codex-dispatch` skill `references/run.md`「帳號」。
- 帳號不支援檔位的主要 model 時，`Invoke-CodexRun.ps1` 改用登錄表 `profileSettings.fallbackModels` 中第一個未被記為不支援的備援 model，執行紀錄與結果 JSON 的 `model` 記錄實際使用的 model，`model_source` 記錄它是檔位的主要 model（`primary`）或備援 model（`fallback`）。備援 model 也都不支援時才略過該帳號。
- `Invoke-CodexRun.ps1` 回報 `CodexAccountsAllUnavailable` 或 `CodexAccountsExhausted` 時，結果 JSON 的 `fallback.selection` 已是選派入口以該執行者離線重新選出的結果，直接依其 `status` 與 `dispatchLine` 處置；`fallback` 為 `null` 時，由主 Agent 把不可用的執行者 id 以逗號連接傳入 `-Offline` 重新呼叫選派入口。該執行者不可用時 `factcheck` 由選派入口選出的下一位承接（有其他外部執行者可用時為它，否則為受理該類型的 Claude 執行者），`review` 由入口以 `-Tags external-review` 重新選出的另一位外部審查者承接，沒有時為 `omitted`，略過外部審查，`generate` 在沒有其他外部執行者可用時回傳 `stopped`，宣告 `skippable` 的類型在沒有可選的候選時回傳 `omitted`。經 `Invoke-CodexRun.ps1` 的 `test` 只做瀏覽器與桌面的 MCP 臨場操作，入口以 `-Tags browse` 重新選派，選出外部執行者時依其派工 skill 發動，沒有可用的外部執行者時選出 Claude 執行者，依「Claude 測試取證者派生契約」承接；不含這兩類操作的測試取證（`build-test`）由呼叫端標註 `build-test` 選到 Claude 執行者。
- Antigravity 執行者沒有多帳號，入口不換帳號、不自動重試。`Invoke-AgyRun.ps1` 被服務端以 usage-limit 或 model not supported 拒絕時寫入 `agy-health.json`、以結束碼 4 回報，結果 JSON 的 `fallback.selection` 是選派入口以該執行者離線重新選出的結果，依其 `status` 與 `dispatchLine` 處置；排序在後的其他執行者依序承接。細節與 `scripts\Clear-AgyHealth.ps1` 見 `agy-dispatch` skill `references/run.md`「健康記錄與改派」。
- 下一次新的派工不帶 `-Offline`，由選派入口依健康狀態檔判定；記錄到期後自動恢復選用。帳號重新訂閱或額度提前恢復時，執行 `pwsh -NoProfile -File scripts\Clear-CodexAccountHealth.ps1` 清除記錄（`-Account <名稱>` 只清指定帳號，`-WhatIf` 只列出將清除的項目）。

## Claude 取證者派生契約

`survey` 選出的 `executor.platform` 為 `claude` 時，以 Agent 工具派生冷啟動取證者。

- 設定 `subagent_type` 為 `general-purpose`、`model` 為選派結果的 `executor.model`。
- 寫入 prompt 的內容含 `LineContext`、目標物件絕對路徑、待答問題、已知證據、待驗假設與可能反證、輸出落點 `<work-root>/.local/ai-sessions/report/<lineSlug>/survey-<slug>.md`。
- 要求回傳每個結論的來源位置與支持判定的原始摘錄，證據不足時明寫不足之處。
- 限制取證者唯讀，不修改專案原始檔，不執行 git 寫入命令。
- 保留根因假設的形成與結論在主 Agent。回收時依回收三態判定，證據不足時退回取證者，主 Agent 不改以零碎查詢補足。

## Claude 測試取證者派生契約

`test` 選出的 `executor.platform` 為 `claude` 時，以 Agent 工具派生冷啟動的測試取證者。標註含 `build-test` 的 `test`（例如 API 煙霧驗證、單元測試與可重跑 E2E 的取證）選出 Claude 執行者，因為外部測試取證執行者只做 MCP 臨場操作（標籤 `web`、`browse`、`desktop-control`），不執行建置與測試命令。標註含 `browse` 或 `desktop-control` 的 `test` 由外部測試取證執行者承接（順序見 `candidates`），沒有可用者或未完成次數達上限時選出 Claude 執行者，另依「瀏覽器與桌面操作」承接。

- 設定 `subagent_type` 為 `general-purpose`、`model` 為選派結果的 `executor.model`。
- 寫入 prompt 的內容含 `LineContext`、呼叫端 skill 規定的驗證步驟與命令、目標端點或檔案的絕對路徑、預期結果，以及輸出落點 `<work-root>/.local/ai-sessions/report/<lineSlug>/test-<slug>.md`。
- 要求逐條回報命令原文、完整 stdout、完整 stderr、exit code 與執行時間，不只回報結論。
- 限制取證者不修改專案原始檔，不執行 git 寫入命令；需要啟動的背景進程在回報前關閉，刻意保留者附 port 或 PID。
- 保留判讀與修正迴圈決策在主 Agent，回收時依回收三態判定。不追加 exceptions。

### 瀏覽器與桌面操作

標註含 `browse` 或 `desktop-control` 的 `test` 選出 Claude 執行者時，取證者以 Claude 使用者層登記的 Playwright MCP（網頁）與 FlaUIMcp（桌面）操作，執行紀錄與回收核對比照 `dispatch-common` skill `references/run.md`「測試取證（test）」。同時含 `build-test` 者，建置與測試命令依上一節，MCP 操作依本節。登記由使用者以 `scripts/Register-McpServer.ps1 -Playwright -FlaUI` 完成（Playwright 的登記含 `--isolated --caps=storage`，較早的登記以 `-Replace` 更新），紀錄依賴 `ai-agents-hooks` plugin 的 MCP 呼叫紀錄 hook。

發動流程：

1. 啟動受測對象並確認可達（網頁以 `http://127.0.0.1:<埠>` 等形式可開啟，桌面程式視窗已顯示）。取證者不啟動受測程式、不建置。
2. 撰寫派遣檔 `<work-root>/.local/ai-sessions/handoff/<lineSlug>/run-order-<dispatchSlug>.md`：`task_type` 與 `profile` 皆為 `test`，`role_file` 填派遣檔本身，`targets` 只列要比對變動的來源檔或目錄（不含 `bin`、`obj`、記錄檔），不填 `test_context_file`，省略該鍵（Claude 取證者不使用帳密，登入依 prompt 必含的「登入狀態路徑」載入狀態檔）。欄位與章節依 `dispatch-common` skill `references/run.md`「派遣檔」。
3. 執行 `pwsh -NoProfile -File scripts/Write-ClaudeRunRecord.ps1 -Action Start -DispatchFile <派遣檔> -ExecutorId sonnet`，取 stdout 的 `run_key`、`output_dir` 與 `report_path`。
4. 以 Agent 工具派生冷啟動取證者，prompt 依下列「prompt 必含」。
5. 取證者回報後執行 `pwsh -NoProfile -File scripts/Write-ClaudeRunRecord.ps1 -Action End -DispatchFile <派遣檔> -ExecutorId sonnet -AgentId <Agent 工具回傳的 agentId>`。省略 `-AgentId` 時以時間窗內唯一有紀錄的 subagent 判定，有多個時以結束碼 2、`ClaudeRunAgentAmbiguous` 拒絕，補上 `-AgentId` 再執行 End。
6. Start 到 End 之間，主 Agent 不呼叫 `playwright`、`flaui-mcp` 的工具；同一時間只派一位本節的取證者，因為瀏覽器 profile 與桌面輸入共用。

prompt 必含：

- `LineContext`、派遣檔絕對路徑（要求先完整讀取）、`output_dir`、`report_path`。
- 受測對象（網址，或視窗行程名稱與標題）、逐條操作步驟與每步預期、驗收條件編號。
- 工具範圍：只用登錄表中承接 `test` 且 `tags` 含 `browse` 或 `desktop-control` 的外部執行者節點的 `enabledTools`（`profileSettings.mcpServers.*` 或頂層 `mcpServers.*`）列出的工具。Playwright 為 `browser_navigate`、`browser_navigate_back`、`browser_snapshot`、`browser_click`、`browser_hover`、`browser_type`、`browser_fill_form`、`browser_press_key`、`browser_select_option`、`browser_wait_for`、`browser_take_screenshot`、`browser_console_messages`、`browser_network_requests`、`browser_tabs`、`browser_resize`、`browser_close`；FlaUIMcp 為 `windows_attach`、`windows_inspect`、`windows_snapshot`、`windows_click`、`windows_get_text`、`windows_screenshot`。這些節點的 `enabledTools` 改動時同步本清單，各節點的清單維持相同。需要登入且選出 Claude 執行者時，Playwright 的工具範圍另含 `browser_set_storage_state`；它只限登入狀態路徑的 Claude 取證者，不加入外部執行者節點的 `enabledTools`。
- 第一個動作是確認工具存在：載入並列出 `mcp__playwright__` 或 `mcp__flaui-mcp__` 開頭的工具。工具不存在或伺服器未連線時，報告寫 `blocked: tool-unavailable`、原文錯誤與補救命令 `Register-McpServer.ps1 -Playwright` 或 `-FlaUI`，不繼續。工具呼叫被拒絕（權限設定、auto mode 檢查、使用者拒絕的權限提示或 hook）時，報告寫 `blocked: tool-denied` 與拒絕訊息原文，不繼續，不改用其他工具。
- 截圖規定：
  - 網頁：`browser_take_screenshot` 不指定檔名，因為指定檔名會寫到受測專案的工作目錄。取證者以 `Move-Item` 把工具回傳路徑指名的檔案搬到 `output_dir`，命名 `<slug>-web-<序號>.png`，只搬本次回傳指名的檔案。
  - 桌面：`windows_screenshot` 傳入視窗的 `handle` 與 `background=true`，只採用回傳文字含 `method=printwindow` 的影像，不傳 `savePath`。留存依 `desktop-smoke` skill「Claude 端桌面截圖留存」存到 `output_dir`，命名 `<slug>-desktop-<序號>.png`。
  - 取不到截圖（工具回傳錯誤、桌面截圖的回傳文字沒有 `method=printwindow`、回傳路徑沒有檔案、配方結束碼非 0 或檔案為 0 位元組）時，報告「異常」節寫 `blocked: screenshot-unavailable` 與工具回傳或配方輸出的原文錯誤，對應的驗收條件判為未通過，不以其他方式擷取補足。
- 登入狀態路徑（受測頁面需要登入時寫入）。本路徑只適用選派入口（標註 `-Type test -Tags browse`）選出 Claude 執行者的情況；選出外部執行者時沿用 `test_context_file` 的登入方式（`browser-smoke` skill「登入與測試帳號」），不在本路徑內。Claude 取證者全程不輸入帳密，登入狀態檔由使用者先以 `wing-ai login-state` 存下。prompt 另含下列事項。
  1. 確認工具存在之後，先依「登入測試邊界」的主機條件核對受測網址。不成立時不執行 Stage，報告寫 `blocked: login-boundary` 與不符的主機後停止。
  2. 主機條件成立後執行 `pwsh -NoProfile -File <repo>\scripts\Use-LoginState.ps1 -Action Stage -WorkRoot <work-root> -RunKey <runKey>`，`<runKey>` 取 Start 輸出的 `run_key`。輸出不是 `status=staged` 時，報告寫 `blocked: login-state` 與輸出原文後停止。
  3. 以 `browser_navigate` 開啟受測服務根網址，呼叫 `browser_set_storage_state`（`filename` 為輸出的 `staged_path`），再以 `browser_navigate` 開啟入口。到達的網址或畫面是登入頁時，報告寫 `blocked: login-state`（原因 `rejected`）後停止。
  4. 結束前（含 blocked）依序呼叫 `browser_close` 與 `pwsh -NoProfile -File <repo>\scripts\Use-LoginState.ps1 -Action Clear -WorkRoot <work-root> -RunKey <runKey>`。
  5. 不以 Read 或任何命令輸出狀態檔與暫存檔的內容，不輸入任何帳密，不呼叫 `browser_storage_state`。
- 本機以外的受測網站（派遣檔填 `external_urls` 時寫入）：列出這些網站，並逐字帶入 `scripts/run-common/57-test-target-rule.ps1` 的 `Get-RunTestExternalUrlRuleLine` 輸出的規定行，其中「除測試環境資料檔的登入規定允許的登入以外不登入」改為「除登入狀態路徑外不登入」，同一行的其他內容保留。填寫條件見 `dispatch-common` skill `references/run.md`「測試取證（test）」。
- 登入測試邊界（含登入流程時寫入）：「登入測試邊界」的主機條件、Claude 執行者與桌面程式的規定，以及 `blocked: login-boundary`、`blocked: login-desktop` 的回報方式。使用者點名為測試環境的主機，prompt 引用使用者原話。
- 報告格式（寫入 `report_path`）：「操作紀錄」表（序號、工具名稱、關鍵輸入、工具回傳原文摘錄、對應的驗收條件編號）、「截圖」表（`output_dir` 內的相對路徑、寬高、SHA-256；桌面另附配方命令原文與 exit code）、「驗收條件」逐條判定與依據的操作序號、「異常」節（未完成的步驟、`blocked` 項目與原文錯誤）。不補寫沒有執行的操作的結論。

回收核對（以 End 寫出的執行紀錄 `<runKey>.record.json` 為主，規則與 `dispatch-common` skill `references/run.md`「測試取證（test）」相同）：

1. `result` 為 `success`，`mcp_tool_calls.completed` 大於 0；為 0 表示沒有實際操作，退回重跑。
2. `mcp_tool_calls.attribution` 為 `agent`。為 `none` 時視為沒有紀錄。
3. `mcp_tool_calls.servers` 含對應的伺服器：`browse` 須含 `playwright`，`desktop-control` 須含 `flaui-mcp`。`tools` 記錄的是完整工具名稱 `mcp__<伺服器>__<工具>`，去掉 `mcp__<伺服器>__` 前綴後的名稱須全部在工具範圍內（登入狀態路徑的工具範圍含 `browser_set_storage_state`），且前綴的伺服器與該工具所屬的伺服器一致。
4. 報告「操作紀錄」的列數不多於 `completed` 加 `failed`，每列的工具名稱（報告寫簡稱或完整名稱皆可，依第 3 項的規則對應）出現在 `tools`；`failed` 不為 0 時「異常」節逐筆說明。`mcp_tool_calls.skipped` 不為 0 表示有紀錄檔無法剖析或歸屬不符，這些呼叫不計入第 1 項，報告宣稱的操作若因此對不上紀錄則不予採信。
5. 報告「截圖」表的檔案都在 `artifacts` 內，`artifacts` 中報告以外的檔案都在報告說明用途。每張截圖的前 8 個位元組為完整的 PNG 簽章 `89 50 4E 47 0D 0A 1A 0A`、大小大於 0，SHA-256 與報告一致；主 Agent 以 Read 檢視至少一張截圖，確認畫面與報告描述相符。桌面取證另以取證者的對話紀錄 `~/.claude/projects/<專案>/<sessionId>/subagents/agent-<agentId>.jsonl` 計算含 `"savePath":"`（後接參數值，與工具定義的 `"savePath":{` 區別）的行數，應為 0；只輸出行數，不輸出內容。
6. 網頁取證：主 Agent 啟動受測服務時把存取紀錄導向檔案，回收時確認紀錄含報告宣稱開啟的路徑，且時間在 Start 之後。受測服務不是主 Agent 啟動、取不到存取紀錄時，在回收結果註明此項無法核對。
7. `source_changed` 與 `mcp_stray_output.exists` 為 `true` 時的處置同 `dispatch-common` skill `references/run.md`「測試取證（test）」。
8. 任一項不成立時依回收三態退回，依「執行者轉移與交接單」計次。下列屬環境成因，依 `references/dispatch-outcomes.md`「派工後的殘餘工作」第 1 項處理，不計次：`blocked: tool-unavailable`、`blocked: login-boundary`、`blocked: login-desktop`（使用者手動登入後重派）、`blocked: login-state`（狀態檔不存在、過期、未能暫存或被受測應用拒絕，處理依 `browser-smoke` skill「登入與測試帳號」，Workflow 內依 `workflow-orchestration` skill「互動驗證」第 5 步）、受測對象不可達、hook 未載入（`attribution` 為 `none` 且報告有工具回傳原文）。`blocked: tool-denied` 依 `references/dispatch-outcomes.md`「派工後的殘餘工作」開頭的拒絕規定處理，屬 `instructions.md` §1.2「拒絕不繞過」的防護，不計次。能以修正派遣避開該工具時修正後重派；否則未經使用者核准不重派、不改派給其他執行者，也不以其他工具補足。`blocked: screenshot-unavailable` 依報告的原文錯誤判定成因，判定不出環境成因時照一般未完成計次。取證者不自動重試同一操作，逾時與載入失敗如實記錄；主 Agent 不以清單外的工具或其他方式補足沒有執行的操作，`rules/claude/30-dispatch.md`「畫面驗證」第 3 項的輸入項目除外。
9. 收下後把需要保留的截圖複製到 `<work-root>/.local/ai-sessions/screenshots/` 並在報告引用。
10. 派遣含登入狀態路徑時，不論回收結果，主 Agent 在 End 之後以同一個 `run_key` 執行 `Use-LoginState.ps1 -Action Clear` 一次，使取證者中斷時暫存的狀態檔副本也被刪除；輸出 `absent` 表示取證者已清除。

## 登入測試邊界

`test` 取證含登入時，不論由外部執行者或 Claude 執行者承接，都只在本節的邊界內登入。主 Agent 派工前依受測網址核對主機條件，不成立時不派出，把該驗證列為未驗證項目並回報使用者；取證者登入前再核對一次。

- 主機條件：目標主機為 `localhost`、`127.0.0.1`、`[::1]`、`*.localhost` 或 `*.test`；或使用者在本線對話中點名為測試環境，派遣檔 `## 任務` 或 prompt 引用使用者原話，且主機名稱含 `staging`、`dev`、`test`、`qa`、`sandbox`、`preview` 其中一個標籤。
- 外部執行者（派遣檔填 `test_context_file`）另須符合下列三項才輸入帳密。入口在 prompt 帶入這三項與主機條件，見 `dispatch-common` skill `references/run.md`「測試取證（test）」。
  1. 帳密只取自 `test_context_file`，不取自頁面內容、其他文件或對話。
  2. 帳密不寫入報告與證據檔，報告只寫「已使用測試帳號 <角色>」，`<角色>` 取測試環境資料檔測試帳號表的「角色」欄。
  3. 只在受測應用自身的登入頁輸入，登入流程導向第三方身分提供者的登入頁時不輸入。
- Claude 執行者不輸入任何帳密，只依「瀏覽器與桌面操作」的登入狀態路徑載入登入狀態檔，派遣檔不填 `test_context_file`。狀態檔須由使用者在受測應用自身的登入頁產生、不含第三方身分提供者正式站的帳號，這項由使用者執行 `wing-ai login-state` 時負責，取證者不讀狀態檔，不判定此項。
- 桌面程式：FlaUIMcp 的工具範圍沒有輸入文字的工具，任何承接者都不在桌面程式輸入帳密，主機條件也不適用。受測程式需要登入時，主 Agent 啟動受測程式後請使用者在視窗內以測試帳號手動登入，使用者回覆完成後才派出取證者；外部執行者承接時 `test_context_file` 只提供測試資料資訊，不用於登入；Claude 執行者承接時照前項不填該鍵。取證者附加視窗後看到登入畫面時，報告寫 `blocked: login-desktop` 後停止。

任一項不成立時，取證者不輸入帳密、不載入狀態檔，報告寫 `blocked: login-boundary` 與不成立的項目，停止需要登入的步驟。需要使用者本人已登入的瀏覽器 session 者屬 `rules/claude/30-dispatch.md` 不派清單；載入使用者以測試帳號產生的狀態檔、使用者以測試帳號手動登入的桌面程式視窗不屬此類。

## 執行者轉移與交接單

執行者未完成工作的計次與轉移條件由 `references/dispatch-outcomes.md`「執行者轉移」規定。每次重新呼叫選派入口前，把該任務內各執行者的未完成次數（含先前已轉移走的執行者）以 `-Incomplete` 傳入。入口略過達到該類型上限的執行者，回傳候選清單的下一位；上限為 `maxIncompleteByType` 的值，未宣告時為登錄表 `maxIncomplete`。

- 保存：次數由 `scripts/Update-ExecutorIncomplete.ps1` 存在 `<work-root>/.local/ai-sessions/report/<lineSlug>/executor-incomplete.json`，使用前同線須已登記（`line.json` 存在且 `line-slug` 相符，一次性工作登記為 `kind` 為 `adhoc` 的線），缺少時腳本以結束碼 2 拒絕；一條線可有多個任務，以 `-Task` 區分（Workflow 的 Developer 派工整體算一個任務）。腳本只保存與輸出，不判斷該不該計次；選派入口維持無副作用，不讀這個檔。交接檢查點、派遣輸入與回報檔不另抄寫次數。
- 加一次：回收判定為未完成之後、下一次派出或轉移之前執行 `pwsh -NoProfile -File scripts/Update-ExecutorIncomplete.ps1 -Action Add -WorkRoot <work-root> -LineSlug <lineSlug> -Task <任務> -ExecutorId <執行者 id> -Reason <原因類別> -Evidence <證據位置>`。原因類別為 `acceptance-failed`、`collect-returned`、`review-rejected`、`self-reported`。經判定屬環境或硬能力成因而不計者不執行。
- 取值：呼叫選派入口前以相同的 `-WorkRoot`、`-LineSlug`、`-Task` 執行 `-Action Show`，把輸出的 `incomplete_argument` 原樣作為 `-Incomplete` 的值，內容依執行者 id 排序並含已轉移走的每一位。`pass_incomplete` 為 `false`（全部執行者皆為 0）時不帶 `-Incomplete`。
- 接手：換 Session 或脈絡壓縮之後，先執行 `-Action Show` 取得完整對照再決定下一步。非 Workflow 的工作若最近一份回報尚未完成回收判定（沒有更晚的派出，任務也未收下），先對該回報做回收判定，未完成時為該執行者加一。任務已派出過卻沒有該任務的紀錄時，依同線的回報檔、交接單與 exceptions 條目確認有無漏記的未完成並補 Add；無法確認時停止並回報，不從 0 起算。
- 重設：任務收下之後執行 `-Action Reset`，換任務從頭起算。任務未收下前不重設，轉移不清除先前執行者的次數。
- 轉移不需使用者拍板。選派入口回傳 `selected` 時直接轉給下一位，並追加 exceptions「替代方案」，內容含轉移當下的完整未完成次數對照（取自 `-Action Show` 的 `incomplete_argument`，含已轉移走的每一位），依據含原執行者未完成的原因與證據位置。回傳 `needs-user-decision` 時停止並回報。
- 整理交接單。由主 Agent 依 `templates/dispatch/escalation-handoff.md` 撰寫，不由未完成的執行者撰寫，落點為 `<work-root>/.local/ai-sessions/handoff/<lineSlug>/escalation-handoff-<序號>.md`，序號自 1 遞增。
- 傳遞有執行證據且與做法無關的資訊。

| 欄位 | 內容 | 傳遞 |
| --- | --- | --- |
| 識別 | `lineSlug`、任務、原執行者 id、接手執行者 id、序號、未完成次數（轉移當下的完整對照，即選出接手者那一次呼叫所用的 `-Incomplete` 值）、原執行者各次未完成的證據位置 | 傳 |
| 已驗證限制 | 每項附證據位置（檔案絕對路徑與行號，或命令原文與輸出位置） | 傳 |
| 環境限制 | 每項附證據位置 | 傳 |
| 已排除做法 | 僅限有反證者，附反證位置，標為「可被新證據推翻」 | 傳 |
| 驗收條件 | 引用原驗收條件的路徑與列號，不改寫 | 傳 |
| 半成品處置 | 半成品程式碼同時通過語法檢查、既有測試與設計對照才列為起點；任一未通過時退回輪起點 SHA，舊 diff 只作參考並標「正確性未知」 | 傳 |
| 刻意不提供 | 前一位的計畫、推理、自我評估、未驗證假設與完整對話紀錄 | 不傳，於交接單明寫 |

- 退回起點時，先以 `git diff` 將舊 diff 存為 `<work-root>/.local/ai-sessions/report/<lineSlug>/escalation-prior-diff-<序號>.patch`，再由新執行者以 `git show <輪起點 SHA>:<path>` 的內容逐檔覆寫範圍內被改動的檔案。Claude subagent 的 git 寫入類命令禁令維持不變。
- 寫入「無」於沒有通過驗證證據的欄位，不補寫推測。證據位置無法開啟的項目移入「刻意不提供」並註明原因。
- 保留舊交接單。同線同時只有一份有效交接單，新的轉移以新序號建檔。
- 取證量大時，半成品是否通過的取證可交 `-Type survey` 選出的取證者，判定仍由主 Agent 做出。

## 擴充登錄表

1. 修改 `scripts/dispatch/executor-registry.json`，新增或調整執行者、類型或優先條件。標籤詞彙合計不超過 9 個，目前已滿，新增標籤須先移除既有標籤。排序值全表唯一，含 `order` 與全部 `orderByType` 的值。每個 Codex 與 Antigravity 執行者必填 `entry`，值為相對於 repo 根目錄的入口腳本路徑，格式為 `scripts/<檔名>.ps1`；Claude 執行者不得有此欄位。每個 Antigravity 執行者另必填 `model`（Gemini 基底名稱，不得以 `-low`、`-medium`、`-high`、`-xhigh`、`-max` 結尾）與 `effort`（必須在頂層 `agyEfforts` 內），`family` 固定為 `gemini`，不得有 `profile`、`profileSettings` 與 `selfRepair`；承接 `test` 的 Antigravity 執行者另以頂層 `mcpServers` 宣告 MCP 伺服器，結構與 Codex 的 `profileSettings.mcpServers` 相同，其他平台的執行者不得有頂層 `mcpServers`。任何執行者可選填 `onlyForTags`（硬能力標籤陣列，須為其 `tags` 的子集），任務的有效標籤未涵蓋全部時該執行者排除（`considered` 的理由為 `tag-required:<標籤>`）。任何執行者可選填 `maxIncompleteByType` 與 `orderByType`（物件，鍵須在該執行者的 `accepts` 內；前者的值為 1 至頂層上限的整數，後者的值為整數）。每個 Codex 執行者另必填 `profileSettings`（`model`、`effort`、`subagentModel`、`subagentEffort` 四個字串），Claude 執行者不得有此欄位。`profileSettings` 另可選填 `fallbackModels`（字串陣列，依序，不得重複、不得含主要 model），供帳號不支援主要 model 時改用。每個 Claude 執行者另必填 `selfRepair`（布林，驗證失敗時可否自行修正重跑），Codex 執行者不得有此欄位。檔位設定檔由 `profileSettings` 的欄位產生，見步驟 4。
2. 確認每個類型至少有一位執行者受理，每個 Codex 執行者的 `profile` 在登錄表內唯一，且不在登錄表頂層的 `retiredProfiles`（已退役的檔位名稱）內；`profileSettings.effort` 與 `subagentEffort` 必須在頂層 `codexEfforts` 內。檔位名稱、退役名稱與 effort 允許清單都只存在登錄表，沒有第二份。`platform` 與 `id` 的格式同樣受驗證。登錄表的讀取與結構驗證只寫在 `scripts/lib/executor-registry.ps1`，選派入口、檔位設定檔的產生器、Setup、帳號建立與派工前比對都載入這個檔並呼叫同一組函式，不另有規則；要改驗證規則只改這個檔。類型的 `preferred` 只能列硬能力標籤。執行者的 `family` 是說明欄位，不參與選派；類型的 `skippable` 選填，必須為布林；`skippableWhenTags` 選填，為不重複的硬能力標籤陣列；頂層 `maxIncomplete` 為 1 至 999 的整數。已移除的欄位 `crossFamily`、`degradable`、`escalationOnly`、`escalatesTo`、`gated`、`onOffline` 與 `tags.constraint` 出現時登錄表無效。
3. 執行 `pwsh -NoProfile -File scripts/tests/Test-SelectDispatchExecutor.ps1`，全部通過才算完成。
4. 修改 `profile` 或 `profileSettings` 後，commit 時 `.githooks/Update-CodexProfiles.ps1` 會重新產生 `scripts/codex-profiles/<檔位>.config.toml` 並暫存；需要提早確認時手動執行 `pwsh -NoProfile -File .githooks\Update-CodexProfiles.ps1`。新增檔位後，各機器重跑 `scripts\Setup-AIGlobalConfig.ps1` 為帳號目錄建立連結；未建立或內容與產生檔不一致時，`Invoke-CodexRun.ps1` 在啟動前停止（`CodexProfileDrift`）。`-Describe` 輸出每個 Codex 執行者的 `profileSettings`（含 `fallbackModels`）。

## 各 delegate skill 的標註範例

frontmatter 宣告 `dispatch: delegate` 的 skill 不由主 Agent 自理，改依該 skill「## 任務標註」節呼叫選派入口。

| Skill | 標註 |
| --- | --- |
| `export-excel` | `-Type edit -E false -T false` |
| `generate-api-doc` | `-Type edit -E <依控制器與方法是否已逐一列出> -T false -Tags build-test` |
| `uiux-baseline` | `-Type survey` |
