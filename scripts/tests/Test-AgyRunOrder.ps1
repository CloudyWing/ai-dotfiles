#Requires -Version 7.0
[CmdletBinding()]
param()

# agy 入口的派遣檔解析與啟動前檢查（agy-run\10-order.ps1）。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $PSScriptRoot 'agy-run-fixtures\AgyTestHelpers.ps1')
. (Join-Path $scriptsRoot 'run-common\00-common.ps1')
. (Join-Path $scriptsRoot 'run-common\57-test-target-rule.ps1')
. (Join-Path $scriptsRoot 'lib\executor-registry.ps1')
. (Join-Path $scriptsRoot 'agy-run\10-order.ps1')

$fence = '```'
$base = New-TestDirectory -Name 'agy-order'
$registry = New-AgyTestRegistry -Directory (Join-Path $base 'registry')
$exec = Join-Path $base 'exec'
$aiRoot = Join-Path $base 'ai'
$reportRoot = Join-Path $exec '.local\ai-sessions\report\line-a'
Write-TestUtf8 -Path (Join-Path $exec 'src\a.txt') -Text 'alpha'
Write-TestUtf8 -Path (Join-Path $exec 'role.md') -Text '# role'
Write-TestUtf8 -Path (Join-Path $exec 'design.md') -Text '# design'
Write-TestUtf8 -Path (Join-Path $aiRoot 'instructions.md') -Text '# rules'
$null = [IO.Directory]::CreateDirectory($reportRoot)

