---
name: session-artifacts
description: 'Use when 建立、讀取、回收、保存或清理 .local/ai-sessions/ 下的交接檔、派遣單、報告或其他工作產物，需要確定分類、落點或 work-root 時；或用腳本改寫既有檔案前需建立、比對、還原或清理還原檢查點時。'
audience: agent
dispatch: inline
policy.allow_implicit_invocation: true
---

# 工作產物分類與落點

本 Skill 提供 Agent 工作產物的分類與存放路徑。`lineSlug` 登記、`LineContext` 驗證、清理範圍與保留範圍由 `instructions.md` §1.4 規定。

## 產物分類與落點

Agent 執行任務產生的檔案依用途分為下列七類，存放於固定目錄。

- **線層交接檔與固定報告**：線登記資料、需求摘要與設計文件分別存入 `<work-root>/.local/ai-sessions/handoff/<lineSlug>/line.json`、`<work-root>/.local/ai-sessions/handoff/<lineSlug>/requirement-summary.md` 與 `<work-root>/.local/ai-sessions/handoff/<lineSlug>/design.md`。執行者轉移的交接單存入 `<work-root>/.local/ai-sessions/handoff/<lineSlug>/escalation-handoff-<序號>.md`，轉移前的舊 diff 存入 `<work-root>/.local/ai-sessions/report/<lineSlug>/escalation-prior-diff-<序號>.patch`。Developer 結案、結案標記 `closure-report.md`（寫入條件見 `rules/claude/20-coordination.md`「結案報告」）、交接檢查點、跨線全貌文件 `coordination-overview.md`（見「跨線全貌文件」）、Reviewer、未解驗證、互動驗證 `interaction-verify.md`（見 `workflow-orchestration` skill「互動驗證」）、Frontend Reviewer、Contract Auditor、Architecture Review、Cleanup Review、fact-check、文件同步（`doc-sync-report.md`、`doc-edit-report.md`、`survey-doc-sync-consistency.md`）、`cost-ledger.md`、過度設計評估 `overdesign-assessment.md`、未解事項清單 `open-items.md`（見「未解事項清單」）與例外紀錄存入 `<work-root>/.local/ai-sessions/report/<lineSlug>/`。寫入前依 `instructions.md` §1.4「工作產物落點」取得已驗證的 `LineContext`。
- **派遣檔與報告**：`dispatchSlug` 識別單次派遣，與識別線的 `lineSlug` 分屬不同名稱空間。派遣檔存入 `<work-root>/.local/ai-sessions/handoff/<lineSlug>/run-order-<dispatchSlug>.md`，每次執行的產物存入 `<work-root>/.local/ai-sessions/report/<lineSlug>/runs/`，含輸出目錄 `<runKey>/`（報告在其中）、`<runKey>.record.json`、`<runKey>.events.jsonl`、`<runKey>.stderr.txt` 與 `<runKey>.last-message.md`，屬保留性質。
- **跨 Session 脈絡紀錄**：耐久的環境前置作業與已知陷阱存入專案根目錄 `AGENTS.local.md` 的「環境前置作業與已知陷阱」節（分工見 `instructions.md` §1.4「專案本機資料的分工」）；覆寫備份存入 `<work-root>/.local/ai-sessions/history/<lineSlug>/`；改寫前的還原點依 `instructions.md` §1.4「腳本改寫安全」，Git 工作樹內為檢查點 ref，工作樹外為 `<work-root>/.local/ai-sessions/backups/`。
- **專案規範**：換機器仍適用的 `AGENTS.md`、`CLAUDE.md`、`GLOSSARY.md` 與 `docs/adr/` 存放於專案原本的規範位置，不歸入 `.local/`。`docs/adr/` 是否進版控依專案 `.gitignore`，判定見 `adr` skill「建立規則」。
- **過程性可棄**：一次性腳本、終端輸出、日誌與暫存下載存入 `<work-root>/.local/ai-sessions/scratch/`。
- **需保留非交付**：整合任務素材、截圖、樣式基準、Demo 畫面、測試環境資料檔分別存入 `<work-root>/.local/ai-sessions/inputs/`、`screenshots/`、`style-baselines/`、`ui-demo/` 與 `test-context/test-context.md`；登入狀態檔不放在 work-root 內。測試取證的截圖在派遣的輸出目錄內產生，收下後把需要保留的複製到 `screenshots/`。測試環境資料檔與登入狀態檔的建立與使用見「測試環境資料檔」。
- **交付產物**：使用者預期交付的資料檔、程式碼與文件存放於專案原本的位置，不放入 `.local/ai-sessions/`。

