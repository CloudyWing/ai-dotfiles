#Requires -Version 7.0
[CmdletBinding()]
param()

# 帳號健康記錄共用判定函式檔（scripts\lib\codex-account-health.ps1）的單元測試與一致性測試。
# 測試只使用暫存目錄內的 machine.json 與健康狀態檔，不讀寫真實 repo 的 .local\codex-account-health.json。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$moduleRoot = Join-Path $scriptsRoot 'codex-run'
$commonRoot = Join-Path $scriptsRoot 'run-common'
$healthLibraryPath = Join-Path $scriptsRoot 'lib\codex-account-health.ps1'
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $commonRoot '00-common.ps1')
. (Join-Path $moduleRoot '40-accounts.ps1')

$now = [DateTimeOffset]::Parse('2026-12-04T00:00:00Z', [Globalization.CultureInfo]::InvariantCulture)
$nowText = '2026-12-04T00:00:00Z'

function New-HealthFixtureEntry {
    param(
        [string]$Account = 'acct-a',
        [string]$CodexHome = 'C:\codex-homes\acct-a',
        [string]$Profile = 'review',
        [AllowNull()][string]$Model = 'gpt-a',
        [string]$Reason = 'model-not-supported',
        [string]$Recorded = '2026-12-03T23:00:00Z',
        [string]$Expires = '2026-12-04T01:00:00Z'
    )

    return [pscustomobject]@{
        account_name = $Account; codex_home = $CodexHome; profile = $Profile; model = $Model; reason_code = $Reason
        recorded_at_utc = $Recorded; expires_at_utc = $Expires; evidence = [pscustomobject]@{ test = 'fixture' }
    }
}

function Get-VerdictFor {
    param([object[]]$Entry, [string[]]$Chain = @('gpt-a'), [string]$Account = 'acct-a', [string]$CodexHome = 'C:\codex-homes\acct-a', [string]$Profile = 'review')

    return Get-CodexHealthVerdict -Entry $Entry -AccountName $Account -CodexHome $CodexHome -Profile $Profile -ModelChain $Chain
}

