#Requires -Version 7.0

<#
.SYNOPSIS
彙整各 work-root 的線狀態、Git 狀態與 Codex 額度，唯讀輸出。

.DESCRIPTION
掃描 work-root 清單下的 .local\ai-sessions\handoff\*\line.json，讀取同線
report\<lineSlug>\handoff-checkpoint.md 的檢查點類型與下一站，加上該 work-root 的
分支、未 commit 檔案數、相對主分支與 upstream 的 ahead/behind，以及 machine.json
codex_accounts 各帳號的額度摘要。

另彙整 Invoke-CodexRun.ps1 在各 work-root 的 report\<lineSlug>\runs\ 寫出的執行紀錄：
執行中、已超過時限（最後活動在 24 小時內）、待判定（派工程式已中斷而結果不明，State 為 pending）與最近結束的派工，以及各登記帳號最近一次的結果與
codex-account-health.json 中未過期的記錄。記錄分兩種顯示：帳號不支援檔位 model 的項目放在帳號的 Unsupported，
帳號額度用完的項目以 UsageLimitUntilUtc 與 UsageLimitBasis 呈現（取同帳號到期最晚者；Basis 為 server-reset 或 default）。

派工紀錄帶有 processes（派工程式與子行程的身分）時，讀取端以 OwnerLiveness 與 ChildLiveness（alive、gone、unknown）推導 State，
推導規則在 run-common\15-liveness.ps1。沒有 processes 的舊紀錄，以及機器或行程身分無法比對（unknown）的紀錄，沿用時限判定。

lines[] 的每個項目另有 dispatchTokens，為該線派工 token 合計 { inputTokens, cachedInputTokens, outputTokens, incomplete } 或 null，
取自同層 Get-LineCost.ps1 的 codex.totals（經 line-status\70-usage.ps1 在同一行程內呼叫），只供面板顯示。線已結案、Get-LineCost.ps1 缺檔或失敗、
沒有帶用量的派工、任一 token 欄位為 null，或帶 -SkipUsage 時為 null。

另有 Platform 為 antigravity 的項目（Name 為 agy），Platform 為 codex 的項目是 Codex 帳號。Antigravity 項目在本機已安裝 agy
時固定加入，未安裝時不加入；安裝判定與 Setup -Check 的 agy-cli 相同（PATH 上有 agy，或預設安裝位置存在），
不為判定安裝而啟動 agy，也不檢查登入狀態。沒有任何紀錄時項目的 Last* 為 null、Unsupported 為空陣列。最近一次結果取 executor_platform 為 antigravity 的執行紀錄
（Codex 帳號的結果不取這類紀錄，缺少 executor_platform 的舊紀錄視為 Codex），其額度用完與不支援 model 的記錄經 lib\agy-health.ps1 讀取（只讀，
未過期者才列出）；agy-health.json 無法讀取時在 warnings 加註，項目的其餘欄位照常輸出。

Antigravity 項目另有 PermissionStatus，反映 agy 全域權限設定（settings.json 與 config.json 的 permissions.allow）經
lib\agy-settings.ps1 的唯讀檢查結果。ok 為兩個設定檔都不存在，或 allow 規則皆為唯讀已知動作；mismatch 為至少一條 allow 規則為
寫入類或無法辨識，派工入口會拒絕執行；unknown 為有設定檔無法解析且沒有 mismatch 的證據，派工入口警告後仍繼續；
null 為無法檢查（lib\agy-settings.ps1 缺檔或檢查失敗），此時在 warnings 加註。輸出不含規則原文。

Antigravity 項目另有 Usage，為 agy usage --json（唯讀查詢，逾時 10 秒）的額度視窗陣列，每筆含 Group（模型群組名稱）、
Id、Window（5h 或 weekly 等）、RemainingPercent（剩餘百分比，0 至 100）與 ResetsAtUtc（重設時間，額度全滿時為 null）。
只在本機已安裝 agy 且未帶 -SkipQuota 時執行，與 Codex 額度同一時點查詢。未查詢、逾時、結束碼非 0、無法啟動或輸出無法解析時
Usage 為 null。查詢失敗時 UsageError 為失敗分類文字（結束碼 N、查詢逾時（10 秒）、輸出無法解析、無法啟動 agy，不含 agy 的輸出原文），
並在頂層 warnings 加註；未查詢或查詢成功時 UsageError 為 null。項目的其餘欄位照常輸出。額度只供顯示，不參與可用判定。