## work-root 判定細則

`task anchor` 與 `work-root` 的定義見 `instructions.md` §1.5「work-root 判定」。本節是判定順序與各步細則的判定來源，由該條指定。

- **`task anchor` 判定順序**：
  1. 使用者本輪明確指定的目標，依目錄、檔案、子系統的優先序解析。
  2. 本輪沒有新指定路徑，但對話上下文明確延續同一個已討論檔案或目錄時，沿用該檔案或目錄。
  3. 上述皆無法取得時，才使用目前工作區目錄作為 fallback。
- **`work-root` 判定順序**：
  1. 先依上述順序取得 `task anchor`。
  2. 從 `task anchor` 往上找最近的技術棧根標記，找到即以該目錄為 `work-root`。
  3. 若找不到技術棧根標記，再往上找 `git root`，找到即以 `git root` 為 `work-root`。
  4. 若連 `git root` 都沒有，才以 `task anchor` 為 `work-root`。
- **連結工作樹的交接物**：工作樹不是經 `git-workflow` skill「建立程序」建立，而主工作樹已有同線的交接物時，先依該程序第 5 步把同線交接物複製進工作樹並比對雜湊，再寫入；雜湊不一致時停止並回報，不移除工作樹。落地時依 `git-workflow` skill「落地程序」歸還主工作樹。
- **指定目標的解析**（`task anchor` 判定順序第 1 步，依下列優先序）：
  - 目錄：直接以該目錄為 `task anchor`。
  - 檔案：以該檔案所在目錄為 `task anchor`。若只提供檔名或相對路徑，先在可見 workspace 內解析成實際路徑；同名檔案有多個且無法判斷時，先回報候選並要求確認。
  - 子系統、前端 app、後端 service 或模組名稱：以可解析出的對應目錄為 `task anchor`。
- **技術棧根標記**：
  - .NET：`*.sln`、`*.slnx`、`*.csproj`
  - Node / 前端：`package.json`
  - Python：`pyproject.toml`、`requirements.txt`
  - Java：`pom.xml`、`build.gradle`、`settings.gradle`
  - Go：`go.mod`
- **多技術棧原則**：同一 repo 內不同技術棧各自有獨立根標記時，以目前 `task anchor` 所在技術棧的最近標記為準，不強制共用同一個 `work-root`。

## 測試環境資料檔

本機 E2E 與外部執行者的測試取證需要登入時，讀專案層的 `<work-root>/.local/ai-sessions/test-context/test-context.md`；Claude 取證者改載入本節後段的登入狀態檔。測試帳號跨線共用，壽命長於任何一條線，因此不放在線目錄。

- 內容：受測程式的啟動方式與網址、測試帳號與密碼（含各帳號的角色與用途）、測試資料的重置方式、不可操作的資料範圍。骨架以 `templates/test-context.md.template` 為準。
- 保留：屬保留性質，不在任務結束的自動清理範圍，位於 `.local/`，不進版控。
- 外送：檔案內容會隨執行端讀取送到模型服務端，只放專為測試建立的帳號，不放正式環境或個人帳號。檔名不落在機密檔樣式內，專案自己的 `.env`、`*.pem`、`*.key`、`secrets.*` 仍不得列入派遣檔，也不得要求執行端讀取（Codex 由命令沙盒阻擋。agy 的 `read_file` 拒絕規則只有 `read_file(*)` 生效，無法依檔名樣式拒讀；實測 `*.key` 讀得到，`.env` 在 headless 模式因需詢問而被自動拒絕）。
- 建立：Agent 不自行建立帳號，也不把其他來源的帳密抄進來。需要登入而此檔不存在時，依範本在固定位置建立，把能從專案讀到的欄位（啟動命令、網址與連接埠、seed 資料中已有的測試帳號名稱）先填好，密碼欄留空，在對話以可點擊的檔案連結列出該檔與待填欄位後停止，等使用者直接編輯填入密碼並回覆已填妥，Agent 讀檔確認待填欄位都有值再繼續。密碼不經由對話提供。
- 派工：`test` 派遣由外部執行者承接時，把此檔的絕對路徑填入派遣檔 `test_context_file`，外部執行者只在 `executor-selection` skill「登入測試邊界」內輸入其中的帳密，見 `dispatch-common` skill `references/run.md`「測試取證（test）」。由 Claude 執行者承接的取證者不使用帳密，改載入下列登入狀態檔。

