---
status: accepted
date: 2026-12-24
---

# ADR-0063：單一工作的改檔守則放在 skill，不設專責的實作角色

## Context

ADR-0018 把診斷與改檔分給兩個角色，改動再小也要填契約並交接，接手者還要重讀一次程式。實測派出 60 行以內的修改時，執行者動手前已讀入的 token 中位數約 16 萬，之後改檔與驗證只增加約 3 萬。

## Decision

移除 Support Engineer，改檔守則放在 `skills/scoped-implementation/SKILL.md`，由改檔者載入；Maintainer 確認根因後自己完成小型修改，較大的修正派出 subagent 依同一份 skill 實作（條文見 `agents/claude/maintainer.md`「交付實作」）。ADR-0018 的有效範圍狀態、契約欄位與雙重驗收仍有效，契約只在派出時使用。決定當時評估並排除的做法如下。

- 保留 Support Engineer，只在較大的修正派出：守則仍分散在角色檔，改檔者依身分讀不同的檔案。
- 把 Support Engineer 合併進 Developer：Developer 以設計文件開工，合併後同一份檔案有兩套開工條件與回報格式。
- 連同 Developer 一起移除：它接手已確認的設計文件，獨立執行合理，移除只改變內容的位置，還要改動面板程式。

## Consequences

規模在免送審門檻內的修正沒有獨立審查，只靠重現步驟、測試與 diff 核對確認。違反本決定的修改例如重新建立專責的修正角色、恢復 Maintainer 一律不改檔，或把改檔守則寫回個別角色檔；守則是否生效取決於 skill 有沒有載入，因此角色檔與派生契約都須明文要求改檔前載入。