function New-Order {
    param([hashtable]$Override = @{}, [string[]]$Remove = @(), [string]$TaskType = 'review', [string]$Profile = 'agy-review', [string]$RawJson)
    $setting = [ordered]@{
        schema = 'ai-agents.codex-run-order.v1'; line_slug = 'line-a'; dispatch_slug = 'review-p1'; task_type = $TaskType; profile = $Profile
        role_file = (Join-Path $exec 'role.md'); execution_root = $exec; report_line_root = $reportRoot; report_name = 'review-report.md'
        targets = @((Join-Path $exec 'src\')); required_reads = @((Join-Path $exec 'design.md'))
    }
    foreach ($key in $Override.Keys) { $setting[$key] = $Override[$key] }
    foreach ($key in $Remove) { $setting.Remove($key) }
    $json = if ([string]::IsNullOrEmpty($RawJson)) { ConvertTo-Json -InputObject $setting -Depth 6 } else { $RawJson }
    $path = Join-Path $exec ('.local\ai-sessions\handoff\line-a\order-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.md')
    Write-TestUtf8 -Path $path -Text ("# 派遣檔`n`n## 派遣設定`n`n${fence}json`n" + $json + "`n${fence}`n`n## 任務`n`n審查。`n")
    return $path
}
Test-Case 'O01 有效的審查派遣檔：回傳執行者 model 與 effort、受理設定' {
    $order = Read-AgyDispatchFile -Path (New-Order) -RegistryPath $registry
    Assert-Equal 'agy-review' $order.executor.id
    Assert-Equal 'gemini-fake-model' $order.executor.model
    Assert-Equal 'high' $order.executor.effort
    Assert-Equal 'review-manifest' $order.task_setting.report_check
    Assert-True ($order.task_setting.inventory -eq $true) '審查需要工作樹盤點'
}
Test-Case 'O02 有效的事實校閱派遣檔' {
    $order = Read-AgyDispatchFile -Path (New-Order -TaskType 'factcheck' -Profile 'agy-factcheck') -RegistryPath $registry
    Assert-Equal 'agy-factcheck' $order.executor.id
    Assert-Equal '執行者' $order.task_setting.executor_label
}
Test-Case 'O04 派遣檔不存在、缺標題、缺 json 區塊、JSON 無法解析：RunDispatchFileInvalid、結束碼 2' {
    $null = Assert-Throws -Script { Read-AgyDispatchFile -Path (Join-Path $exec 'nope.md') -RegistryPath $registry } -Code 'RunDispatchFileInvalid'
    $noHeading = Join-Path $exec 'no-heading.md'; Write-TestUtf8 -Path $noHeading -Text '# x'
    $null = Assert-Throws -Script { Read-AgyDispatchFile -Path $noHeading -RegistryPath $registry } -Code 'RunDispatchFileInvalid' -MessageContains '派遣設定'
    $noBlock = Join-Path $exec 'no-block.md'; Write-TestUtf8 -Path $noBlock -Text "## 派遣設定`n沒有區塊`n"
    $null = Assert-Throws -Script { Read-AgyDispatchFile -Path $noBlock -RegistryPath $registry } -Code 'RunDispatchFileInvalid' -MessageContains 'json'
    $null = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-Order -RawJson '{ nope') -RegistryPath $registry } -Code 'RunDispatchFileInvalid' -MessageContains '無法解析'
    $caught = Assert-Throws -Script { Read-AgyDispatchFile -Path (Join-Path $exec 'nope.md') -RegistryPath $registry } -Code 'RunDispatchFileInvalid'
    Assert-Equal 2 ([int]$caught.Data['ExitCode'])
}
Test-Case 'O05 未知欄位、缺少欄位、錯誤的 schema 與 slug 格式一併回報' {
    $caught = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-Order -Override @{ extra = 1; schema = 'wrong'; line_slug = 'Bad_Slug' } -Remove @('role_file')) -RegistryPath $registry } -Code 'RunDispatchFileInvalid'
    foreach ($fragment in @('未知欄位：extra', 'schema 必須是', 'line_slug 必須符合', '缺少欄位：role_file')) { Assert-True $caught.Message.Contains($fragment) ('缺少錯誤：' + $fragment) }
}
Test-Case 'O06 report_name 含路徑分隔字元、targets 為空、cycle 缺欄位' {
    $caught = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-Order -Override @{ report_name = '..\x.md'; targets = @(); cycle = @{ id = 'c' } }) -RegistryPath $registry } -Code 'RunDispatchFileInvalid'
    foreach ($fragment in @('report_name 只能是檔名', 'targets 不可為空', 'cycle 缺少欄位')) { Assert-True $caught.Message.Contains($fragment) ('缺少錯誤：' + $fragment) }
}
Test-Case 'O07 task_type 不受理：RunTaskTypeUnsupported、結束碼 2（edit、survey、advise 等）' {
    foreach ($type in @('edit', 'survey', 'implement', 'advise')) {
        $caught = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-Order -TaskType $type) -RegistryPath $registry } -Code 'RunTaskTypeUnsupported'
        Assert-Equal 2 ([int]$caught.Data['ExitCode'])
    }
}
Test-Case 'O08 profile 不是登錄表內 antigravity 執行者：RunDispatchFileInvalid（codex-review、sonnet、不存在的 id）' {
    foreach ($profile in @('codex-review', 'sonnet', 'agy-nothing')) {
        $null = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-Order -Profile $profile) -RegistryPath $registry } -Code 'RunDispatchFileInvalid' -MessageContains 'profile'
    }
}
Test-Case 'O09 執行者不受理該 task_type：RunTaskProfileMismatch' {
    $null = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-Order -TaskType 'factcheck' -Profile 'agy-review') -RegistryPath $registry } -Code 'RunTaskProfileMismatch'
}
Test-Case 'O12 已移除的 evidence 欄位：RunDispatchFileInvalid（未知欄位）' {
    $caught = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-Order -Override @{ advisor_request_source = 'user-explicit'; evidence_file = (Join-Path $exec 'role.md'); question_ids = @('Q1') }) -RegistryPath $registry } -Code 'RunDispatchFileInvalid'
    foreach ($fragment in @('未知欄位：advisor_request_source', '未知欄位：evidence_file', '未知欄位：question_ids')) { Assert-True $caught.Message.Contains($fragment) ('缺少錯誤：' + $fragment) }
}
Test-Case 'O13 登錄表沒有 antigravity 執行者時錯誤訊息說明原因' {
    $emptyRegistry = New-AgyTestRegistry -Directory (Join-Path $base 'registry-empty') -Executor @(@{ id = 'agy-other'; accepts = @('review'); order = 77; model = 'gemini-fake-model'; effort = 'low' })
    $caught = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-Order) -RegistryPath $emptyRegistry } -Code 'RunDispatchFileInvalid'
    Assert-True $caught.Message.Contains('agy-other') '錯誤訊息應列出已知的 antigravity 執行者'
}

