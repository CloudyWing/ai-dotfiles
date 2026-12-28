# MCP 伺服器的安裝與登記

mcp-lab、infra-lab、FlaUIMcp 與 Playwright MCP 都是選用項目。先依下方說明手動安裝，再登記到 Claude Code。登記只寫設定，不下載、不啟動服務，不需要系統管理員身分。

`wing-ai mcp` 以問答登記，缺少的值會詢問，同一項連續 3 次輸入無效時略過該項。不帶項目時逐項詢問是否登記，也可以直接指定項目名稱（`mcp-lab`、`infra-lab`、`flaui`、`playwright`）。

```powershell
wing-ai mcp
wing-ai mcp mcp-lab infra-lab
wing-ai mcp -Replace mcp-lab
```

要在腳本中指定參數時，直接執行 `Register-McpServer.ps1`（也可寫成 `wing-ai Register-McpServer`）。

```powershell
~\.ai-agents\scripts\Register-McpServer.ps1 -McpLab -McpLabHost <主機位址>
~\.ai-agents\scripts\Register-McpServer.ps1 -InfraLab -InfraLabDistro <發行版名稱> -InfraLabWslRepo <WSL 內 infra-lab 的路徑>
~\.ai-agents\scripts\Register-McpServer.ps1 -FlaUI
~\.ai-agents\scripts\Register-McpServer.ps1 -Playwright
```

- 可以在同一個命令指定多項。沒有指定任何項目時 `Register-McpServer.ps1` 只印出用法。
- 四項都會登記到 Claude Code 使用者層，新登記的 MCP 在重新啟動 Claude Code 的 Session 後載入。
- 已存在且內容與預期相同的登記會略過。內容不同時預設保留現有登記，只提示哪個欄位不同。加上 `-Replace` 才改用預期內容，它會先備份 `~\.claude.json`，再逐項移除舊登記並重新登記；重新登記失敗時，訊息附上備份檔路徑。`-Replace` 不能與 `-Check` 一起使用。
- `-McpLabHost` 指定 mcp-lab 的主機位址，預設 `127.0.0.1`，埠號依範本。mcp-lab 跑在其他主機時使用，只能搭配 `-McpLab`，或沒有指定項目的 `-Check`。
- `-FlaUI` 把執行檔路徑寫入 Codex 桌面版與各派工帳號的設定檔，並登記到 Claude Code 使用者層（名稱 `flaui-mcp`）。預設路徑為 `%LOCALAPPDATA%\Programs\FlaUIMcp\FlaUIMcp.exe`，用 `-FlaUIPath` 指定其他路徑。
- `-Playwright` 把 Playwright MCP 登記到 Claude Code 使用者層。前置需要 Node.js 20 以上（`npx`）與 Google Chrome。`wing-ai mcp playwright` 發現缺少時，會逐項詢問是否以 winget 安裝（`OpenJS.NodeJS.LTS`、`Google.Chrome`），安裝完成才登記；直接執行 `Register-McpServer.ps1 -Playwright` 不安裝前置。其他瀏覽器的安裝方式見 [Playwright MCP 的安裝說明](https://playwright.dev/mcp/installation)。登記的啟動引數含 `--isolated`（瀏覽器 profile 只存在記憶體，瀏覽器關閉後不保留 Cookie 與登入狀態）與 `--caps=storage`（啟用載入登入狀態檔的工具，登入狀態檔以 `wing-ai login-state` 產生）。已登記過 Playwright MCP 而引數不含這兩項時，執行 `wing-ai mcp -Replace playwright` 重新登記，並重新啟動 Claude Code 的 Session。
- 加上 `-WhatIf` 預覽，不寫入任何東西。
- 加上 `-Check` 唯讀檢查，缺少任一項時結束碼為 1。檢查 mcp-lab 時，沒有指定 `-McpLabHost` 就以已登記的主機為預期。

## mcp-lab

來源為 [mcp-lab](https://github.com/CloudyWing/mcp-lab)，以 Docker Compose 執行一組 MCP 服務，安裝在 WSL。

1. 在系統管理員 pwsh 執行 `wsl --install` 啟用 WSL，重新開機後建立 Linux 使用者，詳見 [Microsoft 的 WSL 安裝說明](https://learn.microsoft.com/windows/wsl/install)。
2. 依 mcp-lab 的 README 安裝 Docker 並啟動服務。
3. 執行 `wing-ai mcp mcp-lab`，輸入主機位址（本機直接按 Enter 使用 `127.0.0.1`）。登記不需要服務已在執行。

## infra-lab

來源為 [infra-lab](https://github.com/CloudyWing/infra-lab)，以 Taskfile 驅動本機 Docker 服務，安裝在 WSL，前置需求同 mcp-lab。

1. 依 infra-lab 的 README 安裝，新電腦以 `task bootstrap` 初始化。
2. 在 WSL 內執行 `task mcp:config`，它會印出形如 `claude mcp add infra-lab --scope user -- wsl.exe -d <發行版名稱> -e bash <WSL 內 repo 路徑>/scripts/mcp.sh` 的命令，從中取得發行版名稱與 WSL 內 repo 路徑。
3. 執行 `wing-ai mcp infra-lab`，從 WSL 發行版清單選擇並輸入 WSL 內 repo 路徑。已登記過時，既有的值作為預設。直接使用參數時，執行 `Register-McpServer.ps1 -InfraLab` 並帶入這兩個值。這兩個值只在首次登記時需要。

## FlaUIMcp

來源為 [FlaUIMcp](https://github.com/CloudyWing/FlaUIMcp) 的 Releases，下載 `FlaUIMcp-win-x64-<版本>-self-contained.zip`，不需要另外安裝 .NET。派工的桌面測試需要 1.0.0 以上版本，因為只採用以視窗擷取的截圖。

1. 有用 Codex 時，確認已安裝 Codex 桌面版，且 `~/.codex/config.toml` 已存在。`-FlaUI` 不會建立這個檔。沒有這個檔也沒有登記派工帳號時，`-FlaUI` 略過 Codex 端，只登記到 Claude Code；有登記派工帳號而缺少這個檔時，回報未完成。
2. 解壓到 `%LOCALAPPDATA%\Programs\FlaUIMcp`。路徑不帶版號，升級時設定不必改。
3. 執行 `wing-ai mcp flaui`。預設路徑沒有檔案時會詢問執行檔路徑。先前登記過 `FlaUI.Mcp.exe` 時改執行 `wing-ai mcp -Replace flaui`，並重新啟動 Claude Code 的 Session。
4. 之後每次新建派工帳號，或 FlaUIMcp 換了位置（以 `-FlaUIPath` 指定新路徑），都重新執行一次。換了位置時，Claude Code 端的 `flaui-mcp` 登記不會自動更新，加上 `-Replace` 重新執行。
