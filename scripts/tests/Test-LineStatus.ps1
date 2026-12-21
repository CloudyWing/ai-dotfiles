#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module -Name Microsoft.PowerShell.Utility
$scriptPath = Join-Path $PSScriptRoot '..\Get-LineStatus.ps1'
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('line-status-' + [guid]::NewGuid().ToString('N'))
$hostPath = (Get-Process -Id $PID).Path
$failed = 0
. (Join-Path $PSScriptRoot 'TestWait.ps1')

function Test-Case {
    param([string]$Id, [scriptblock]$Check)
    try {
        if (-not (& $Check)) { throw '條件不成立' }
        Write-Output "PASS $Id"
    }
    catch {
        $script:failed++
        Write-Output "FAIL $Id $($_.Exception.Message)"
    }
}

function Copy-LineStatusBundle {
    # 將 Get-LineStatus.ps1 與它必要的檔案（line-status\、lib\ascii-json.ps1、lib\codex-account-health.ps1）及派工 token 彙整用的 Get-LineCost.ps1 與其相依的 Get-ClaudeSessionUsage.ps1 複製到隔離目錄，回傳複製後的腳本路徑。
    param([Parameter(Mandatory)][string]$Destination)

    $scriptsDirectory = Split-Path -Parent $scriptPath
    $null = New-Item -ItemType Directory -Path $Destination, (Join-Path $Destination 'lib') -Force
    $copiedScript = Join-Path $Destination 'Get-LineStatus.ps1'
    Copy-Item -LiteralPath $scriptPath -Destination $copiedScript
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory 'line-status') -Destination (Join-Path $Destination 'line-status') -Recurse
    foreach ($costScript in @('Get-LineCost.ps1', 'Get-ClaudeSessionUsage.ps1')) {
        Copy-Item -LiteralPath (Join-Path $scriptsDirectory $costScript) -Destination (Join-Path $Destination $costScript)
    }
    foreach ($library in @('ascii-json.ps1', 'codex-account-health.ps1')) {
        Copy-Item -LiteralPath (Join-Path $scriptsDirectory ('lib\' + $library)) -Destination (Join-Path $Destination ('lib\' + $library))
    }
    return $copiedScript
}

function New-FakeQuotaScript {
    param(
        [string]$Path,
        [string]$Body
    )

    $content = "param([string]`$CodexHome)`r`n" + $Body + "`r`n"
    [IO.File]::WriteAllText($Path, $content, (New-Object Text.UTF8Encoding($true)))
    return $Path
}

# agy 權限設定夾具：<家目錄>\.gemini\antigravity-cli\settings.json 與 <家目錄>\.gemini\config\config.json。文字為空時不建立該檔。
function New-AgyPermissionFixture {
    param([string]$Name, [string]$SettingsText, [string]$ConfigText)

    $fixtureHome = Join-Path $tempRoot ('agy-home-' + $Name)
    $settings = Join-Path $fixtureHome '.gemini\antigravity-cli\settings.json'
    $config = Join-Path $fixtureHome '.gemini\config\config.json'
    New-Item -ItemType Directory -Force -Path $fixtureHome | Out-Null
    foreach ($pair in @(@($settings, $SettingsText), @($config, $ConfigText))) {
        if ([string]::IsNullOrEmpty([string]$pair[1])) { continue }
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent ([string]$pair[0])) | Out-Null
        [IO.File]::WriteAllText([string]$pair[0], [string]$pair[1], (New-Object Text.UTF8Encoding($false)))
    }
    return [pscustomobject]@{ Home = $fixtureHome; Settings = $settings; Config = $config }
}

# LOCALAPPDATA 夾具：有或沒有 agy\bin\agy.exe（內容為空的假檔，只供存在判定）。
function New-AgyLocalAppData {
    param([string]$Name, [bool]$WithAgy)

    $directory = Join-Path $tempRoot ('localappdata-' + $Name)
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
    if ($WithAgy) {
        $binDirectory = Join-Path $directory 'agy\bin'
        New-Item -ItemType Directory -Force -Path $binDirectory | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $binDirectory 'agy.exe'), [byte[]]@(77, 90))
    }
    return $directory
}

# 子行程環境注入：PATH 移除含 agy.* 的目錄（-ExtraPathDirectory 可補回一個目錄），LOCALAPPDATA 與 USERPROFILE 指向夾具。回傳結束碼與標準輸出文字。
function Invoke-HostWithAgyEnvironment {
    param([string[]]$ArgumentList, [string]$LocalAppData, [string]$UserProfileDirectory, [string]$ExtraPathDirectory)

    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $hostPath
    foreach ($argument in $ArgumentList) { $info.ArgumentList.Add($argument) }
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $kept = @([Environment]::GetEnvironmentVariable('PATH') -split ';' | Where-Object {
            -not [string]::IsNullOrWhiteSpace($_) -and @(Get-ChildItem -LiteralPath $_ -Filter 'agy.*' -File -ErrorAction SilentlyContinue).Count -eq 0
        })
    if (-not [string]::IsNullOrWhiteSpace($ExtraPathDirectory)) { $kept = @($ExtraPathDirectory) + $kept }
    $info.Environment['PATH'] = $kept -join ';'
    $info.Environment['LOCALAPPDATA'] = $LocalAppData
    $info.Environment['USERPROFILE'] = $UserProfileDirectory
    $process = [Diagnostics.Process]::Start($info)
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $process.WaitForExit()
    $stdout = $stdoutTask.GetAwaiter().GetResult()
    $null = $stderrTask.GetAwaiter().GetResult()
    return [pscustomobject]@{ Code = $process.ExitCode; Text = $stdout }
}

