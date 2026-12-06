---
name: fact-check-note
description: 技術內容事實校閱：逐條檢查技術文件的觀念、術語與 API 版本正確性，產出附官方依據的校閱報告，作為改檔流程的輸入。Use when the user asks to verify, fact-check, or audit the accuracy of technical documentation or notes.
audience: human
dispatch: either
policy.allow_implicit_invocation: true
---

# 技術內容事實校閱

對使用者提供的技術文件、筆記或說明進行逐條查核，標記可能有誤或已過時的資訊，產出可供 `apply-fact-check` skill 接續處理的結構化報告。

## 校閱範圍

### 1. 觀念正確性

- 技術定義是否正確（如「同步」與「非同步」的說明、「堆疊」與「堆積」的區分）？
- 比較說明是否有邏輯矛盾？

### 2. 術語一致性

- 同一概念是否在文件中使用了多個不同名稱但未說明對應關係？
- 術語是否符合該技術領域的慣用說法（如 .NET 慣用「例外」而非「異常」）？

### 3. API / 版本正確性

- 提到的方法名稱、屬性名稱是否存在於宣稱的版本中？
- 是否引用了已廢棄 (deprecated) 或已移除的 API？
- 版本號與功能的對應是否正確？

### 4. 命令與路徑

- 文件中的 CLI 指令是否有明顯的語法錯誤？
- 範例路徑是否符合目標平台慣例（Windows vs Unix）？

## Web Search 查證最低底線

以下情境為**強制查證底線**，必須使用 Web Search 工具查閱官方文件或版本發布說明，不得僅依賴訓練資料作答：

- 文件中提及特定版本號的 API 行為或功能。
- 文件中引用了可能在近期版本中異動的方法、屬性或套件。
- AI 對某項說法「不確定但有印象」，無法明確說出文件來源。
- 文件內容與 AI 訓練資料中的認知有出入，但無法確定哪方正確。

上述為不可省略的最低要求。Agent 應依自身判斷對其他項目額外查證，本清單不是天花板。

## 嚴重程度分級規則

報告中條目嚴重程度的分類為責任分界，必須嚴格遵守：

- **`❌ 有誤`**：必須**同時**滿足兩個條件：
  1. 校閱者能明確指出錯誤之處。
  2. **附上官方來源連結**（RFC、官方文件、法規原文、IANA 註冊、官方 GitHub Release 等）。
  - 不符合上述條件者**一律降格為 `⚠️`**。即使校閱者「確信」某說法錯誤，只要拿不出公開依據，仍屬 `⚠️`。
- **`⚠️ 待確認`**：校閱者有疑慮但無法獨立判定，需使用者裁決。
- **`✅ 無需修正`**：校閱者已查核且確認與官方資料一致。

`❌` 對改檔方為事實層約束（不可違反），`⚠️` 為待裁決事項。校閱者不得用權威語氣表達主觀判斷。

## 輸出位置與 Rotation

校閱完成前，先從呼叫端取得 `LineContext`，驗證 `lineSlug` 符合 `^[a-z0-9]+(?:-[a-z0-9]+)*$`，並確認 `<work-root>/.local/ai-sessions/handoff/<lineSlug>/line.json` 的 `line-slug` 欄位相符。缺少有效 `LineContext` 或 manifest 時停止固定報告寫入。

校閱完成後，將 human-facing 報告寫入 `<work-root>/.local/ai-sessions/report/<lineSlug>/fact-check-report.md`。經 `scripts/Invoke-CodexRun.ps1` 發動時，改寫入 prompt `報告檔:` 行指定的路徑，不執行下列 Rotation；經 `scripts/Invoke-AgyRun.ps1` 發動時不寫入任何檔案，最終回答即完整報告，由入口存成報告檔，同樣不執行 Rotation；Rotation 與同線固定報告的寫入由主 Agent 回收時執行（見 `codex-dispatch` skill `references/run.md`「事實校閱與影像產生的回收」）。

### 寫入前 Rotation（避免覆蓋歷史）

寫入新報告前，若同線的 `fact-check-report.md` 已存在：