Test-Case 'O14 啟動前檢查：全部路徑合格時不丟錯，也不建立任何檔案' {
    $before = @(Get-ChildItem -LiteralPath $base -Recurse -Force).Count
    $order = Read-AgyDispatchFile -Path (New-Order) -RegistryPath $registry
    $afterRead = @(Get-ChildItem -LiteralPath $base -Recurse -Force).Count
    Test-AgyPreStart -Order $order -AiAgentsRoot $aiRoot
    Assert-Equal $afterRead @(Get-ChildItem -LiteralPath $base -Recurse -Force).Count
    Assert-True ($afterRead -ge $before) '讀取派遣檔前的檔案數不應減少'
}
Test-Case 'O15 啟動前檢查：不存在、非絕對、可讀根目錄之外、敏感檔名、不安全字元逐項回報' {
    $outside = Join-Path $base 'elsewhere\x.md'; Write-TestUtf8 -Path $outside -Text 'x'
    Write-TestUtf8 -Path (Join-Path $exec '.env') -Text 'S=1'
    $order = Read-AgyDispatchFile -Path (New-Order -Override @{ required_reads = @((Join-Path $exec 'missing.md'), 'relative\x.md', $outside, (Join-Path $exec '.env')); report_name = 'a&b.md' }) -RegistryPath $registry
    $caught = Assert-Throws -Script { Test-AgyPreStart -Order $order -AiAgentsRoot $aiRoot } -Code 'RunPathsInvalid'
    Assert-Equal 2 ([int]$caught.Data['ExitCode'])
    $reasons = @($caught.Data['Details'] | ForEach-Object { $_.reason })
    foreach ($reason in @('missing', 'not-absolute', 'outside-readable-roots', 'denied-pattern', 'unsafe-char')) { Assert-True ($reasons -contains $reason) ('缺少原因：' + $reason) }
}
Test-Case 'O17 啟動前檢查：execution_root 不存在或非絕對' {
    $order = Read-AgyDispatchFile -Path (New-Order -Override @{ execution_root = (Join-Path $base 'no-such-root') }) -RegistryPath $registry
    $caught = Assert-Throws -Script { Test-AgyPreStart -Order $order -AiAgentsRoot $aiRoot } -Code 'RunPathsInvalid'
    Assert-True (@($caught.Data['Details'] | Where-Object { $_.reason -ceq 'missing' }).Count -ge 1) '應回報 missing'
}
Test-Case 'O18 task 設定表：只受理 review、factcheck、design、generate、test，鍵大小寫需完全相符' {
    Assert-Equal @('review', 'factcheck', 'design', 'generate', 'test') @((Get-AgyTaskTypeSetting).Keys)
    Assert-True ($null -eq (Get-AgyTaskTypeSetting -TaskType 'Review')) '大小寫不同不得受理'
    Assert-True ($null -eq (Get-AgyTaskTypeSetting -TaskType '')) '空字串不得受理'
}