登入狀態檔 `%USERPROFILE%\.wing-ai\login-state\<key>\auth-state.json` 供 Claude 取證者載入。`<key>` 由 work-root 的完整路徑雜湊產生，同目錄的 `work-root.txt` 記錄對應的 work-root。`wing-ai login-state` 存檔前確認狀態目錄不在 work-root 內、也不在 Git 工作樹內，不符時不存檔並停止；找不到 git 或 git 回傳錯誤時略過 Git 工作樹的判定。檔案因此不在外部執行者的可讀範圍（agy 的 cwd 與 `--add-dir`、Codex 沙盒的可讀根目錄）內，前提是 agy 的全域 `permissions.allow` 沒有放行 `read_file(*)` 或涵蓋使用者目錄的規則；agy 無法依檔名樣式拒讀，只能以位置隔離。

- 產生：使用者在 work-root 執行 `wing-ai login-state`，以測試帳號在開啟的瀏覽器登入。Agent 不自行產生，也不輸入帳密。
- 保留：屬保留性質，不在任務結束的自動清理範圍，位於使用者目錄，存檔前確認不在 work-root 與 Git 工作樹內。舊版產生於 `<work-root>/.local/ai-sessions/test-context/auth-state.json`，`wing-ai login-state` 對同一個 work-root 存檔成功後移除舊位置的檔，刪除失敗時只警告；`Use-LoginState.ps1` 不讀舊位置。新的狀態檔取代舊檔，不留備份，因為狀態檔等同登入憑證，不增加副本。
- 外送：內容等同登入憑證，不以 Read 或任何命令輸出，不送入對話、派遣檔與報告。Claude 取證者經 `scripts/Use-LoginState.ps1` 暫存到 Playwright MCP 輸出目錄的 `login-state/` 後以 `browser_set_storage_state` 載入，結束時清除暫存。外部執行者不載入此檔。派工入口的機密樣式仍含 `auth-state.json`，作為舊位置留下的檔的防線（只對 Codex 與派遣檔檢查有效）。
- 檢查：`pwsh -NoProfile -File scripts/Use-LoginState.ps1 -Action Status -WorkRoot <work-root>` 輸出狀態（`valid`、`expired`、`invalid`、`missing`）與到期時間，不輸出內容；舊位置仍有檔時另輸出 `legacy_state=present` 與 `remedy=wing-ai login-state`，只有舊位置有檔時狀態為 `missing`。

## 線登記與 LineContext

登記者與登記時機由 `instructions.md` §1.4「工作產物落點」規定。登記操作如下。

1. 從需求的核心目的推導小寫英數單字，以連字號串接為候選值，確認符合 `^[a-z0-9]+(?:-[a-z0-9]+)*$`。無法取得有效候選值時，停止派遣並要求使用者補充需求的核心目的，不設定預設 slug。
2. 對尚未登記線的對話，以不帶 `-Force` 的目錄建立操作保留 `<work-root>/.local/ai-sessions/handoff/<candidate>/`。目錄已存在或建立競爭失敗時，依序改用 `<candidate>-2`、`<candidate>-3`，直到成功建立為止。已存在但缺少 `line.json` 的目錄仍視為已占用。work-root 屬於有多個工作樹的 repo 時，同一 repo 其他工作樹（`git worktree list --porcelain` 列出者，含主 checkout 與連結工作樹）的 `.local/ai-sessions/handoff/<candidate>/` 存在也視為已占用，例外是該目錄是本線要接續的同一條線（依「work-root 判定細則」的「連結工作樹的交接物」複製進來）。目的是避免落地歸還本機資料時覆蓋另一條同名的線。
3. 目錄保留成功後立即寫入 `line.json`。寫入失敗時停止後續交接檔寫入，保留該目錄作為已占用的候選值，並回報錯誤。

```json
{
  "schema": "ai-sessions.line.v1",
  "line-slug": "invoice-export",
  "semantic-label": "invoice export",
  "kind": "workflow",
  "created-at-utc": "2026-08-27T00:00:00.0000000Z"
}
```