腳本由本檔、同層 line-status\ 的函式檔、lib\ascii-json.ps1 與 lib\codex-account-health.ps1 組成，缺任一個時以 LineStatusModuleUnavailable 結束碼 1 結束，不單檔複製執行。
腳本不寫入任何檔案。Git 以 --no-optional-locks 執行，避免 status 更新 index。
執行紀錄只讀 *.record.json 與同名 events.jsonl 的最後寫入時間，不讀事件內容與報告。

.PARAMETER WorkRoot
要掃描的 work-root 清單，可含萬用字元或以分號分隔。省略或正規化後為空時，使用預設清單：
$env:USERPROFILE\.ai-agents 主 checkout，加上 git worktree list 在該 repo 登記的全部 worktree。
預設清單的路徑以字面路徑處理，不展開萬用字元。

.PARAMETER IncludeDefaultWorkRoot
把預設清單加在 -WorkRoot 清單之前合併掃描，重複路徑（不分大小寫）只保留一筆。
git 無法列出 worktree、主 checkout 不存在或不是 repo 時，預設清單只含存在的主 checkout，並在 warnings 加入一則警告。

.PARAMETER MachineConfigPath
machine.json 路徑，讀取其中的 codex_accounts。

.PARAMETER ForceWorkRoot
以分號分隔的路徑清單，不展開萬用字元。即使沒有 handoff 目錄仍列出 work-root 並納入 scannedRoots；不存在或非資料夾者略過。

.PARAMETER WithCheckpointOnly
只列出有 handoff-checkpoint.md 的線。

.PARAMETER SkipQuota
不查詢 Codex 額度，也不執行 agy usage。

.PARAMETER SkipUsage
不彙整各線的派工 token：所有 lines[] 項目的 dispatchTokens 為 null，且不呼叫 Get-LineCost.ps1。

.PARAMETER AsJson
輸出 JSON，供面板或其他工具讀取。
#>
[CmdletBinding()]
param(
    [string[]]$WorkRoot = @(),

    [string]$MachineConfigPath = (Join-Path -Path $env:USERPROFILE -ChildPath '.ai-agents\.local\machine.json'),

    [string[]]$ForceWorkRoot = @(),

    [switch]$WithCheckpointOnly,

    [switch]$SkipQuota,

    [switch]$SkipUsage,

    [switch]$AsJson,

    [switch]$IncludeDefaultWorkRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$WorkRoot = @($WorkRoot | ForEach-Object { $_ -split ';' } | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 })
$ForceWorkRoot = @($ForceWorkRoot | ForEach-Object { $_ -split ';' } | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 })
$script:Warnings = New-Object 'System.Collections.Generic.List[string]'
# 仍無結果且最後活動已超過 24 小時的派工不再列出，與新入口記錄帳號不支援 model 的保留時間相同。
$script:AbandonAfterSeconds = 24 * 60 * 60
# 紀錄自帶時限時，近期事件門檻的下限，與新入口 Invoke-CodexRunMain 預設的回合結束寬限相同。
$script:MinSilenceSeconds = 60
# agy usage 查詢的逾時秒數，與 Codex 額度查詢的 10 秒相同。
$script:AgyUsageTimeoutSeconds = 10

# 函式檔內以 $script:LineStatusScriptRoot 取得本腳本所在位置（dot-source 進來的函式檔內，$PSScriptRoot 不是本腳本所在目錄）。
$script:LineStatusScriptRoot = $PSScriptRoot

