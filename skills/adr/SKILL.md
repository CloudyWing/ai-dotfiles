---
name: adr
description: 'Use when 要向使用者提出 ADR 候選，或要撰寫、修改 docs/adr/ 下的 Architecture Decision Record 時；依寫入門檻檢核候選、管理序號、狀態與被推翻的決策。'
audience: agent
dispatch: inline
policy.allow_implicit_invocation: true
---

# Architecture Decision Record

## 寫入門檻

只有下列三條全部成立時才建立 ADR：

1. 決策影響跨模組的結構、公開契約或日後會被人修改或推翻的取捨；單一函式、欄位或腳本內部細節不成文。
2. 當時真的做過這個決定。被捨棄的選項必須是決定當時實際被提出或評估過的做法，並附當時的來源（需求摘要、設計文件的選型章節、報告、commit 訊息或決定當時的對話紀錄），來源須同時顯示該決定與當時的考量。撰寫 ADR 時才想到的替代做法不算；沿用既有做法、當時沒有人提出別的做法者是現況描述，不成文。使用者是決定者，可以陳述當時的決定與考量作為來源；Agent 提問後使用者的答覆若只是在回答提問，而不是陳述一個已經做過的決定，不構成來源。查不到來源時向使用者確認「當時是否做過這個決定、考量是什麼」，確認前不寫，使用者表示沒有這回事或不記得時不成文，不由結果倒推或自行補寫動機。
3. 提出者具體寫出「維護者可能做出哪一種違反決定的修改」，並已核對現行規則、skill、`AGENTS.md`、程式與其註解都沒有載明足以防止這個修改。寫不出具體的修改，或這些位置已載明時不成文。

任一條不成立時，將決策留在原本的設計文件或程式碼脈絡，不建立 ADR。

## 提出候選

任何 Agent 向使用者提出 ADR 候選前，先自行以上列門檻檢核。提給使用者的每一項必須已附被捨棄的選項、維護者可能做出的違反修改與當時的來源，過不了門檻的不提。路線圖、待辦清單與報告中順手記下的候選只是線索，不是成文依據。

## 建立規則

- 建檔前必須取得使用者在對話中對該候選的同意，一般回覆即可。未取得同意不得建立檔案。由子代理或子 Session 承接撰寫時，同意由協調者向使用者取得，傳達方式依協調者取得同意的時點決定。派生或啟動之前已取得的，在 brief 附上使用者的原話。子代理派生之後才取得的，由派生它的協調者把使用者的原話直接傳給該子代理，或重新派生並在 brief 附上原話；子代理與協調者在同一個 Session，不經轉述。子 Session 啟動之後才取得的，不論候選何時提出，由協調 Session 依 `session-artifacts` skill `references/relayed-authorization.md` 的轉述條件傳達，轉述成立即視為已取得同意，修改 brief 檔案不算傳達。執行者沒有收到使用者的原話，也沒有收到成立的轉述時，不得建檔。
- 先讀取 `docs/adr/` 的檔名，取目前最大四位數序號加一；不存在時從 `0001` 開始。
- 在 repo 根目錄執行 `git check-ignore -q docs/adr/0000-check.md`（檔案不必存在）判定 ADR 是否進版控，以檔案路徑判定使 `docs/adr/` 與 `docs/adr/*.md` 兩種排除寫法都能命中。結束碼 0 為本機 ADR，照常建立，但進版控的文件、程式碼註解、XML 文件、commit 訊息與 PR 描述不引用其路徑或編號，見 `doc-placement` skill L3；結束碼 1 為進版控；非 Git 專案沒有版控，不套用引用限制。
- 使用 `~/.ai-agents/templates/adr/0000-template.md` 的 frontmatter，`status` 為 `accepted` 或 `superseded`，`date` 填決定日，格式為 `yyyy-MM-dd`。補記既有決定時填決定日，並在 `Context` 註明是補記。尚未決定的事不成文。
- 未被推翻的 ADR 刪除 frontmatter 的 `superseded-by` 欄，沒有被部分取代的刪除 `partially-superseded-by` 欄，不保留空值。
- 正文的 `Context` 以 1 至 2 句話完成，`Decision` 與 `Consequences` 各以 1 至 3 句話完成，清單項目不計入句數。
- `Context` 只寫迫使做決定的問題或限制，可附支持該問題的實測數據，只取影響決定的數字。使用者原話、當時的來源、實作位置（檔案、函式、腳本）與討論經過不寫入。決定日已在 frontmatter，日期只在本身就是限制時寫入，例如外部服務的停用日。
- 當時的來源在提出候選時列給使用者，並保存在 `<work-root>/.local/ai-sessions/report/<lineSlug>/adr-sources.md`，不寫入 ADR。一份 ADR 一節，標題寫 ADR 序號，內容含決定的來源，以及每個被捨棄選項的提出位置與捨棄理由。沒有登記線時，先登記 `kind` 為 `adhoc` 的線。
- `Decision` 寫選了什麼、沒選什麼、為什麼，被捨棄的選項以清單列出，每項一句。欄位名稱、門檻數值、函式名稱與表格不寫入，改以路徑指向規則檔、skill 或程式。
- ADR 是否已發佈依下列順序判定，命中即停止。
  1. repo 有遠端（`git remote` 有輸出）且 ADR 進版控時，執行 `git log -1 --format=%H --remotes --follow -- <ADR 路徑>`。有輸出為已發佈，沒有輸出為尚未發佈；命令以非零結束碼失敗時視為已發佈。
  2. repo 沒有遠端、ADR 為本機 ADR（`git check-ignore` 結束碼 0），或專案不是 Git 專案時，本 Session 建立的 ADR 為尚未發佈，其餘為已發佈。