`kind` 為選填欄位，值為 `workflow` 或 `adhoc`，缺少時視為 `workflow`。需求線使用 `workflow`；不屬任何需求線的一次性取證使用 `adhoc`。`lineSlug` 識別同一條線的持久交接與固定報告，與識別單次派遣的 `dispatchSlug` 分屬不同名稱空間。

同一條線的後續寫入、驗收、實作與審查均沿用已登記的 `lineSlug`，每次跨派遣時傳遞 `LineContext`，至少包含下列欄位：

- `sourceRoot`：已解析的 work-root 絕對路徑。
- `lineSlug`：已登記並驗證的線識別。
- `sourceLineRoot`：`<sourceRoot>/.local/ai-sessions/handoff/<lineSlug>`。
- `dispatchLineRoot`：執行端讀取同線交接檔的目錄。Claude subagent 直接修改來源工作樹時等於 `sourceLineRoot`；經外部執行者的入口腳本（`scripts/Invoke-CodexRun.ps1`、`scripts/Invoke-AgyRun.ps1`）發動時為派遣檔所在目錄。
- `reportLineRoot`：同線報告目錄，Claude 路徑為來源 `report/<lineSlug>`。

接收端驗證 `LineContext` 是硬性前置：`lineSlug` 符合上列格式，且同線 `line.json` 存在、其 `line-slug` 欄位與傳入的 `lineSlug` 一致。缺少 `LineContext`、找不到 `line.json`，或 `line-slug` 不一致時，一律停止寫入固定名稱交接檔與報告，交由上游建立正確的線脈絡，不以預設值、時間戳或 `dispatchSlug` 代替。

## 跨線全貌文件

全貌文件記錄協調者同時協調多條線時的現況，使新的主 Session 或壓縮後的主 Session 不依對話記憶接續。單一線的交接由 `handoff-checkpoint.md` 承擔，全貌文件不重抄其欄位。

- **建立條件**：協調者同時協調兩條以上尚未結案的線（含子 Session 或子代理承接的子線）時建立。只協調單一線時不建立，該線的交接由 `handoff-checkpoint.md` 承擔。
- **位置**：每個 work-root 只有一份，固定為 `<work-root>/.local/ai-sessions/report/coordination/coordination-overview.md`，線登記檔為 `handoff/coordination/line.json`，其 `kind` 為 `adhoc`。不論協調者有沒有自己的需求線，一律使用這個位置，讓接手者不需要任何線索就能定位。
- **固定 slug 的登記**：`coordination` 是保留給全貌文件的 slug，需求線登記時不使用。`handoff/coordination/` 與其 `line.json` 已存在時沿用，不依「線登記與 LineContext」的遞增規則改用 `coordination-2`，否則接手者會另建一份而遺棄原檔。目錄存在但缺少 `line.json` 時補寫 `line.json` 後沿用。`line.json` 的 `line-slug` 不是 `coordination`，或 `kind` 不是 `adhoc` 時，停止並回報使用者，不另建其他目錄。目錄不存在時才登記。
- **保留**：檔案屬同線報告，依 `instructions.md` §1.4 的保留清單保留，不在自動清理範圍。
- **範本**：`templates/coordination-overview.md.template`，區塊標題與表頭固定，不增減區塊。建立實際文件時刪除範本內的全部註解。
- **維護者**：由啟動各線的主 Session 手動維護，不設腳本或檢查。擔任該線 `Analyst` 的子 Session 不寫入，分工見 `workflow-orchestration` skill `references/child-sessions.md`「子線的分工」。

四個區塊的內容與更新方式如下。

| 區塊 | 內容 | 更新時機 | 更新方式 |
| --- | --- | --- | --- |
| 現況 | 更新時間、整合分支與遠端的位置、未 push 的 commit、進行中的線工作樹 | push、落地、建立或移除線工作樹之後；接手核對發現不一致時 | 整段覆寫 |
| 各線狀態 | 線名、執行者（子 Session 或子代理的識別）、分支與工作樹、目前在哪一站、下一步 | 派出、回收、換站、結案時 | 逐列更新；結案的線移除該列；尚未開線的待辦列在表尾，站欄填「未開線」 |
| 等使用者決定 | 提出時間、線名（或「跨線」）、一句話問題 | 依「升級兩道篩」判定須使用者拍板時 | 新增一列；使用者回覆後移除該列，回覆內容構成決定時同時追加到「已拍板的決定」 |
| 已拍板的決定 | 時間、使用者原話、適用範圍（線名與涵蓋邊界，或「跨線」） | 使用者做出決定的當輪 | 只追加，不壓縮、不改寫、不移除既有條目；決定被後續決定取代時，追加新條目並註明取代哪一條，原條目不動 |

