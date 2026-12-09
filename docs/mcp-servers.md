# MCP 伺服器的安裝與登記

mcp-lab、infra-lab、FlaUI.Mcp 與 Playwright MCP 都是選用項目。先依下方說明手動安裝，再執行 `Register-McpServer.ps1` 登記。腳本只寫設定，不下載、不安裝、不啟動服務，不需要系統管理員身分。

```powershell
~\.ai-agents\scripts\Register-McpServer.ps1 -McpLab
~\.ai-agents\scripts\Register-McpServer.ps1 -InfraLab -InfraLabDistro <發行版名稱> -InfraLabWslRepo <WSL 內 infra-lab 的路徑>
~\.ai-agents\scripts\Register-McpServer.ps1 -FlaUI
~\.ai-agents\scripts\Register-McpServer.ps1 -Playwright
```

- 可以在同一個命令指定多項。沒有指定任何項目時只印出用法。
- 四項都會登記到 Claude Code 使用者層，新登記的 MCP 在重新啟動 Claude Code 的 Session 後載入。已存在的登記不會被覆寫；要改用新內容時，先執行 `claude mcp remove <名稱> --scope user` 再重新執行腳本。
- `-FlaUI` 把執行檔路徑寫入 Codex 桌面版與各派工帳號的設定檔，並登記到 Claude Code 使用者層（名稱 `flaui-mcp`）。預設路徑為 `%LOCALAPPDATA%\Programs\FlaUI-MCP\FlaUI.Mcp.exe`，用 `-FlaUIPath` 指定其他路徑。
- `-Playwright` 把 Playwright MCP 登記到 Claude Code 使用者層。前置需要 Node.js 20 以上（`npx`），預設使用 Google Chrome，瀏覽器的安裝方式見 [Playwright MCP 的安裝說明](https://playwright.dev/mcp/installation)。
- 加上 `-WhatIf` 預覽，不寫入任何東西。
- 加上 `-Check` 唯讀檢查，缺少任一項時結束碼為 1。

## mcp-lab

來源為 [mcp-lab](https://github.com/CloudyWing/mcp-lab)，以 Docker Compose 執行一組 MCP 服務，安裝在 WSL。

1. 在系統管理員 pwsh 執行 `wsl --install` 啟用 WSL，重新開機後建立 Linux 使用者，詳見 [Microsoft 的 WSL 安裝說明](https://learn.microsoft.com/windows/wsl/install)。
2. 依 mcp-lab 的 README 安裝 Docker 並啟動服務。
3. 執行 `Register-McpServer.ps1 -McpLab`。登記不需要服務已在執行。

## infra-lab

來源為 [infra-lab](https://github.com/CloudyWing/infra-lab)，以 Taskfile 驅動本機 Docker 服務，安裝在 WSL，前置需求同 mcp-lab。

1. 依 infra-lab 的 README 安裝，新電腦以 `task bootstrap` 初始化。
2. 在 WSL 內執行 `task mcp:config`，它會印出形如 `claude mcp add infra-lab --scope user -- wsl.exe -d <發行版名稱> -e bash <WSL 內 repo 路徑>/scripts/mcp.sh` 的命令，從中取得發行版名稱與 WSL 內 repo 路徑。
3. 執行 `Register-McpServer.ps1 -InfraLab` 並帶入這兩個值。這兩個值只在首次登記時需要。

## FlaUI.Mcp

來源為 [FlaUI-MCP](https://github.com/starpia-forge/FlaUI-MCP) 的 Releases。選符合平台（x64 或 arm64）的壓縮檔，`self-contained` 版不需要 .NET，`framework-dependent` 版需要 .NET 8 Runtime。

1. 有用 Codex 時，確認已安裝 Codex 桌面版，且 `~/.codex/config.toml` 已存在。`-FlaUI` 不會建立這個檔。
2. 解壓到 `%LOCALAPPDATA%\Programs\FlaUI-MCP`。路徑不帶版號，升級時設定不必改。
3. 執行 `Register-McpServer.ps1 -FlaUI`。
4. 之後每次新建派工帳號，或 FlaUI.Mcp 換了位置（以 `-FlaUIPath` 指定新路徑），都重新執行一次。換了位置時，Claude Code 端的 `flaui-mcp` 登記不會跟著更新，先執行 `claude mcp remove flaui-mcp --scope user` 再重新執行。
