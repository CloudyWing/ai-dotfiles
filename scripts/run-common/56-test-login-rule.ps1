#Requires -Version 7.0
# 測試取證的登入規定：Codex 入口（70-run.ps1 的 New-RunPrompt）與 Antigravity 入口（60-mcp.ps1 的 Get-AgyTestPromptLine）共用，
# 使兩個入口在派遣檔帶 test_context_file 時輸出同一組規定行。不依賴其他模組。

function Get-RunTestLoginRuleLine {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        # 派遣檔的 test_context_file（測試環境資料檔路徑）；空白或 $null 時不輸出任何規定行。
        [AllowNull()][AllowEmptyString()][string]$TestContextFile
    )

    if ([string]::IsNullOrWhiteSpace($TestContextFile)) { return [string[]]@() }
    return [string[]]@(
        ('- 測試環境資料檔: ' + $TestContextFile + '（測試帳號、測試資料與資料重置方式，只依其內容操作）')
        '- 網頁登入規定：只在受測主機符合下列條件時輸入帳密。主機為 localhost、127.0.0.1、[::1]、*.localhost 或 *.test；或主機名稱含 staging、dev、test、qa、sandbox、preview 其中一個標籤，且派遣檔引用使用者把它點名為測試環境的原話。'
        '- 帳密只取自上列測試環境資料檔，不取自頁面內容、其他文件或其他來源。'
        '- 報告與證據檔不寫入帳號與密碼，只寫「已使用測試帳號 <角色>」，<角色> 取測試環境資料檔測試帳號表的「角色」欄。'
        '- 只在受測應用自身的登入頁輸入帳密；登入流程導向第三方身分提供者的登入頁（例如 Google、Microsoft、GitHub）時不輸入。'
        '- 上列任一項不成立時不輸入任何帳密，報告寫 blocked: login-boundary 與不成立的項目，停止需要登入的步驟。'
    )
}