- 不寫歷史經過、已結案線的細節與各線報告的內容。這些由 `git log` 與各線的 `handoff/<lineSlug>/`、`report/<lineSlug>/` 承載，全貌文件需要時只寫路徑。
- 各線的站名只寫一個詞，細節與該線的未決事項留在該線的 `handoff-checkpoint.md`。「等使用者決定」只收須使用者回覆的問題。
- 「已拍板的決定」記錄決定本身，不構成授權。決策權交付字樣的效力依 `rules/claude/20-coordination.md`「授權期限」，跨 Session 的指示依同節的協調 Session 指示。
- 篇幅以協調者能整份載入為準。前三個區塊合計超過 300 行時，移除混入的歷史經過、已結案線的細節與各線報告的重抄；「已拍板的決定」不計入此上限，也不因篇幅壓縮。

接手時依下列步驟進行。

1. 在固定位置讀取全貌文件。不存在時表示沒有進行中的跨線協調，仍在進行的單一線依該線的 `handoff-checkpoint.md` 接續。
2. 依「各線狀態」逐線依 `workflow-orchestration` skill「交接檢查點欄位」第 4 步接手該線。沒有檢查點的線，實讀同線 `requirement-summary.md`（以 brief 承接而沒有需求摘要的線略過）與 `report/<lineSlug>/` 下的結案或派工回報。站欄為「未開線」的列沒有交接物可讀，只作為待辦。
3. 以 `git` 與磁碟的實際狀態核對「現況」（分支位置、未 push 的 commit、`git worktree list`）。與文件不一致時以實際狀態為準，並更正文件。
4. 逐項確認「等使用者決定」仍待回覆，已被使用者回覆者移除並依回覆更新其他區塊。

## 結案標記檔

寫入時點與寫入者依 `rules/claude/20-coordination.md`「結案報告」的結案標記檔，本節是其細則。結案報告各區的收錄條件與格式見 `references/closure-report.md`。

- 由協調者自行寫入，不派工。線仍在進行中的中途總結不寫。
- 寫入前取得已驗證的 `LineContext`，檔案已存在時先依「覆寫前備份」處理。
- `kind` 為 `adhoc` 的線與 bug 線同樣適用；保留 slug `coordination` 的全貌文件線不適用。未登記線的工作不為寫標記而登記線。
- 此檔是工作總覽面板判定線已結案的訊號，檔名固定為 `closure-report.md`，與 Developer 的 `implement-closure-report.md` 是不同檔案。
- 結案報告涵蓋多條線時，每條已登記且已結案的線各寫一份，內容只含該線的部分；由子 Session 擔任 `Analyst` 的子線由該子 Session 自行寫入，主 Session 不代寫。
- 已結案的線再度派工、開始新一輪修正或收到使用者在同線追加的需求時，協調者先把 `closure-report.md` 依「覆寫前備份」移入 `history/<lineSlug>/`，使進行中的線不被面板判為已結案。

## requirement-summary.md 格式

需求意圖驗收與設計驗收都以同線 `requirement-summary.md` 為唯一比對依據，此檔使需求原意不依賴對話 context 而存在。只在使用者確認需求摘要後寫入，欄位如下：

- **需求背景**：核心目的與主要範圍。
- **程式面項目**：已觀察的問題、改善方向。
- **功能面項目**：新增功能、擴充方向。
- **排除項目**（若有）：明確不做的範圍。
- **已確定的實作約束**（若有）：對話過程中已由使用者拍板的實作面限制，例如指定沿用某既有機制、指定使用某既有元件而非自行實作、指定不得改動某模組。每條註明來源為使用者拍板，並保留當初的具體措辭，不改寫成抽象敘述。這類共識既非需求項目也非驗收方向，缺少此欄時會在整理摘要的過程中流失。
- **假設清單**（若有）：若需補充資訊時的合理假設，每條附依據與性質，格式依 `requirement-context` skill「依據標註」。
- **驗收方向**：各項目的完成判斷依據。
- **Workflow 深度**：本線的有效深度，解析優先序依 `workflow-orchestration` skill `references/workflow-depth.md`，升級判定在使用者確認需求摘要前完成。