1. 讀取舊檔的 `校閱時間` 欄位（格式 `YYYY-MM-DD HH:mm`）。
2. 將舊檔 rename 為 `fact-check-report-<YYYYMMDD-HHmm>.md`（去除分隔符號），保留在同一個 `report/<lineSlug>/` 目錄。
3. 若舊檔缺少有效時間欄位，改以舊檔的最後修改時間（mtime）作為命名依據。
4. Rotation 完成後，再寫入新報告至 `<work-root>/.local/ai-sessions/report/<lineSlug>/fact-check-report.md`。

此 rotation 由校閱端負責，rotation 範圍限於同一條線。`apply-fact-check` 永遠只讀同線固定名稱的 `fact-check-report.md`。

## 跨端交接契約

- `fact-check-note` 是交接鏈的查證段。Claude 端單一入口在 G1 取得使用者確認後，以 `Type=factcheck`，依 `executor-selection` 選出執行者（Antigravity `agy-factcheck` 優先，其次 Codex `factcheck`，兩者都離線時為 Claude subagent）執行本 Skill；各執行者都產出同一份固定報告。
- 校閱完成後，上游只將報告寫入 `<work-root>/.local/ai-sessions/report/<lineSlug>/fact-check-report.md`。此固定檔是 `apply-fact-check` 的唯一輸入；下游讀取失敗時停止並回報缺件，不建立替代報告。
- 回收固定報告後，Claude 端進入 `apply-fact-check`，由其 G2、G3、G4 gate 管理後續使用者裁決。上游不改寫目標文件，也不替下游穿越 gate。

### 報告格式

```markdown
# 事實校閱報告

- **目標文件**：[完整檔案路徑]
- **校閱時間**：YYYY-MM-DD HH:mm

## ❌ 有誤（事實層約束，不可違反）

### 條目 1

- **位置**：第 X 行（或第 X-Y 行）
- **原文（verbatim）**：

  > [完整引用，必須足以唯一定位至文件中該行，不得僅截關鍵詞]

- **錯誤事實**：[具體說明錯誤之處]
- **正確事實（binding）**：[修正後的技術事實陳述]
- **建議措辭（reference only）**：[供改檔方參考的改寫範例；改檔方應依文件語氣自行重寫，不必照抄]
- **官方依據**：[完整 URL，並標明文件名稱與章節]

## ⚠️ 待確認

### 條目 1

- **位置**：第 X 行
- **原文（verbatim）**：

  > [完整引用]

- **疑慮**：[說明不確定之處]
- **建議查閱**：[對應的官方文件或規格來源；若已查過仍無法確認，註明「已查閱 X，但未找到明確依據」]

## ✅ 已查核且未發現問題

[簡述已查核的範圍或項目]
```

## 重要限制

- **單一檔案校閱**：本 skill 一次處理一個目標文件，產出對應的單份報告。多份文件需分次執行。
- **不修改原文**：此 skill 僅產出報告檔，不直接更改文件內容。修改動作由 `apply-fact-check` skill 負責。
- **不補充「最新資訊」**：若原文說法有時效性疑慮，僅標記並提示使用者查閱，不依訓練資料自行補充最新資訊。

## 派遣發動

`fact-check-note` 的派遣歸屬為 `either`。主 Agent 以 `Type=factcheck`，依 `executor-selection` 選出執行者；選出 Codex `factcheck` 時先載入 `codex-dispatch` skill，選出 Antigravity `agy-factcheck` 時先載入 `agy-dispatch` skill，依選派入口輸出的 `executor.entry` 撰寫派遣檔，`task_type` 為 `factcheck`，`role_file` 指定本文件。

派遣檔 `## 邊界` 寫「唯讀，不得寫入目標文件」。上網查證由入口在 `exec` 前加 `--search`，派遣檔不另外指定。查證結果寫入派遣指定的報告檔，原始文件維持不變。

派遣回收時依派遣檔 `## 驗收條件` 逐條判定，再依 `codex-dispatch` 的「收下」、「退回」或「升級」三態處理。回報只提供事實層、官方來源與待使用者裁決的條目，不直接改寫目標文件。