try {
    $root = New-TestDirectory -Name 'health'
    $repo = New-TestGitRepository -Directory $root -WithWorktree

    # 路徑解析：純檔案讀取的解析結果必須與派工入口（git 解析）一致。
    Test-Case 'RESOLVE-MATCHES-RUN 主 checkout 與 linked worktree 解出的路徑與派工入口的解析一致' {
        $expected = Join-Path $repo.Root '.local\machine.json'
        $fromMain = Resolve-CodexMainMachineConfigPath -StartDirectory $repo.Root
        $fromWorktree = Resolve-CodexMainMachineConfigPath -StartDirectory $repo.Worktree
        $fromSub = Resolve-CodexMainMachineConfigPath -StartDirectory (Join-Path $repo.Worktree 'nested-not-created')
        Assert-True ($fromMain -ieq $expected) ('主 checkout 解出 ' + $fromMain)
        Assert-True ($fromWorktree -ieq $expected) ('worktree 解出 ' + $fromWorktree)
        Assert-True ($fromSub -ieq $expected) ('worktree 下不存在的子目錄解出 ' + $fromSub)
        Assert-True ($fromMain -ieq (Resolve-RunMachineConfigPath -StartDirectory $repo.Root)) '與派工入口對主 checkout 的解析不一致'
        Assert-True ($fromWorktree -ieq (Resolve-RunMachineConfigPath -StartDirectory $repo.Worktree)) '與派工入口對 worktree 的解析不一致'
    }
    Test-Case 'RESOLVE-NULL 找不到 .git、gitdir 無法解析、缺 commondir、共同目錄名稱不是 .git、超過 8 層時回傳 $null 且不丟例外' {
        $plain = New-TestDirectory -Name 'plain'
        Assert-True ($null -eq (Resolve-CodexMainMachineConfigPath -StartDirectory $plain)) '沒有 .git 應為 $null'
        $badPointer = New-TestDirectory -Name 'badptr'
        Write-TestUtf8 -Path (Join-Path $badPointer '.git') -Text "not a pointer`n"
        Assert-True ($null -eq (Resolve-CodexMainMachineConfigPath -StartDirectory $badPointer)) 'gitdir 格式不符應為 $null'
        $noCommon = New-TestDirectory -Name 'nocommon'
        $gitDir = Join-Path $noCommon 'real-gitdir'
        $null = [IO.Directory]::CreateDirectory($gitDir)
        Write-TestUtf8 -Path (Join-Path $noCommon '.git') -Text ('gitdir: ' + $gitDir + "`n")
        Assert-True ($null -eq (Resolve-CodexMainMachineConfigPath -StartDirectory $noCommon)) '缺 commondir 應為 $null'
        $wrongName = New-TestDirectory -Name 'wrongname'
        $wrongGit = Join-Path $wrongName 'store\worktrees\x'
        $null = [IO.Directory]::CreateDirectory($wrongGit)
        Write-TestUtf8 -Path (Join-Path $wrongGit 'commondir') -Text "..\..`n"
        Write-TestUtf8 -Path (Join-Path $wrongName '.git') -Text ('gitdir: ' + $wrongGit + "`n")
        Assert-True ($null -eq (Resolve-CodexMainMachineConfigPath -StartDirectory $wrongName)) '共同目錄名稱不是 .git 應為 $null'
        $deep = New-TestDirectory -Name 'deep'
        $null = [IO.Directory]::CreateDirectory((Join-Path $deep '.git'))
        $leaf = $deep
        foreach ($level in 1..9) { $leaf = Join-Path $leaf ('d' + $level) }
        $null = [IO.Directory]::CreateDirectory($leaf)
        Assert-True ($null -eq (Resolve-CodexMainMachineConfigPath -StartDirectory $leaf)) '超過 8 層應為 $null'
        Assert-True ($null -ne (Resolve-CodexMainMachineConfigPath -StartDirectory (Join-Path $deep 'd1\d2\d3'))) '8 層內應可解出'
    }

    # 狀態檔讀取。
    $stateRoot = New-TestDirectory -Name 'state'
    $stateMachine = Join-Path $stateRoot 'machine.json'
    $stateHealth = Join-Path $stateRoot 'codex-account-health.json'
    $writeState = {
        param([object[]]$Entries)
        Write-TestUtf8 -Path $stateHealth -Text (ConvertTo-Json -InputObject ([ordered]@{ schema = 'ai-agents.codex-account-health.v1'; entries = @($Entries) }) -Depth 6)
    }
    Test-Case 'STATE-ABSENT 狀態檔不存在時 entries 為空、file_exists 為 false、不視為無效' {
        if (Test-Path -LiteralPath $stateHealth) { Remove-Item -LiteralPath $stateHealth -Force }
        $state = Read-CodexHealthState -MachineConfigPath $stateMachine -NowUtc $now
        Assert-Equal 0 @($state.entries).Count
        Assert-True (-not [bool]$state.file_exists) 'file_exists 應為 false'
        Assert-True (-not [bool]$state.state_file_invalid) 'state_file_invalid 應為 false'
        Assert-True ($state.path -ieq $stateHealth) ('路徑為 ' + $state.path)
    }
    Test-Case 'STATE-INVALID 無法解析、schema 不符、項目缺欄位時整份視為空並標示 state_file_invalid' {
        foreach ($text in @('{ not json', '{"schema":"other","entries":[]}', '{"schema":"ai-agents.codex-account-health.v1"}', '{"schema":"ai-agents.codex-account-health.v1","entries":[{"account_name":"acct-a"}]}', '[]')) {
            Write-TestUtf8 -Path $stateHealth -Text $text
            $state = Read-CodexHealthState -MachineConfigPath $stateMachine -NowUtc $now
            Assert-True ([bool]$state.state_file_invalid) ('未標示無效：' + $text)
            Assert-Equal 0 @($state.entries).Count
        }
    }
    Test-Case 'STATE-EXPIRY 只保留到期時間嚴格大於現在的項目，剛好等於現在視為已過期' {
        & $writeState @(
            (New-HealthFixtureEntry -Account 'a-expired' -Expires '2026-12-03T23:59:59Z'),
            (New-HealthFixtureEntry -Account 'a-edge' -Expires $nowText),
            (New-HealthFixtureEntry -Account 'a-active' -Expires '2026-12-04T00:00:01Z'))
        $state = Read-CodexHealthState -MachineConfigPath $stateMachine -NowUtc $now
        Assert-True (-not [bool]$state.state_file_invalid) '不應標示無效'
        Assert-Equal @('a-active') @($state.entries | ForEach-Object { $_.account_name })
    }

    # 鍵比對。
    Test-Case 'KEY-MATCH-USAGE usage-limit 以帳號為單位：忽略檔位與 model，不與 model-not-supported 項目互相比對' {
        $usage = New-HealthFixtureEntry -Reason 'usage-limit' -Model $null -Profile 'review'
        $mns = New-HealthFixtureEntry -Reason 'model-not-supported'
        Assert-True (Test-CodexHealthKeyMatch -Entry $usage -ReasonCode 'usage-limit' -AccountName 'acct-a' -CodexHome 'C:\codex-homes\acct-a' -Profile 'test' -Model 'other') 'usage-limit 應忽略檔位與 model'
        Assert-True (-not (Test-CodexHealthKeyMatch -Entry $usage -ReasonCode 'model-not-supported' -AccountName 'acct-a' -CodexHome 'C:\codex-homes\acct-a' -Profile 'review' -Model 'gpt-a')) 'usage-limit 項目不應符合 model-not-supported 鍵'
        Assert-True (-not (Test-CodexHealthKeyMatch -Entry $mns -ReasonCode 'usage-limit' -AccountName 'acct-a' -CodexHome 'C:\codex-homes\acct-a' -Profile 'review' -Model 'gpt-a')) 'model-not-supported 項目不應符合 usage-limit 鍵'
        Assert-True (-not (Test-CodexHealthKeyMatch -Entry $usage -ReasonCode 'usage-limit' -AccountName 'acct-b' -CodexHome 'C:\codex-homes\acct-a' -Profile 'review' -Model $null)) '帳號名稱不同不應符合'
        Assert-True (-not (Test-CodexHealthKeyMatch -Entry $usage -ReasonCode 'usage-limit' -AccountName 'acct-a' -CodexHome 'C:\codex-homes\other' -Profile 'review' -Model $null)) 'codex_home 不同不應符合'
    }
    Test-Case 'KEY-MATCH-MODEL model-not-supported 比對帳號、codex_home、檔位與 model；大小寫與尾端分隔符不影響；任一邊 model 為空視為相符' {
        $entry = New-HealthFixtureEntry -Model 'GPT-A'
        Assert-True (Test-CodexHealthKeyMatch -Entry $entry -ReasonCode 'model-not-supported' -AccountName 'ACCT-A' -CodexHome 'c:\CODEX-homes\acct-a\' -Profile 'REVIEW' -Model 'gpt-a') '大小寫與尾端分隔符應相符'
        Assert-True (-not (Test-CodexHealthKeyMatch -Entry $entry -ReasonCode 'model-not-supported' -AccountName 'acct-a' -CodexHome 'C:\codex-homes\acct-a' -Profile 'test' -Model 'gpt-a')) '檔位不同不應符合'
        Assert-True (-not (Test-CodexHealthKeyMatch -Entry $entry -ReasonCode 'model-not-supported' -AccountName 'acct-a' -CodexHome 'C:\codex-homes\acct-a' -Profile 'review' -Model 'gpt-b')) 'model 不同不應符合'
        Assert-True (Test-CodexHealthKeyMatch -Entry $entry -ReasonCode 'model-not-supported' -AccountName 'acct-a' -CodexHome 'C:\codex-homes\acct-a' -Profile 'review' -Model $null) '查詢 model 為空應符合'
        $blank = New-HealthFixtureEntry -Model $null
        Assert-True (Test-CodexHealthKeyMatch -Entry $blank -ReasonCode 'model-not-supported' -AccountName 'acct-a' -CodexHome 'C:\codex-homes\acct-a' -Profile 'review' -Model 'gpt-b') '項目 model 為空應符合任何 model'
    }
    Test-Case 'KEY-MATCH-OTHER-REASON reason_code 不是 usage-limit 的項目一律視為 model-not-supported' {
        $odd = New-HealthFixtureEntry -Reason 'something-else'
        Assert-True (Test-CodexHealthKeyMatch -Entry $odd -ReasonCode 'model-not-supported' -AccountName 'acct-a' -CodexHome 'C:\codex-homes\acct-a' -Profile 'review' -Model 'gpt-a') '應視為 model-not-supported'
        Assert-True ((Get-VerdictFor -Entry @($odd)).blocked) '判定應為被擋'
    }

    # 判定。
    Test-Case 'VERDICT-NONE 沒有項目時不被擋，usable_models 為整個 model 清單' {
        $verdict = Get-VerdictFor -Entry @() -Chain @('gpt-a', 'gpt-b')
        Assert-True (-not [bool]$verdict.blocked) '不應被擋'
        Assert-Equal @('gpt-a', 'gpt-b') @($verdict.usable_models)
        Assert-True ($null -eq $verdict.until_utc -and $null -eq $verdict.recorded_at_utc) 'until_utc 與 recorded_at_utc 應為 $null'
    }
    Test-Case 'VERDICT-USAGE usage-limit 整個帳號被擋，until_utc 為該項目到期時間，recorded_at_utc 為記錄時間' {
        $usage = New-HealthFixtureEntry -Reason 'usage-limit' -Model $null -Recorded '2026-12-03T22:00:00Z' -Expires '2026-12-04T03:00:00Z'
        $verdict = Get-VerdictFor -Entry @($usage) -Chain @('gpt-a', 'gpt-b')
        Assert-True ([bool]$verdict.blocked) '應被擋'
        Assert-Equal 'usage-limit' $verdict.kind
        Assert-Equal 0 @($verdict.usable_models).Count
        Assert-Equal '2026-12-04T03:00:00Z' $verdict.until_utc.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
        Assert-Equal '2026-12-03T22:00:00Z' $verdict.recorded_at_utc.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
    }
    Test-Case 'VERDICT-MODEL 只有部分 model 被擋時仍可用；全部被擋時帳號被擋，until_utc 為各 model 恢復時間中最早者' {
        $first = New-HealthFixtureEntry -Model 'gpt-a' -Expires '2026-12-04T05:00:00Z'
        $second = New-HealthFixtureEntry -Model 'gpt-b' -Expires '2026-12-04T02:00:00Z'
        $partial = Get-VerdictFor -Entry @($first) -Chain @('gpt-a', 'gpt-b')
        Assert-True (-not [bool]$partial.blocked) '備援 model 可用時不應被擋'
        Assert-Equal @('gpt-b') @($partial.usable_models)
        $all = Get-VerdictFor -Entry @($first, $second) -Chain @('gpt-a', 'gpt-b')
        Assert-True ([bool]$all.blocked) '全部 model 被擋應被擋'
        Assert-Equal 'model-not-supported' $all.kind
        Assert-Equal '2026-12-04T02:00:00Z' $all.until_utc.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
    }
    Test-Case 'VERDICT-BOTH 兩類都全擋時 kind 為 usage-limit，until_utc 取兩者較晚者，recorded_at_utc 取最早者' {
        $usage = New-HealthFixtureEntry -Reason 'usage-limit' -Model $null -Recorded '2026-12-03T22:30:00Z' -Expires '2026-12-04T03:00:00Z'
        $model = New-HealthFixtureEntry -Model 'gpt-a' -Recorded '2026-12-03T21:00:00Z' -Expires '2026-12-04T06:00:00Z'
        $verdict = Get-VerdictFor -Entry @($usage, $model) -Chain @('gpt-a')
        Assert-Equal 'usage-limit' $verdict.kind
        Assert-Equal '2026-12-04T06:00:00Z' $verdict.until_utc.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
        Assert-Equal '2026-12-03T21:00:00Z' $verdict.recorded_at_utc.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
        # usage-limit 全擋但 model-not-supported 沒有全擋時，until_utc 只看 usage-limit。
        $mixed = Get-VerdictFor -Entry @($usage, $model) -Chain @('gpt-a', 'gpt-b')
        Assert-Equal '2026-12-04T03:00:00Z' $mixed.until_utc.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
    }
    Test-Case 'VERDICT-SAME-MODEL-MULTI 同一個 model 有多筆符合項目時要全部到期才恢復' {
        $early = New-HealthFixtureEntry -Model 'gpt-a' -Expires '2026-12-04T01:00:00Z'
        $late = New-HealthFixtureEntry -Model $null -Expires '2026-12-04T04:00:00Z'
        $verdict = Get-VerdictFor -Entry @($early, $late) -Chain @('gpt-a')
        Assert-Equal '2026-12-04T04:00:00Z' $verdict.until_utc.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
    }
    Test-Case 'VERDICT-NULL-PRIMARY 主要 model 無法取得且沒有備援時，model 清單只有一個空項，空 model 的項目可擋住它' {
        $chain = Get-CodexModelChain -PrimaryModel $null -FallbackModel @()
        Assert-Equal 1 @($chain).Count
        Assert-True ($null -eq @($chain)[0]) '唯一的項目應為 $null'
        $blank = New-HealthFixtureEntry -Model $null
        Assert-True ([bool](Get-CodexHealthVerdict -Entry @($blank) -AccountName 'acct-a' -CodexHome 'C:\codex-homes\acct-a' -Profile 'review' -ModelChain $chain).blocked) '空 model 項目應擋住'
        Assert-True (-not [bool](Get-CodexHealthVerdict -Entry @() -AccountName 'acct-a' -CodexHome 'C:\codex-homes\acct-a' -Profile 'review' -ModelChain $chain).blocked) '沒有項目不應被擋'
        $withFallback = Get-CodexModelChain -PrimaryModel 'gpt-a' -FallbackModel @('gpt-b', 'gpt-a', '')
        Assert-Equal @('gpt-a', 'gpt-b') @($withFallback)
    }

    # 執行者層級判定。
    $healthRoot = New-TestDirectory -Name 'exec'
    $homeA = New-TestAccountHome -Root $healthRoot -Name 'acct-a' -Profile 'review' -Model 'gpt-a'
    $homeB = New-TestAccountHome -Root $healthRoot -Name 'acct-b' -Profile 'review' -Model 'gpt-a'
    $accounts = @([pscustomobject]@{ name = 'acct-a'; codex_home = $homeA }, [pscustomobject]@{ name = 'acct-b'; codex_home = $homeB })
    Test-Case 'EXEC-BLOCK 登記帳號全部被擋才算執行者被擋；有一個帳號可用就不擋；沒有帳號時不擋' {
        $usageA = New-HealthFixtureEntry -Account 'acct-a' -CodexHome $homeA -Reason 'usage-limit' -Model $null -Expires '2026-12-04T05:00:00Z'
        $usageB = New-HealthFixtureEntry -Account 'acct-b' -CodexHome $homeB -Reason 'usage-limit' -Model $null -Expires '2026-12-04T03:00:00Z'
        $one = Get-CodexExecutorHealthBlock -Account $accounts -Entry @($usageA) -Profile 'review' -FallbackModel @()
        Assert-True (-not [bool]$one.blocked) '只有一個帳號被擋不應擋住執行者'
        $both = Get-CodexExecutorHealthBlock -Account $accounts -Entry @($usageA, $usageB) -Profile 'review' -FallbackModel @()
        Assert-True ([bool]$both.blocked) '兩個帳號都被擋應擋住執行者'
        Assert-Equal @('usage-limit') @($both.kinds)
        Assert-Equal '2026-12-04T03:00:00Z' $both.until_utc.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
        $none = Get-CodexExecutorHealthBlock -Account @() -Entry @($usageA, $usageB) -Profile 'review' -FallbackModel @()
        Assert-True (-not [bool]$none.blocked) '沒有登記帳號不應擋'
    }
    Test-Case 'EXEC-BLOCK-KINDS kinds 為被擋帳號 kind 的聯集並排序' {
        $usageA = New-HealthFixtureEntry -Account 'acct-a' -CodexHome $homeA -Reason 'usage-limit' -Model $null
        $modelB = New-HealthFixtureEntry -Account 'acct-b' -CodexHome $homeB -Reason 'model-not-supported' -Model 'gpt-a'
        $block = Get-CodexExecutorHealthBlock -Account $accounts -Entry @($usageA, $modelB) -Profile 'review' -FallbackModel @()
        Assert-True ([bool]$block.blocked) '應被擋'
        Assert-Equal @('model-not-supported', 'usage-limit') @($block.kinds)
    }
    Test-Case 'CONTEXT-STATES Get-CodexHealthContext 的 state 與 entries：ok、absent、invalid、machine-unreadable' {
        $machine = New-TestMachineConfig -Directory $healthRoot -Account @(@{ name = 'acct-a'; codex_home = $homeA }, @{ name = 'acct-b'; codex_home = $homeB })
        $healthFile = Join-Path $healthRoot 'codex-account-health.json'
        $absent = Get-CodexHealthContext -MachineConfigPath $machine -NowUtc $now
        Assert-Equal 'absent' $absent.state
        Assert-Equal 2 @($absent.accounts).Count
        Write-TestUtf8 -Path $healthFile -Text (ConvertTo-Json -InputObject ([ordered]@{ schema = 'ai-agents.codex-account-health.v1'; entries = @((New-HealthFixtureEntry -Account 'acct-a' -CodexHome $homeA -Reason 'usage-limit' -Model $null)) }) -Depth 6)
        $ok = Get-CodexHealthContext -MachineConfigPath $machine -NowUtc $now
        Assert-Equal 'ok' $ok.state
        Assert-Equal 1 @($ok.entries).Count
        Write-TestUtf8 -Path $healthFile -Text '{ broken'
        $invalid = Get-CodexHealthContext -MachineConfigPath $machine -NowUtc $now
        Assert-Equal 'invalid' $invalid.state
        Assert-Equal 0 @($invalid.entries).Count
        $unreadable = Get-CodexHealthContext -MachineConfigPath (Join-Path $healthRoot 'absent\machine.json') -NowUtc $now
        Assert-Equal 'machine-unreadable' $unreadable.state
        Assert-Equal 0 @($unreadable.entries).Count
    }
    Test-Case 'CONTEXT-RELATIVE-PATH 裸檔名與相對路徑解析成完整路徑後讀同目錄狀態檔；路徑無法解析時降級為 machine-unreadable 而不丟例外' {
        $relativeRoot = New-TestDirectory -Name 'relative'
        $relativeHome = New-TestAccountHome -Root (Join-Path $relativeRoot 'homes') -Name 'acct-a' -Profile 'review' -Model 'gpt-a'
        $null = New-TestMachineConfig -Directory $relativeRoot -Account @(@{ name = 'acct-a'; codex_home = $relativeHome })
        Write-TestUtf8 -Path (Join-Path $relativeRoot 'codex-account-health.json') -Text (ConvertTo-Json -InputObject ([ordered]@{ schema = 'ai-agents.codex-account-health.v1'; entries = @((New-HealthFixtureEntry -Account 'acct-a' -CodexHome $relativeHome -Reason 'usage-limit' -Model $null)) }) -Depth 6)
        $savedDirectory = [Environment]::CurrentDirectory
        try {
            [Environment]::CurrentDirectory = $relativeRoot
            $bare = Get-CodexHealthContext -MachineConfigPath 'machine.json' -NowUtc $now
            $dotted = Get-CodexHealthContext -MachineConfigPath '.\machine.json' -NowUtc $now
            $barePath = Get-CodexHealthFilePath -MachineConfigPath 'machine.json'
        }
        finally { [Environment]::CurrentDirectory = $savedDirectory }
        Assert-Equal 'ok' $bare.state
        Assert-Equal 1 @($bare.entries).Count
        Assert-Equal 'ok' $dotted.state
        Assert-True ($barePath -ieq [IO.Path]::GetFullPath((Join-Path $relativeRoot 'codex-account-health.json'))) ('狀態檔路徑為 ' + $barePath)
        # 路徑含 NUL 字元（GetFullPath 丟例外）與指向磁碟機根目錄（沒有父目錄）時，降級為 machine-unreadable。
        $nul = Get-CodexHealthContext -MachineConfigPath ("a`0b\machine.json") -NowUtc $now
        $driveRoot = Get-CodexHealthContext -MachineConfigPath ([IO.Path]::GetPathRoot($relativeRoot)) -NowUtc $now
        Assert-Equal 'machine-unreadable' $nul.state
        Assert-Equal 0 @($nul.entries).Count
        Assert-Equal 'machine-unreadable' $driveRoot.state
    }

    # 一致性：選派入口與派工入口的帳號挑選對同一份狀態檔、同一個時間點得到相同的可用與否。
    $selectorScript = Join-Path $scriptsRoot 'Select-DispatchExecutor.ps1'
    $hostPath = [Environment]::ProcessPath
    $primaryModel = 'gpt-6.2-sol'
    # agy 執行者排在 Codex 之前，本案例只驗證 Codex 帳號健康的判定，選派入口改讀不含 antigravity 節點的登錄表。
    $codexOnlyRegistry = New-CodexOnlyRegistry -Name 'consistency-registry'
    # 備援 model 取自出貨登錄表 codex-review 的 fallbackModels，與選派入口讀到的一致。
    $registryFallback = [string[]]@(@(([IO.File]::ReadAllText($codexOnlyRegistry) | ConvertFrom-Json).executors | Where-Object { $_.id -ceq 'codex-review' })[0].profileSettings.fallbackModels)
    $makeConsistencyFixture = {
        param([string]$Name, [object[]]$Spec)

        $base = New-TestDirectory -Name $Name
        $homes = Join-Path $base 'homes'
        $homeA = [IO.Path]::GetFullPath((New-TestAccountHome -Root $homes -Name 'acct-a' -Profile 'review' -Model $primaryModel))
        $homeB = [IO.Path]::GetFullPath((New-TestAccountHome -Root $homes -Name 'acct-b' -Profile 'review' -Model $primaryModel))
        $machine = New-TestMachineConfig -Directory (Join-Path $base '.local') -Account @(@{ name = 'acct-a'; codex_home = $homeA }, @{ name = 'acct-b'; codex_home = $homeB })
        $entries = foreach ($item in $Spec) {
            $accountHome = if ($item.Account -ceq 'acct-a') { $homeA } else { $homeB }
            $entry = [ordered]@{
                account_name = $item.Account; codex_home = $accountHome; profile = 'review'; model = $item.Model; reason_code = $item.Reason
                recorded_at_utc = '2026-12-03T23:00:00Z'; expires_at_utc = $item.Expires
            }
            if ($item.Reason -ceq 'usage-limit') { $entry['expires_basis'] = 'default' }
            $entry['evidence'] = [ordered]@{ fixture = 'consistency' }
            $entry
        }
        Write-TestUtf8 -Path (Join-Path $base '.local\codex-account-health.json') -Text (ConvertTo-Json -InputObject ([ordered]@{ schema = 'ai-agents.codex-account-health.v1'; entries = @($entries) }) -Depth 6)
        return [pscustomobject]@{ Machine = $machine }
    }
    $future = '2026-12-04T02:00:00Z'
    $past = '2026-12-03T23:30:00Z'
    $scenarios = @(
        @{ Name = 'none'; Spec = @(); Usable = $true },
        @{ Name = 'usage-a'; Spec = @(@{ Account = 'acct-a'; Reason = 'usage-limit'; Model = $null; Expires = $future }); Usable = $true },
        @{ Name = 'usage-a-b'; Spec = @(@{ Account = 'acct-a'; Reason = 'usage-limit'; Model = $null; Expires = $future }, @{ Account = 'acct-b'; Reason = 'usage-limit'; Model = $null; Expires = $future }); Usable = $false; Kinds = @('usage-limit'); EntryOverride = $false },
        @{ Name = 'usage-a-b-expired'; Spec = @(@{ Account = 'acct-a'; Reason = 'usage-limit'; Model = $null; Expires = $past }, @{ Account = 'acct-b'; Reason = 'usage-limit'; Model = $null; Expires = $past }); Usable = $true },
        @{ Name = 'usage-b-expired-at-now'; Spec = @(@{ Account = 'acct-a'; Reason = 'usage-limit'; Model = $null; Expires = $future }, @{ Account = 'acct-b'; Reason = 'usage-limit'; Model = $null; Expires = $nowText }); Usable = $true },
        @{ Name = 'mns-a-primary-only'; Spec = @(@{ Account = 'acct-a'; Reason = 'model-not-supported'; Model = $primaryModel; Expires = $future }, @{ Account = 'acct-b'; Reason = 'model-not-supported'; Model = $primaryModel; Expires = $future }); Usable = $true },
        @{ Name = 'mns-all-models'; Spec = @(@{ Account = 'acct-a'; Reason = 'model-not-supported'; Model = $primaryModel; Expires = $future }, @{ Account = 'acct-a'; Reason = 'model-not-supported'; Model = $registryFallback[0]; Expires = $future }, @{ Account = 'acct-b'; Reason = 'model-not-supported'; Model = $primaryModel; Expires = $future }, @{ Account = 'acct-b'; Reason = 'model-not-supported'; Model = $registryFallback[0]; Expires = $future }); Usable = $false; Kinds = @('model-not-supported'); EntryOverride = $true },
        @{ Name = 'usage-a-mns-b'; Spec = @(@{ Account = 'acct-a'; Reason = 'usage-limit'; Model = $null; Expires = $future }, @{ Account = 'acct-b'; Reason = 'model-not-supported'; Model = $primaryModel; Expires = $future }, @{ Account = 'acct-b'; Reason = 'model-not-supported'; Model = $registryFallback[0]; Expires = $future }); Usable = $false; Kinds = @('model-not-supported', 'usage-limit'); EntryOverride = $true }
    )
    Test-Case 'CONSISTENCY-MATRIX 同一份狀態檔與時間點，選派入口選到 Codex 審查執行者，若且唯若派工入口有不靠覆寫的候選帳號；全部 model-not-supported 與混合情境的覆寫探測為兩端已知差異（design §7 B2）；選派入口以 -Tags external-review 選外部審查，沒有可用的 Codex 時為 omitted' {
        foreach ($scenario in $scenarios) {
            $fixture = & $makeConsistencyFixture ('consistency-' + $scenario.Name) $scenario.Spec
            $selection = Get-RunAccountCandidate -Profile 'review' -MachineConfigPath $fixture.Machine -FallbackModel $registryFallback -NowUtc $now
            $entryUsable = @($selection.candidates | Where-Object { -not [bool]$_.health_override }).Count -gt 0
            $output = & $hostPath -NoProfile -File $selectorScript -Type review -Tags external-review -RegistryPath $codexOnlyRegistry -MachineConfigPath $fixture.Machine -NowUtc $nowText 2>$null
            $document = (@($output | ForEach-Object { [string]$_ }) -join "`n") | ConvertFrom-Json
            $selectorUsable = ($null -ne $document.executor) -and ([string]$document.executor.platform -ceq 'codex')
            Assert-Equal $scenario.Usable $entryUsable ($scenario.Name + ' 派工入口的判定')
            Assert-Equal $scenario.Usable $selectorUsable ($scenario.Name + ' 選派入口的判定')
            Assert-Equal $entryUsable $selectorUsable ($scenario.Name + ' 兩個入口的判定一致')
            if (-not $scenario.Usable) {
                Assert-Equal 'account-health' @($document.skipped)[0].reason ($scenario.Name + ' 略過原因')
                Assert-Equal $scenario.Kinds @(@($document.skipped)[0].kinds) ($scenario.Name + ' 選派入口的略過種類')
                # 派工入口只有 model-not-supported 的帳號可被覆寫探測一次；usage-limit 帳號永不進入覆寫，兩端在這點上已知不同。
                Assert-Equal $scenario.EntryOverride (@($selection.candidates | Where-Object { [bool]$_.health_override }).Count -gt 0) ($scenario.Name + ' 派工入口的覆寫探測')
                $entryKinds = @($selection.skipped | ForEach-Object { if ($_.reason_code -ceq 'UsageLimitRecorded') { 'usage-limit' } elseif ($_.reason_code -ceq 'ModelNotSupportedRecorded') { 'model-not-supported' } } | Sort-Object -Unique)
                if (-not $scenario.EntryOverride) { Assert-Equal $scenario.Kinds $entryKinds ($scenario.Name + ' 派工入口的略過種類與選派入口一致') }
                else { Assert-True (@($entryKinds | Where-Object { $scenario.Kinds -notcontains $_ }).Count -eq 0) ($scenario.Name + ' 派工入口的略過種類是選派入口的子集') }
            }
        }
    }
    Test-Case 'CONSISTENCY-NO-SECOND-IMPL 選派入口不含健康項目的到期比較；派工入口的帳號模組不另寫與現在時間比較的有效期判定，只有 usage-limit 到期時間的計算比較了 NowUtc' {
        $selectorText = [IO.File]::ReadAllText($selectorScript)
        Assert-True (-not $selectorText.Contains('expires_at_utc')) '選派入口不應讀取 expires_at_utc'
        Assert-True (-not [regex]::IsMatch($selectorText, '-(gt|ge|lt|le)\s+\$(now|NowUtc)\b|\$(now|NowUtc)\s+-(gt|ge|lt|le)\b')) '選派入口不應另寫與現在時間的比較'
        $accountsPath = Join-Path $moduleRoot '40-accounts.ps1'
        $accountsAst = [Management.Automation.Language.Parser]::ParseFile($accountsPath, [ref]$null, [ref]$null)
        $comparisons = @($accountsAst.FindAll({
                    param($node)
                    $node -is [Management.Automation.Language.BinaryExpressionAst] -and
                    $node.Operator -in @('Greater', 'Less', 'Ge', 'Le', 'Igt', 'Ilt', 'Ige', 'Ile', 'Cgt', 'Clt', 'Cge', 'Cle') -and
                    $node.Extent.Text -match 'NowUtc'
                }, $true))
        foreach ($comparison in $comparisons) {
            $owner = $comparison.Parent
            while ($null -ne $owner -and $owner -isnot [Management.Automation.Language.FunctionDefinitionAst]) { $owner = $owner.Parent }
            Assert-True ($null -ne $owner -and $owner.Name -ceq 'Get-RunUsageLimitExpiry') ('不應在其他函式比較 NowUtc：' + $comparison.Extent.Text)
        }
        Assert-True (-not [regex]::IsMatch([IO.File]::ReadAllText($accountsPath), 'expires_at_utc\s*-(gt|ge|lt|le)')) '不應另寫 expires_at_utc 的比較'
    }
    Test-Case 'FALLBACK-NO-REAL-HEALTH 派工入口的備援選派固定帶 -MachineConfigPath 與 -NowUtc，不落到真實狀態檔' {
        $runText = [IO.File]::ReadAllText((Join-Path $moduleRoot '70-run.ps1'))
        $ast = [Management.Automation.Language.Parser]::ParseInput($runText, [ref]$null, [ref]$null)
        $function = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Get-RunFallbackSelection' }, $true))
        Assert-Equal 1 $function.Count
        $body = $function[0].Body.Extent.Text
        Assert-True ($body.Contains('-MachineConfigPath')) '備援選派應帶 -MachineConfigPath'
        Assert-True ($body.Contains('-NowUtc')) '備援選派應帶 -NowUtc'
    }

    # 靜態檢查。
    $libraryText = [IO.File]::ReadAllText($healthLibraryPath)
    $libraryAst = [Management.Automation.Language.Parser]::ParseFile($healthLibraryPath, [ref]$null, [ref]$null)
    Test-Case 'LIB-STATIC-PURE 共用函式檔只定義函式，不 dot-source、不寫檔、不呼叫網路、不讀環境變數' {
        $dotSources = @($libraryAst.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.InvocationOperator -eq [Management.Automation.Language.TokenKind]::Dot }, $true))
        $topLevel = @($libraryAst.EndBlock.Statements | Where-Object { $_ -isnot [Management.Automation.Language.FunctionDefinitionAst] })
        Assert-Equal 0 $dotSources.Count
        Assert-Equal 0 $topLevel.Count
        $forbidden = 'Set-Content|Add-Content|Out-File|New-Item|Remove-Item|Copy-Item|Move-Item|Rename-Item|Tee-Object|Export-|Invoke-WebRequest|Invoke-RestMethod|\$env:|GetEnvironmentVariable|WriteAllText|>>'
        Assert-True (-not [regex]::IsMatch($libraryText, $forbidden)) '發現不允許的寫檔、網路或環境變數用法'
    }
    Test-Case 'LIB-STATIC-NAMES 共用函式檔不使用派工入口專屬函式，也不定義 Register-、Clear-、Write- 開頭的函式' {
        Assert-True (-not $libraryText.Contains('Get-RunJsonProperty')) '不應使用 Get-RunJsonProperty'
        Assert-True (-not $libraryText.Contains('New-RunError')) '不應使用 New-RunError'
        $names = @($libraryAst.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
        Assert-True ($names.Count -gt 0) '應定義函式'
        Assert-Equal 0 @($names | Where-Object { $_ -match '^(Register|Clear|Write)-' }).Count
    }
    Test-Case 'WRAPPER-SINGLE-IMPL Test-RunHealthKeyMatch 只轉呼叫共用函式檔的 Test-CodexHealthKeyMatch，不自帶比對邏輯' {
        $accountsPath = Join-Path $moduleRoot '40-accounts.ps1'
        $accountsAst = [Management.Automation.Language.Parser]::ParseFile($accountsPath, [ref]$null, [ref]$null)
        $wrapper = @($accountsAst.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Test-RunHealthKeyMatch' }, $true))
        Assert-Equal 1 $wrapper.Count
        $body = $wrapper[0].Body.Extent.Text
        $calls = @($wrapper[0].Body.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -ceq 'Test-CodexHealthKeyMatch' }, $true))
        Assert-Equal 1 $calls.Count
        Assert-True (-not [regex]::IsMatch($body, '-ieq|TrimEnd|OrdinalIgnoreCase')) '包裝函式不應自帶比對邏輯'
    }
    # Get-CodexHealthDisplayEntry：面板顯示用的寬鬆讀取，與 Read-CodexHealthState 的嚴格判定分開。
    $displayRoot = New-TestDirectory -Name 'health-display'
    function Write-DisplayFile {
        param([string]$Name, [string]$Text)

        $path = Join-Path $displayRoot $Name
        [IO.File]::WriteAllText($path, $Text, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
        return $path
    }
    Test-Case 'DISPLAY-MISSING-FILE 檔案不存在時回傳空陣列' {
        $result = @(Get-CodexHealthDisplayEntry -Path (Join-Path $displayRoot 'not-created.json') -NowUtc $now)
        Assert-Equal 0 $result.Count
    }
    Test-Case 'DISPLAY-RELATIVE-PATH 相對路徑依 PowerShell 目前位置解析，不依行程目前目錄' {
        $relativeRoot = New-TestDirectory -Name 'health-display-relative'
        [IO.File]::WriteAllText((Join-Path $relativeRoot 'relative.json'), '{"schema":"ai-agents.codex-account-health.v1","entries":[{"account_name":"acct-rel","expires_at_utc":"2026-12-04T02:00:00Z"}]}', (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
        Push-Location -LiteralPath $relativeRoot
        try {
            $result = @(Get-CodexHealthDisplayEntry -Path 'relative.json' -NowUtc $now)
        }
        finally {
            Pop-Location
        }
        Assert-Equal 1 $result.Count
        Assert-Equal 'acct-rel' $result[0].entry.account_name
    }
    Test-Case 'DISPLAY-SCHEMA-MISMATCH schema 不符或無法解析時擲出例外' {
        $wrongSchema = Write-DisplayFile -Name 'wrong-schema.json' -Text '{"schema":"ai-agents.codex-account-health.v0","entries":[]}'
        $null = Assert-Throws -Script { $null = Get-CodexHealthDisplayEntry -Path $wrongSchema -NowUtc $now } -MessageContains 'schema 不符'
        $noSchema = Write-DisplayFile -Name 'no-schema.json' -Text '{"entries":[]}'
        $null = Assert-Throws -Script { $null = Get-CodexHealthDisplayEntry -Path $noSchema -NowUtc $now } -MessageContains 'schema 不符'
        $broken = Write-DisplayFile -Name 'broken.json' -Text '{"schema":'
        $null = Assert-Throws -Script { $null = Get-CodexHealthDisplayEntry -Path $broken -NowUtc $now }
    }
    Test-Case 'DISPLAY-NO-ENTRIES 缺 entries 屬性時回傳空陣列，不擲出例外' {
        $path = Write-DisplayFile -Name 'no-entries.json' -Text '{"schema":"ai-agents.codex-account-health.v1"}'
        $result = @(Get-CodexHealthDisplayEntry -Path $path -NowUtc $now)
        Assert-Equal 0 $result.Count
    }
    Test-Case 'DISPLAY-LENIENT 缺 account_name 的項目仍回傳，由呼叫端略過；非物件項目略過' {
        $path = Write-DisplayFile -Name 'lenient.json' -Text '{"schema":"ai-agents.codex-account-health.v1","entries":[{"profile":"review","expires_at_utc":"2026-12-04T01:00:00Z"},"text",null,{"account_name":"acct-a","expires_at_utc":"2026-12-04T02:00:00Z"}]}'
        $result = @(Get-CodexHealthDisplayEntry -Path $path -NowUtc $now)
        Assert-Equal 2 $result.Count
        Assert-True ($null -eq $result[0].entry.PSObject.Properties['account_name']) '第一筆應是缺 account_name 的項目'
        Assert-Equal 'acct-a' $result[1].entry.account_name
        Assert-True ($result[1].expires_at -is [DateTimeOffset]) 'expires_at 應為 DateTimeOffset'
        Assert-Equal '2026-12-04T02:00:00Z' $result[1].expires_at.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
    }
    Test-Case 'DISPLAY-STRICT-DIFFERS 同一份缺欄位的檔案，嚴格讀取整份無效而顯示讀取只略過該筆' {
        $strictRoot = New-TestDirectory -Name 'health-display-strict'
        $text = '{"schema":"ai-agents.codex-account-health.v1","entries":[{"account_name":"acct-a","expires_at_utc":"2026-12-04T02:00:00Z"}]}'
        $healthPath = Join-Path $strictRoot 'codex-account-health.json'
        [IO.File]::WriteAllText($healthPath, $text, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
        $strict = Read-CodexHealthState -MachineConfigPath (Join-Path $strictRoot 'machine.json') -NowUtc $now
        Assert-True $strict.file_exists '狀態檔應存在'
        Assert-True $strict.state_file_invalid '嚴格讀取應判定缺欄位的檔案無效'
        $display = @(Get-CodexHealthDisplayEntry -Path $healthPath -NowUtc $now)
        Assert-Equal 1 $display.Count
    }
    Test-Case 'DISPLAY-EXPIRY 到期時間無法解析的項目略過，等於 NowUtc 視為已過期，大於 NowUtc 才回傳' {
        $path = Write-DisplayFile -Name 'expiry.json' -Text '{"schema":"ai-agents.codex-account-health.v1","entries":[{"account_name":"unparsable","expires_at_utc":"not-a-time"},{"account_name":"missing"},{"account_name":"equal","expires_at_utc":"2026-12-04T00:00:00Z"},{"account_name":"past","expires_at_utc":"2026-12-03T00:00:00Z"},{"account_name":"future","expires_at_utc":"2026-12-04T00:00:01Z"}]}'
        $result = @(Get-CodexHealthDisplayEntry -Path $path -NowUtc $now)
        Assert-Equal 1 $result.Count
        Assert-Equal 'future' $result[0].entry.account_name
    }
}
finally {
    $exitCode = Complete-TestRun
}
exit $exitCode