# 必要的函式檔以本腳本所在位置為基準，依序載入 lib\ascii-json.ps1、lib\codex-account-health.ps1 與 line-status\*.ps1（依檔名排序）。
# 任一檔不存在或載入失敗時以 LineStatusModuleUnavailable 結束碼 1 結束，stdout 為空（被 dot-source 時改為 throw）。
# lib\agy-settings.ps1 與 lib\agy-health.ps1 不是必要檔，由使用它們的函式在內部載入，缺檔時降級。
$modulePaths = New-Object -TypeName 'System.Collections.Generic.List[string]'
$modulePaths.Add((Join-Path -Path $PSScriptRoot -ChildPath 'lib\ascii-json.ps1'))
$modulePaths.Add((Join-Path -Path $PSScriptRoot -ChildPath 'lib\codex-account-health.ps1'))
$lineStatusModuleRoot = Join-Path -Path $PSScriptRoot -ChildPath 'line-status'
$lineStatusModules = @()
if (Test-Path -LiteralPath $lineStatusModuleRoot -PathType Container) {
    $lineStatusModules = @(Get-ChildItem -LiteralPath $lineStatusModuleRoot -Filter '*.ps1' | Sort-Object -Property Name)
}
if ($lineStatusModules.Count -eq 0) { $modulePaths.Add($lineStatusModuleRoot) }
foreach ($module in $lineStatusModules) { $modulePaths.Add($module.FullName) }
foreach ($modulePath in $modulePaths) {
    try {
        if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) { throw '檔案不存在，或目錄內沒有 .ps1 檔' }
        . $modulePath
    }
    catch {
        $loadMessage = 'LineStatusModuleUnavailable：{0}：{1}' -f $modulePath, $_.Exception.Message
        if ($MyInvocation.InvocationName -eq '.') { throw $loadMessage }
        [Console]::Error.WriteLine($loadMessage)
        exit 1
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    try {
        $defaultRoots = @()
        if ($IncludeDefaultWorkRoot -or $WorkRoot.Count -eq 0) {
            $defaultRoots = @(Get-DefaultWorkRootList)
        }
        $roots = Resolve-WorkRootList -Patterns $WorkRoot -LiteralPaths $defaultRoots
        $forcedRoots = Resolve-ForceRootList -Paths $ForceWorkRoot
        foreach ($forcedRoot in $forcedRoots) {
            if (@($roots) -notcontains $forcedRoot) { $roots = @($roots) + $forcedRoot }
        }
        $gitStatuses = @()
        $lineRecords = New-Object -TypeName System.Collections.Generic.List[object]

        foreach ($root in $roots) {
            $handoffRoot = Join-Path -Path $root -ChildPath '.local\ai-sessions\handoff'
            $hasHandoff = Test-Path -LiteralPath $handoffRoot -PathType Container
            if (-not $hasHandoff -and $forcedRoots -notcontains $root) {
                Write-Verbose ('略過（沒有 handoff 目錄）：{0}' -f $root)
                continue
            }

            $gitStatuses += Get-WorkRootGitStatus -Root $root
            if (-not $hasHandoff) {
                Write-Verbose ('略過線資料（沒有 handoff 目錄）：{0}' -f $root)
                continue
            }
            $lineFiles = @(Get-ChildItem -LiteralPath $handoffRoot -Directory | ForEach-Object {
                    $candidate = Join-Path -Path $_.FullName -ChildPath 'line.json'
                    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                        Get-Item -LiteralPath $candidate
                    }
                })
            foreach ($lineFile in $lineFiles) {
                $record = Get-LineRecord -Root $root -LineFile $lineFile
                if ($WithCheckpointOnly -and $null -eq $record.CheckpointType -and $null -eq $record.CheckpointUpdatedUtc) {
                    continue
                }
                $lineRecords.Add($record)
            }
        }

        $quotaSummaries = @()
        $accountList = @()
        if (-not $SkipQuota) {
            $quotaScript = Join-Path -Path $PSScriptRoot -ChildPath 'Get-CodexQuota.ps1'
            $accountList = @(Get-CodexAccountList -Path $MachineConfigPath | ForEach-Object { $_ })
            foreach ($account in $accountList) {
                $quotaSummaries += Get-QuotaSummary -Name ([string]$account.name) -CodexHome ([string]$account.codex_home) -QuotaScriptPath $quotaScript
            }
        }

        # Antigravity 額度與 Codex 額度同一時點查詢：本機已安裝 agy 且未帶 -SkipQuota 時才執行 agy。
        $agyExecutable = Get-AgyExecutablePath
        $agyUsage = $null
        $agyUsageError = $null
        if (-not $SkipQuota -and -not [string]::IsNullOrWhiteSpace($agyExecutable)) {
            $agyWarnings = New-Object -TypeName System.Collections.Generic.List[string]
            $agyQuery = Get-AgyUsage -ExecutablePath $agyExecutable -Warnings $agyWarnings
            $agyUsage = $agyQuery.Buckets
            $agyUsageError = $agyQuery.Error
            foreach ($agyWarning in $agyWarnings) {
                if ($AsJson) { $script:Warnings.Add($agyWarning) } else { Write-Warning $agyWarning }
            }
        }

        # 派工彙整失敗只影響派工區塊，不讓整份輸出失敗。
        try {
            if ($SkipQuota -and (Test-Path -LiteralPath $MachineConfigPath -PathType Leaf)) {
                $accountList = @(Get-CodexAccountList -Path $MachineConfigPath | ForEach-Object { $_ })
            }
            $accountNames = @($accountList | ForEach-Object { [string](Get-ObjectValue -Object $_ -Name 'name') } | Where-Object { $_.Length -gt 0 })
            $dispatchSummary = Get-DispatchSummary -Roots @($roots) -AccountNames $accountNames `
                -HealthPath (Join-Path -Path (Split-Path -Parent $MachineConfigPath) -ChildPath 'codex-account-health.json') `
                -AgyHealthDirectory (Split-Path -Parent $MachineConfigPath) `
                -AgyInstalled (-not [string]::IsNullOrWhiteSpace($agyExecutable)) `
                -AgyUsage $agyUsage `
                -AgyUsageError $agyUsageError `
                -RunScriptPath (Join-Path -Path $PSScriptRoot -ChildPath 'codex-run\70-run.ps1')
        }
        catch {
            $dispatchSummary = [pscustomobject][ordered]@{
                timeoutSeconds      = $null
                turnEndGraceSeconds = $null
                totalCount          = 0
                runs                = @()
                history             = @()
                accounts            = @()
                warnings            = @()
                error               = '派工紀錄無法彙整，請按「重新整理」再試一次'
                errorDetail         = (($_.Exception.Message -split "`r?`n", 2)[0])
            }
        }

        foreach ($lineRecord in $lineRecords) {
            $dispatchTokens = $null
            if (-not $SkipUsage) {
                $dispatchTokens = Get-LineDispatchToken -Root $lineRecord.WorkRoot -LineSlug $lineRecord.LineSlug -Closed ([bool]$lineRecord.HasClosureReport)
            }
            Add-Member -InputObject $lineRecord -NotePropertyName dispatchTokens -NotePropertyValue $dispatchTokens -Force
        }

        $sortedLines = @($lineRecords | Sort-Object -Property @(
                @{ Expression = { $_.WorkRoot }; Descending = $false },
                @{ Expression = { if ($null -eq $_.CheckpointUpdatedUtc) { '' } else { $_.CheckpointUpdatedUtc } }; Descending = $true },
                @{ Expression = { $_.LineSlug }; Descending = $false }
            ))

        if ($AsJson) {
            $document = [ordered]@{
                schema         = 'ai-agents.line-status.v1'
                generatedAtUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
                scannedRoots   = @($roots)
                warnings       = @($script:Warnings.ToArray())
                workRoots      = @($gitStatuses)
                lines          = $sortedLines
                quota          = @($quotaSummaries)
                dispatch       = $dispatchSummary
            }
            Write-Output (ConvertTo-AsciiJson -Json ($document | ConvertTo-Json -Depth 6))
            exit 0
        }

        Write-Output '== Work-roots'
        $gitStatuses | ForEach-Object {
            $upstreamText = '-'
            if ($null -ne $_.Upstream) {
                $upstreamText = ('{0} +{1}/-{2}' -f $_.Upstream, $_.UpstreamAhead, $_.UpstreamBehind)
            }
            $mainText = '-'
            if ($null -ne $_.MainBranch -and $null -ne $_.MainAhead) {
                $mainText = ('{0} +{1}/-{2}' -f $_.MainBranch, $_.MainAhead, $_.MainBehind)
            }
            [pscustomobject]@{
                WorkRoot = $_.Path
                Branch   = Format-Cell -Value $_.Branch
                Dirty    = Format-Cell -Value $_.DirtyCount
                VsMain   = $mainText
                Upstream = $upstreamText
                Error    = Format-Cell -Value $_.Error -MaxLength 50
            }
        } | Format-Table -AutoSize | Out-String -Width 400 | Write-Output

        Write-Output ('== Lines ({0})' -f $sortedLines.Count)
        $sortedLines | ForEach-Object {
            $updated = '-'
            if ($null -ne $_.CheckpointUpdatedUtc) {
                $updated = ([DateTime]::Parse($_.CheckpointUpdatedUtc, [System.Globalization.CultureInfo]::InvariantCulture)).ToLocalTime().ToString('MM-dd HH:mm')
            }
            [pscustomobject]@{
                LineSlug   = $_.LineSlug
                Kind       = Format-Cell -Value $_.Kind
                Checkpoint = Format-Cell -Value $_.CheckpointType -MaxLength 30
                Updated    = $updated
                NextStop   = Format-Cell -Value $_.NextStop -MaxLength 70
                WorkRoot   = Split-Path -Leaf $_.WorkRoot
            }
        } | Format-Table -AutoSize | Out-String -Width 400 | Write-Output

        Write-Output ('== Dispatch ({0})' -f $dispatchSummary.totalCount)
        if ($null -ne $dispatchSummary.error) {
            Write-Output $dispatchSummary.error
        }
        @($dispatchSummary.runs) | ForEach-Object {
            [pscustomobject]@{
                Line     = Format-Cell -Value $_.LineSlug
                Type     = Format-Cell -Value $_.TaskType
                Account  = Format-Cell -Value $_.Account
                Model    = Format-Cell -Value $_.Model
                State    = $_.State
                Started  = Format-Cell -Value $_.StartedUtc
                Seconds  = Format-Cell -Value $_.DurationSeconds
                Result   = Format-Cell -Value $_.Result
                Reason   = Format-Cell -Value $(if ($_.State -ceq 'pending') { if ($_.ChildLiveness -ceq 'alive') { 'child-alive' } else { 'owner-gone' } } elseif ($null -ne $_.RejectionKind) { $_.RejectionKind } elseif ($null -ne $_.FailureReason) { $_.FailureReason } else { $_.Error }) -MaxLength 40
                WorkRoot = Split-Path -Leaf $_.WorkRoot
            }
        } | Format-Table -AutoSize | Out-String -Width 400 | Write-Output
        @($dispatchSummary.warnings) | ForEach-Object { Write-Output $_ }

        if (-not $SkipQuota) {
            Write-Output '== Codex quota'
            $quotaSummaries | ForEach-Object {
                [pscustomobject]@{
                    Account   = $_.Name
                    State     = $_.State
                    Primary   = Format-QuotaWindowText -State $_.State -Remaining $_.PrimaryRemaining -ResetsAtLocal $_.PrimaryResetsAtLocal -WindowName 'primary'
                    Secondary = Format-QuotaWindowText -State $_.State -Remaining $_.SecondaryRemaining -ResetsAtLocal $_.SecondaryResetsAtLocal -WindowName 'secondary'
                    Error     = Format-Cell -Value $_.Error -MaxLength 60
                }
            } | Format-Table -AutoSize | Out-String -Width 400 | Write-Output

            if ($null -ne $agyUsage) {
                Write-Output '== Antigravity quota'
                @($agyUsage) | ForEach-Object {
                    [pscustomobject]@{
                        Group     = $_.Group
                        Window    = $_.Window
                        Remaining = ('{0}%' -f $_.RemainingPercent)
                        ResetsUtc = Format-Cell -Value $_.ResetsAtUtc
                    }
                } | Format-Table -AutoSize | Out-String -Width 400 | Write-Output
            }
        }

        exit 0
    }
    catch {
        [Console]::Error.WriteLine(('Get-LineStatus.ps1 失敗：{0}' -f $_.Exception.Message))
        exit 1
    }
}