- 尚未發佈的 ADR，決策在發佈前改變時直接修改該 ADR，不另建推翻它的新 ADR，也不另外取得使用者同意。`date` 改為新的決定日；修改後的內容仍須通過「寫入門檻」與本節的格式規定，被捨棄的選項同樣附決定當時的來源，寫入同一份 `adr-sources.md`。
- 已發佈的 ADR 採追加式寫入，不覆寫或重排。若已發佈的決策被推翻，建立新序號的 ADR，並只更動舊 ADR 的 frontmatter：`status` 標為 `superseded`，`superseded-by` 填入新 ADR 的四位數序號，正文維持原樣。
- 已發佈的決策只有一部分被取代時，同樣建立新序號的 ADR，正文寫明取代哪一部分、其餘決定仍有效。舊 ADR 只更動 frontmatter：`status` 維持 `accepted`，`partially-superseded-by` 填入新 ADR 的四位數序號，已有序號時以逗號分隔追加。目的是讓只讀舊 ADR 的人知道其中有內容已經失效。之後整份被推翻時，改依上一項標示，並保留 `partially-superseded-by`。
- 發現較早的 ADR 漏標部分取代，而取代方已發佈且正文沒有指名該 ADR 時，不改取代方的正文，只補舊 ADR 的 `partially-superseded-by`。已標為 `superseded` 的 ADR 不改回 `accepted`，其中仍有效的部分以取代它的 ADR 正文為準。

## 驗證

- 確認新檔案序號未與既有 ADR 衝突。
- 確認 frontmatter 有 `status` 與 `date`，且正文每個區段符合「建立規則」的句數限制，`Context` 沒有該節列為不寫入的內容。
- 確認 `Decision` 的被捨棄選項與理由都有決定當時的來源，來源已保存在同線報告，且已寫出維護者可能做出的違反修改。
- 確認已發佈的 ADR 的正文未被改寫，推翻關係由新 ADR 的正文與舊 ADR 的 `superseded-by` 雙向表達，部分取代由新 ADR 的正文與舊 ADR 的 `partially-superseded-by` 雙向表達，補標漏標者只需後者。
