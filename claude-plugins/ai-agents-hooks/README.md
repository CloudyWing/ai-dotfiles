# ai-agents-hooks

本 repo 的 Claude Code hook，以 plugin `ai-agents-hooks@ai-agents-local` 提供，由 Setup 安裝並啟用。修改 hook 後，新 session 不需重新安裝即可採用新內容。

| Hook | 用途 |
| --- | --- |
| `post-edit-write` | 寫入檔案後檢查 BOM 規範，並檢查本次寫入 `.md` 的文字是否含全形破折號，有發現時以 `additionalContext` 送給模型；散文式冒號候選與格式檢查提示只寫入 debug log |
| `doc-path` | 進版控的 `.md` 含本機磁碟機絕對路徑時提醒改用佔位符或相對路徑，不阻擋寫入 |
| `host-guard` | 拒絕直接呼叫 `powershell.exe` 的命令並提示改用 pwsh。其他專案明確需要 5.1 時，在 Claude Code 設定的 `env` 加入 `AI_AGENTS_ALLOW_POWERSHELL51=1` |
| `mcp-call-record` | 記錄 subagent 對 Playwright MCP 與 FlaUI.Mcp 的工具呼叫，供 Claude 測試取證核對實際操作，不記輸入與回傳內容 |