程式面與功能面兩欄各自使用 `## 程式面項目` 與 `## 功能面項目` 二級標題，各出現恰好一次。節內只能是一個 `| # | 項目 | 內容 |` 表格，`#` 欄為純數字編號，兩節合併後不得重複；表格前後不得有說明段落、清單或其他表格，補充說明寫在「需求背景」或其他欄位。沒有項目的一節保留標題，節內只寫一行「無」。驗收方向寫入「內容」欄的完整句子，不另加第四欄，表頭第三欄不得改名。項目取自文件時，在「內容」欄句末附「依據：<來源文件>，<位置>：「<原文摘錄>」」，寫法依 `requirement-context` skill「依據標註」。`Architect` 的 `〔需求 #n〕` 標註、Developer 的「需求對照」節與主 Agent 的結構核對都以此編號為鍵。

`## Workflow 深度` 節固定為下列三行，深度值只能是 `full` 或 `light`：

```markdown
## Workflow 深度

- 深度：light
- 來源：由 project-kind=sample 推導
- 升級判定：未命中（必發清單第 2 項：否；library 公開 API：否；UI 線為版面規劃或先做 Demo：否）
```

來源欄寫出命中的優先序層級；逐線指定時寫「Analyst 逐線指定」並附理由。

UI 線別為「先做 Demo」時另寫 `## Demo 版本` 節，其他線別不寫。本節固定為下列兩行，不受程式面與功能面兩節只能是表格的限制：

```markdown
## Demo 版本

- 版本：客戶版、開發版
- 支援裝置：桌面 1280、手機 390
```

- 版本值是「客戶版」「開發版」「精簡版」的非空子集，以「、」分隔。
- 支援裝置每項為 `<名稱> <寬度整數>`，寬度單位為 px，至少一項，以「、」分隔。

## 未解事項清單

協調者依 `rules/claude/20-coordination.md`「未解事項清單」維護 `<work-root>/.local/ai-sessions/report/<lineSlug>/open-items.md`，第一次寫入時建立，寫入前取得已驗證的 `LineContext`。每筆一個三級標題，編號在同線內遞增，不重用。

```markdown
### O-<三位數> <一句話描述>

- 狀態：未處理 | 已處理 | 使用者已接受 | 協調者判定
- 來源：審查候選 | 未修正 finding | 審查品質備註 | 測試異常 | 範圍外問題 | 做到一半 | 未驗證 | 自標待確認 | 待使用者決定 | 協調 Session 指示
- 位置：<檔案:行號、報告路徑或 T-code>
- 發現時間：<yyyy-MM-dd HH:mm:ss +hh:mm>
- 處置：<已處理寫處理方式與 commit 短 SHA；使用者已接受寫使用者原話、接受的動作（推送、某次發佈、不用做或另開一條線）、接受時的 Session 識別與含時區的時間，位置是 Git 追蹤的檔案時另寫接受時 SHA（接受當下該項所在分支尖端的完整 SHA）；協調者判定寫判定種類（可能誤判或維持）、理由、證據位置與查證時間，可能誤判另寫查證過的檔案或路徑與試過的條件，維持另寫交付決策權的原話與其 Session 識別與時間，以及作成決定的 Session 識別與時間；不是缺陷而改為已處理時寫證據位置；範圍外問題寫處置建議與使用者的決定，使用者決定另開一條線時依使用者已接受記原話、Session 識別與時間；未處理寫「無」>
```

- 協調 Session 指示：依 `rules/claude/20-coordination.md`「授權期限」記錄的使用者決定。狀態寫「已處理」，處置寫決定內容、以「」包住的使用者原話、協調 Session 的識別與含時區的時間。推送檢查以「」判定有沒有原話，處置欄的其他文字不使用「」，指示沒有附原話時寫明沒有原話。
- 更新：狀態改變時就地更新該筆的狀態與處置欄，不刪除條目。
- 已決的判定：「使用者已接受」「協調者判定」兩種狀態在推送與發佈時是否算已決、對哪些動作有效，以及各自須附的原話、出處或查證紀錄，依 `git-workflow` skill `references/open-items-before-push.md`「已決與未決」。
- 保存：本檔屬 `report/` 的保留性質，結案後不刪除。