try {
    New-Item -ItemType Directory -Path $tempRoot | Out-Null
    # 靜態檢查讀主檔加上 line-status 下全部函式檔的合併文字。
    $lineStatusFiles = @((Resolve-Path $scriptPath).Path) + @(Get-ChildItem -LiteralPath (Join-Path (Split-Path -Parent (Resolve-Path $scriptPath).Path) 'line-status') -Filter '*.ps1' | Sort-Object -Property Name | ForEach-Object { $_.FullName })
    $text = (@($lineStatusFiles | ForEach-Object { [IO.File]::ReadAllText($_) })) -join "`n"
    Test-Case C01 {
        $ok = $lineStatusFiles.Count -eq 9
        foreach ($file in $lineStatusFiles) {
            $bytes = [IO.File]::ReadAllBytes($file)
            $tokens = $null; $errors = $null
            $null = [Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
            if (-not ($bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191 -and $errors.Count -eq 0)) { $ok = $false; Write-Output ('  C01 不合格：' + $file) }
        }
        $ok
    }
    Test-Case C02 { $text -notmatch 'Set-Content|Add-Content|Out-File|New-Item|Remove-Item|Copy-Item|Move-Item|Rename-Item|Set-ItemProperty|Tee-Object|Export-|\[IO\.File\]::(?:Write|Append|Create|Delete|Move|Copy)|WriteAllText|>>' }
    Test-Case C03 { ([regex]::Matches($text, "'git'")).Count -eq 1 -and $text -match '(?s)function Invoke-Git.*?--no-optional-locks.*?Invoke-ExternalCommand -FilePath ''git''' }
    . $scriptPath
    Test-Case C04 {
        (Get-NextStepSummary @('Developer 派工：P1=Codex、P2=Codex', 'Reviewer 審查本輪 diff。之後驗收。')) -eq 'Reviewer 審查本輪 diff。' -and
        (Get-NextStepSummary @('`[派工] 自己做（需要對話脈絡）：P1 規則檔撰寫', '實作 Phase 1 至 9。其餘')) -eq '實作 Phase 1 至 9。' -and
        (Get-NextStepSummary @('`[派工判定: 不派] P1 規則檔撰寫', '實作 Phase 1 至 9。其餘')) -eq '實作 Phase 1 至 9。' -and
        (Get-NextStepSummary @('00. 最新進度：X。下一步派 Y。')) -eq '最新進度：X。' -and
        (Get-NextStepSummary @('P5（instructions.md T023 到 T025）待使用者同意；之後驗收。')) -eq 'P5（instructions.md T023 到 T025）待使用者同意；之後驗收。'
    }
    Test-Case C04b {
        (Get-NextStepSummary @('派工判定規則已確認，接著整理文件。', '進入下一階段。')) -eq '派工判定規則已確認，接著整理文件。' -and
        (Get-NextStepSummary @('派工] 後續整理文件。')) -eq '派工] 後續整理文件。' -and
        (Get-NextStepSummary @('[派工]沒有空白的一般敘述。')) -eq '派工]沒有空白的一般敘述。' -and
        (Get-NextStepSummary @('1. [派工] 自己做（小改動）：P1', '實作 Phase 1。')) -eq '實作 Phase 1。' -and
        $null -eq (Get-NextStepSummary @('[派工判定: 不派] P1 規則檔撰寫'))
    }
    Test-Case C05 { $null -eq (Get-NextStepSummary @('Developer 派工：P1=Codex')) -and $null -eq (Get-NextStepSummary @('P1：E=是、T=是。', 'P2：E=是')) -and $null -eq (Get-NextStepSummary @()) }

    # 檢查點類型：清單與表格兩種格式都去除反引號，括號說明原樣保留，無檢查點檔時為 null。
    $kDirectory = Join-Path $tempRoot 'checkpoint-type'
    New-Item -ItemType Directory -Force -Path $kDirectory | Out-Null
    $kNoBom = New-Object Text.UTF8Encoding($false)
    $kList = Join-Path $kDirectory 'list.md'
    $kTable = Join-Path $kDirectory 'table.md'
    $kParen = Join-Path $kDirectory 'paren.md'
    [IO.File]::WriteAllText($kList, "- 檢查點類型：``developer-collected```r`n- 下一站：Reviewer 審查。", $kNoBom)
    [IO.File]::WriteAllText($kTable, "| 欄位 | 值 |`r`n| --- | --- |`r`n| 檢查點類型 | ``design-accepted`` |`r`n| 下一站 | Developer 派工。 |", $kNoBom)
    [IO.File]::WriteAllText($kParen, "- 檢查點類型：``developer-collected``（Phase 1 至 3 已回收）", $kNoBom)
    Test-Case K01 { (Get-CheckpointSummary -Path $kList).Type -ceq 'developer-collected' -and (Get-CheckpointSummary -Path $kTable).Type -ceq 'design-accepted' }
    Test-Case K02 { (Get-CheckpointSummary -Path $kParen).Type -ceq 'developer-collected（Phase 1 至 3 已回收）' }
    Test-Case K03 { $null -eq (Get-CheckpointSummary -Path (Join-Path $kDirectory 'missing.md')) }

    # 線訊號：CreatedUtc、HasRequirementSummary、HasDesign、ReportUpdatedUtc。
    $nRoot = Join-Path $tempRoot 'line-signals'
    function New-SignalLine {
        param([string]$Slug, [string]$LineJson, [string[]]$HandoffFiles = @(), [hashtable]$ReportFiles = @{}, [hashtable]$RunFiles = @{}, [Nullable[DateTime]]$LineFileUtc)
        $handoffDirectory = Join-Path $nRoot ".local\ai-sessions\handoff\$Slug"
        $reportDirectory = Join-Path $nRoot ".local\ai-sessions\report\$Slug"
        New-Item -ItemType Directory -Force -Path $handoffDirectory | Out-Null
        $lineFile = Join-Path $handoffDirectory 'line.json'
        [IO.File]::WriteAllText($lineFile, $LineJson, $kNoBom)
        if ($null -ne $LineFileUtc) { [IO.File]::SetLastWriteTimeUtc($lineFile, $LineFileUtc) }
        foreach ($name in $HandoffFiles) { [IO.File]::WriteAllText((Join-Path $handoffDirectory $name), 'x', $kNoBom) }
        if ($ReportFiles.Count -gt 0 -or $RunFiles.Count -gt 0) { New-Item -ItemType Directory -Force -Path $reportDirectory | Out-Null }
        foreach ($name in $ReportFiles.Keys) {
            $path = Join-Path $reportDirectory $name
            [IO.File]::WriteAllText($path, 'x', $kNoBom)
            [IO.File]::SetLastWriteTimeUtc($path, $ReportFiles[$name])
        }
        if ($RunFiles.Count -gt 0) {
            New-Item -ItemType Directory -Force -Path (Join-Path $reportDirectory 'runs') | Out-Null
            foreach ($name in $RunFiles.Keys) {
                $path = Join-Path $reportDirectory ('runs\' + $name)
                [IO.File]::WriteAllText($path, 'x', $kNoBom)
                [IO.File]::SetLastWriteTimeUtc($path, $RunFiles[$name])
            }
        }
        return Get-LineRecord -Root $nRoot -LineFile (Get-Item -LiteralPath $lineFile)
    }
    $nFull = New-SignalLine -Slug 'n-full' -LineJson '{"line-slug":"n-full","created-at-utc":"2026-11-01T01:02:03.4567890Z"}' -HandoffFiles @('requirement-summary.md', 'design.md') -ReportFiles @{ 'a.md' = [DateTime]::new(2026, 11, 2, 0, 0, 0, [DateTimeKind]::Utc); 'b.md' = [DateTime]::new(2026, 11, 3, 4, 5, 6, [DateTimeKind]::Utc) } -RunFiles @{ 'x.record.json' = [DateTime]::new(2026, 11, 9, 0, 0, 0, [DateTimeKind]::Utc) }
    $nSummaryOnly = New-SignalLine -Slug 'n-summary' -LineJson '{"line-slug":"n-summary","created-at-utc":"2026-11-01T01:02:03Z"}' -HandoffFiles @('requirement-summary.md')
    $nFileTime = [DateTime]::new(2026, 10, 20, 8, 9, 10, [DateTimeKind]::Utc)
    $nBare = New-SignalLine -Slug 'n-bare' -LineJson '{"line-slug":"n-bare"}' -LineFileUtc $nFileTime
    $nBadDate = New-SignalLine -Slug 'n-baddate' -LineJson '{"line-slug":"n-baddate","created-at-utc":"not-a-date"}' -LineFileUtc $nFileTime
    $nBroken = New-SignalLine -Slug 'n-broken' -LineJson '{ not json' -HandoffFiles @('requirement-summary.md', 'design.md') -ReportFiles @{ 'a.md' = [DateTime]::new(2026, 11, 2, 0, 0, 0, [DateTimeKind]::Utc) }
    $nIntent = New-SignalLine -Slug 'n-intent' -LineJson '{"line-slug":"n-intent"}' -ReportFiles @{ 'intent-acceptance.md' = [DateTime]::new(2026, 11, 2, 0, 0, 0, [DateTimeKind]::Utc) }
    $nClosure = New-SignalLine -Slug 'n-closure' -LineJson '{"line-slug":"n-closure"}' -ReportFiles @{ 'closure-report.md' = [DateTime]::new(2026, 11, 2, 0, 0, 0, [DateTimeKind]::Utc) }
    $nImplementOnly = New-SignalLine -Slug 'n-implement' -LineJson '{"line-slug":"n-implement"}' -ReportFiles @{ 'implement-closure-report.md' = [DateTime]::new(2026, 11, 2, 0, 0, 0, [DateTimeKind]::Utc) }
    $nRunsOnly = New-SignalLine -Slug 'n-runsonly' -LineJson '{"line-slug":"n-runsonly"}' -RunFiles @{ 'closure-report.md' = [DateTime]::new(2026, 11, 2, 0, 0, 0, [DateTimeKind]::Utc) }
    $nBrokenClosure = New-SignalLine -Slug 'n-brokenclosure' -LineJson '{ not json' -ReportFiles @{ 'closure-report.md' = [DateTime]::new(2026, 11, 2, 0, 0, 0, [DateTimeKind]::Utc) }
    $nRaw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $nRoot -SkipQuota -SkipUsage -AsJson
    $nJson = ($nRaw -join "`n") | ConvertFrom-Json
    $nJsonFull = @($nJson.lines | Where-Object { $_.LineSlug -eq 'n-full' })
    Test-Case N01 {
        $nFull.HasRequirementSummary -eq $true -and $nFull.HasDesign -eq $true -and $nSummaryOnly.HasRequirementSummary -eq $true -and $nSummaryOnly.HasDesign -eq $false -and $nBare.HasRequirementSummary -eq $false -and $nBare.HasDesign -eq $false -and
        $nFull.HasRequirementSummary -is [bool] -and $nBare.HasDesign -is [bool] -and
        $nJsonFull.Count -eq 1 -and (($nJsonFull[0].PSObject.Properties.Name -join ',') -eq 'LineSlug,Kind,SemanticLabel,WorkRoot,CheckpointType,NextStop,NextStepSummary,CheckpointUpdatedUtc,CreatedUtc,HasRequirementSummary,HasDesign,ReportUpdatedUtc,HasClosureReport,Error,dispatchTokens') -and $nJsonFull[0].HasDesign -eq $true
    }
    Test-Case N02 { $nFull.ReportUpdatedUtc -ceq '2026-11-03T04:05:06Z' -and ([DateTime]$nJsonFull[0].ReportUpdatedUtc).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') -ceq '2026-11-03T04:05:06Z' }
    Test-Case N03 { $null -eq $nBare.ReportUpdatedUtc -and $null -eq $nSummaryOnly.ReportUpdatedUtc }
    Test-Case N04 { $nFull.CreatedUtc -ceq '2026-11-01T01:02:03Z' -and $nSummaryOnly.CreatedUtc -ceq '2026-11-01T01:02:03Z' }
    Test-Case N05 { $nBare.CreatedUtc -ceq '2026-10-20T08:09:10Z' -and $nBadDate.CreatedUtc -ceq '2026-10-20T08:09:10Z' -and $null -eq $nBare.Error -and $null -eq $nBadDate.Error }
    Test-Case N06 { $nBroken.Error -match '^line\.json 解析失敗' -and $null -eq $nBroken.CreatedUtc -and $nBroken.HasRequirementSummary -eq $false -and $nBroken.HasDesign -eq $false -and $null -eq $nBroken.ReportUpdatedUtc }
    Test-Case N07 { $nIntent.HasClosureReport -eq $true -and $nClosure.HasClosureReport -eq $true }
    Test-Case N08 { $nImplementOnly.HasClosureReport -eq $false -and $nBare.HasClosureReport -eq $false -and $nRunsOnly.HasClosureReport -eq $false -and $nFull.HasClosureReport -is [bool] }
    Test-Case N09 { $nBrokenClosure.Error -match '^line\.json 解析失敗' -and $nBrokenClosure.HasClosureReport -eq $false }
    Test-Case N10 {
        $nJsonLines = @{}
        foreach ($item in @($nJson.lines)) { $nJsonLines[[string]$item.LineSlug] = $item }
        $nTextRaw = (& $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $nRoot -SkipQuota) -join "`n"
        $nJsonLines['n-intent'].HasClosureReport -is [bool] -and $nJsonLines['n-intent'].HasClosureReport -eq $true -and $nJsonLines['n-closure'].HasClosureReport -eq $true -and
        $nJsonLines['n-implement'].HasClosureReport -eq $false -and $nJsonLines['n-runsonly'].HasClosureReport -eq $false -and $nJsonLines['n-bare'].HasClosureReport -eq $false -and
        $nTextRaw -notmatch 'HasClosureReport'
    }

    $repo =(Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    $top = [IO.Path]::GetFullPath((& git -C $repo rev-parse --show-toplevel).Trim())
    if ($LASTEXITCODE -ne 0) { throw '無法取得 Git 工作樹' }
    $common = (& git -C $repo rev-parse --git-common-dir).Trim()
    if ($LASTEXITCODE -ne 0) { throw '無法取得 Git 共用目錄' }
    $main = [IO.Directory]::GetParent([IO.Path]::GetFullPath([IO.Path]::Combine($repo, $common))).FullName
    $linked = $null
    if (-not [string]::Equals($top, $main, [StringComparison]::OrdinalIgnoreCase)) { $linked = $top }
    else {
        $worktrees = @(& git -C $repo worktree list --porcelain)
        if ($LASTEXITCODE -ne 0) { throw '無法列出 Git 工作樹' }
        foreach ($entry in $worktrees) {
            if ($entry -match '^worktree (.+)$' -and -not [string]::Equals([IO.Path]::GetFullPath($Matches[1]), $main, [StringComparison]::OrdinalIgnoreCase)) { $linked = [IO.Path]::GetFullPath($Matches[1]); break }
        }
    }
    if ($null -eq $linked) { Write-Output 'SKIP C06a 無 linked worktree' }
    else {
        $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot "$main;$linked" -SkipQuota -AsJson
        $code = $LASTEXITCODE
        $gitJson = ($raw -join "`n") | ConvertFrom-Json
        $mainStatus = @($gitJson.workRoots | Where-Object { $_.Path -eq $main })
        $linkedStatus = @($gitJson.workRoots | Where-Object { $_.Path -eq $linked })
        if ($mainStatus.Count -eq 0) { $mainStatus = @(Get-WorkRootGitStatus -Root $main) }
        if ($linkedStatus.Count -eq 0) { $linkedStatus = @(Get-WorkRootGitStatus -Root $linked) }
        $mainProbe = Invoke-Git -Root $main -Arguments @('rev-parse', '--is-inside-work-tree')
        if ($mainProbe.ExitCode -ne 0 -and $mainProbe.StdErr -match 'Permission denied') {
            Test-Case C06aLinked { $code -eq 0 -and @($gitJson.scannedRoots).Count -eq 2 -and $linkedStatus[0].IsLinkedWorktree -eq $true }
            Write-Output 'SKIP C06aMain sandbox 拒絕存取主工作樹'
        }
        else { Test-Case C06a { $code -eq 0 -and @($gitJson.scannedRoots).Count -eq 2 -and $mainStatus[0].IsLinkedWorktree -eq $false -and $linkedStatus[0].IsLinkedWorktree -eq $true } }
    }
    foreach ($root in @($tempRoot)) {
        $handoff = Join-Path $root '.local\ai-sessions\handoff\fixture-line'
        $report = Join-Path $root '.local\ai-sessions\report\fixture-line'
        New-Item -ItemType Directory -Force -Path $handoff, $report | Out-Null
        [IO.File]::WriteAllText((Join-Path $handoff 'line.json'), '{"line-slug":"fixture-line"}', (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText((Join-Path $report 'handoff-checkpoint.md'), "- 下一站：Developer 派工：P1=Codex`r`n  - Reviewer 審查本輪 diff。之後驗收。", (New-Object Text.UTF8Encoding($false)))
    }
    $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $tempRoot -SkipQuota -AsJson
    $code = $LASTEXITCODE
    $json = ($raw -join "`n") | ConvertFrom-Json
    Test-Case C06b { $code -eq 0 -and @($json.lines | Where-Object { $_.NextStepSummary -eq 'Reviewer 審查本輪 diff。' -and $_.NextStop -match 'Developer 派工' }).Count -eq 1 }
    Test-Case C07 { ($raw -join '') -notmatch '[^\u0000-\u007f]' -and $json.lines[0].NextStepSummary -match '[\u4e00-\u9fff]' }
    # 未帶 -SkipQuota 的案例一律經 Invoke-HostWithAgyEnvironment 執行（PATH 移除 agy、LOCALAPPDATA 指向沒有 agy 的夾具），不啟動本機真的 agy。
    $isolatedLocalAppData = New-AgyLocalAppData -Name 'isolated' -WithAgy $false
    $isolatedHome = (New-AgyPermissionFixture -Name 'isolated').Home
    $emptyRun = Invoke-HostWithAgyEnvironment -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath, '-WorkRoot', (Join-Path $tempRoot 'nope'), '-MachineConfigPath', (Join-Path $tempRoot 'missing.json'), '-AsJson') -LocalAppData $isolatedLocalAppData -UserProfileDirectory $isolatedHome
    $raw = $emptyRun.Text -split "`r?`n"
    $empty = ($raw -join "`n") | ConvertFrom-Json
    Test-Case C08 { ($raw -join "`n").TrimStart().StartsWith('{') -and @($empty.warnings).Count -eq 1 -and @($empty.quota).Count -eq 0 }
    Test-Case C09 { $emptyRun.Code -eq 0 -and @($empty.lines).Count -eq 0 -and @($empty.workRoots).Count -eq 0 -and @($empty.scannedRoots).Count -eq 0 }
    $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -SkipQuota -AsJson
    $actual = ($raw -join "`n") | ConvertFrom-Json
    if (-not (Test-Path (Join-Path $env:USERPROFILE '.ai-agents'))) { Write-Output 'SKIP C10 .ai-agents 不存在' }
    else {
        Test-Case C10 { $LASTEXITCODE -eq 0 -and (@(Get-ChildItem -LiteralPath (Join-Path $env:USERPROFILE '.ai-agents\.claude\worktrees') -Directory -ErrorAction SilentlyContinue).Count -eq 0 -or @($actual.scannedRoots | Where-Object { $_ -like (Join-Path $env:USERPROFILE '.ai-agents\.claude\worktrees\*') }).Count -gt 0) }
        if ($PSScriptRoot -like (Join-Path $env:USERPROFILE '.ai-agents\.claude\worktrees\status-board-p2*')) {
            Test-Case C10Line { @($actual.lines | Where-Object { $_.LineSlug -eq 'status-board-p2' }).Count -gt 0 }
        }
        else { Write-Output 'SKIP C10Line 非 status-board-p2 worktree' }
    }
    # 預設掃描範圍只有主 checkout 與其 git worktree，不含其他專案。
    $defaultMain = Join-Path $env:USERPROFILE '.ai-agents'
    $allowedRoots = @($defaultMain)
    if (Test-Path -LiteralPath $defaultMain -PathType Container) {
        $allowedRoots += @(git -C $defaultMain worktree list --porcelain | Where-Object { $_.StartsWith('worktree ') } | ForEach-Object { $_.Substring(9).Replace('/', '\') })
    }
    Test-Case C11 { @($actual.scannedRoots | Where-Object { $allowedRoots -notcontains $_ }).Count -eq 0 }
    $executorLines = @($actual.lines | Where-Object { $_.NextStop -match '^`?\[(?:派工\] |派工判定: )|^(?:Developer 派工|P\d+[=＝:：])' })
    if ($executorLines.Count -eq 0) { Write-Output 'SKIP C12 樣本不足' }
    else { Test-Case C12 { @($executorLines | Where-Object { $_.NextStepSummary -match '^`?\[(?:派工\] |派工判定: )|^(?:Developer 派工|P\d+[=＝:：])' }).Count -eq 0 } }
    $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot ';' -SkipQuota -AsJson
    $code = $LASTEXITCODE
    $fallback = ($raw -join "`n") | ConvertFrom-Json
    Test-Case C13 { $code -eq 0 -and (($fallback.scannedRoots -join ';') -eq ($actual.scannedRoots -join ';')) }

    $noHandoff = $null
    foreach ($name in @('claude-plugins', 'scripts', 'skills', 'docs')) {
        $candidate = Join-Path $repo $name
        if ((Test-Path -LiteralPath $candidate -PathType Container) -and -not (Test-Path -LiteralPath (Join-Path $candidate '.local\ai-sessions\handoff') -PathType Container)) {
            $noHandoff = (Get-Item -LiteralPath $candidate).FullName.TrimEnd('\')
            break
        }
    }
    $literal = Join-Path $tempRoot 'repo[1]'
    $plain = Join-Path $tempRoot 'plain'
    New-Item -ItemType Directory -Path $literal, $plain | Out-Null
    if ($null -eq $noHandoff) { Write-Output 'SKIP C14 C14g C15 C16 無可用夾具' }
    else {
        $probe = Invoke-Git -Root $noHandoff -Arguments @('rev-parse', '--is-inside-work-tree')
        $indexPath = $null
        $beforeHash = $null
        if ($probe.ExitCode -eq 0 -and $probe.StdErr -notmatch 'Permission denied') {
            $dir = Invoke-Git -Root $noHandoff -Arguments @('rev-parse', '--git-dir')
            $commonDir = Invoke-Git -Root $noHandoff -Arguments @('rev-parse', '--git-common-dir')
            $gitPath = [IO.Path]::GetFullPath([IO.Path]::Combine($noHandoff, $dir.StdOut.Trim()))
            $commonPath = [IO.Path]::GetFullPath([IO.Path]::Combine($noHandoff, $commonDir.StdOut.Trim()))
            $indexPath = Join-Path $gitPath 'index'
            if (Test-Path -LiteralPath $indexPath) { $beforeHash = (Get-FileHash -LiteralPath $indexPath -Algorithm SHA256).Hash }
        }
        $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $tempRoot -ForceWorkRoot $noHandoff -SkipQuota -AsJson
        $code = $LASTEXITCODE
        $forced = ($raw -join "`n") | ConvertFrom-Json
        $row = @($forced.workRoots | Where-Object { $_.Path -eq $noHandoff })
        Test-Case C14 { $code -eq 0 -and $row.Count -eq 1 -and @($forced.scannedRoots | Where-Object { $_ -eq $noHandoff }).Count -eq 1 -and @($forced.lines | Where-Object { $_.WorkRoot -eq $noHandoff }).Count -eq 0 }
        if ($null -eq $indexPath) { Write-Output 'SKIP C14g Git 資料無法讀取' }
        else {
            $afterHash = $null
            if (Test-Path -LiteralPath $indexPath) { $afterHash = (Get-FileHash -LiteralPath $indexPath -Algorithm SHA256).Hash }
            Test-Case C14g { $dir.ExitCode -eq 0 -and $commonDir.ExitCode -eq 0 -and $null -eq $row[0].Error -and -not [string]::IsNullOrEmpty($row[0].Branch) -and $row[0].IsLinkedWorktree -eq (-not [string]::Equals($gitPath, $commonPath, [StringComparison]::OrdinalIgnoreCase)) -and $beforeHash -eq $afterHash }
        }
        $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot "$tempRoot;$noHandoff" -SkipQuota -AsJson
        $unforced = ($raw -join "`n") | ConvertFrom-Json
        Test-Case C15 { $LASTEXITCODE -eq 0 -and @($unforced.workRoots | Where-Object { $_.Path -eq $noHandoff }).Count -eq 0 -and @($unforced.scannedRoots | Where-Object { $_ -eq $noHandoff }).Count -eq 1 }
        $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $noHandoff -ForceWorkRoot "$noHandoff;$($noHandoff.ToUpperInvariant())" -SkipQuota -AsJson
        $dedup = ($raw -join "`n") | ConvertFrom-Json
        $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $tempRoot -ForceWorkRoot $tempRoot -SkipQuota -AsJson
        $dedupLines = ($raw -join "`n") | ConvertFrom-Json
        Test-Case C16 { @($dedup.scannedRoots | Where-Object { $_ -eq $noHandoff }).Count -eq 1 -and @($dedup.workRoots | Where-Object { $_.Path -eq $noHandoff }).Count -eq 1 -and @($dedupLines.lines | Where-Object { $_.LineSlug -eq 'fixture-line' }).Count -eq 1 }
    }
    $none = Join-Path $tempRoot 'nope'
    $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $none -ForceWorkRoot (Join-Path $tempRoot '*') -SkipQuota -AsJson
    $wild = ($raw -join "`n") | ConvertFrom-Json
    $wildCode = $LASTEXITCODE
    $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $none -ForceWorkRoot (Join-Path $tempRoot 'missing') -SkipQuota -AsJson
    $missing = ($raw -join "`n") | ConvertFrom-Json
    Test-Case C17 { $wildCode -eq 0 -and $LASTEXITCODE -eq 0 -and @($wild.scannedRoots).Count -eq 0 -and @($wild.workRoots).Count -eq 0 -and @($wild.warnings).Count -eq 0 -and @($missing.scannedRoots).Count -eq 0 -and @($missing.workRoots).Count -eq 0 -and @($missing.warnings).Count -eq 0 }
    $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $none -ForceWorkRoot $literal -SkipQuota -AsJson
    $literalResult = ($raw -join "`n") | ConvertFrom-Json
    Test-Case C18 { $LASTEXITCODE -eq 0 -and @($literalResult.scannedRoots | Where-Object { $_ -eq $literal }).Count -eq 1 -and @($literalResult.workRoots | Where-Object { $_.Path -eq $literal }).Count -eq 1 }
    $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $none -ForceWorkRoot $plain -SkipQuota -AsJson
    $plainResult = ($raw -join "`n") | ConvertFrom-Json
    Test-Case C19 { $LASTEXITCODE -eq 0 -and @($plainResult.workRoots).Count -eq 1 -and $plainResult.workRoots[0].Path -eq $plain -and $null -ne $plainResult.workRoots[0].Error -and $null -eq $plainResult.workRoots[0].DirtyCount }
    $raw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $tempRoot -SkipQuota -AsJson
    $original = ($raw -join "`n") | ConvertFrom-Json
    $encodedCommand = "& '" + $scriptPath.Replace("'", "''") + "' -WorkRoot '" + $tempRoot.Replace("'", "''") + "' -ForceWorkRoot '' -SkipQuota -AsJson"
    $encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($encodedCommand))
    $emptyResult = Invoke-ExternalCommand -FilePath $hostPath -ArgumentList @('-NoProfile', '-EncodedCommand', $encodedCommand)
    $emptyForce = $emptyResult.StdOut | ConvertFrom-Json
    Test-Case C20 { $emptyResult.ExitCode -eq 0 -and (($original.PSObject.Properties.Name -join ',') -eq 'schema,generatedAtUtc,scannedRoots,warnings,workRoots,lines,quota,dispatch') -and $original.schema -eq 'ai-agents.line-status.v1' -and (($original | Select-Object * -ExcludeProperty generatedAtUtc | ConvertTo-Json -Depth 6) -eq ($emptyForce | Select-Object * -ExcludeProperty generatedAtUtc | ConvertTo-Json -Depth 6)) }
    Test-Case C21 {
        $tokens = $null; $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile((Resolve-Path $scriptPath).Path, [ref]$tokens, [ref]$errors)
        (($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }) -join ',') -eq 'WorkRoot,MachineConfigPath,ForceWorkRoot,WithCheckpointOnly,SkipQuota,SkipUsage,AsJson,IncludeDefaultWorkRoot' -and $ast.ParamBlock.Parameters[2].StaticType -eq [string[]]
    }

    # 預設 work-root 清單改由 git worktree list 動態取得，測試以暫存 USERPROFILE 內的 .ai-agents 夾具驗證。
    function Invoke-LineStatusWithProfile {
        param([string]$ProfilePath, [string[]]$ScriptArguments)
        $previousProfile = $env:USERPROFILE
        try {
            $env:USERPROFILE = $ProfilePath
            $output = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath @ScriptArguments -SkipQuota -AsJson
            return [pscustomobject]@{ Code = $LASTEXITCODE; Json = (($output -join "`n") | ConvertFrom-Json) }
        }
        finally { $env:USERPROFILE = $previousProfile }
    }
    $dynHome = Join-Path $tempRoot 'dyn-home'
    $dynMain = Join-Path $dynHome '.ai-agents'
    $dynTreeA = Join-Path $dynHome 'trees\line-a'
    $dynTreeB = Join-Path $dynHome 'trees[1]\line-b'
    New-Item -ItemType Directory -Force -Path $dynMain, (Split-Path -Parent $dynTreeA), (Split-Path -Parent $dynTreeB) | Out-Null
    $gitSetup = @(
        @('-C', $dynMain, 'init', '-q', '-b', 'main'),
        @('-C', $dynMain, '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', '-c', 'commit.gpgsign=false', 'commit', '-q', '--allow-empty', '-m', 'init'),
        @('-C', $dynMain, 'worktree', 'add', '-q', '-b', 'dyn-a', $dynTreeA),
        @('-C', $dynMain, 'worktree', 'add', '-q', '-b', 'dyn-b', $dynTreeB)
    )
    $dynReady = $true
    foreach ($gitArguments in $gitSetup) {
        & git @gitArguments *> $null
        if ($LASTEXITCODE -ne 0) { $dynReady = $false; break }
    }
    if (-not $dynReady) { Write-Output 'SKIP W01 W02 W03 W04 W05 無法建立 git 夾具' }
    else {
        foreach ($dynRoot in @($dynMain, $dynTreeA, $dynTreeB)) {
            New-Item -ItemType Directory -Force -Path (Join-Path $dynRoot '.local\ai-sessions\handoff') | Out-Null
        }
        $dynExtra = Join-Path $tempRoot 'dyn-extra'
        New-Item -ItemType Directory -Force -Path (Join-Path $dynExtra '.local\ai-sessions\handoff') | Out-Null
        $dynBase = Invoke-LineStatusWithProfile -ProfilePath $dynHome -ScriptArguments @()
        Test-Case W01 {
            $roots = @($dynBase.Json.scannedRoots)
            $dynBase.Code -eq 0 -and $roots.Count -eq 3 -and $roots -contains $dynMain -and $roots -contains $dynTreeA -and $roots -contains $dynTreeB -and @($dynBase.Json.warnings).Count -eq 0
        }
        Test-Case W02 {
            $include = Invoke-LineStatusWithProfile -ProfilePath $dynHome -ScriptArguments @('-IncludeDefaultWorkRoot', '-WorkRoot', $dynExtra)
            $roots = @($include.Json.scannedRoots)
            $include.Code -eq 0 -and $roots.Count -eq 4 -and $roots[0] -eq $dynMain -and $roots[3] -eq $dynExtra -and $roots -contains $dynTreeA -and $roots -contains $dynTreeB
        }
        Test-Case W03 {
            $upper = Invoke-LineStatusWithProfile -ProfilePath $dynHome -ScriptArguments @('-IncludeDefaultWorkRoot', '-WorkRoot', $dynMain.ToUpperInvariant())
            $roots = @($upper.Json.scannedRoots)
            $upper.Code -eq 0 -and @($roots | Where-Object { [string]::Equals($_, $dynMain, [StringComparison]::OrdinalIgnoreCase) }).Count -eq 1 -and $roots.Count -eq 3
        }
        Test-Case W04 {
            $roots = @($dynBase.Json.scannedRoots)
            $roots -contains $dynTreeB -and $dynTreeB -match '\[1\]' -and @($dynBase.Json.workRoots | Where-Object { $_.Path -eq $dynTreeB -and $_.IsLinkedWorktree -eq $true -and $null -eq $_.Error }).Count -eq 1
        }
        Test-Case W05 {
            $explicit = Invoke-LineStatusWithProfile -ProfilePath $dynHome -ScriptArguments @('-WorkRoot', $dynExtra)
            $explicitRoots = @($explicit.Json.scannedRoots)
            $explicit.Code -eq 0 -and $explicitRoots.Count -eq 1 -and $explicitRoots[0] -eq $dynExtra
        }
    }
    $plainHome = Join-Path $tempRoot 'dyn-plain-home'
    New-Item -ItemType Directory -Force -Path (Join-Path $plainHome '.ai-agents\.local\ai-sessions\handoff') | Out-Null
    $plainDefault = Invoke-LineStatusWithProfile -ProfilePath $plainHome -ScriptArguments @()
    Test-Case W06 {
        $plainRoots = @($plainDefault.Json.scannedRoots)
        $plainDefault.Code -eq 0 -and $plainRoots.Count -eq 1 -and $plainRoots[0] -eq (Join-Path $plainHome '.ai-agents') -and @($plainDefault.Json.warnings).Count -eq 1 -and @($plainDefault.Json.warnings)[0] -match 'worktree'
    }
    $emptyHome = Join-Path $tempRoot 'dyn-empty-home'
    New-Item -ItemType Directory -Force -Path $emptyHome | Out-Null
    $missingMain = Invoke-LineStatusWithProfile -ProfilePath $emptyHome -ScriptArguments @()
    Test-Case W07 { $missingMain.Code -eq 0 -and @($missingMain.Json.scannedRoots).Count -eq 0 -and @($missingMain.Json.warnings).Count -eq 1 }
    Test-Case W08 {
        ([regex]::Matches($text, 'function Get-DefaultWorkRootList')).Count -eq 1 -and $text -notmatch 'claude-worktrees|\.ai-agents\.wt|\.claude\\worktrees'
    }

    $fakeQuotaPath = Join-Path $tempRoot 'Fake-Quota.ps1'
    $fakeCodexHome = Join-Path $tempRoot 'fake-codex-home'
    Test-Case C22 {
        $null = New-FakeQuotaScript -Path $fakeQuotaPath -Body "[Console]::Error.WriteLine('Get-CodexQuota.ps1 失敗：QuotaApiFailure; category=HttpFailure; status=401'); exit 1"
        $summary = Get-QuotaSummary -Name 'a' -CodexHome $fakeCodexHome -QuotaScriptPath $fakeQuotaPath
        $summary.State -eq 'unknown' -and $summary.ErrorKind -eq 'auth-expired' -and $summary.ErrorReason -eq '登入失效' -and $summary.Error.Contains('失敗：') -and -not $summary.Error.Contains([string][char]0xfffd)
    }
    Test-Case C23 {
        $null = New-FakeQuotaScript -Path $fakeQuotaPath -Body "[Console]::Error.WriteLine('QuotaApiServiceRejected; refusal flags are present.'); exit 1"
        $summary = Get-QuotaSummary -Name 'a' -CodexHome $fakeCodexHome -QuotaScriptPath $fakeQuotaPath
        $summary.State -eq 'unknown' -and $summary.ErrorKind -eq 'limit-reached' -and $summary.ErrorReason -eq '已達上限'
    }
    Test-Case C24 {
        $cases = @(
            @{ Text = 'category=DnsFailure'; Reason = '無法解析 chatgpt.com' },
            @{ Text = 'category=Timeout'; Reason = '查詢逾時' },
            @{ Text = 'category=ConnectionFailure'; Reason = '無法連線 chatgpt.com' },
            @{ Text = 'category=HttpFailure; status=500'; Reason = '服務回應 HTTP 500' },
            @{ Text = 'AuthenticationDataUnavailable'; Reason = '找不到登入資料' }
        )
        $valid = $true
        foreach ($case in $cases) {
            $failure = Get-QuotaFailureInfo -StdErr $case.Text -ExitCode 1
            if ($failure.Kind -ne 'other' -or $failure.Reason -ne $case.Reason) { $valid = $false }
        }
        $timeout = Get-QuotaFailureInfo -Message '子行程逾時（10 秒）'
        $fallback = Get-QuotaFailureInfo -StdErr "exit 1：Get-CodexQuota.ps1 失敗：自訂原因`r`n第二行" -ExitCode 1
        $long = Get-QuotaFailureInfo -StdErr ('x' * 81) -ExitCode 1
        $priority = Get-QuotaFailureInfo -StdErr 'QuotaApiServiceRejected; HttpFailure; status=401' -ExitCode 1
        $null = New-FakeQuotaScript -Path $fakeQuotaPath -Body "[Console]::Out.WriteLine('primary_remaining_percent=invalid'); exit 0"
        $parseFailure = Get-QuotaSummary -Name 'a' -CodexHome $fakeCodexHome -QuotaScriptPath $fakeQuotaPath
        $valid -and $timeout.Kind -eq 'other' -and $timeout.Reason -eq '查詢逾時（10 秒）' -and $fallback.Reason -eq '自訂原因' -and $long.Reason.Length -eq 80 -and $priority.Kind -eq 'auth-expired' -and $parseFailure.State -eq 'unknown' -and $parseFailure.ErrorKind -eq 'other' -and -not [string]::IsNullOrWhiteSpace($parseFailure.ErrorReason)
    }
    Test-Case C25 {
        $failure = Get-QuotaFailureInfo -StdErr 'category=HttpFailure; status=4011' -ExitCode 1
        $failure.Kind -eq 'other' -and $failure.Reason -eq '服務回應 HTTP 4011'
    }
    Test-Case C26 {
        $null = New-FakeQuotaScript -Path $fakeQuotaPath -Body 'exit 1'
        $summary = Get-QuotaSummary -Name 'a' -CodexHome $fakeCodexHome -QuotaScriptPath $fakeQuotaPath
        $summary.State -eq 'unknown' -and $summary.ErrorKind -eq 'other' -and $summary.ErrorReason -eq '未取得錯誤訊息（exit 1）'
    }
    Test-Case C27 {
        $null = New-FakeQuotaScript -Path $fakeQuotaPath -Body "throw 'fixture failure'"
        $summary = Get-QuotaSummary -Name 'a' -CodexHome $fakeCodexHome -QuotaScriptPath $fakeQuotaPath
        $summary.State -eq 'unknown' -and $summary.ErrorKind -eq 'other' -and $summary.Error -match '^exit 1：'
    }
    Test-Case C28 {
        $null = New-FakeQuotaScript -Path $fakeQuotaPath -Body "[Console]::Out.WriteLine('primary_remaining_percent=12.5'); [Console]::Out.WriteLine('primary_resets_at_local=2026-01-01 12:00'); exit 0"
        $summary = Get-QuotaSummary -Name 'a' -CodexHome $fakeCodexHome -QuotaScriptPath $fakeQuotaPath
        $summary.State -eq 'ok' -and $summary.PrimaryRemaining -eq 12.5 -and $summary.PrimaryResetsAtLocal -eq '2026-01-01 12:00' -and $null -eq $summary.Error -and $null -eq $summary.ErrorKind -and $null -eq $summary.ErrorReason
    }
    Test-Case C29 {
        $quotedPath = Join-Path $tempRoot "it's quota.ps1"
        $quotedHome = Join-Path $tempRoot "it's-home"
        $body = @'
if ($CodexHome -notmatch "it's-home$") { [Console]::Error.WriteLine('CodexHome mismatch'); exit 1 }
[Console]::Out.WriteLine('primary_remaining_percent=33')
exit 0
'@
        $null = New-FakeQuotaScript -Path $quotedPath -Body $body
        $summary = Get-QuotaSummary -Name 'a' -CodexHome $quotedHome -QuotaScriptPath $quotedPath
        $summary.State -eq 'ok' -and $summary.PrimaryRemaining -eq 33 -and $summary.CodexHome -eq $quotedHome
    }
    Test-Case C28b {
        $null = New-FakeQuotaScript -Path $fakeQuotaPath -Body "[Console]::Out.WriteLine('primary_remaining_percent=40'); [Console]::Out.WriteLine('primary_window_minutes=43200'); [Console]::Out.WriteLine('secondary_window=none'); exit 0"
        $summary = Get-QuotaSummary -Name 'a' -CodexHome $fakeCodexHome -QuotaScriptPath $fakeQuotaPath
        $summary.State -eq 'ok' -and $summary.PrimaryWindowMinutes -eq 43200 -and $summary.PrimaryWindowMinutes -is [int64] -and $null -eq $summary.SecondaryRemaining
    }
    Test-Case C28c {
        $null = New-FakeQuotaScript -Path $fakeQuotaPath -Body "[Console]::Out.WriteLine('primary_remaining_percent=40'); [Console]::Out.WriteLine('primary_window_minutes=300'); [Console]::Out.WriteLine('secondary_remaining_percent=70'); exit 0"
        $summary = Get-QuotaSummary -Name 'a' -CodexHome $fakeCodexHome -QuotaScriptPath $fakeQuotaPath
        $summary.State -eq 'ok' -and $summary.PrimaryWindowMinutes -eq 300 -and $summary.SecondaryRemaining -eq 70
    }
    Test-Case C28d {
        $null = New-FakeQuotaScript -Path $fakeQuotaPath -Body "[Console]::Out.WriteLine('primary_remaining_percent=40'); exit 0"
        $summary = Get-QuotaSummary -Name 'a' -CodexHome $fakeCodexHome -QuotaScriptPath $fakeQuotaPath
        $summary.State -eq 'ok' -and $null -eq $summary.PrimaryWindowMinutes
    }
    Test-Case C28e {
        $null = New-FakeQuotaScript -Path $fakeQuotaPath -Body "[Console]::Out.WriteLine('primary_remaining_percent=40'); [Console]::Out.WriteLine('primary_window_minutes=abc'); exit 0"
        $summary = Get-QuotaSummary -Name 'a' -CodexHome $fakeCodexHome -QuotaScriptPath $fakeQuotaPath
        $summary.State -eq 'ok' -and $null -eq $summary.PrimaryWindowMinutes
    }
    Test-Case C28f {
        $null = New-FakeQuotaScript -Path $fakeQuotaPath -Body "[Console]::Error.WriteLine('Get-CodexQuota.ps1 失敗：QuotaApiFailure; category=Timeout; timeout_seconds=30'); exit 1"
        $summary = Get-QuotaSummary -Name 'a' -CodexHome $fakeCodexHome -QuotaScriptPath $fakeQuotaPath
        $summary.State -eq 'unknown' -and $null -eq $summary.PrimaryWindowMinutes
    }
    Test-Case C30 {
        $bundle = Join-Path $tempRoot 'bundle'
        $emptyRoot = Join-Path $tempRoot 'empty-root'
        New-Item -ItemType Directory -Path $emptyRoot | Out-Null
        $copiedScript = Copy-LineStatusBundle -Destination $bundle
        $null = New-FakeQuotaScript -Path (Join-Path $bundle 'Get-CodexQuota.ps1') -Body "[Console]::Error.WriteLine('Get-CodexQuota.ps1 失敗：QuotaApiFailure; category=HttpFailure; status=401'); exit 1"
        $machinePath = Join-Path $bundle 'machine.json'
        $machine = @{ codex_accounts = @(@{ name = 'a'; codex_home = $fakeCodexHome }, @{ name = 'b'; codex_home = $fakeCodexHome }) } | ConvertTo-Json -Depth 4
        [IO.File]::WriteAllText($machinePath, $machine, (New-Object Text.UTF8Encoding($false)))
        $quotaRun = Invoke-HostWithAgyEnvironment -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $copiedScript, '-WorkRoot', $emptyRoot, '-MachineConfigPath', $machinePath, '-AsJson') -LocalAppData $isolatedLocalAppData -UserProfileDirectory $isolatedHome
        $raw = $quotaRun.Text -split "`r?`n"
        $code = $quotaRun.Code
        $quotaJson = ($raw -join "`n") | ConvertFrom-Json
        $keys = 'Name,CodexHome,State,PrimaryRemaining,PrimaryResetsAtLocal,PrimaryWindowMinutes,SecondaryRemaining,SecondaryResetsAtLocal,Error,ErrorKind,ErrorReason'
        $code -eq 0 -and @($quotaJson.quota).Count -eq 2 -and ($raw -join '') -notmatch '[^\u0000-\u007f]' -and @($quotaJson.quota | Where-Object { ($_.PSObject.Properties.Name -join ',') -eq $keys -and $_.ErrorKind -eq 'auth-expired' -and $_.Error -match '失敗：' }).Count -eq 2
    }
    # 隔離目錄缺少 line-status\ 時，必要檔載入失敗：結束碼 1、stderr 以 LineStatusModuleUnavailable 開頭、stdout 為空。
    Test-Case C30c {
        $bundle = Join-Path $tempRoot 'bundle-missing-modules'
        $emptyRoot = Join-Path $tempRoot 'empty-root-missing-modules'
        New-Item -ItemType Directory -Path $emptyRoot | Out-Null
        $copiedScript = Copy-LineStatusBundle -Destination $bundle
        Remove-Item -LiteralPath (Join-Path $bundle 'line-status') -Recurse -Force
        $info = New-Object Diagnostics.ProcessStartInfo
        $info.FileName = $hostPath
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.UseShellExecute = $false
        foreach ($argument in @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $copiedScript, '-WorkRoot', $emptyRoot, '-SkipQuota', '-AsJson')) { $info.ArgumentList.Add($argument) }
        $process = [Diagnostics.Process]::Start($info)
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        $process.ExitCode -eq 1 -and $stderr.StartsWith('LineStatusModuleUnavailable') -and [string]::IsNullOrWhiteSpace($stdout)
    }
    # 單獨複製的腳本在已安裝 agy 的環境下載入不到 lib\agy-settings.ps1：權限狀態降級為 null 並加註，其餘輸出與結束碼不變。
    Test-Case C30b {
        $bundle = Join-Path $tempRoot 'bundle-agy'
        $emptyRoot = Join-Path $tempRoot 'empty-root-agy'
        New-Item -ItemType Directory -Path $emptyRoot | Out-Null
        $copiedScript = Copy-LineStatusBundle -Destination $bundle
        $null = New-FakeQuotaScript -Path (Join-Path $bundle 'Get-CodexQuota.ps1') -Body "[Console]::Error.WriteLine('Get-CodexQuota.ps1 失敗：QuotaApiFailure; category=HttpFailure; status=401'); exit 1"
        $machinePath = Join-Path $bundle 'machine.json'
        $machine = @{ codex_accounts = @(@{ name = 'a'; codex_home = $fakeCodexHome }, @{ name = 'b'; codex_home = $fakeCodexHome }) } | ConvertTo-Json -Depth 4
        [IO.File]::WriteAllText($machinePath, $machine, (New-Object Text.UTF8Encoding($false)))
        $profileFixture = New-AgyPermissionFixture -Name 'bundle' -SettingsText '{"permissions":{"allow":["read_file(*)"]}}'
        $result = Invoke-HostWithAgyEnvironment -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $copiedScript, '-WorkRoot', $emptyRoot, '-MachineConfigPath', $machinePath, '-AsJson') -LocalAppData (New-AgyLocalAppData -Name 'bundle' -WithAgy $true) -UserProfileDirectory $profileFixture.Home
        $bundleJson = $result.Text | ConvertFrom-Json
        $codexKeys = 'Name,Platform,LastResult,LastFailureReason,LastRejectionKind,LastLimitResetLocal,LastEndedUtc,Unsupported,UsageLimitUntilUtc,UsageLimitBasis'
        $codexItems = @($bundleJson.dispatch.accounts | Where-Object { $_.Platform -eq 'codex' })
        $agyItem = @($bundleJson.dispatch.accounts | Where-Object { $_.Platform -eq 'antigravity' })
        $result.Code -eq 0 -and $codexItems.Count -eq 2 -and @($codexItems | Where-Object { ($_.PSObject.Properties.Name -join ',') -ne $codexKeys }).Count -eq 0 -and $agyItem.Count -eq 1 -and (@($agyItem[0].PSObject.Properties.Name) -contains 'PermissionStatus') -and $null -eq $agyItem[0].PermissionStatus -and @($bundleJson.dispatch.warnings) -contains 'Antigravity 權限設定無法檢查，未標示權限狀態'
    }
    # 各線派工 token：dispatchTokens 取自同層 Get-LineCost.ps1 的 codex.totals，只供顯示。
    $usageRoot = Join-Path $tempRoot 'usage-root'
    foreach ($usageSlug in @('tok-line', 'none-line', 'fail-line', 'closed-line', 'real-line')) {
        $usageHandoff = Join-Path $usageRoot ".local\ai-sessions\handoff\$usageSlug"
        New-Item -ItemType Directory -Force -Path $usageHandoff | Out-Null
        [IO.File]::WriteAllText((Join-Path $usageHandoff 'line.json'), ('{{"line-slug":"{0}"}}' -f $usageSlug), (New-Object Text.UTF8Encoding($false)))
    }
    $usageClosedReport = Join-Path $usageRoot '.local\ai-sessions\report\closed-line'
    New-Item -ItemType Directory -Force -Path $usageClosedReport | Out-Null
    [IO.File]::WriteAllText((Join-Path $usageClosedReport 'closure-report.md'), 'x', (New-Object Text.UTF8Encoding($false)))
    $usageBundle = Join-Path $tempRoot 'bundle-usage'
    $usageScriptCopy = Copy-LineStatusBundle -Destination $usageBundle
    $fakeCostLines = @(
        'param([string]$WorkRoot, [string]$LineSlug)',
        'Add-Content -LiteralPath (Join-Path $PSScriptRoot ''cost-calls.log'') -Value $LineSlug',
        'if ($LineSlug -eq ''tok-line'') {',
        '    ''{"codex":{"run_count":3,"totals":{"runs_with_usage":2,"input_tokens":1200,"cached_input_tokens":800,"output_tokens":50,"usage_incomplete":true}}}''',
        '    exit 0',
        '}',
        'if ($LineSlug -eq ''none-line'') {',
        '    ''{"codex":{"run_count":1,"totals":{"runs_with_usage":0,"input_tokens":null,"cached_input_tokens":null,"output_tokens":null,"usage_incomplete":false}}}''',
        '    exit 0',
        '}',
        'exit 1'
    )
    [IO.File]::WriteAllText((Join-Path $usageBundle 'Get-LineCost.ps1'), ($fakeCostLines -join "`r`n"), (New-Object Text.UTF8Encoding($true)))
    $usageRaw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $usageScriptCopy -WorkRoot $usageRoot -SkipQuota -AsJson
    $usageCode = $LASTEXITCODE
    $usageJson = ($usageRaw -join "`n") | ConvertFrom-Json
    $usageByLine = @{}
    foreach ($usageLine in @($usageJson.lines)) { $usageByLine[$usageLine.LineSlug] = $usageLine }
    $usageCalls = @(Get-Content -LiteralPath (Join-Path $usageBundle 'cost-calls.log'))
    Test-Case TOK01 {
        $tokens = $usageByLine['tok-line'].dispatchTokens
        $usageCode -eq 0 -and $tokens.inputTokens -eq 1200 -and $tokens.cachedInputTokens -eq 800 -and $tokens.outputTokens -eq 50 -and $tokens.incomplete -eq $true
    }
    Test-Case TOK02 {
        $null -eq $usageByLine['none-line'].dispatchTokens -and $null -eq $usageByLine['fail-line'].dispatchTokens -and $null -eq $usageByLine['closed-line'].dispatchTokens -and $usageCalls -notcontains 'closed-line'
    }
    $skipRaw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $usageScriptCopy -WorkRoot $usageRoot -SkipQuota -SkipUsage -AsJson
    $skipCode = $LASTEXITCODE
    $skipJson = ($skipRaw -join "`n") | ConvertFrom-Json
    Test-Case TOK03 {
        $skipCode -eq 0 -and @($skipJson.lines).Count -eq 5 -and @($skipJson.lines | Where-Object { $null -ne $_.dispatchTokens }).Count -eq 0 -and @(Get-Content -LiteralPath (Join-Path $usageBundle 'cost-calls.log')).Count -eq $usageCalls.Count
    }
    # 隔離目錄的真正 Get-LineCost.ps1 對沒有派工紀錄的線輸出 run_count 0，dispatchTokens 為 null 且彙整不失敗。
    $realBundle = Join-Path $tempRoot 'bundle-usage-real'
    $realScript = Copy-LineStatusBundle -Destination $realBundle
    $realRaw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $realScript -WorkRoot $usageRoot -SkipQuota -AsJson
    $realCode = $LASTEXITCODE
    $realJson = ($realRaw -join "`n") | ConvertFrom-Json
    Test-Case TOK04 {
        $realCode -eq 0 -and @($realJson.lines).Count -eq 5 -and @($realJson.lines | Where-Object { $null -ne $_.dispatchTokens }).Count -eq 0 -and (Test-Path -LiteralPath (Join-Path $realBundle 'Get-LineCost.ps1'))
    }
    # 派工執行紀錄彙整（Invoke-CodexRun.ps1 的 runs\*.record.json）
    $dispatchNow = [DateTime]::new(2026, 11, 16, 12, 0, 0, [DateTimeKind]::Utc)
    $dispatchMain = Join-Path $tempRoot 'dispatch-main'
    $dispatchTree = Join-Path $tempRoot 'dispatch-tree'
    $dispatchEmpty = Join-Path $tempRoot 'dispatch-empty'
    $runScript = Join-Path $PSScriptRoot '..\codex-run\70-run.ps1'
    $noBom = New-Object Text.UTF8Encoding($false)
    function New-RunFixture {
        param([string]$Root, [string]$Line, [string]$RunKey, [hashtable]$Fields, [string]$RawText, [Nullable[DateTime]]$EventsUtc, [Nullable[DateTime]]$RecordUtc)
        $runs = Join-Path $Root ".local\ai-sessions\report\$Line\runs"
        New-Item -ItemType Directory -Force -Path $runs | Out-Null
        $path = Join-Path $runs ($RunKey + '.record.json')
        $text = $RawText
        if ([string]::IsNullOrEmpty($text)) {
            $record = [ordered]@{ schema = 'ai-agents.codex-run-record.v1'; run_key = $RunKey; line_slug = $Line; dispatch_slug = 'fx'; task_type = 'review'; profile = 'review'; account = @{ name = 'acct-a'; codex_home = 'C:\x' }; model = 'model-x'; started_utc = '2026-11-16T11:00:00.0000000Z'; ended_utc = $null; duration_seconds = $null; result = $null; failure_reason = $null; terminated_by_entry = $null; rejection_kind = $null; item_event_count = $null; future_field = @{ nested = 1 } }
            foreach ($key in $Fields.Keys) { $record[$key] = $Fields[$key] }
            $text = $record | ConvertTo-Json -Depth 6
        }
        [IO.File]::WriteAllText($path, $text, $noBom)
        if ($null -ne $RecordUtc) { [IO.File]::SetLastWriteTimeUtc($path, $RecordUtc) }
        if ($null -ne $EventsUtc) {
            $events = Join-Path $runs ($RunKey + '.events.jsonl')
            [IO.File]::WriteAllText($events, '{"type":"turn.started"}', $noBom)
            [IO.File]::SetLastWriteTimeUtc($events, $EventsUtc)
        }
    }
    New-Item -ItemType Directory -Path $dispatchEmpty | Out-Null
    $healthMissing = Join-Path $tempRoot 'no-health.json'
    $none = Get-DispatchSummary -Roots @($dispatchEmpty, (Join-Path $tempRoot 'dispatch-absent')) -AccountNames @() -HealthPath $healthMissing -RunScriptPath $runScript -NowUtc $dispatchNow
    Test-Case D01 { $none.totalCount -eq 0 -and @($none.runs).Count -eq 0 -and @($none.accounts).Count -eq 0 -and $null -eq $none.error -and $none.timeoutSeconds -eq 1800 -and $none.turnEndGraceSeconds -eq 60 -and @($none.warnings).Count -eq 0 }

    # 執行中：最近有事件、事件間隔數分鐘、超過預設時限但仍有事件（以較大 -TimeoutSeconds 發動）
    New-RunFixture -Root $dispatchTree -Line 'line-tree' -RunKey 'run-tree' -Fields @{ started_utc = '2026-11-16T11:50:00.0000000Z' } -EventsUtc $dispatchNow.AddSeconds(-10) -RecordUtc $dispatchNow.AddMinutes(-10)
    New-RunFixture -Root $dispatchTree -Line 'line-tree' -RunKey 'run-gap' -Fields @{ started_utc = '2026-11-16T11:40:00.0000000Z' } -EventsUtc $dispatchNow.AddSeconds(-200) -RecordUtc $dispatchNow.AddMinutes(-20)
    New-RunFixture -Root $dispatchMain -Line 'line-main' -RunKey 'run-long-alive' -Fields @{ started_utc = '2026-11-16T10:00:00.0000000Z' } -EventsUtc $dispatchNow.AddSeconds(-30) -RecordUtc $dispatchNow.AddMinutes(-120)
    # 超過時限：預設時限與事件皆過久；紀錄自帶時限且已超過；紀錄自帶較大時限而尚未超過；停留超過 24 小時
    New-RunFixture -Root $dispatchMain -Line 'line-main' -RunKey 'run-overdue' -Fields @{ started_utc = '2026-11-16T11:00:00.0000000Z' } -EventsUtc $dispatchNow.AddMinutes(-55) -RecordUtc $dispatchNow.AddMinutes(-60)
    New-RunFixture -Root $dispatchMain -Line 'line-main' -RunKey 'run-own-limit' -Fields @{ started_utc = '2026-11-16T11:45:00.0000000Z'; timeout_seconds = 600; turn_end_grace_seconds = 60 } -EventsUtc $dispatchNow.AddMinutes(-5) -RecordUtc $dispatchNow.AddMinutes(-15)
    New-RunFixture -Root $dispatchMain -Line 'line-main' -RunKey 'run-own-long' -Fields @{ started_utc = '2026-11-16T10:30:00.0000000Z'; timeout_seconds = 7200; turn_end_grace_seconds = 60 } -EventsUtc $dispatchNow.AddMinutes(-40) -RecordUtc $dispatchNow.AddMinutes(-90)
    New-RunFixture -Root $dispatchMain -Line 'line-main' -RunKey 'run-abandoned' -Fields @{ started_utc = '2026-11-13T12:00:00.0000000Z' } -RecordUtc $dispatchNow.AddDays(-3)
    # 紀錄只帶其中一個時限欄位，或寬限為 0
    New-RunFixture -Root $dispatchMain -Line 'line-main' -RunKey 'run-only-timeout' -Fields @{ started_utc = '2026-11-16T11:15:00.0000000Z'; timeout_seconds = 600 } -EventsUtc $dispatchNow.AddSeconds(-20) -RecordUtc $dispatchNow.AddMinutes(-45)
    New-RunFixture -Root $dispatchMain -Line 'line-main' -RunKey 'run-only-silent' -Fields @{ started_utc = '2026-11-16T11:15:30.0000000Z'; timeout_seconds = 600 } -EventsUtc $dispatchNow.AddMinutes(-5) -RecordUtc $dispatchNow.AddMinutes(-45)
    New-RunFixture -Root $dispatchMain -Line 'line-main' -RunKey 'run-grace0' -Fields @{ started_utc = '2026-11-16T11:16:00.0000000Z'; timeout_seconds = 600; turn_end_grace_seconds = 0 } -EventsUtc $dispatchNow.AddSeconds(-5) -RecordUtc $dispatchNow.AddMinutes(-44)
    # 已結束與異常紀錄
    New-RunFixture -Root $dispatchMain -Line 'line-main' -RunKey 'run-ok' -Fields @{ ended_utc = '2026-11-16T11:10:00.0000000Z'; duration_seconds = 600.04; result = 'success'; item_event_count = 12; report = @{ exists = $true; bytes = 10 }; review_report_check = @{ valid = $true; errors = @() } } -RecordUtc $dispatchNow.AddMinutes(-50)
    New-RunFixture -Root $dispatchMain -Line 'line-main' -RunKey 'run-rejected' -Fields @{ account = @{ name = 'acct-b' }; ended_utc = '2026-11-16T11:20:00.0000000Z'; duration_seconds = 15.7; result = 'rejected'; failure_reason = 'usage-limit'; rejection_kind = 'usage-limit'; limit_reset_raw = 'Nov 22nd, 2026 5:21 PM'; limit_reset_local = '2026-11-22T17:21:00+08:00'; item_event_count = 0 } -RecordUtc $dispatchNow.AddMinutes(-40)
    New-RunFixture -Root $dispatchMain -Line 'line-main' -RunKey 'run-timeout' -Fields @{ ended_utc = '2026-11-16T11:30:00.0000000Z'; duration_seconds = 1800.2; result = 'failed'; failure_reason = 'timeout'; terminated_by_entry = 'timeout' } -RecordUtc $dispatchNow.AddMinutes(-30)
    New-RunFixture -Root $dispatchMain -Line 'line-bad' -RunKey 'run-corrupt' -RawText '{ "run_key": "run-corrupt", ' -RecordUtc $dispatchNow.AddMinutes(-70)
    New-RunFixture -Root $dispatchMain -Line 'line-bad' -RunKey 'run-sparse' -RawText '{ "result": "success" }' -RecordUtc $dispatchNow.AddMinutes(-80)
    New-RunFixture -Root $dispatchMain -Line 'line-bad' -RunKey 'run-minimal' -RawText '{ "started_utc": "2026-11-16T10:00:00Z", "result": "success", "account": "not-an-object", "duration_seconds": "n/a", "item_event_count": 1e30 }' -RecordUtc $dispatchNow.AddMinutes(-90)
    New-RunFixture -Root $dispatchMain -Line 'line-bad' -RunKey 'run-badtypes' -RawText '{ "started_utc": "2026-11-16T10:00:00Z", "result": "failed", "failure_reason": "timeout", "item_event_count": "2026-01-01T00:00:00Z", "duration_seconds": -5, "timeout_seconds": "x" }' -RecordUtc $dispatchNow.AddMinutes(-91)
    # 同名紀錄：主 checkout 有已結束的版本，線工作樹留著執行中的舊快照，已結束者優先
    New-RunFixture -Root $dispatchTree -Line 'line-tree' -RunKey 'run-dup' -Fields @{ started_utc = '2026-11-16T11:55:00.0000000Z' } -EventsUtc $dispatchNow.AddMinutes(-4) -RecordUtc $dispatchNow.AddMinutes(-5)
    New-RunFixture -Root $dispatchMain -Line 'line-tree' -RunKey 'run-dup' -Fields @{ started_utc = '2026-11-16T11:55:00.0000000Z'; ended_utc = '2026-11-16T11:57:00.0000000Z'; result = 'success' } -RecordUtc $dispatchNow.AddMinutes(-95)
    $healthPath = Join-Path $tempRoot 'codex-account-health.json'
    $healthEntries = @(
        @{ account_name = 'acct-b'; codex_home = 'C:\x'; profile = 'review'; model = 'model-x'; reason_code = 'model-not-supported'; recorded_at_utc = '2026-11-16T00:00:00Z'; expires_at_utc = '2026-11-17T00:00:00Z' },
        @{ account_name = 'acct-b'; codex_home = 'C:\x'; profile = 'test'; model = 'model-old'; reason_code = 'model-not-supported'; recorded_at_utc = '2026-11-14T00:00:00Z'; expires_at_utc = '2026-11-15T00:00:00Z' },
        @{ account_name = 'acct-b'; codex_home = 'C:\x'; reason_code = 'usage-limit'; expires_basis = 'server-reset'; recorded_at_utc = '2026-11-16T10:00:00Z'; expires_at_utc = '2026-11-16T15:30:00Z' },
        @{ account_name = 'acct-b'; codex_home = 'C:\x'; reason_code = 'usage-limit'; expires_basis = 'default'; recorded_at_utc = '2026-11-16T09:00:00Z'; expires_at_utc = '2026-11-16T14:00:00Z' },
        @{ account_name = 'acct-a'; codex_home = 'C:\x'; reason_code = 'usage-limit'; expires_basis = 'default'; recorded_at_utc = '2026-11-15T00:00:00Z'; expires_at_utc = '2026-11-15T01:00:00Z' },
        @{ account_name = 'acct-z'; profile = 'review'; expires_at_utc = '2026-11-17T00:00:00Z' },
        @{ profile = 'broken' }
    )
    [IO.File]::WriteAllText($healthPath, (@{ schema = 'ai-agents.codex-account-health.v1'; entries = $healthEntries } | ConvertTo-Json -Depth 5), $noBom)
    $fixtureRoots = @($dispatchMain, $dispatchTree)
    $fixtureFileCount = @(Get-ChildItem -LiteralPath $fixtureRoots -Recurse -File).Count
    $beforeFiles = @(Get-ChildItem -LiteralPath $fixtureRoots -Recurse -File | ForEach-Object { $_.FullName + '|' + $_.Length + '|' + $_.LastWriteTimeUtc.Ticks }) -join "`n"
    $summary = Get-DispatchSummary -Roots @($dispatchTree, $dispatchMain, $dispatchEmpty) -AccountNames @('acct-a', 'ACCT-B', 'acct-unused') -HealthPath $healthPath -RunScriptPath $runScript -NowUtc $dispatchNow
    $byKey = @{}
    foreach ($item in @($summary.runs)) { $byKey[$item.RunKey] = $item }
    $order = @($summary.runs | ForEach-Object { $_.RunKey }) -join ','
    Test-Case D02 { $summary.totalCount -eq 17 -and $null -eq $summary.error -and $order -eq 'run-tree,run-own-limit,run-gap,run-grace0,run-only-silent,run-only-timeout,run-overdue,run-own-long,run-long-alive,run-dup,run-timeout,run-rejected,run-ok,run-corrupt,run-sparse,run-minimal,run-badtypes' }
    Test-Case D03 { $byKey['run-tree'].State -eq 'running' -and $byKey['run-tree'].LastEventUtc -eq '2026-11-16T11:59:50Z' -and $byKey['run-tree'].StartedUtc -eq '2026-11-16T11:50:00Z' -and $byKey['run-tree'].Account -eq 'acct-a' -and $byKey['run-tree'].Model -eq 'model-x' -and $byKey['run-tree'].TaskType -eq 'review' -and $null -eq $byKey['run-tree'].Result -and $byKey['run-tree'].LimitSource -eq 'default' -and -not ($byKey['run-tree'].PSObject.Properties.Name -contains 'IsQuiet') }
    Test-Case D04 { $byKey['run-gap'].State -eq 'running' -and $byKey['run-gap'].LastEventUtc -eq '2026-11-16T11:56:40Z' -and $byKey['run-long-alive'].State -eq 'running' -and $byKey['run-own-long'].State -eq 'running' -and $byKey['run-own-long'].LimitSource -eq 'record' }
    Test-Case D05 { $byKey['run-ok'].State -eq 'ended' -and $byKey['run-ok'].Result -eq 'success' -and $byKey['run-ok'].DurationSeconds -eq 600 -and $byKey['run-ok'].EndedUtc -eq '2026-11-16T11:10:00Z' -and $byKey['run-ok'].ItemEventCount -eq 12 -and $byKey['run-ok'].ReportExists -eq $true -and $byKey['run-ok'].ReviewReportValid -eq $true -and $null -eq $byKey['run-ok'].LastEventUtc }
    Test-Case D06 { $byKey['run-rejected'].State -eq 'ended' -and $byKey['run-rejected'].Result -eq 'rejected' -and $byKey['run-rejected'].RejectionKind -eq 'usage-limit' -and $byKey['run-rejected'].Account -eq 'acct-b' -and $byKey['run-rejected'].ItemEventCount -eq 0 }
    Test-Case D07 { $byKey['run-timeout'].State -eq 'ended' -and $byKey['run-timeout'].Result -eq 'failed' -and $byKey['run-timeout'].FailureReason -eq 'timeout' -and $byKey['run-timeout'].TerminatedByEntry -eq 'timeout' }
    Test-Case D08 { $byKey['run-overdue'].State -eq 'overdue' -and $byKey['run-overdue'].LimitSource -eq 'default' -and $byKey['run-overdue'].LastEventUtc -eq '2026-11-16T11:05:00Z' -and $byKey['run-own-limit'].State -eq 'overdue' -and $byKey['run-own-limit'].LimitSource -eq 'record' -and -not $byKey.ContainsKey('run-abandoned') }
    Test-Case D19 { $byKey['run-only-timeout'].State -eq 'running' -and $byKey['run-only-timeout'].LimitSource -eq 'record' -and $byKey['run-only-silent'].State -eq 'overdue' -and $byKey['run-only-silent'].LimitSource -eq 'record' -and $byKey['run-grace0'].State -eq 'running' -and $byKey['run-grace0'].LimitSource -eq 'record' }
    Test-Case D09 { $byKey['run-corrupt'].State -eq 'invalid' -and $byKey['run-corrupt'].Error -match '^執行紀錄無法讀取' -and $byKey['run-corrupt'].LineSlug -eq 'line-bad' }
    $all = Get-DispatchSummary -Roots @($dispatchTree, $dispatchMain) -AccountNames @() -HealthPath $healthMissing -RunScriptPath $runScript -NowUtc $dispatchNow -EndedLimit 50
    $allKey = @{}
    foreach ($item in @($all.runs)) { $allKey[$item.RunKey] = $item }
    Test-Case D10 { $allKey['run-sparse'].State -eq 'invalid' -and $allKey['run-sparse'].Error -match 'started_utc' -and $allKey['run-minimal'].State -eq 'ended' -and $null -eq $allKey['run-minimal'].Account -and $null -eq $allKey['run-minimal'].DurationSeconds -and $null -eq $allKey['run-minimal'].ItemEventCount -and $allKey['run-badtypes'].State -eq 'ended' -and $allKey['run-badtypes'].Result -eq 'failed' -and $null -eq $allKey['run-badtypes'].ItemEventCount -and $null -eq $allKey['run-badtypes'].DurationSeconds }
    Test-Case D11 { $byKey['run-tree'].WorkRoot -eq $dispatchTree -and $byKey['run-gap'].WorkRoot -eq $dispatchTree -and $byKey['run-ok'].WorkRoot -eq $dispatchMain -and $allKey['run-dup'].State -eq 'ended' -and $allKey['run-dup'].WorkRoot -eq $dispatchMain -and $allKey['run-dup'].LineSlug -eq 'line-tree' -and @($all.runs | Where-Object { $_.RunKey -eq 'run-dup' }).Count -eq 1 }
    $accountA = @($summary.accounts | Where-Object { $_.Name -eq 'acct-a' })[0]
    $accountB = @($summary.accounts | Where-Object { $_.Name -eq 'ACCT-B' })[0]
    $accountUnused = @($summary.accounts | Where-Object { $_.Name -eq 'acct-unused' })[0]
    Test-Case D12 { @($summary.accounts).Count -eq 3 -and $accountA.LastResult -eq 'success' -and $accountA.LastEndedUtc -eq '2026-11-16T11:57:00Z' -and @($accountA.Unsupported).Count -eq 0 -and $accountB.LastResult -eq 'rejected' -and $accountB.LastRejectionKind -eq 'usage-limit' -and @($accountB.Unsupported).Count -eq 1 -and $accountB.Unsupported[0].Model -eq 'model-x' -and $accountB.Unsupported[0].Profile -eq 'review' -and $null -eq $accountUnused.LastResult -and @($accountUnused.Unsupported).Count -eq 0 }
    Test-Case D12-USAGE-LIMIT { $accountB.UsageLimitUntilUtc -eq '2026-11-16T15:30:00Z' -and $accountB.UsageLimitBasis -eq 'server-reset' -and @($accountB.Unsupported).Count -eq 1 -and $accountB.Unsupported[0].Model -eq 'model-x' -and $null -eq $accountA.UsageLimitUntilUtc -and $null -eq $accountA.UsageLimitBasis -and $null -eq $accountUnused.UsageLimitUntilUtc -and $null -eq $accountUnused.UsageLimitBasis }
    # 紀錄內的時間帶 +08:00 位移，輸出為同一時刻在本機時區的 ISO 文字。
    $expectedReset = ([DateTimeOffset]::Parse('2026-11-22T17:21:00+08:00')).LocalDateTime.ToString('yyyy-MM-ddTHH:mm:sszzz', [System.Globalization.CultureInfo]::InvariantCulture)
    Test-Case D12b { $byKey['run-rejected'].LimitResetLocal -eq $expectedReset -and $null -eq $byKey['run-ok'].LimitResetLocal -and $accountB.LastLimitResetLocal -eq $expectedReset -and $null -eq $accountA.LastLimitResetLocal -and $null -eq $accountUnused.LastLimitResetLocal }
    # 輸入型別：Z 結尾（UTC）還原為同一時刻的本機時區文字；非字串、空字串與空白為 null。
    $dispatchReset = Join-Path $tempRoot 'dispatch-reset'
    $resetInputs = [ordered]@{ 'reset-z' = '2026-11-22T09:21:00Z'; 'reset-number' = 12345; 'reset-empty' = ''; 'reset-blank' = '   '; 'reset-bool' = $true }
    foreach ($key in $resetInputs.Keys) {
        New-RunFixture -Root $dispatchReset -Line 'line-reset' -RunKey $key -Fields @{ account = @{ name = 'acct-r' }; ended_utc = '2026-11-16T11:20:00.0000000Z'; result = 'rejected'; failure_reason = 'usage-limit'; rejection_kind = 'usage-limit'; limit_reset_local = $resetInputs[$key] } -RecordUtc $dispatchNow.AddMinutes(-40)
    }
    $resetSummary = Get-DispatchSummary -Roots @($dispatchReset) -AccountNames @() -HealthPath $healthMissing -RunScriptPath $runScript -NowUtc $dispatchNow -EndedLimit 50
    $resetByKey = @{}
    foreach ($item in @($resetSummary.runs)) { $resetByKey[$item.RunKey] = $item }
    $expectedZ = ([DateTimeOffset]::Parse('2026-11-22T09:21:00Z')).LocalDateTime.ToString('yyyy-MM-ddTHH:mm:sszzz', [System.Globalization.CultureInfo]::InvariantCulture)
    Test-Case D12c { $resetByKey['reset-z'].LimitResetLocal -eq $expectedZ -and $null -eq $resetByKey['reset-number'].LimitResetLocal -and $null -eq $resetByKey['reset-empty'].LimitResetLocal -and $null -eq $resetByKey['reset-blank'].LimitResetLocal -and $null -eq $resetByKey['reset-bool'].LimitResetLocal -and $resetByKey['reset-number'].State -eq 'ended' }
    # 筆數上限只限制最近一個總時限以外的紀錄；執行中與超過時限者不被排擠
    $limited = Get-DispatchSummary -Roots @($dispatchTree, $dispatchMain) -AccountNames @() -HealthPath $healthMissing -RunScriptPath $runScript -NowUtc $dispatchNow -ReadLimit 1 -EndedLimit 1
    $limitedKeys = @($limited.runs | ForEach-Object { $_.RunKey })
    Test-Case D13 { $limited.totalCount -eq 18 -and @('run-tree', 'run-gap', 'run-long-alive', 'run-own-limit', 'run-own-long', 'run-overdue', 'run-only-timeout', 'run-only-silent', 'run-grace0' | Where-Object { $limitedKeys -notcontains $_ }).Count -eq 0 -and $limitedKeys -notcontains 'run-minimal' }
    $brokenHealth = Join-Path $tempRoot 'broken-health.json'
    [IO.File]::WriteAllText($brokenHealth, '{ not json', $noBom)
    $noLimit = Get-DispatchSummary -Roots @($dispatchMain) -AccountNames @('acct-b') -HealthPath $brokenHealth -RunScriptPath (Join-Path $tempRoot 'missing-run.ps1') -NowUtc $dispatchNow
    $noLimitKey = @{}
    foreach ($item in @($noLimit.runs)) { $noLimitKey[$item.RunKey] = $item }
    Test-Case D14 { $null -eq $noLimit.timeoutSeconds -and $null -eq $noLimit.turnEndGraceSeconds -and @($noLimit.warnings).Count -eq 2 -and $noLimitKey['run-overdue'].State -eq 'running' -and $null -eq $noLimitKey['run-overdue'].LimitSource -and $noLimitKey['run-own-limit'].State -eq 'overdue' -and -not $noLimitKey.ContainsKey('run-abandoned') -and $noLimitKey['run-only-silent'].State -eq 'overdue' -and $noLimitKey['run-only-silent'].LimitSource -eq 'record' -and $noLimitKey['run-only-timeout'].State -eq 'running' -and @($noLimit.accounts[0].Unsupported).Count -eq 0 -and $noLimit.accounts[0].LastResult -eq 'rejected' }
    Test-Case D14-WARNING-NOTE { @($noLimit.warnings) -contains '帳號狀態檔無法讀取，未顯示不支援的 model，也未顯示額度用完的資訊' -and $null -eq $noLimit.accounts[0].UsageLimitUntilUtc -and $null -eq $noLimit.accounts[0].UsageLimitBasis }
    $dispatchMachine = Join-Path $tempRoot 'machine.json'
    [IO.File]::WriteAllText($dispatchMachine, (@{ codex_accounts = @(@{ name = 'acct-a'; codex_home = 'C:\x' }) } | ConvertTo-Json -Depth 4), $noBom)
    # agy 權限設定與安裝環境夾具：ok（allow 皆為唯讀已知動作）、mismatch（含 command(...)）、config 含寫入類規則、無法解析、兩個設定檔皆不存在。
    $agyOk = New-AgyPermissionFixture -Name 'ok' -SettingsText '{"permissions":{"allow":["read_file(*)","read_url(*)"]}}'
    $agyMismatch = New-AgyPermissionFixture -Name 'mismatch' -SettingsText '{"permissions":{"allow":["read_file(*)","command(git status)"]}}'
    $agyConfigMismatch = New-AgyPermissionFixture -Name 'config-mismatch' -SettingsText '{"permissions":{"allow":["read_file(*)"]}}' -ConfigText '{"userSettings":{"permissions":{"allow":["write_file(*)"]}}}'
    $agyUnparseable = New-AgyPermissionFixture -Name 'unparseable' -SettingsText '{ not json'
    $agyNoSettings = New-AgyPermissionFixture -Name 'none'
    $localAppDataInstalled = New-AgyLocalAppData -Name 'installed' -WithAgy $true
    $localAppDataMissing = New-AgyLocalAppData -Name 'missing' -WithAgy $false
    # 未安裝 agy 的環境：Antigravity 項目不輸出。
    $uninstalled = Invoke-HostWithAgyEnvironment -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath, '-WorkRoot', "$dispatchMain;$dispatchTree", '-ForceWorkRoot', $dispatchTree, '-MachineConfigPath', $dispatchMachine, '-SkipQuota', '-AsJson') -LocalAppData $localAppDataMissing -UserProfileDirectory $agyOk.Home
    $raw = $uninstalled.Text -split "`r?`n"
    $code = $uninstalled.Code
    $dispatchJson = ($raw -join "`n") | ConvertFrom-Json
    Test-Case D15 { $code -eq 0 -and ($raw -join '') -notmatch '[^\u0000-\u007f]' -and $dispatchJson.dispatch.totalCount -eq 8 -and $dispatchJson.dispatch.timeoutSeconds -eq 1800 -and @($dispatchJson.dispatch.accounts).Count -eq 1 -and $dispatchJson.dispatch.accounts[0].Name -eq 'acct-a' -and @($dispatchJson.dispatch.accounts[0].Unsupported).Count -eq 0 -and (@($dispatchJson.dispatch.accounts[0].PSObject.Properties.Name) -contains 'UsageLimitUntilUtc') -and (@($dispatchJson.dispatch.accounts[0].PSObject.Properties.Name) -contains 'UsageLimitBasis') -and $null -eq $dispatchJson.dispatch.accounts[0].UsageLimitUntilUtc -and $null -eq $dispatchJson.dispatch.error -and @($dispatchJson.lines).Count -eq 0 }
    $rawText = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot "$dispatchMain;$dispatchTree" -MachineConfigPath $dispatchMachine -SkipQuota
    $textCode = $LASTEXITCODE
    Test-Case D16 { $textCode -eq 0 -and ($rawText -join "`n") -match '== Dispatch \(8\)' -and ($rawText -join "`n") -match 'line-main' }
    # 歷史派工（history）：已結束與無法讀取的紀錄，精簡欄位，依「EndedUtc 缺值回退 RecordUpdatedUtc」降冪。
    $historyKeys = 'RunKey,LineSlug,TaskType,ExecutorPlatform,Account,State,Result,FailureReason,RejectionKind,EndedUtc,RecordUpdatedUtc,DurationSeconds'
    $historyOrder = @($summary.history | ForEach-Object { $_.RunKey }) -join ','
    $historyLimited = Get-DispatchSummary -Roots @($dispatchTree, $dispatchMain) -AccountNames @() -HealthPath $healthMissing -RunScriptPath $runScript -NowUtc $dispatchNow -HistoryLimit 3 -EndedLimit 3
    Test-Case Y01 { @($summary.history).Count -eq 8 -and @($summary.history | Where-Object { $_.State -ne 'ended' -and $_.State -ne 'invalid' }).Count -eq 0 -and @($historyLimited.history).Count -eq 3 -and @($dispatchJson.dispatch.history).Count -eq 8 -and @($none.history).Count -eq 0 }
    Test-Case Y02 { @($summary.history | Where-Object { ($_.PSObject.Properties.Name -join ',') -ne $historyKeys }).Count -eq 0 -and $summary.history[0].RunKey -eq 'run-dup' -and $summary.history[0].EndedUtc -eq '2026-11-16T11:57:00Z' -and $summary.history[0].Result -eq 'success' -and $null -ne $summary.history[0].RecordUpdatedUtc }
    Test-Case Y03 { $historyOrder -eq 'run-dup,run-timeout,run-rejected,run-ok,run-corrupt,run-sparse,run-minimal,run-badtypes' }
    $runsClosedLimited = @($historyLimited.runs | Where-Object { $_.State -eq 'ended' -or $_.State -eq 'invalid' } | ForEach-Object { $_.RunKey }) -join ','
    Test-Case Y04 { @($summary.runs).Count -eq 17 -and (@($summary.runs | Select-Object -Last 8 | ForEach-Object { $_.RunKey }) -join ',') -eq $historyOrder -and $runsClosedLimited -eq 'run-dup,run-timeout,run-rejected' -and @($historyLimited.runs).Count -eq 12 -and -not (@($summary.runs[0].PSObject.Properties.Name) -contains 'history') -and @($summary.runs[0].PSObject.Properties.Name).Count -eq 30 }
    Test-Case Y05 {
        $dispatchJson.dispatch.PSObject.Properties.Name -contains 'history' -and
        $text -match '(?s)catch \{\s*\$dispatchSummary = \[pscustomobject\]\[ordered\]@\{.*?runs\s+= @\(\)\s+history\s+= @\(\)\s+accounts' -and
        ($rawText -join "`n") -notmatch 'history' -and ($rawText -join "`n") -match '== Dispatch \(8\)'
    }
    $afterFiles = @(Get-ChildItem -LiteralPath $fixtureRoots -Recurse -File | ForEach-Object { $_.FullName + '|' + $_.Length + '|' + $_.LastWriteTimeUtc.Ticks }) -join "`n"
    Test-Case D17 { $beforeFiles -eq $afterFiles -and @(Get-ChildItem -LiteralPath $fixtureRoots -Recurse -File).Count -eq $fixtureFileCount }
    Test-Case D18 {
        $numbers = @((ConvertTo-CountOrNull -Value 3), (ConvertTo-CountOrNull -Value 3.5), (ConvertTo-CountOrNull -Value 1e30), (ConvertTo-CountOrNull -Value -1), (ConvertTo-CountOrNull -Value '3'), (ConvertTo-CountOrNull -Value $true), (ConvertTo-CountOrNull -Value ([DateTime]::UtcNow)), (ConvertTo-CountOrNull -Value 0 -Minimum 1))
        ($numbers[0] -eq 3) -and (@($numbers | Select-Object -Skip 1 | Where-Object { $null -ne $_ }).Count -eq 0) -and $null -eq (ConvertTo-NumberOrNull -Value ([double]::NaN))
    }
    # Antigravity 執行者的紀錄（executor_platform 為 antigravity、帳號名 agy、沒有事件檔）沿用同一組彙整，不報錯也不被略過；沒有事件檔時活動時間取紀錄檔的寫入時間。
    $dispatchAgy = Join-Path $tempRoot 'dispatch-agy'
    New-RunFixture -Root $dispatchAgy -Line 'line-agy' -RunKey 'agy-ok' -Fields @{ executor_platform = 'antigravity'; account = @{ name = 'agy' }; model = 'gemini-4-neon'; ended_utc = '2026-11-16T11:10:00.0000000Z'; duration_seconds = 42.2; result = 'success'; report = @{ exists = $true; bytes = 10 } } -RecordUtc $dispatchNow.AddMinutes(-50)
    New-RunFixture -Root $dispatchAgy -Line 'line-agy' -RunKey 'agy-running' -Fields @{ executor_platform = 'antigravity'; account = @{ name = 'agy' }; model = 'gemini-4-neon'; started_utc = '2026-11-16T11:58:00.0000000Z' } -RecordUtc $dispatchNow.AddSeconds(-30)
    $agySummary = Get-DispatchSummary -Roots @($dispatchAgy) -AccountNames @() -HealthPath $healthMissing -RunScriptPath $runScript -NowUtc $dispatchNow
    $agyKey = @{}
    foreach ($item in @($agySummary.runs)) { $agyKey[$item.RunKey] = $item }
    Test-Case D20 { $null -eq $agySummary.error -and $agySummary.totalCount -eq 2 -and $agyKey['agy-ok'].State -eq 'ended' -and $agyKey['agy-ok'].Result -eq 'success' -and $agyKey['agy-ok'].Account -eq 'agy' -and $agyKey['agy-ok'].Model -eq 'gemini-4-neon' -and $agyKey['agy-running'].State -eq 'running' -and $null -eq $agyKey['agy-running'].LastEventUtc -and @($agySummary.warnings).Count -eq 0 }
    # Antigravity 健康記錄（agy-health.json，與 machine.json 同目錄）併入 accounts，Platform 為 antigravity。
    function New-AgyHealthDir {
        param([string]$Name, [object[]]$Entries, [string]$RawText)
        $dir = Join-Path $tempRoot $Name
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $text = if ([string]::IsNullOrEmpty($RawText)) { @{ schema = 'ai-agents.agy-health.v1'; entries = @($Entries) } | ConvertTo-Json -Depth 5 } else { $RawText }
        [IO.File]::WriteAllText((Join-Path $dir 'agy-health.json'), $text, $noBom)
        return $dir
    }
    $agyHealthEntries = @(
        # 到期最晚的記錄（15:30）放在第二筆，移除依到期時間排序時 D21 會取到第一筆而失敗。
        @{ reason_code = 'usage-limit'; executor_id = 'agy-neon'; model = $null; recorded_at_utc = '2026-11-16T09:00:00Z'; expires_at_utc = '2026-11-16T14:00:00Z'; expires_basis = 'default' },
        @{ reason_code = 'usage-limit'; executor_id = 'agy-neon'; model = $null; recorded_at_utc = '2026-11-16T10:00:00Z'; expires_at_utc = '2026-11-16T15:30:00Z'; expires_basis = 'reset-time' },
        @{ reason_code = 'usage-limit'; executor_id = 'agy-neon'; model = $null; recorded_at_utc = '2026-11-15T09:00:00Z'; expires_at_utc = '2026-11-16T11:00:00Z'; expires_basis = 'default' },
        @{ reason_code = 'model-not-supported'; executor_id = 'agy-neon'; model = 'gemini-4-neon'; recorded_at_utc = '2026-11-16T00:00:00Z'; expires_at_utc = '2026-11-17T00:00:00Z'; expires_basis = 'default' },
        @{ reason_code = 'model-not-supported'; executor_id = 'agy-old'; model = 'gemini-old'; recorded_at_utc = '2026-11-14T00:00:00Z'; expires_at_utc = '2026-11-15T00:00:00Z'; expires_basis = 'default' }
    )
    $agyDirFull = New-AgyHealthDir -Name 'agy-health-full' -Entries $agyHealthEntries
    $agyFull = Get-DispatchSummary -Roots @($dispatchAgy) -AccountNames @('acct-a') -HealthPath $healthMissing -AgyHealthDirectory $agyDirFull -AgyInstalled $true -AgySettingsPath $agyOk.Settings -RunScriptPath $runScript -NowUtc $dispatchNow
    $agyFullItem = @($agyFull.accounts | Where-Object { $_.Platform -eq 'antigravity' })
    Test-Case D21 { $agyFullItem.Count -eq 1 -and $agyFullItem[0].Name -eq 'agy' -and $agyFullItem[0].UsageLimitUntilUtc -eq '2026-11-16T15:30:00Z' -and $agyFullItem[0].UsageLimitBasis -eq 'server-reset' -and @($agyFullItem[0].Unsupported).Count -eq 1 -and $agyFullItem[0].Unsupported[0].Model -eq 'gemini-4-neon' -and $agyFullItem[0].Unsupported[0].Profile -eq 'agy-neon' -and $agyFullItem[0].LastResult -eq 'success' -and @($agyFull.warnings).Count -eq 0 }
    Test-Case D21b { @($agyFull.accounts | Where-Object { $_.Platform -eq 'codex' }).Count -eq 1 -and @($agyFull.accounts)[0].Name -eq 'acct-a' -and @($agyFull.accounts)[0].Platform -eq 'codex' }
    $agyDirDefault = New-AgyHealthDir -Name 'agy-health-default' -Entries @($agyHealthEntries[0])
    $agyDefault = Get-DispatchSummary -Roots @($dispatchAgy) -AccountNames @() -HealthPath $healthMissing -AgyHealthDirectory $agyDirDefault -AgyInstalled $true -AgySettingsPath $agyOk.Settings -RunScriptPath $runScript -NowUtc $dispatchNow
    Test-Case D22 { $agyDefault.accounts[0].Name -eq 'agy' -and $agyDefault.accounts[0].UsageLimitUntilUtc -eq '2026-11-16T14:00:00Z' -and $agyDefault.accounts[0].UsageLimitBasis -eq 'default' -and @($agyDefault.accounts[0].Unsupported).Count -eq 0 }
    $agyDirExpired = New-AgyHealthDir -Name 'agy-health-expired' -Entries @($agyHealthEntries[2], $agyHealthEntries[4])
    $agyExpired = Get-DispatchSummary -Roots @($dispatchAgy) -AccountNames @() -HealthPath $healthMissing -AgyHealthDirectory $agyDirExpired -AgyInstalled $true -AgySettingsPath $agyOk.Settings -RunScriptPath $runScript -NowUtc $dispatchNow
    Test-Case D23 { @($agyExpired.accounts).Count -eq 1 -and $null -eq $agyExpired.accounts[0].UsageLimitUntilUtc -and $null -eq $agyExpired.accounts[0].UsageLimitBasis -and @($agyExpired.accounts[0].Unsupported).Count -eq 0 -and @($agyExpired.warnings).Count -eq 0 }
    $agyDirInvalid = New-AgyHealthDir -Name 'agy-health-invalid' -RawText '{ not json'
    $agyInvalid = Get-DispatchSummary -Roots @($dispatchAgy) -AccountNames @() -HealthPath $healthMissing -AgyHealthDirectory $agyDirInvalid -AgyInstalled $true -AgySettingsPath $agyOk.Settings -RunScriptPath $runScript -NowUtc $dispatchNow
    Test-Case D24 { $null -eq $agyInvalid.error -and @($agyInvalid.warnings) -contains 'Antigravity 狀態檔無法讀取，未顯示額度用完與不支援的 model' -and @($agyInvalid.accounts).Count -eq 1 -and $agyInvalid.accounts[0].Platform -eq 'antigravity' -and $null -eq $agyInvalid.accounts[0].UsageLimitUntilUtc -and @($agyInvalid.accounts[0].Unsupported).Count -eq 0 -and $agyInvalid.accounts[0].LastResult -eq 'success' }
    $agyEmptyDir = Join-Path $tempRoot 'agy-health-none'
    New-Item -ItemType Directory -Force -Path $agyEmptyDir | Out-Null
    # 未安裝 agy 時，即使有 agy 的派工紀錄與（無法解析的）健康記錄檔也不輸出 Antigravity 項目，不讀取健康記錄，也不產生警告。
    $agyAbsent = Get-DispatchSummary -Roots @($dispatchAgy) -AccountNames @('acct-a') -HealthPath $healthMissing -AgyHealthDirectory $agyDirInvalid -AgyInstalled $false -AgySettingsPath $agyOk.Settings -RunScriptPath $runScript -NowUtc $dispatchNow
    Test-Case D25 { @($agyAbsent.accounts).Count -eq 1 -and @($agyAbsent.accounts | Where-Object { $_.Platform -eq 'antigravity' -or $_.Name -eq 'agy' }).Count -eq 0 -and @($agyAbsent.warnings).Count -eq 0 }
    # 已安裝但沒有任何派工紀錄與健康記錄檔時，仍輸出 Antigravity 項目，Last* 為 null、Unsupported 為空；兩個權限設定檔皆不存在時 PermissionStatus 為 ok。
    $agyIdle = Get-DispatchSummary -Roots @($dispatchEmpty) -AccountNames @() -HealthPath $healthMissing -AgyHealthDirectory $agyEmptyDir -AgyInstalled $true -AgySettingsPath $agyNoSettings.Settings -RunScriptPath $runScript -NowUtc $dispatchNow
    Test-Case D25b { @($agyIdle.accounts).Count -eq 1 -and $agyIdle.accounts[0].Platform -eq 'antigravity' -and $agyIdle.accounts[0].Name -eq 'agy' -and $null -eq $agyIdle.accounts[0].LastResult -and $null -eq $agyIdle.accounts[0].LastFailureReason -and $null -eq $agyIdle.accounts[0].LastRejectionKind -and $null -eq $agyIdle.accounts[0].LastLimitResetLocal -and $null -eq $agyIdle.accounts[0].LastEndedUtc -and @($agyIdle.accounts[0].Unsupported).Count -eq 0 -and $null -eq $agyIdle.accounts[0].UsageLimitUntilUtc -and $null -eq $agyIdle.accounts[0].UsageLimitBasis -and $agyIdle.accounts[0].PermissionStatus -ceq 'ok' -and @($agyIdle.warnings).Count -eq 0 }
    $agyRunsOnly = Get-DispatchSummary -Roots @($dispatchAgy) -AccountNames @() -HealthPath $healthMissing -AgyHealthDirectory $agyEmptyDir -AgyInstalled $true -AgySettingsPath $agyOk.Settings -RunScriptPath $runScript -NowUtc $dispatchNow
    Test-Case D26 { @($agyRunsOnly.accounts).Count -eq 1 -and $agyRunsOnly.accounts[0].Platform -eq 'antigravity' -and $agyRunsOnly.accounts[0].LastResult -eq 'success' -and $agyRunsOnly.accounts[0].LastEndedUtc -eq '2026-11-16T11:10:00Z' -and $null -eq $agyRunsOnly.accounts[0].UsageLimitUntilUtc -and @($agyRunsOnly.warnings).Count -eq 0 }
    $agyNoDir = Get-DispatchSummary -Roots @($dispatchAgy) -AccountNames @() -HealthPath $healthMissing -AgyInstalled $true -AgySettingsPath $agyOk.Settings -RunScriptPath $runScript -NowUtc $dispatchNow
    $agyHealthOnly = Get-DispatchSummary -Roots @($dispatchEmpty) -AccountNames @() -HealthPath $healthMissing -AgyHealthDirectory $agyDirFull -AgyInstalled $true -AgySettingsPath $agyOk.Settings -RunScriptPath $runScript -NowUtc $dispatchNow
    Test-Case D27 { @($agyNoDir.accounts).Count -eq 1 -and $null -eq $agyNoDir.accounts[0].UsageLimitUntilUtc -and @($agyHealthOnly.accounts).Count -eq 1 -and $agyHealthOnly.accounts[0].Platform -eq 'antigravity' -and $null -eq $agyHealthOnly.accounts[0].LastResult -and $agyHealthOnly.accounts[0].UsageLimitBasis -eq 'server-reset' }
    # 端到端使用實際時鐘，記錄的到期時間取遠未來。
    $agyJsonEntries = @(
        @{ reason_code = 'usage-limit'; executor_id = 'agy-neon'; model = $null; recorded_at_utc = '2026-11-16T10:00:00Z'; expires_at_utc = '2099-01-01T00:00:00Z'; expires_basis = 'reset-time' },
        @{ reason_code = 'model-not-supported'; executor_id = 'agy-neon'; model = 'gemini-4-neon'; recorded_at_utc = '2026-11-16T00:00:00Z'; expires_at_utc = '2099-01-01T00:00:00Z'; expires_basis = 'default' }
    )
    $agyJsonDir = New-AgyHealthDir -Name 'agy-health-json' -Entries $agyJsonEntries
    [IO.File]::WriteAllText((Join-Path $agyJsonDir 'machine.json'), (@{ codex_accounts = @(@{ name = 'acct-a'; codex_home = 'C:\x' }) } | ConvertTo-Json -Depth 4), $noBom)
    $installedRun = Invoke-HostWithAgyEnvironment -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath, '-WorkRoot', $dispatchAgy, '-MachineConfigPath', (Join-Path $agyJsonDir 'machine.json'), '-SkipQuota', '-AsJson') -LocalAppData $localAppDataInstalled -UserProfileDirectory $agyOk.Home
    $rawAgy = $installedRun.Text -split "`r?`n"
    $codeAgy = $installedRun.Code
    $agyJson = ($rawAgy -join "`n") | ConvertFrom-Json
    $agyJsonItem = @($agyJson.dispatch.accounts | Where-Object { $_.Platform -eq 'antigravity' })
    Test-Case D28 { $codeAgy -eq 0 -and ($rawAgy -join '') -notmatch '[^\u0000-\u007f]' -and @($agyJson.dispatch.accounts).Count -eq 2 -and $agyJson.dispatch.accounts[0].Platform -eq 'codex' -and $agyJsonItem.Count -eq 1 -and $agyJsonItem[0].Name -eq 'agy' -and $agyJsonItem[0].UsageLimitBasis -eq 'server-reset' -and @($agyJsonItem[0].Unsupported).Count -eq 1 }
    # 已安裝 agy 且 Codex 帳號名剛好是 agy 時，Codex 與 Antigravity 兩筆項目並存，兩者的最近結果不互相污染（缺少 executor_platform 的舊紀錄視為 Codex）。
    $dispatchClash = Join-Path $tempRoot 'dispatch-clash'
    New-RunFixture -Root $dispatchClash -Line 'line-clash' -RunKey 'codex-named-agy' -Fields @{ account = @{ name = 'agy'; codex_home = 'C:\x' }; ended_utc = '2026-11-16T11:05:00.0000000Z'; result = 'failed'; failure_reason = 'timeout' } -RecordUtc $dispatchNow.AddMinutes(-55)
    $clashCodexOnly = Get-DispatchSummary -Roots @($dispatchClash) -AccountNames @('agy') -HealthPath $healthMissing -AgyHealthDirectory $agyEmptyDir -AgyInstalled $true -AgySettingsPath $agyOk.Settings -RunScriptPath $runScript -NowUtc $dispatchNow
    Test-Case D29 { @($clashCodexOnly.accounts).Count -eq 2 -and $clashCodexOnly.accounts[0].Platform -eq 'codex' -and $clashCodexOnly.accounts[0].Name -eq 'agy' -and $clashCodexOnly.accounts[0].LastResult -eq 'failed' -and $clashCodexOnly.accounts[0].LastFailureReason -eq 'timeout' -and $clashCodexOnly.accounts[1].Platform -eq 'antigravity' -and $null -eq $clashCodexOnly.accounts[1].LastResult -and @($clashCodexOnly.runs | Where-Object { $_.RunKey -eq 'codex-named-agy' })[0].ExecutorPlatform -eq 'codex' }
    New-RunFixture -Root $dispatchClash -Line 'line-clash' -RunKey 'agy-real' -Fields @{ executor_platform = 'antigravity'; account = @{ name = 'agy' }; ended_utc = '2026-11-16T11:30:00.0000000Z'; result = 'success' } -RecordUtc $dispatchNow.AddMinutes(-30)
    $clashBoth = Get-DispatchSummary -Roots @($dispatchClash) -AccountNames @('agy') -HealthPath $healthMissing -AgyHealthDirectory $agyEmptyDir -AgyInstalled $true -AgySettingsPath $agyOk.Settings -RunScriptPath $runScript -NowUtc $dispatchNow
    $clashCodexItem = @($clashBoth.accounts | Where-Object { $_.Platform -eq 'codex' })
    $clashAgyItem = @($clashBoth.accounts | Where-Object { $_.Platform -eq 'antigravity' })
    Test-Case D30 { $clashCodexItem.Count -eq 1 -and $clashAgyItem.Count -eq 1 -and $clashCodexItem[0].LastResult -eq 'failed' -and $clashCodexItem[0].LastFailureReason -eq 'timeout' -and $clashAgyItem[0].LastResult -eq 'success' -and $null -eq $clashAgyItem[0].LastFailureReason -and @($clashBoth.runs | Where-Object { $_.RunKey -eq 'agy-real' })[0].ExecutorPlatform -eq 'antigravity' }
    # agy 權限狀態：以夾具的設定檔檢查，結果為 ok、mismatch 或 unknown；檢查只讀取設定檔。
    $permissionFixtureFiles = @($agyOk, $agyMismatch, $agyConfigMismatch, $agyUnparseable, $agyNoSettings | ForEach-Object { $_.Settings; $_.Config } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Sort-Object)
    $permissionHashBefore = @($permissionFixtureFiles | ForEach-Object { $_ + '|' + (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash }) -join "`n"
    $permissionOptions = @{ Roots = @($dispatchEmpty); AccountNames = @(); HealthPath = $healthMissing; AgyHealthDirectory = $agyEmptyDir; AgyInstalled = $true; RunScriptPath = $runScript; NowUtc = $dispatchNow }
    $permOk = Get-DispatchSummary @permissionOptions -AgySettingsPath $agyOk.Settings
    $permMismatch = Get-DispatchSummary @permissionOptions -AgySettingsPath $agyMismatch.Settings
    $permConfigMismatch = Get-DispatchSummary @permissionOptions -AgySettingsPath $agyConfigMismatch.Settings
    Test-Case D31 { $permOk.accounts[0].PermissionStatus -ceq 'ok' -and $permMismatch.accounts[0].PermissionStatus -ceq 'mismatch' -and $permConfigMismatch.accounts[0].PermissionStatus -ceq 'mismatch' -and @($permMismatch.warnings).Count -eq 0 -and -not (@($permMismatch.accounts[0].PSObject.Properties.Name) -contains 'findings') }
    $permUnknown = Get-DispatchSummary @permissionOptions -AgySettingsPath $agyUnparseable.Settings
    Test-Case D32 { $permUnknown.accounts[0].PermissionStatus -ceq 'unknown' -and @($permUnknown.warnings).Count -eq 0 -and @($permUnknown.accounts).Count -eq 1 }
    $permNone = Get-DispatchSummary @permissionOptions -AgySettingsPath $agyNoSettings.Settings
    Test-Case D33 { $permNone.accounts[0].PermissionStatus -ceq 'ok' -and @($permNone.warnings).Count -eq 0 }
    $permissionFilesAfter = @($agyOk, $agyMismatch, $agyConfigMismatch, $agyUnparseable, $agyNoSettings | ForEach-Object { $_.Settings; $_.Config } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Sort-Object)
    $permissionHashAfter = @($permissionFilesAfter | ForEach-Object { $_ + '|' + (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash }) -join "`n"
    Test-Case D34 { $permissionFixtureFiles.Count -eq 5 -and $permissionHashBefore -eq $permissionHashAfter }
    # 安裝判定：PATH 上有 agy.exe、僅預設安裝位置有、兩者皆無。
    $pathAgyDirectory = Join-Path $tempRoot 'path-with-agy'
    New-Item -ItemType Directory -Force -Path $pathAgyDirectory | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $pathAgyDirectory 'agy.exe'), [byte[]]@(77, 90))
    $probeArguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', ". '$scriptPath'; Write-Output ('[' + (Get-AgyExecutablePath) + ']')")
    $probePath = Invoke-HostWithAgyEnvironment -ArgumentList $probeArguments -LocalAppData $localAppDataMissing -UserProfileDirectory $agyOk.Home -ExtraPathDirectory $pathAgyDirectory
    $probeDefault = Invoke-HostWithAgyEnvironment -ArgumentList $probeArguments -LocalAppData $localAppDataInstalled -UserProfileDirectory $agyOk.Home
    $probeNone = Invoke-HostWithAgyEnvironment -ArgumentList $probeArguments -LocalAppData $localAppDataMissing -UserProfileDirectory $agyOk.Home
    Test-Case D35 {
        $probePath.Code -eq 0 -and $probeDefault.Code -eq 0 -and $probeNone.Code -eq 0 -and
        $probePath.Text.Trim() -ieq ('[' + (Join-Path $pathAgyDirectory 'agy.exe') + ']') -and
        $probeDefault.Text.Trim() -ieq ('[' + (Join-Path $localAppDataInstalled 'agy\bin\agy.exe') + ']') -and
        $probeNone.Text.Trim() -ceq '[]'
    }
    # 子行程 -AsJson：未安裝時沒有 Antigravity 項目；已安裝時有項目與 PermissionStatus 鍵。輸出為 ASCII、結束碼 0。
    $jsonArguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath, '-WorkRoot', $dispatchAgy, '-MachineConfigPath', $dispatchMachine, '-SkipQuota', '-AsJson')
    $jsonMissing = Invoke-HostWithAgyEnvironment -ArgumentList $jsonArguments -LocalAppData $localAppDataMissing -UserProfileDirectory $agyMismatch.Home
    $jsonInstalled = Invoke-HostWithAgyEnvironment -ArgumentList $jsonArguments -LocalAppData $localAppDataInstalled -UserProfileDirectory $agyMismatch.Home
    $jsonMissingParsed = $jsonMissing.Text | ConvertFrom-Json
    $jsonInstalledParsed = $jsonInstalled.Text | ConvertFrom-Json
    $jsonInstalledItem = @($jsonInstalledParsed.dispatch.accounts | Where-Object { $_.Platform -eq 'antigravity' })
    Test-Case D36 {
        $jsonMissing.Code -eq 0 -and $jsonInstalled.Code -eq 0 -and $jsonMissing.Text -notmatch '[^\u0000-\u007f]' -and $jsonInstalled.Text -notmatch '[^\u0000-\u007f]' -and
        @($jsonMissingParsed.dispatch.accounts | Where-Object { $_.Platform -eq 'antigravity' }).Count -eq 0 -and
        $jsonInstalledItem.Count -eq 1 -and (@($jsonInstalledItem[0].PSObject.Properties.Name) -contains 'PermissionStatus') -and $jsonInstalledItem[0].PermissionStatus -ceq 'mismatch' -and
        @($jsonInstalledParsed.dispatch.accounts | Where-Object { $_.Platform -eq 'codex' } | Where-Object { @($_.PSObject.Properties.Name) -contains 'PermissionStatus' }).Count -eq 0
    }
    # Antigravity 額度（agy usage --json）：以 PATH 上的假 agy.cmd 驗證，不呼叫真的 agy。假檔每次執行都寫一個標記檔，用來判定「有沒有被執行」。
    $agyUsageJson = '{"conversation_id":"","status":"SUCCESS","response":"x","command":{"name":"usage","data":{"description":"d","groups":[{"name":"Gemini Models","description":"g","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","description":"w","window":"weekly","remaining_fraction":0.06109495088458061,"reset_time":"2026-12-13T06:14:43Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.9843205213546753,"reset_time":"2026-12-09T09:30:30Z"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1}]}]}}}'
    function New-FakeAgy {
        param([string]$Name, [string]$Output, [int]$ExitCode = 0)

        $directory = Join-Path $tempRoot ('fake-agy-' + $Name)
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
        $marker = Join-Path $directory 'executed.txt'
        $payload = Join-Path $directory 'payload.txt'
        [IO.File]::WriteAllText($payload, $Output, (New-Object Text.UTF8Encoding($false)))
        $lines = @('@echo off', ('echo %* >> "{0}"' -f $marker), ('type "{0}"' -f $payload), ('exit /b {0}' -f $ExitCode))
        [IO.File]::WriteAllText((Join-Path $directory 'agy.cmd'), (($lines -join "`r`n") + "`r`n"), (New-Object Text.ASCIIEncoding))
        return [pscustomobject]@{ Directory = $directory; Path = (Join-Path $directory 'agy.cmd'); Marker = $marker }
    }
    $fakeAgyOk = New-FakeAgy -Name 'ok' -Output $agyUsageJson
    $fakeAgyFail = New-FakeAgy -Name 'fail' -Output '' -ExitCode 3
    $fakeAgyGarbage = New-FakeAgy -Name 'garbage' -Output 'not json'
    $fakeAgyStatus = New-FakeAgy -Name 'status' -Output ($agyUsageJson -replace '"status":"SUCCESS"', '"status":"ERROR"')
    $fakeAgyNoGroups = New-FakeAgy -Name 'nogroups' -Output '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}'
    $agyUsageWarnings = New-Object -TypeName System.Collections.Generic.List[string]
    $agyUsageOkResult = Get-AgyUsage -ExecutablePath $fakeAgyOk.Path -Warnings $agyUsageWarnings
    $agyUsageOk = $agyUsageOkResult.Buckets
    Test-Case U01 {
        $agyUsageWarnings.Count -eq 0 -and $null -eq $agyUsageOkResult.Error -and @($agyUsageOk).Count -eq 4 -and
        $agyUsageOk[0].Group -ceq 'Gemini Models' -and $agyUsageOk[0].Id -ceq 'gemini-weekly' -and $agyUsageOk[0].Window -ceq 'weekly' -and $agyUsageOk[0].RemainingPercent -eq 6.1 -and $agyUsageOk[0].ResetsAtUtc -ceq '2026-12-13T06:14:43Z' -and
        $agyUsageOk[1].Window -ceq '5h' -and $agyUsageOk[1].RemainingPercent -eq 98.4 -and $agyUsageOk[1].ResetsAtUtc -ceq '2026-12-09T09:30:30Z' -and
        $agyUsageOk[2].Group -ceq 'Claude and GPT models' -and $agyUsageOk[2].RemainingPercent -eq 100 -and $null -eq $agyUsageOk[2].ResetsAtUtc -and $null -eq $agyUsageOk[3].ResetsAtUtc -and
        (Get-Content -LiteralPath $fakeAgyOk.Marker -Raw).Trim() -ceq 'usage --json'
    }
    Test-Case U02 {
        $warnings = New-Object -TypeName System.Collections.Generic.List[string]
        $usage = Get-AgyUsage -ExecutablePath $fakeAgyFail.Path -Warnings $warnings
        $null -eq $usage.Buckets -and $usage.Error -ceq '結束碼 3' -and $warnings.Count -eq 1 -and $warnings[0] -ceq 'Antigravity 額度無法查詢（結束碼 3），未顯示額度'
    }
    Test-Case U03 {
        $results = foreach ($fake in @($fakeAgyGarbage, $fakeAgyStatus, $fakeAgyNoGroups)) {
            $warnings = New-Object -TypeName System.Collections.Generic.List[string]
            $usage = Get-AgyUsage -ExecutablePath $fake.Path -Warnings $warnings
            $null -eq $usage.Buckets -and $usage.Error -ceq '輸出無法解析' -and $warnings.Count -eq 1 -and $warnings[0] -ceq 'Antigravity 額度無法查詢（輸出無法解析），未顯示額度' -and $warnings[0] -notmatch 'not json'
        }
        @($results | Where-Object { $_ -ne $true }).Count -eq 0 -and @($results).Count -eq 3
    }
    Test-Case U04 {
        $warnings = New-Object -TypeName System.Collections.Generic.List[string]
        $bogusExecutable = Join-Path $tempRoot 'bogus-agy.exe'
        [IO.File]::WriteAllBytes($bogusExecutable, [byte[]]@(77, 90))
        $usage = Get-AgyUsage -ExecutablePath $bogusExecutable -Warnings $warnings
        $null -eq $usage.Buckets -and $usage.Error -ceq '無法啟動 agy' -and $warnings.Count -eq 1 -and $warnings[0] -ceq 'Antigravity 額度無法查詢（無法啟動 agy），未顯示額度'
    }
    # 逾時分類：以 1 秒逾時與會睡眠的假 agy 驗證（Invoke-ExternalCommand 的逾時訊息改寫時，這裡會失敗）。
    $fakeAgySlow = New-FakeAgy -Name 'slow' -Output ''
    # 標記含隨機的 -l 值（只改緩衝區大小，不改持續時間），從約 60000 種值中取一個，降低並行執行的其他測試行程比對到或終止這份測試的假 ping 的機率；兩個行程仍有約 1/60000 的機率取到相同的值。
    $slowPingMarker = '-n 47 -l ' + ([int]([BitConverter]::ToUInt32([guid]::NewGuid().ToByteArray(), 0) % 60000) + 100) + ' 127.0.0.1'
    [IO.File]::WriteAllText($fakeAgySlow.Path, "@echo off`r`nping $slowPingMarker > nul`r`n", (New-Object Text.ASCIIEncoding))
    function Get-SlowPingProcess {
        @(Get-CimInstance -ClassName Win32_Process -Filter "Name = 'ping.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like "*$slowPingMarker*" })
    }
    Test-Case U04b {
        $warnings = New-Object -TypeName System.Collections.Generic.List[string]
        $previousTimeout = $script:AgyUsageTimeoutSeconds
        $script:AgyUsageTimeoutSeconds = 1
        try { $usage = Get-AgyUsage -ExecutablePath $fakeAgySlow.Path -Warnings $warnings }
        finally { $script:AgyUsageTimeoutSeconds = $previousTimeout }
        $matched = $null -eq $usage.Buckets -and $usage.Error -ceq '查詢逾時（1 秒）' -and $warnings.Count -eq 1 -and $warnings[0] -ceq 'Antigravity 額度無法查詢（查詢逾時（1 秒）），未顯示額度'
        if (-not $matched) { throw ('實際值 Buckets={0}；Error={1}；warnings=[{2}]' -f ($null -eq $usage.Buckets ? 'null' : 'non-null'), $usage.Error, ($warnings -join ' | ')) }
        $matched
    }
    # 逾時須終止整棵行程樹：假 agy 派生的 ping 不得殘留。等待最多 30 秒讓這次的 ping 結束，仍存在者視為殘留並強制清除。
    Test-Case U04c {
        $gone = Wait-TestCondition -Condition { @(Get-SlowPingProcess).Count -eq 0 } -TimeoutSeconds 30 -IntervalMilliseconds 100
        foreach ($item in @(Get-SlowPingProcess)) { Stop-Process -Id $item.ProcessId -Force -ErrorAction SilentlyContinue }
        $gone
    }
    # Get-DispatchSummary：-AgyUsage 原樣放入 Antigravity 項目的 Usage，未提供時為 null；Codex 項目沒有這個欄位。
    $usageSummary = Get-DispatchSummary -Roots @($dispatchEmpty) -AccountNames @('acct-a') -HealthPath $healthMissing -AgyHealthDirectory $agyEmptyDir -AgyInstalled $true -AgySettingsPath $agyOk.Settings -AgyUsage $agyUsageOk -RunScriptPath $runScript -NowUtc $dispatchNow
    $noUsageSummary = Get-DispatchSummary -Roots @($dispatchEmpty) -AccountNames @('acct-a') -HealthPath $healthMissing -AgyHealthDirectory $agyEmptyDir -AgyInstalled $true -AgySettingsPath $agyOk.Settings -RunScriptPath $runScript -NowUtc $dispatchNow
    Test-Case U05 {
        $withItem = @($usageSummary.accounts | Where-Object { $_.Platform -eq 'antigravity' })
        $withoutItem = @($noUsageSummary.accounts | Where-Object { $_.Platform -eq 'antigravity' })
        $codexItem = @($usageSummary.accounts | Where-Object { $_.Platform -eq 'codex' })
        $withItem.Count -eq 1 -and @($withItem[0].Usage).Count -eq 4 -and $withItem[0].Usage[0].Group -ceq 'Gemini Models' -and
        $withoutItem.Count -eq 1 -and (@($withoutItem[0].PSObject.Properties.Name) -contains 'Usage') -and $null -eq $withoutItem[0].Usage -and
        $codexItem.Count -eq 1 -and -not (@($codexItem[0].PSObject.Properties.Name) -contains 'Usage') -and -not (@($codexItem[0].PSObject.Properties.Name) -contains 'UsageError') -and
        (@($withItem[0].PSObject.Properties.Name) -contains 'UsageError') -and $null -eq $withItem[0].UsageError -and $null -eq $withoutItem[0].UsageError
    }
    $errorSummary = Get-DispatchSummary -Roots @($dispatchEmpty) -AccountNames @() -HealthPath $healthMissing -AgyHealthDirectory $agyEmptyDir -AgyInstalled $true -AgySettingsPath $agyOk.Settings -AgyUsageError '結束碼 3' -RunScriptPath $runScript -NowUtc $dispatchNow
    Test-Case U05b { $errorSummary.accounts[0].Platform -eq 'antigravity' -and $null -eq $errorSummary.accounts[0].Usage -and $errorSummary.accounts[0].UsageError -ceq '結束碼 3' }
    # 子行程：已安裝（PATH 上有假 agy）且未帶 -SkipQuota 時查詢額度；帶 -SkipQuota 或未安裝時不執行 agy；agy 失敗時 Usage 為 null、頂層 warnings 加註、結束碼 0。
    $agyUsageMachineDir = Join-Path $tempRoot 'agy-usage-machine'
    New-Item -ItemType Directory -Force -Path $agyUsageMachineDir | Out-Null
    $agyUsageMachine = Join-Path $agyUsageMachineDir 'machine.json'
    [IO.File]::WriteAllText($agyUsageMachine, (@{ codex_accounts = @() } | ConvertTo-Json -Depth 4), $noBom)
    $usageRunArguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath, '-WorkRoot', $dispatchEmpty, '-MachineConfigPath', $agyUsageMachine, '-AsJson')
    $usageRunOk = Invoke-HostWithAgyEnvironment -ArgumentList $usageRunArguments -LocalAppData $localAppDataMissing -UserProfileDirectory $agyOk.Home -ExtraPathDirectory $fakeAgyOk.Directory
    $usageRunOkParsed = $usageRunOk.Text | ConvertFrom-Json
    $usageRunOkItem = @($usageRunOkParsed.dispatch.accounts | Where-Object { $_.Platform -eq 'antigravity' })
    Test-Case U06 {
        $usageRunOk.Code -eq 0 -and $usageRunOk.Text -notmatch '[^\u0000-\u007f]' -and $usageRunOkItem.Count -eq 1 -and @($usageRunOkItem[0].Usage).Count -eq 4 -and
        $usageRunOkItem[0].Usage[1].Window -ceq '5h' -and $usageRunOkItem[0].Usage[1].RemainingPercent -eq 98.4 -and $usageRunOkItem[0].Usage[1].Group -ceq 'Gemini Models' -and
        @($usageRunOkParsed.warnings).Count -eq 0 -and @($usageRunOkParsed.dispatch.warnings).Count -eq 0
    }
    Remove-Item -LiteralPath $fakeAgyOk.Marker -Force
    $usageRunSkipped = Invoke-HostWithAgyEnvironment -ArgumentList ($usageRunArguments + '-SkipQuota') -LocalAppData $localAppDataMissing -UserProfileDirectory $agyOk.Home -ExtraPathDirectory $fakeAgyOk.Directory
    $usageRunSkippedParsed = $usageRunSkipped.Text | ConvertFrom-Json
    $usageRunSkippedItem = @($usageRunSkippedParsed.dispatch.accounts | Where-Object { $_.Platform -eq 'antigravity' })
    Test-Case U07 {
        $usageRunSkipped.Code -eq 0 -and $usageRunSkippedItem.Count -eq 1 -and $null -eq $usageRunSkippedItem[0].Usage -and @($usageRunSkippedParsed.warnings).Count -eq 0 -and -not (Test-Path -LiteralPath $fakeAgyOk.Marker)
    }
    $usageRunUninstalled = Invoke-HostWithAgyEnvironment -ArgumentList $usageRunArguments -LocalAppData $localAppDataMissing -UserProfileDirectory $agyOk.Home
    $usageRunUninstalledParsed = $usageRunUninstalled.Text | ConvertFrom-Json
    Test-Case U08 {
        $usageRunUninstalled.Code -eq 0 -and @($usageRunUninstalledParsed.dispatch.accounts | Where-Object { $_.Platform -eq 'antigravity' }).Count -eq 0 -and @($usageRunUninstalledParsed.warnings).Count -eq 0 -and -not (Test-Path -LiteralPath $fakeAgyOk.Marker)
    }
    $usageRunFail = Invoke-HostWithAgyEnvironment -ArgumentList $usageRunArguments -LocalAppData $localAppDataMissing -UserProfileDirectory $agyOk.Home -ExtraPathDirectory $fakeAgyFail.Directory
    $usageRunFailParsed = $usageRunFail.Text | ConvertFrom-Json
    $usageRunFailItem = @($usageRunFailParsed.dispatch.accounts | Where-Object { $_.Platform -eq 'antigravity' })
    Test-Case U09 {
        $usageRunFail.Code -eq 0 -and $usageRunFailItem.Count -eq 1 -and $usageRunFailItem[0].Name -ceq 'agy' -and $null -eq $usageRunFailItem[0].Usage -and $usageRunFailItem[0].UsageError -ceq '結束碼 3' -and $usageRunFailItem[0].PermissionStatus -ceq 'ok' -and
        @($usageRunFailParsed.warnings) -contains 'Antigravity 額度無法查詢（結束碼 3），未顯示額度'
    }
    # 派工程式中斷後的待判定（pending）：存活判定取自紀錄的 processes，時限推導取自 -NowUtc；使用獨立 fixture 根目錄與獨立的彙整呼叫。
    . (Join-Path $PSScriptRoot '..\run-common\15-liveness.ps1')
    $pendProcs = New-Object 'System.Collections.Generic.List[System.Diagnostics.Process]'
    function Start-PendProcess {
        $process = Start-Process -FilePath $hostPath -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep 300') -PassThru -WindowStyle Hidden
        $pendProcs.Add($process)
        $null = Wait-TestCondition -Condition { $null -ne (Get-RunProcessIdentity -ProcessId $process.Id) } -TimeoutSeconds 30 -IntervalMilliseconds 100
        $identity = Get-RunProcessIdentity -ProcessId $process.Id
        if ($null -eq $identity) { throw '測試行程取不到識別' }
        return [pscustomobject]@{ Process = $process; Identity = $identity }
    }
    function Stop-PendProcess {
        param([Parameter(Mandatory)][System.Diagnostics.Process]$Process)
        try { $Process.Kill($true) } catch { $null = $_ }
        $null = $Process.WaitForExit(10000)
    }
    function New-PendProcesses {
        param([object]$Owner, [object]$Child = $null, [string]$Machine = [Environment]::MachineName)
        return @{ machine = $Machine; owner = $Owner; child = $Child; capture_error = $null }
    }
    function New-PendOwner {
        param([Parameter(Mandatory)][object]$Identity, [string]$StartUtc = $null)
        $value = if ([string]::IsNullOrEmpty($StartUtc)) { $Identity['start_utc'] } else { $StartUtc }
        return @{ role = 'entry'; pid = $Identity['pid']; name = $Identity['name']; start_utc = $value }
    }
    function New-PendChild {
        param([Parameter(Mandatory)][object]$Identity)
        return @{ pid = $Identity['pid']; name = $Identity['name']; start_utc = $Identity['start_utc'] }
    }
    try {
        $deadOwner = Start-PendProcess
        $deadChild = Start-PendProcess
        $liveOwner = Start-PendProcess
        $liveChild = Start-PendProcess
        $shiftedOwner = Start-PendProcess
        Stop-PendProcess -Process $deadOwner.Process
        Stop-PendProcess -Process $deadChild.Process
        $shiftedStart = ([DateTime]::Parse($shiftedOwner.Identity['start_utc'], [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)).AddHours(-1).ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        $pendRoot = Join-Path $tempRoot 'dispatch-pend'
        $recent = $dispatchNow.AddMinutes(-5)
        $old = $dispatchNow.AddDays(-3)
        $startedRecent = '2026-11-16T11:55:00.0000000Z'
        $startedOld = '2026-11-13T12:00:00.0000000Z'
        New-RunFixture -Root $pendRoot -Line 'line-pend' -RunKey 'pend-1' -Fields @{ started_utc = $startedRecent; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity)) } -RecordUtc $recent
        New-RunFixture -Root $pendRoot -Line 'line-pend' -RunKey 'pend-2' -Fields @{ started_utc = $startedOld; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity) -Child (New-PendChild -Identity $liveChild.Identity)) } -RecordUtc $old
        New-RunFixture -Root $pendRoot -Line 'line-pend' -RunKey 'pend-3' -Fields @{ started_utc = $startedOld; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity) -Child (New-PendChild -Identity $deadChild.Identity)) } -RecordUtc $old
        New-RunFixture -Root $pendRoot -Line 'line-pend' -RunKey 'pend-4' -Fields @{ started_utc = $startedRecent; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $shiftedOwner.Identity -StartUtc $shiftedStart)) } -RecordUtc $recent
        New-RunFixture -Root $pendRoot -Line 'line-pend' -RunKey 'pend-5a' -Fields @{ started_utc = $startedRecent; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $liveOwner.Identity)) } -RecordUtc $recent
        New-RunFixture -Root $pendRoot -Line 'line-pend' -RunKey 'pend-5b' -Fields @{ started_utc = '2026-11-16T10:00:00.0000000Z'; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $liveOwner.Identity)) } -RecordUtc $dispatchNow.AddMinutes(-110)
        New-RunFixture -Root $pendRoot -Line 'line-pend' -RunKey 'pend-6' -Fields @{ started_utc = $startedRecent; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity) -Machine 'OTHER-PC-NOT-THIS-ONE') } -RecordUtc $recent
        New-RunFixture -Root $pendRoot -Line 'line-pend' -RunKey 'pend-9' -Fields @{ started_utc = $startedRecent; ended_utc = '2026-11-16T11:58:00.0000000Z'; result = 'success'; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity) -Child (New-PendChild -Identity $liveChild.Identity)) } -RecordUtc $recent
        $pend = Get-DispatchSummary -Roots @($pendRoot) -AccountNames @() -HealthPath $healthMissing -RunScriptPath $runScript -NowUtc $dispatchNow
        $pendKey = @{}
        foreach ($item in @($pend.runs)) { $pendKey[$item.RunKey] = $item }
        Test-Case D-PEND-1 { $pendKey['pend-1'].State -ceq 'pending' -and $pendKey['pend-1'].OwnerLiveness -ceq 'gone' -and $null -eq $pendKey['pend-1'].ChildLiveness -and $pendKey['pend-1'].OwnerRole -ceq 'entry' -and $pendKey['pend-1'].OwnerPid -eq $deadOwner.Process.Id -and $null -eq $pendKey['pend-1'].ChildPid }
        Test-Case D-PEND-2 { $pendKey['pend-2'].State -ceq 'pending' -and $pendKey['pend-2'].OwnerLiveness -ceq 'gone' -and $pendKey['pend-2'].ChildLiveness -ceq 'alive' -and $pendKey['pend-2'].ChildPid -eq $liveChild.Process.Id }
        Test-Case D-PEND-3 { -not $pendKey.ContainsKey('pend-3') }
        Test-Case D-PEND-4 { $pendKey['pend-4'].State -ceq 'pending' -and $pendKey['pend-4'].OwnerLiveness -ceq 'gone' }
        Test-Case D-PEND-5 { $pendKey['pend-5a'].State -ceq 'running' -and $pendKey['pend-5a'].OwnerLiveness -ceq 'alive' -and $null -eq $pendKey['pend-5a'].ChildLiveness -and $pendKey['pend-5b'].State -ceq 'overdue' -and $pendKey['pend-5b'].OwnerLiveness -ceq 'alive' }
        Test-Case D-PEND-6 { $pendKey['pend-6'].State -ceq 'running' -and $pendKey['pend-6'].OwnerLiveness -ceq 'unknown' }
        Test-Case D-PEND-9 { $pendKey['pend-9'].State -ceq 'ended' -and $null -eq $pendKey['pend-9'].OwnerLiveness -and $null -eq $pendKey['pend-9'].ChildLiveness -and $null -eq $pendKey['pend-9'].OwnerRole -and $null -eq $pendKey['pend-9'].OwnerPid -and $null -eq $pendKey['pend-9'].ChildPid }

        # 筆數上限之外：超過 24 小時而子行程仍在執行的紀錄照常讀取；子行程已結束或沒有子行程者不列出。
        $limitRoot = Join-Path $tempRoot 'dispatch-pend-limit'
        New-RunFixture -Root $limitRoot -Line 'line-limit' -RunKey 'limit-ended' -Fields @{ started_utc = $startedRecent; ended_utc = '2026-11-16T11:58:00.0000000Z'; result = 'success' } -RecordUtc $recent
        New-RunFixture -Root $limitRoot -Line 'line-limit' -RunKey 'limit-child-alive' -Fields @{ started_utc = $startedOld; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity) -Child (New-PendChild -Identity $liveChild.Identity)) } -RecordUtc $old
        New-RunFixture -Root $limitRoot -Line 'line-limit' -RunKey 'limit-child-gone' -Fields @{ started_utc = $startedOld; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity) -Child (New-PendChild -Identity $deadChild.Identity)) } -RecordUtc $old.AddMinutes(-1)
        New-RunFixture -Root $limitRoot -Line 'line-limit' -RunKey 'limit-no-child' -Fields @{ started_utc = $startedOld; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity)) } -RecordUtc $old.AddMinutes(-2)
        $limited = Get-DispatchSummary -Roots @($limitRoot) -AccountNames @() -HealthPath $healthMissing -RunScriptPath $runScript -NowUtc $dispatchNow -ReadLimit 1
        $limitedKey = @{}
        foreach ($item in @($limited.runs)) { $limitedKey[$item.RunKey] = $item }
        Test-Case D-PEND-13 { $limitedKey['limit-child-alive'].State -ceq 'pending' -and $limitedKey['limit-child-alive'].ChildLiveness -ceq 'alive' -and -not $limitedKey.ContainsKey('limit-child-gone') -and -not $limitedKey.ContainsKey('limit-no-child') -and $limitedKey['limit-ended'].State -ceq 'ended' }

        # 競態：判為待判定之前，入口寫入結果時改判已結束。
        $raceRoot = Join-Path $tempRoot 'dispatch-pend-race'
        New-RunFixture -Root $raceRoot -Line 'line-race' -RunKey 'pend-race' -Fields @{ started_utc = $startedRecent; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity)) } -RecordUtc $recent
        $racePath = Join-Path $raceRoot '.local\ai-sessions\report\line-race\runs\pend-race.record.json'
        $script:raceOriginal = ${function:Get-RunProcessSnapshot}
        $script:raceCalls = 0
        $script:racePath = $racePath
        function Get-RunProcessSnapshot {
            param([Parameter(Mandatory)][int]$ProcessId)
            if ($script:raceCalls -eq 0) {
                $script:raceCalls++
                $current = [IO.File]::ReadAllText($script:racePath)
                [IO.File]::WriteAllText($script:racePath, [regex]::Replace($current, '"result"\s*:\s*null', '"result": "success"'), $noBom)
            }
            return (& $script:raceOriginal -ProcessId $ProcessId)
        }
        $race = Get-DispatchSummary -Roots @($raceRoot) -AccountNames @() -HealthPath $healthMissing -RunScriptPath $runScript -NowUtc $dispatchNow
        Set-Item -Path function:Get-RunProcessSnapshot -Value $script:raceOriginal
        Test-Case D-PEND-7 { $script:raceCalls -eq 1 -and @($race.runs).Count -eq 1 -and $race.runs[0].State -ceq 'ended' -and $race.runs[0].Result -ceq 'success' -and $null -eq $race.runs[0].OwnerLiveness }

        # 同名紀錄在兩個根目錄：已結束者優先。
        $dupA = Join-Path $tempRoot 'dispatch-pend-dup-a'
        $dupB = Join-Path $tempRoot 'dispatch-pend-dup-b'
        New-RunFixture -Root $dupA -Line 'line-dup' -RunKey 'pend-dup' -Fields @{ started_utc = $startedRecent; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity)) } -RecordUtc $recent
        New-RunFixture -Root $dupB -Line 'line-dup' -RunKey 'pend-dup' -Fields @{ started_utc = $startedRecent; ended_utc = '2026-11-16T11:58:00.0000000Z'; result = 'success' } -RecordUtc $dispatchNow.AddMinutes(-4)
        $dup = Get-DispatchSummary -Roots @($dupA, $dupB) -AccountNames @() -HealthPath $healthMissing -RunScriptPath $runScript -NowUtc $dispatchNow
        Test-Case D-PEND-8 { @($dup.runs).Count -eq 1 -and $dup.runs[0].State -ceq 'ended' -and $dup.runs[0].WorkRoot -eq $dupB }

        # 文字模式與 JSON 輸出使用實際時間，fixture 的時間以現在為準。
        $liveRoot = Join-Path $tempRoot 'dispatch-pend-live'
        $liveNow = [DateTime]::UtcNow
        $liveStarted = $liveNow.AddMinutes(-5).ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        New-RunFixture -Root $liveRoot -Line 'line-live-gone' -RunKey 'live-gone' -Fields @{ started_utc = $liveStarted; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity)) } -RecordUtc $liveNow.AddMinutes(-1)
        New-RunFixture -Root $liveRoot -Line 'line-live-child' -RunKey 'live-child' -Fields @{ started_utc = $liveStarted; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity) -Child (New-PendChild -Identity $liveChild.Identity)) } -RecordUtc $liveNow.AddMinutes(-1)
        $liveText = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $liveRoot -MachineConfigPath $dispatchMachine -SkipQuota
        $liveTextCode = $LASTEXITCODE
        $liveTextLines = @($liveText | ForEach-Object { [string]$_ })
        Test-Case D-PEND-10 {
            $goneLine = @($liveTextLines | Where-Object { $_ -match 'line-live-gone' })
            $childLine = @($liveTextLines | Where-Object { $_ -match 'line-live-child' })
            $liveTextCode -eq 0 -and $goneLine.Count -eq 1 -and $goneLine[0] -match '\bpending\b' -and $goneLine[0] -match 'owner-gone' -and $childLine.Count -eq 1 -and $childLine[0] -match '\bpending\b' -and $childLine[0] -match 'child-alive'
        }
        $liveRaw = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $scriptPath -WorkRoot $liveRoot -MachineConfigPath $dispatchMachine -SkipQuota -AsJson
        $liveJsonCode = $LASTEXITCODE
        $liveJson = ($liveRaw -join "`n") | ConvertFrom-Json
        $liveByKey = @{}
        foreach ($item in @($liveJson.dispatch.runs)) { $liveByKey[$item.RunKey] = $item }
        Test-Case D-PEND-12 { $liveJsonCode -eq 0 -and ($liveRaw -join '') -notmatch '[^\u0000-\u007f]' -and $liveByKey['live-gone'].State -eq 'pending' -and $liveByKey['live-gone'].OwnerLiveness -eq 'gone' -and $null -eq $liveByKey['live-gone'].ChildLiveness -and $liveByKey['live-child'].ChildLiveness -eq 'alive' -and $liveByKey['live-child'].ChildPid -eq $liveChild.Process.Id -and $liveByKey['live-child'].OwnerRole -eq 'entry' }

        # 文字預篩依賴 Write-RunJsonAtomic 輸出的 "result": null 形式。
        $openPath = Join-Path $tempRoot 'open-check\open.record.json'
        $donePath = Join-Path $tempRoot 'open-check\done.record.json'
        & {
            . (Join-Path $PSScriptRoot '..\run-common\00-common.ps1')
            Write-RunJsonAtomic -Path $openPath -InputObject ([ordered]@{ run_key = 'open'; started_utc = $startedRecent; ended_utc = $null; result = $null; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity)) })
            Write-RunJsonAtomic -Path $donePath -InputObject ([ordered]@{ run_key = 'done'; started_utc = $startedRecent; ended_utc = $startedRecent; result = 'success'; processes = $null })
        }
        $childPath = Join-Path $tempRoot 'open-check\child.record.json'
        & {
            . (Join-Path $PSScriptRoot '..\run-common\00-common.ps1')
            Write-RunJsonAtomic -Path $childPath -InputObject ([ordered]@{ run_key = 'child'; started_utc = $startedRecent; ended_utc = $null; result = $null; processes = (New-PendProcesses -Owner (New-PendOwner -Identity $deadOwner.Identity) -Child (New-PendChild -Identity $deadChild.Identity)) })
        }
        Test-Case D-PEND-11 { (Test-RunRecordOpen -Items @([pscustomobject]@{ File = (Get-Item -LiteralPath $openPath) })) -eq $true -and (Test-RunRecordOpen -Items @([pscustomobject]@{ File = (Get-Item -LiteralPath $donePath) })) -eq $false -and (Test-RunRecordOpen -Items @([pscustomobject]@{ File = (Get-Item -LiteralPath $openPath) }) -RequireChild) -eq $false -and (Test-RunRecordOpen -Items @([pscustomobject]@{ File = (Get-Item -LiteralPath $childPath) }) -RequireChild) -eq $true }
    }
    finally {
        foreach ($process in $pendProcs) { Stop-PendProcess -Process $process }
    }
    Test-Case C31 { $script:failed -eq 0 }
}
catch {
    $failed++
    Write-Output "FAIL setup $($_.Exception.Message)"
}
finally {
    if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
}
Write-Output "FAILED: $failed"
if ($failed -gt 0) { exit 1 }
exit 0
