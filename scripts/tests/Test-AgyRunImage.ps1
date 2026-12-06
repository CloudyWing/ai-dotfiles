#Requires -Version 7.0
[CmdletBinding()]
param()

# agy generate 的影像取得：從 agy 對話目錄收錄影像、複製到輸出目錄，以及入口以假 agy 端對端的成功與失敗案例。不呼叫服務端。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$entryPath = Join-Path $scriptsRoot 'Invoke-AgyRun.ps1'
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $PSScriptRoot 'agy-run-fixtures\AgyTestHelpers.ps1')
. (Join-Path $scriptsRoot 'codex-run\00-common.ps1')
. (Join-Path $scriptsRoot 'lib\executor-registry.ps1')
. (Join-Path $scriptsRoot 'agy-run\10-order.ps1')
. (Join-Path $scriptsRoot 'agy-run\50-materialize.ps1')
$hostPath = [Environment]::ProcessPath
$fence = '```'

function New-ImageBytes {
    param([ValidateSet('jpeg', 'png', 'webp', 'text')][string]$Kind = 'jpeg', [int]$Size = 64)
    $bytes = New-Object byte[] $Size
    switch ($Kind) {
        'jpeg' { $bytes[0] = 0xFF; $bytes[1] = 0xD8; $bytes[2] = 0xFF; $bytes[3] = 0xE0 }
        'png' { $bytes[0] = 0x89; $bytes[1] = 0x50; $bytes[2] = 0x4E; $bytes[3] = 0x47; $bytes[4] = 0x0D; $bytes[5] = 0x0A; $bytes[6] = 0x1A; $bytes[7] = 0x0A }
        'webp' { $bytes[0] = 0x52; $bytes[1] = 0x49; $bytes[2] = 0x46; $bytes[3] = 0x46; $bytes[8] = 0x57; $bytes[9] = 0x45; $bytes[10] = 0x42; $bytes[11] = 0x50 }
        default { $text = [Text.Encoding]::UTF8.GetBytes('not an image'); $bytes = $text }
    }
    return , $bytes
}
function Write-TestBytes {
    param([string]$Path, [byte[]]$Bytes)
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllBytes($Path, $Bytes)
}

