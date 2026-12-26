# 派遣檔：<dispatch-slug>

<!--
本檔是派工入口（選派入口輸出的 executor.entry 指定的入口腳本）的唯一輸入。入口只解析「## 派遣設定」之下的第一個 json 區塊，其餘章節全文留給執行者閱讀。
派遣檔放在執行者可讀取的位置：執行目錄（execution_root）、~\.ai-agents 或同線報告目錄（report_line_root）之下。
欄位規則：
- schema 固定 ai-agents.codex-run-order.v1。
- line_slug、dispatch_slug 為小寫英數與連字號。
- task_type 取 review、factcheck、generate 或 test，各類型的 role_file 與 report_name 見 skills\dispatch-common\references\run.md「依 task_type 的差異」，經 scripts\Invoke-CodexRun.ps1 發動時的入口差異見 skills\codex-dispatch\references\run.md。經 scripts\Invoke-AgyRun.ps1 發動時另受理 design（帶 uiux 標籤的 Demo 起草），各類型的入口差異（含 test 的工作區 MCP 設定與桌面截圖收集）見 skills\agy-dispatch\references\run.md「依 task_type 的差異」。design 的 ## 任務 開頭固定行依 skills\workflow-orchestration\SKILL.md「需求確認後的分派」第 4 點。
- profile 取 executor-selection skill「承接者用語與入口對照」的入口對照表指定的欄位（executor.profile 或 executor.id）；改由 Claude 審查者承接時沿用原值，Claude 審查者不讀這一欄。
- role_file、execution_root、report_line_root、targets、required_reads 一律為絕對路徑；targets 的目錄以結尾反斜線標示，required_reads 可為空陣列。
- report_name 只含檔名。報告落在 <report_line_root>\runs\<dispatch_slug>-<runId>\<report_name>。
- test_context_file 只在 task_type 為 test 時選填，值為 <work-root>\.local\ai-sessions\test-context\test-context.md 的絕對路徑（檔案必須存在）；test 的 profile 依同一入口對照表取自選派入口選出的外部測試取證執行者，role_file 填派遣檔本身，受測對象與登入方式寫在「## 任務」，見 skills\dispatch-common\references\run.md「測試取證（test）」。
- external_urls 只在 task_type 為 test 且受測網站不在本機時填寫（http、含 port 或 IP 者不填），值為 1 至 3 個 https://<主機> 的陣列，見 skills\dispatch-common\references\run.md「測試取證（test）」。
- cycle 選填，含 id、round（正整數）、role，寫入成本帳的 cycle 欄位；省略時三欄寫「-」。
- 不得出現其他鍵，也不得列出 .env、.env.*、*.pem、*.key、secrets.*、auth-state.json 等機密樣式檔。
-->

## 派遣設定

```json
{
  "schema": "ai-agents.codex-run-order.v1",
  "line_slug": "<line-slug>",
  "dispatch_slug": "<dispatch-slug>",
  "task_type": "review",
  "profile": "review",
  "role_file": "C:\\Users\\<user>\\.ai-agents\\agents\\shared\\reviewer.md",
  "execution_root": "C:\\Users\\<user>\\.ai-agents.wt\\<line-slug>",
  "report_line_root": "C:\\Users\\<user>\\.ai-agents.wt\\<line-slug>\\.local\\ai-sessions\\report\\<line-slug>",
  "report_name": "review-report.md",
  "targets": [
    "C:\\Users\\<user>\\.ai-agents.wt\\<line-slug>\\scripts\\"
  ],
  "required_reads": [
    "C:\\Users\\<user>\\.ai-agents.wt\\<line-slug>\\.local\\ai-sessions\\handoff\\<line-slug>\\design.md"
  ],
  "cycle": { "id": "<cycle-id>", "round": 1, "role": "review" }
}
```

## 任務

<任務說明、審查重點與前輪報告路徑。審查退回後的修正派遣在此放「前輪未閉合 finding 處置」表。>

## 驗收條件

| # | 驗收條件 |
| --- | --- |
| 1 | <可由報告內容判定的條件> |

## 邊界

固定唯讀。不得修改目標物件，不得執行建置與測試，不得建立 commit。審查報告的自驗命令 `scripts/Test-CodexReviewReport.ps1` 不在此限（經 `scripts/Invoke-AgyRun.ps1` 發動時由入口代驗）。唯一可寫入的位置是 prompt 指定的輸出目錄，報告檔、影像與例外回報都寫在其中。

## 回報必備欄位

報告含下列內容。以下為審查的欄位；事實校閱改依 `fact-check-note` skill「報告格式」，影像產生改為逐一列出輸出目錄內的影像檔名與用途，測試取證改為逐條驗收條件的操作紀錄（MCP 工具與結果）、截圖檔名與對應條件，都保留 `## 例外回報`。

- `## 總覽`：審查結論（pass 或 fail）與逐條驗收條件的判定。
- `## Finding manifest`：唯一一個 json 區塊，格式為 `codex-run.review-findings.v1`，每個 finding 有 `id`、`severity`、`status`、`summary`。
- `## 例外回報`：偏離設計、自行採用假設、範圍外既有問題等條目，格式同 `exceptions.md`；沒有時刪除整節。