## 覆寫前備份

需求摘要、`design.md` 與需保留前版的同線固定報告，覆寫前依下列順序備份，不需詢問使用者確認。

1. 確認目標檔案是否存在。不存在時直接寫入新內容。
2. 確認 `<work-root>/.local/ai-sessions/history/<lineSlug>/` 存在，不存在時建立。
3. 將既有檔案改名為 `<原檔名>.<yyyyMMdd_HHmmss>` 並移入該目錄。同名備份已存在時停止並回報，不覆寫既有備份。
4. 確認備份檔存在後，才寫入新內容。

經外部執行者執行的備份另依 `dispatch-common` skill `references/collect.md`「覆寫前備份」。

## 還原檢查點

本節的還原檢查點是 `instructions.md` §1.4「腳本改寫安全」在 Git 工作樹內建立的還原點，存在 `refs/ai-checkpoints/` 下；與本 skill 其他節的交接檢查點 `handoff-checkpoint.md` 是不同產物。何時必須建立依該條規定。本節是建立方式與清理的判定來源，由該條指定。

還原點依目標檔案的位置選擇方式。一次改寫的目標分屬兩種位置時，兩種都建立。

- **Git 工作樹內**（含未追蹤與被 Git 忽略的檔案）：以 `~/.ai-agents/scripts/Invoke-AICheckpoint.ps1` 建立還原檢查點，在回報記下輸出的 ref，命令與參數見下表。沒有 `lineSlug` 的一次性改寫，先登記 `kind` 為 `adhoc` 的線。
- **Git 工作樹外**（非 Git 專案、repo 以外的路徑，例如網路磁碟上的手冊）：將受影響的檔案複製到 `<work-root>/.local/ai-sessions/backups/<時間戳>/`（保留原始相對路徑），並附一行 `manifest.txt` 記錄該次操作。
- **檢查點清理**：線落地後，主 Agent 在環境清理時只刪除內容可由整合分支歷史取回的檢查點，是否可取回由下表「線落地後清理」的命令判定，不由 Agent 自行判斷，也不刪除該線的全部檢查點。保留下來的檢查點，以及該 repo 超過 30 天的舊檢查點，列入結案報告第 7 區的保留產物，刪除與否由使用者決定。目的是避免 ref 無限累積，同時不刪除只存在於檢查點的內容。

命令在 repo 根目錄執行，以 `-RepoRoot` 指定其他 repo。

| 用途 | 命令 | 結果 |
| --- | --- | --- |
| 建立 | `~/.ai-agents/scripts/Invoke-AICheckpoint.ps1 -Action New -LineSlug <lineSlug> -Path <目標>` | 輸出 ref `refs/ai-checkpoints/<lineSlug>/<n>`，在回報記下這個 ref |
| 比對 | `-Action Compare -Ref <ref>`，加 `-ShowDiff` 時附 diff | 逐檔狀態為 `same`、`modified`、`missing` 或 `created` |
| 還原 | `-Action Restore -Ref <ref>`，給 `-Path` 時只還原列出的路徑 | 寫回前先為將被改動的檔案另建一個檢查點，使還原本身可以復原 |
| 線落地後清理 | `-Action Remove -LineSlug <lineSlug> -RecoverableOnly -IntegrationRef <整合分支>` | 只刪除內容可由整合分支歷史取回者，其餘列在輸出的 `kept` 並附原因 |
| 列出舊檢查點 | `-Action List -OlderThanDays 30` | 只讀，列出該 repo 建立超過 30 天的檢查點 |

- 檢查點逐位元組保存檔案，不經行尾轉換與 filter，也不在任何分支新增 commit。
- ref 為 repo 共用，移除線工作樹後仍可取用，歸還本機資料時不需複製。
- `kept` 列出的檢查點與 `-OlderThanDays 30` 列出的檢查點列入結案報告第 7 區的保留產物，刪除與否由使用者決定。

## 需求級成本累計

`cost-ledger.v2` 列格式見 `references/cost-ledger.md`，寫入或讀取同線 `cost-ledger.md` 時讀取。一條線的成本以 `scripts/Get-LineCost.ps1` 唯讀計算；`事件` 列由派工腳本追加，`循環重啟` 與 `候選` 列由協調者追加。

成效比對的指標、程序與基準數字見 `references/cost-comparison.md`。