# ---------- 影像收錄 ----------
$base = New-TestDirectory -Name 'agy-image-unit'
$stateRoot = Join-Path $base 'antigravity-cli'
$conversation = 'e7c36c10-b44e-42b6-84f6-62a53591cf84'
$brain = Join-Path $stateRoot ('brain\' + $conversation)
Write-TestBytes -Path (Join-Path $brain 'red_circle.jpg') -Bytes (New-ImageBytes 'jpeg' 100)
Write-TestBytes -Path (Join-Path $brain 'blue.PNG') -Bytes (New-ImageBytes 'png' 80)
Write-TestBytes -Path (Join-Path $brain 'green.webp') -Bytes (New-ImageBytes 'webp' 90)
Write-TestBytes -Path (Join-Path $brain 'fake.jpg') -Bytes (New-ImageBytes 'text')
Write-TestBytes -Path (Join-Path $brain 'notes.txt') -Bytes (New-ImageBytes 'text')
Write-TestBytes -Path (Join-Path $brain 'empty.png') -Bytes ([byte[]]@())
Write-TestBytes -Path (Join-Path $brain '.system_generated\steps\18\media_0.png') -Bytes (New-ImageBytes 'png' 50)
Write-TestBytes -Path (Join-Path $brain 'scratch\inner.jpg') -Bytes (New-ImageBytes 'jpeg' 50)
Test-Case 'IM01 收錄頂層影像：白名單副檔名且檔頭相符的 jpg、png、webp；文字檔、偽裝副檔名、空檔、子目錄內的檔案不收錄' {
    $found = Get-AgyGeneratedImage -AgyStateRoot $stateRoot -ConversationId $conversation
    Assert-Equal @('blue.PNG', 'green.webp', 'red_circle.jpg') @($found.images | ForEach-Object { $_.name })
    Assert-Equal 100 @($found.images | Where-Object { $_.name -ceq 'red_circle.jpg' })[0].bytes
    $hash = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes((Join-Path $brain 'red_circle.jpg')))).ToLowerInvariant()
    Assert-Equal $hash @($found.images | Where-Object { $_.name -ceq 'red_circle.jpg' })[0].sha256
    $skipped = @($found.skipped) -join '；'
    Assert-True ($skipped.Contains('fake.jpg') -and $skipped.Contains('notes.txt') -and $skipped.Contains('empty.png')) ('應列出略過的檔案：' + $skipped)
    Assert-True (-not $skipped.Contains('media_0.png') -and -not $skipped.Contains('inner.jpg')) '子目錄內的檔案不列入也不收錄'
}
Test-Case 'IM02 conversation_id 空白、格式不符或目錄不存在：沒有影像，不丟例外（路徑逃逸字元不被接受）' {
    foreach ($id in @('', '   ', '..', '..\other', 'a/b', 'a\b', 'x:y', 'no-such-conversation')) {
        $found = Get-AgyGeneratedImage -AgyStateRoot $stateRoot -ConversationId $id
        Assert-Equal 0 @($found.images).Count ('應沒有影像：' + $id)
    }
    $nullId = Get-AgyGeneratedImage -AgyStateRoot $stateRoot -ConversationId $null
    Assert-Equal 0 @($nullId.images).Count
}
Test-Case 'IM03 影像超過 10 張上限：多出的列入略過' {
    $many = Join-Path $stateRoot 'brain\many-images'
    foreach ($i in 1..12) { Write-TestBytes -Path (Join-Path $many ('img' + $i.ToString('00') + '.jpg')) -Bytes (New-ImageBytes 'jpeg' 20) }
    $found = Get-AgyGeneratedImage -AgyStateRoot $stateRoot -ConversationId 'many-images'
    Assert-Equal 10 @($found.images).Count
    Assert-Equal 2 @($found.skipped).Count
}
Test-Case 'IM04 複製到輸出目錄的 images：雜湊與來源一致、檔名不變；沒有影像時不建立目錄' {
    $out = Join-Path $base 'out'
    $found = Get-AgyGeneratedImage -AgyStateRoot $stateRoot -ConversationId $conversation
    $copied = @(Copy-AgyGeneratedImage -Image @($found.images) -OutputDirectory $out)
    Assert-Equal 3 $copied.Count
    foreach ($item in $copied) {
        Assert-True ([IO.File]::Exists($item.path)) ('應存在：' + $item.path)
        Assert-Equal (Get-RunSha256File -Path $item.source) (Get-RunSha256File -Path $item.path)
        Assert-Equal (Join-Path $out ('images\' + $item.name)) $item.path
    }
    $none = @(Copy-AgyGeneratedImage -Image @() -OutputDirectory (Join-Path $base 'out-none'))
    Assert-Equal 0 $none.Count
    Assert-True (-not [IO.Directory]::Exists((Join-Path $base 'out-none\images'))) '沒有影像不建立 images'
}

# ---------- 入口端對端（假 agy） ----------
function New-GenerateEnvironment {
    param([string]$Name)
    $envBase = New-TestDirectory -Name $Name
    $exec = Join-Path $envBase 'exec'
    $aiRoot = Join-Path $envBase 'ai'
    Write-TestUtf8 -Path (Join-Path $exec 'src\a.txt') -Text "alpha`n"
    Write-TestUtf8 -Path (Join-Path $exec 'role.md') -Text '# role'
    Write-TestUtf8 -Path (Join-Path $aiRoot 'instructions.md') -Text '# rules'
    $reportRoot = Join-Path $exec '.local\ai-sessions\report\line-a'
    $null = [IO.Directory]::CreateDirectory($reportRoot)
    $registry = New-AgyTestRegistry -Directory (Join-Path $envBase 'registry') -Executor @(@{ id = 'agy-generate'; accepts = @('generate'); order = 34; model = 'gemini-fake-model'; effort = 'medium'; gated = $false; tags = @('image-gen') })
    $settingsPath = Join-Path $envBase 'gemini\antigravity-cli\settings.json'
    return [pscustomobject]@{
        Base = $envBase; Exec = $exec; AiRoot = $aiRoot; ReportRoot = $reportRoot; Machine = (New-TestMachineConfig -Directory (Join-Path $envBase 'machine')); Registry = $registry
        Scenarios = (Join-Path $envBase 'scenarios'); Agy = (New-FakeAgyCmd -Directory (Join-Path $envBase 'fake')); SettingsPath = $settingsPath
        Brain = (Join-Path (Split-Path -Parent $settingsPath) 'brain\fake-conv')
    }
}
function New-GenerateOrder {
    param($Environment)
    $setting = [ordered]@{
        schema = 'ai-agents.codex-run-order.v1'; line_slug = 'line-a'; dispatch_slug = 'gen-p1'; task_type = 'generate'; profile = 'agy-generate'
        role_file = (Join-Path $Environment.Exec 'role.md'); execution_root = $Environment.Exec; report_line_root = $Environment.ReportRoot
        report_name = 'generate-report.md'; targets = @(($Environment.Exec + '\src\')); required_reads = @()
    }
    $path = Join-Path $Environment.Exec '.local\ai-sessions\handoff\line-a\gen-p1.md'
    Write-TestUtf8 -Path $path -Text ("# 派遣檔`n`n## 派遣設定`n`n${fence}json`n" + (ConvertTo-Json -InputObject $setting -Depth 6) + "`n${fence}`n`n## 任務`n`n產生一張紅色圓形。`n")
    return $path
}
function Invoke-GenerateEntry {
    param($Environment, [string]$OrderPath)
    [Environment]::SetEnvironmentVariable('FAKE_AGY_SCENARIO', (Join-Path $Environment.Scenarios 'scenario.json'))
    $errPath = Join-Path $Environment.Base ('stderr-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
    $arguments = @('-NoProfile', '-File', $entryPath, '-DispatchFile', $OrderPath, '-AgyPath', $Environment.Agy, '-MachineConfigPath', $Environment.Machine, '-RegistryPath', $Environment.Registry,
        '-AiAgentsRoot', $Environment.AiRoot, '-SettingsPath', $Environment.SettingsPath, '-PromptArgumentLimit', '0')
    $output = & $hostPath @arguments 2> $errPath
    $exitCode = $LASTEXITCODE
    $stdoutText = (@($output | ForEach-Object { [string]$_ }) -join "`n")
    $document = $null
    try { $document = ConvertFrom-Json -InputObject $stdoutText } catch { $document = $null }
    return [pscustomobject]@{ ExitCode = $exitCode; Stdout = $stdoutText; Document = $document; Stderr = (Get-Content -LiteralPath $errPath -Raw -ErrorAction SilentlyContinue) }
}

$savedScenario = [Environment]::GetEnvironmentVariable('FAKE_AGY_SCENARIO')
try {
    $e1 = New-GenerateEnvironment -Name 'agy-image-ok'
    Write-TestBytes -Path (Join-Path $e1.Brain 'red_circle.jpg') -Bytes (New-ImageBytes 'jpeg' 200)
    $null = Set-AgyScenario -Directory $e1.Scenarios -Scenario @{ response = '已產生 red_circle.jpg（紅色圓形）。' }
    $run1 = Invoke-GenerateEntry -Environment $e1 -OrderPath (New-GenerateOrder -Environment $e1)
    Test-Case 'IE01 generate 成功：結束碼 0、影像複製到該次輸出目錄的 images、報告為 agy 的回答、紀錄含影像清單' {
        Assert-True ($null -ne $run1.Document) ('stdout 不是 JSON：' + $run1.Stdout + ' / stderr：' + $run1.Stderr)
        Assert-Equal 0 $run1.ExitCode
        $attempt = $run1.Document.attempt
        Assert-Equal 'success' $attempt.result
        Assert-Equal 1 $attempt.images.count
        $image = @($attempt.images.files)[0]
        Assert-Equal (Join-Path $e1.ReportRoot ('runs\' + $attempt.run_key + '\images\red_circle.jpg')) $image.path
        Assert-Equal (Get-RunSha256File -Path (Join-Path $e1.Brain 'red_circle.jpg')) (Get-RunSha256File -Path $image.path)
        Assert-True ([IO.File]::ReadAllText($attempt.report_path).Contains('red_circle.jpg')) '報告為 agy 的回答'
        $record = Get-Content -LiteralPath $attempt.record_path -Raw | ConvertFrom-Json
        Assert-Equal 1 $record.images.count
        Assert-Equal 'generate' $record.task_type
    }
    Test-Case 'IE02 prompt 說明影像產生與輸出方式，命令列沒有 --json-schema 與略過權限旗標' {
        $call = @(Get-AgyCall -Directory $e1.Scenarios)[0]
        $argument = @($call.args)
        Assert-True (-not ($argument -contains '--json-schema')) 'generate 不用結構化輸出'
        Assert-True (($argument -join ' ') -notmatch 'sandbox|dangerously') '不得有 --sandbox 與略過權限旗標'
        Assert-Equal 'plan' $argument[([array]::IndexOf($argument, '--mode') + 1)]
        $prompt = [string](ConvertFrom-Json -InputObject $call.stdin_text).message.content
        foreach ($fragment in @('image-generator', '不得宣稱已產生', '最終回答即報告')) { Assert-True $prompt.Contains($fragment) ('prompt 缺少：' + $fragment) }
    }
    $e2 = New-GenerateEnvironment -Name 'agy-image-missing'
    $null = Set-AgyScenario -Directory $e2.Scenarios -Scenario @{ response = '影像產生失敗：503 No capacity available。' }
    $run2 = Invoke-GenerateEntry -Environment $e2 -OrderPath (New-GenerateOrder -Environment $e2)
    Test-Case 'IE03 agy 回答成功但對話目錄沒有影像：failed image-missing、結束碼 1，報告保留 agy 的說明' {
        Assert-Equal 1 $run2.ExitCode
        Assert-Equal 'failed' $run2.Document.attempt.result
        Assert-Equal 'image-missing' $run2.Document.attempt.failure_reason
        Assert-Equal 0 $run2.Document.attempt.images.count
        Assert-True ([IO.File]::ReadAllText($run2.Document.attempt.report_path).Contains('503')) '報告應保留 agy 的說明'
        Assert-True ($run2.Stderr.Contains('image-missing')) 'stderr 應說明原因'
    }
    $e3 = New-GenerateEnvironment -Name 'agy-image-nonimage'
    Write-TestBytes -Path (Join-Path $e3.Brain 'fake.jpg') -Bytes (New-ImageBytes 'text')
    $null = Set-AgyScenario -Directory $e3.Scenarios -Scenario @{ response = '完成。' }
    $run3 = Invoke-GenerateEntry -Environment $e3 -OrderPath (New-GenerateOrder -Environment $e3)
    Test-Case 'IE04 對話目錄只有偽裝成影像的檔案：failed image-missing，略過清單記入紀錄' {
        Assert-Equal 1 $run3.ExitCode
        Assert-Equal 'image-missing' $run3.Document.attempt.failure_reason
        Assert-True ((@($run3.Document.attempt.images.skipped) -join '；').Contains('fake.jpg')) '應記錄略過的檔案'
        Assert-True (-not [IO.Directory]::Exists((Join-Path (Split-Path -Parent $run3.Document.attempt.report_path) 'images'))) '不得建立 images'
    }
    Test-Case 'IE05 只有 generate 啟用影像取得，其他類型沒有 images 欄位' {
        foreach ($type in @('review', 'factcheck', 'advise', 'design')) { Assert-True (-not (Get-AgyTaskTypeSetting -TaskType $type).images) ($type + ' 不取影像') }
        Assert-True (Get-AgyTaskTypeSetting -TaskType 'generate').images 'generate 取影像'
        Assert-True (-not (Get-AgyTaskTypeSetting -TaskType 'generate').structured) 'generate 不是 structured'
    }
}
finally {
    [Environment]::SetEnvironmentVariable('FAKE_AGY_SCENARIO', $savedScenario)
}

exit (Complete-TestRun)