function New-TestOrder {
    param([hashtable]$Override = @{}, [string[]]$Remove = @())
    $values = @{ task_type = 'test'; profile = 'agy-test'; report_name = 'test-report.md'; required_reads = @() }
    foreach ($key in $Override.Keys) { $values[$key] = $Override[$key] }
    return (New-Order -Override $values -Remove $Remove -TaskType 'test' -Profile 'agy-test')
}
$testRegistry = New-AgyTestRegistry -Directory (Join-Path $base 'registry-test') -Executor @(@{ id = 'agy-review'; accepts = @('review'); order = 30; model = 'gemini-fake-model'; effort = 'high' }; @{ id = 'agy-test'; accepts = @('test'); order = 18; model = 'gemini-fake-model'; effort = 'medium'; tags = @('web', 'browse', 'desktop-control')
        mcpServers = [ordered]@{ playwright = [ordered]@{ command = 'npx'; args = @('-y', '@playwright/mcp'); envVars = @('PLAYWRIGHT_MCP_OUTPUT_DIR'); enabledTools = @('browser_navigate') } } })
$contextDirectory = Join-Path $exec '.local\ai-sessions\test-context'
Write-TestUtf8 -Path (Join-Path $contextDirectory 'test-context.md') -Text '# 測試環境'
Test-Case 'O19 test 派遣檔：受理設定為 mcp、工作位置含 execution_root，執行者帶登錄表的 mcp_servers，test_context_file 可省略' {
    $order = Read-AgyDispatchFile -Path (New-TestOrder) -RegistryPath $testRegistry
    Assert-Equal 'agy-test' $order.executor.id
    Assert-True ($order.task_setting.mcp -eq $true) 'test 為 mcp 類型'
    Assert-Equal @('execution_root', 'ai-agents', 'report_line_root') @($order.task_setting.add_dir_roots)
    Assert-Equal @('playwright') @($order.executor.mcp_servers.Keys)
    Assert-Equal @('browser_navigate') @($order.executor.mcp_servers['playwright'].EnabledTools)
    Assert-True ($null -eq $order.test_context_file) '未填 test_context_file 時為 null'
    foreach ($type in @('review', 'factcheck', 'design', 'generate')) { Assert-True (-not (Get-AgyTaskTypeSetting -TaskType $type).mcp) ($type + ' 不是 mcp 類型') }
}
Test-Case 'O20 test_context_file：只有 mcp 類型可填，必須是非空字串' {
    $contextPath = Join-Path $contextDirectory 'test-context.md'
    $order = Read-AgyDispatchFile -Path (New-TestOrder -Override @{ test_context_file = $contextPath }) -RegistryPath $testRegistry
    Assert-Equal $contextPath $order.test_context_file
    $null = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-Order -Override @{ test_context_file = $contextPath }) -RegistryPath $testRegistry } -Code 'RunDispatchFileInvalid' -MessageContains 'test_context_file'
    foreach ($bad in @('', '   ')) {
        $null = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-TestOrder -Override @{ test_context_file = $bad }) -RegistryPath $testRegistry } -Code 'RunDispatchFileInvalid' -MessageContains 'test_context_file'
    }
}
Test-Case 'O22 external_urls：解析後去掉結尾 /；沒有此欄位時為空陣列而不是 $null' {
    $order = Read-AgyDispatchFile -Path (New-TestOrder -Override @{ external_urls = @('https://example.com/', 'https://a.example.net') }) -RegistryPath $testRegistry
    Assert-Equal @('https://example.com', 'https://a.example.net') @($order.external_urls)
    $none = Read-AgyDispatchFile -Path (New-TestOrder) -RegistryPath $testRegistry
    Assert-True ($none.external_urls -is [string[]] -and $none.external_urls.Count -eq 0) '沒有欄位時應為空陣列'
}
Test-Case 'O23 NEGATIVE external_urls：非 test 類型出現、值不合格或不是陣列時以 RunDispatchFileInvalid（結束碼 2）拒絕，Details 列出各問題' {
    $null = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-Order -Override @{ external_urls = @('https://example.com') }) -RegistryPath $testRegistry } -Code 'RunDispatchFileInvalid' -MessageContains 'external_urls'
    foreach ($bad in @('https://example.com', @(), @('http://example.com'), @('https://localhost'), @('https://a.com', 'https://b.com', 'https://c.com', 'https://d.com'), @(5))) {
        $null = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-TestOrder -Override @{ external_urls = $bad }) -RegistryPath $testRegistry } -Code 'RunDispatchFileInvalid' -MessageContains 'external_urls'
    }
    $caught = Assert-Throws -Script { Read-AgyDispatchFile -Path (New-TestOrder -Override @{ external_urls = @('http://a.com', 'https://B.com') }) -RegistryPath $testRegistry } -Code 'RunDispatchFileInvalid'
    Assert-Equal 2 @($caught.Data['Details']).Count
    Assert-Equal 2 ([int]$caught.Data['ExitCode'])
}
Test-Case 'O21 test 啟動前檢查：test_context_file 須為存在的 test-context.md 固定路徑，其他位置或不存在逐項回報；合格時不丟錯' {
    $contextPath = Join-Path $contextDirectory 'test-context.md'
    Test-AgyPreStart -Order (Read-AgyDispatchFile -Path (New-TestOrder -Override @{ test_context_file = $contextPath }) -RegistryPath $testRegistry) -AiAgentsRoot $aiRoot
    $elsewhere = Join-Path $exec 'notes.md'; Write-TestUtf8 -Path $elsewhere -Text 'x'
    $caught = Assert-Throws -Script { Test-AgyPreStart -Order (Read-AgyDispatchFile -Path (New-TestOrder -Override @{ test_context_file = $elsewhere }) -RegistryPath $testRegistry) -AiAgentsRoot $aiRoot } -Code 'RunPathsInvalid'
    Assert-True (@($caught.Data['Details'] | Where-Object { $_.reason -ceq 'not-test-context-path' }).Count -eq 1) '應回報 not-test-context-path'
    $missing = Join-Path $exec '.local\ai-sessions\test-context\sub\test-context.md'
    $caught2 = Assert-Throws -Script { Test-AgyPreStart -Order (Read-AgyDispatchFile -Path (New-TestOrder -Override @{ test_context_file = $missing }) -RegistryPath $testRegistry) -AiAgentsRoot $aiRoot } -Code 'RunPathsInvalid'
    Assert-True (@($caught2.Data['Details'] | Where-Object { $_.reason -ceq 'missing' }).Count -eq 1) '應回報 missing'
    $caught3 = Assert-Throws -Script { Test-AgyPreStart -Order (Read-AgyDispatchFile -Path (New-TestOrder -Override @{ test_context_file = '.local\ai-sessions\test-context\test-context.md' }) -RegistryPath $testRegistry) -AiAgentsRoot $aiRoot } -Code 'RunPathsInvalid'
    Assert-True (@($caught3.Data['Details'] | Where-Object { $_.reason -ceq 'not-absolute' }).Count -eq 1) '應回報 not-absolute'
}
Test-Case 'O22 一次讀取函式：雜湊等於同一份位元組的雜湊，文字與 ReadAllText 一致（無 BOM、單一 BOM、雙 BOM），他人只讀開檔時可讀、持有寫入 handle 時讀取失敗' {
    $utf8 = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
    $body = "# 派遣檔`n`n中文內容 http://localhost:8080 `u{1F600}`r`n"
    foreach ($bomCount in @(0, 1, 2)) {
        $prefix = [byte[]]@()
        for ($index = 0; $index -lt $bomCount; $index++) { $prefix = [byte[]]($prefix + [byte[]](0xEF, 0xBB, 0xBF)) }
        $bytes = [byte[]]($prefix + $utf8.GetBytes($body))
        $path = Join-Path $exec ('single-read-' + $bomCount + '.md')
        [IO.File]::WriteAllBytes($path, $bytes)
        $expectedText = [IO.File]::ReadAllText($path, $utf8)
        if ($expectedText.Length -gt 0 -and $expectedText[0] -eq [char]0xFEFF) { $expectedText = $expectedText.Substring(1) }
        $holder = New-Object System.IO.FileStream -ArgumentList @($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try { $content = Read-RunDispatchFileContent -Path $path }
        finally { $holder.Dispose() }
        $writer = New-Object System.IO.FileStream -ArgumentList @($path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $failure = $null
            try { $null = Read-RunDispatchFileContent -Path $path } catch { $failure = $_.Exception }
            $root = $failure
            while ($null -ne $root -and $null -ne $root.InnerException) { $root = $root.InnerException }
            Assert-True ($root -is [IO.IOException]) ('BOM 數 ' + $bomCount + '：他人持有寫入 handle 時應以 IOException 失敗，實際為 ' + $(if ($null -eq $root) { '成功讀入' } else { $root.GetType().FullName }))
        }
        finally { $writer.Dispose() }
        Assert-Equal ([Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()) $content.sha256 ('BOM 數 ' + $bomCount + '：雜湊應等於位元組的雜湊')
        Assert-Equal (Get-RunSha256File -Path $path) $content.sha256 ('BOM 數 ' + $bomCount + '：雜湊應等於 Get-RunSha256File')
        Assert-Equal $expectedText $content.text ('BOM 數 ' + $bomCount + '：文字應與 ReadAllText 一致')
        Assert-True ($content.text.Length -eq 0 -or $content.text[0] -ne [char]0xFEFF) ('BOM 數 ' + $bomCount + '：文字不得以 U+FEFF 開頭')
    }
}
Test-Case 'O23 order 帶 dispatch_file_sha256 與 dispatch_text：雜湊等於檔案雜湊，文字為派遣檔全文（BOM 已去除）' {
    $path = New-Order
    $order = Read-AgyDispatchFile -Path $path -RegistryPath $registry
    Assert-Equal (Get-RunSha256File -Path $path) $order.dispatch_file_sha256
    Assert-Equal ([IO.File]::ReadAllText($path, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))) $order.dispatch_text
    $bomPath = Join-Path $exec 'order-with-bom.md'
    $original = [IO.File]::ReadAllBytes($path)
    [IO.File]::WriteAllBytes($bomPath, [byte[]]([byte[]](0xEF, 0xBB, 0xBF) + $original))
    $bomOrder = Read-AgyDispatchFile -Path $bomPath -RegistryPath $registry
    Assert-Equal (Get-RunSha256File -Path $bomPath) $bomOrder.dispatch_file_sha256
    Assert-True ($bomOrder.dispatch_file_sha256 -cne $order.dispatch_file_sha256) '含 BOM 的位元組雜湊不同於不含 BOM 者'
    Assert-Equal $order.dispatch_text $bomOrder.dispatch_text
}
Test-Case 'O24 order 的雜湊、文字與解析結果都取自同一次 Read-RunDispatchFileContent 呼叫（子範圍覆寫回傳哨兵值）' {
    $path = New-Order
    $sentinelSha = ('ab' * 32)
    $sentinelText = [IO.File]::ReadAllText($path, (New-Object System.Text.UTF8Encoding -ArgumentList @($false))).Replace('review-p1', 'sentinel-slug')
    Assert-True ($sentinelText.Contains('sentinel-slug')) '哨兵文字應與檔案內容不同'
    $script:readCalls = 0
    $order = & {
        function Read-RunDispatchFileContent {
            param([string]$Path)
            $script:readCalls++
            return [pscustomobject]@{ sha256 = $sentinelSha; text = $sentinelText }
        }
        Read-AgyDispatchFile -Path $path -RegistryPath $registry
    }
    Assert-Equal 1 $script:readCalls 'Read-RunDispatchFileContent 應只被呼叫一次'
    Assert-Equal $sentinelSha $order.dispatch_file_sha256
    Assert-Equal $sentinelText $order.dispatch_text
    Assert-Equal 'sentinel-slug' $order.dispatch_slug
}

exit (Complete-TestRun)
