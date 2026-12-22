# ai-agents-hooks

本 repo 的 Claude Code hook，以 plugin `ai-agents-hooks@ai-agents-local` 提供，由 Setup 安裝並啟用。修改 hook 後，新 session 不需重新安裝即可採用新內容。

| Hook | 用途 |
| --- | --- |
| `post-edit-write` | 寫入檔案後檢查 BOM 規範，並檢查本次寫入 `.md` 的文字是否含全形破折號，有發現時以 `additionalContext` 送給模型；散文式冒號候選與格式檢查提示只寫入 debug log |
| `doc-path` | 進版控的 `.md` 含本機磁碟機絕對路徑時提醒改用佔位符或相對路徑，不阻擋寫入 |
| `host-guard` | 拒絕直接呼叫 `powershell.exe` 的命令並提示改用 pwsh。其他專案明確需要 5.1 時，在 Claude Code 設定的 `env` 加入 `AI_AGENTS_ALLOW_POWERSHELL51=1` |
| `mcp-call-record` | 記錄 subagent 對 Playwright MCP 與 FlaUI.Mcp 的工具呼叫，供 Claude 測試取證核對實際操作，不記輸入與回傳內容 |
| `worktree-shell-guard` | 事件帶 `agentId`（subagent）、工作階段的目前目錄位於連結工作樹，且 Bash 或 PowerShell 命令全文（含引號、heredoc 與 here-string 內的文字）出現主 checkout 內、且不在本工作樹內的絕對路徑時拒絕，訊息列出命中的路徑並指示改用工作樹內的對應路徑；路徑位於主 checkout 之下 `.claude/worktrees` 內的其他工作樹時，訊息改為指出屬於其他工作樹。比對大小寫不分，`/` 與 `\` 視為相同，`C:\`、`C:/` 與 `/c/` 形式視為相同，主 checkout 根目錄本身也算命中；`<主根>2` 這類以主根開頭、但下一個字元仍是名稱字元的相鄰名稱不算。判定不解析重新導向、命令引數、別名與變數，因此不分寫入或讀取，從工作樹讀取主 checkout（如 `cat`、`Get-Content`）也會被攔下，subagent 需要主 checkout 的內容時應改請協調者提供。主執行緒不攔。僅為最佳努力的提醒，判定偏向放行，已知限制包括：由變數、字串連接或相對路徑組出的主 checkout 路徑偵測不到，腳本或子行程內部組出的路徑偵測不到，以 `~` 開頭的路徑偵測不到。判定依據是工作階段的目前目錄，subagent 實際的目前目錄與其不同時，以工作階段的為準 |
