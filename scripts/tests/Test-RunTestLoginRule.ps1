#Requires -Version 7.0
[CmdletBinding()]
param()

# 測試取證的登入規定共用函式（run-common\56-test-login-rule.ps1）。Codex 與 Antigravity 兩個入口的 prompt 都經由它輸出規定行。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $scriptsRoot 'run-common\56-test-login-rule.ps1')

Test-Case 'LR01 帶資料檔路徑時依序輸出六行規定，第一行含該路徑，其餘為固定文字' {
    $path = 'D:\proj\.local\ai-sessions\test-context\test-context.md'
    $lines = @(Get-RunTestLoginRuleLine -TestContextFile $path)
    Assert-Equal 6 $lines.Count
    Assert-Equal ('- 測試環境資料檔: ' + $path + '（測試帳號、測試資料與資料重置方式，只依其內容操作）') $lines[0]
    Assert-True ($lines[1].StartsWith('- 網頁登入規定：只在受測主機符合下列條件時輸入帳密。')) '第 2 行應為登入規定'
    Assert-True ($lines[1].Contains('localhost、127.0.0.1、[::1]、*.localhost 或 *.test') -and $lines[1].Contains('staging、dev、test、qa、sandbox、preview') -and $lines[1].Contains('派遣檔引用使用者把它點名為測試環境的原話')) '第 2 行應含主機條件與使用者點名條件'
    Assert-True ($lines[2].Contains('帳密只取自上列測試環境資料檔')) '第 3 行應限制帳密來源'
    Assert-True ($lines[3].Contains('已使用測試帳號 <角色>') -and $lines[3].Contains('「角色」欄')) '第 4 行應規定報告只寫測試帳號角色'
    Assert-True ($lines[4].Contains('第三方身分提供者') -and $lines[4].Contains('Google、Microsoft、GitHub')) '第 5 行應排除第三方身分提供者登入頁'
    Assert-True ($lines[5].Contains('blocked: login-boundary')) '第 6 行應規定不成立時回報 blocked: login-boundary'
    Assert-True (@($lines | Where-Object { $_.Contains('blocked: login-desktop') }).Count -eq 0) '桌面規定不屬於共用函式的輸出，由兩個入口的桌面操作指示輸出'
    Assert-True (@($lines | Where-Object { $_ -isnot [string] }).Count -eq 0) '每個元素都應是字串'
}
Test-Case 'LR02 資料檔路徑為 $null、空字串、空白或未指定時沒有任何輸出，不含登入規定' {
    foreach ($value in @($null, '', '   ')) {
        Assert-Equal 0 @(Get-RunTestLoginRuleLine -TestContextFile $value).Count
    }
    Assert-Equal 0 @(Get-RunTestLoginRuleLine).Count
}
Test-Case 'LR03 嵌入陣列運算式時空結果不產生元素，有資料檔時展開為六個元素' {
    $with = @('a'; Get-RunTestLoginRuleLine -TestContextFile 'C:\x\test-context.md'; 'z')
    $without = @('a'; Get-RunTestLoginRuleLine -TestContextFile ''; 'z')
    Assert-Equal 8 $with.Count
    Assert-Equal 2 $without.Count
}

exit (Complete-TestRun)
