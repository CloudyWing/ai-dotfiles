#Requires -Version 7.0
# pull 後提醒（由 post-merge、post-rewrite hook 呼叫）：只執行 Setup -Check 並列出不符項目。
# 只讀、不提權、不修改任何檔案，結束碼一律為 0；任何錯誤只印一行警告。
# 只載入 scripts\entry\00-common.ps1 與 20-setup-run.ps1，不載入提權與問答相關的檔案。
param(
    [string]$HookName = '',
    [string]$HookArgument = ''
)

try {
    if ($env:AI_AGENTS_SKIP_SETUP_REMINDER -ceq '1') { exit 0 }
    if ($HookName -ceq 'post-rewrite' -and $HookArgument -cne 'rebase') { exit 0 }

    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'scripts\entry\00-common.ps1')
    . (Join-Path $repoRoot 'scripts\entry\20-setup-run.ps1')

    if (-not (Test-EntryExpectedRoot -RepoRoot $repoRoot)) { exit 0 }
    if (-not (Test-EntryMainCheckout -RepoRoot $repoRoot)) { exit 0 }

    $check = Invoke-EntrySetupCheck -RepoRoot $repoRoot -PwshPath ([System.Environment]::ProcessPath) -TimeoutSeconds 60
    if (-not [string]::IsNullOrEmpty([string]$check.Error)) {
        Write-Host ('[ai-agents] Setup -Check 無法完成：' + $check.Error)
        exit 0
    }
    if ($check.Result.allOk -eq $true) { exit 0 }

    $issues = @(Get-EntrySetupIssue -Result $check.Result)
    Write-Host ('[ai-agents] Setup -Check 有 ' + $issues.Count + ' 項不符：')
    Format-EntrySetupIssue -Issue $issues
    Write-Host '[ai-agents] 執行 wing-ai update 補齊；尚未註冊入口命令時執行 pwsh -NoProfile -File ~\.ai-agents\bin\wing-ai.ps1 update'
}
catch {
    Write-Host ('[ai-agents] pull 後提醒執行失敗：' + $_.Exception.Message)
}
exit 0
