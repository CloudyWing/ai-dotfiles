#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
$moduleRoot = Join-Path $scriptsRoot 'codex-run'
$commonRoot = Join-Path $scriptsRoot 'run-common'
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $commonRoot '00-common.ps1')
. (Join-Path $moduleRoot '10-order.ps1')
. (Join-Path $moduleRoot '45-profile-sync.ps1')
. (Join-Path $moduleRoot '70-run.ps1')

try {
    $root = New-TestDirectory -Name 'order'
    $exec = Join-Path $root 'exec'
    $aiRoot = Join-Path $root 'ai-agents'
    $reportRoot = Join-Path $root 'report\line-a'
    $outside = Join-Path $root 'outside'
    foreach ($dir in @($exec, $aiRoot, $reportRoot, $outside, (Join-Path $exec 'src'))) { $null = New-Item -ItemType Directory -Path $dir -Force }
    $roleFile = Join-Path $aiRoot 'reviewer.toml'
    $designFile = Join-Path $reportRoot 'design.md'
    $targetFile = Join-Path $exec 'src\a.txt'
    foreach ($file in @($roleFile, $designFile, $targetFile)) { Write-TestUtf8 -Path $file -Text 'x' }

    function New-OrderSetting {
        param([hashtable]$Override = @{}, [string[]]$Remove = @())
        $setting = [ordered]@{
            schema = 'ai-agents.codex-run-order.v1'
            line_slug = 'line-a'
            dispatch_slug = 'review-p1'
            task_type = 'review'
            profile = 'review'
            role_file = $roleFile
            execution_root = $exec
            report_line_root = $reportRoot
            report_name = 'review-report.md'
            targets = @(($exec + '\src\'), $targetFile)
            required_reads = @($designFile)
            cycle = [ordered]@{ id = 'line-a-review'; round = 1; role = 'review' }
        }
        foreach ($key in $Override.Keys) { $setting[$key] = $Override[$key] }
        foreach ($key in $Remove) { $setting.Remove($key) }
        return $setting
    }
    function Write-OrderFile {
        param([hashtable]$Override = @{}, [string[]]$Remove = @(), [string]$Name = 'order.md', [string]$RawJson)
        $json = if ($PSBoundParameters.ContainsKey('RawJson')) { $RawJson } else { ConvertTo-Json -InputObject (New-OrderSetting -Override $Override -Remove $Remove) -Depth 6 }
        $text = "# 派遣檔：review-p1`n`n## 派遣設定`n`n``````json`n$json`n```````n`n## 任務`n`n審查 src。`n"
        $path = Join-Path $reportRoot $Name
        Write-TestUtf8 -Path $path -Text $text
        return $path
    }
    function Get-PreStartDetails {
        param([string]$Path)
        $order = Read-RunDispatchFile -Path $Path
        $caught = Assert-Throws -Code 'RunPathsInvalid' -Script { Test-RunPreStart -Order $order -AiAgentsRoot $aiRoot }
        return @($caught.Data['Details'])
    }

    Test-Case 'ORDER-PARSE 合法派遣檔解析出全部欄位' {
        $order = Read-RunDispatchFile -Path (Write-OrderFile)
        Assert-Equal 'ai-agents.codex-run-order.v1' $order.schema
        Assert-Equal 'line-a' $order.line_slug
        Assert-Equal 'review-p1' $order.dispatch_slug
        Assert-Equal 'review' $order.task_type
        Assert-Equal 'review' $order.profile
        Assert-Equal $roleFile $order.role_file
        Assert-Equal $exec $order.execution_root
        Assert-Equal $reportRoot $order.report_line_root
        Assert-Equal 'review-report.md' $order.report_name
        Assert-Equal @(($exec + '\src\'), $targetFile) @($order.targets)
        Assert-Equal @($designFile) @($order.required_reads)
        Assert-Equal 'line-a-review' $order.cycle.id
        Assert-Equal 1 ([int]$order.cycle.round)
        Assert-Equal 'review' $order.cycle.role
    }
    Test-Case 'ORDER-CYCLE-ABSENT cycle 缺少時為 null' {
        $order = Read-RunDispatchFile -Path (Write-OrderFile -Remove @('cycle'))
        Assert-True ($null -eq $order.cycle)
    }
    Test-Case 'ORDER-READS-EMPTY required_reads 為空合法' {
        $path = Write-OrderFile -Override @{ required_reads = @() }
        $order = Read-RunDispatchFile -Path $path
        Assert-Equal 0 (@($order.required_reads).Count)
        Test-RunPreStart -Order $order -AiAgentsRoot $aiRoot
    }
    Test-Case 'ORDER-PRESTART-OK 合法派遣檔通過啟動前檢查' {
        $order = Read-RunDispatchFile -Path (Write-OrderFile)
        Test-RunPreStart -Order $order -AiAgentsRoot $aiRoot
    }
    Test-Case 'ORDER-PRESTART-THREE-MISSING 同時缺少 3 個路徑時 details 恰 3 筆且皆為 missing' {
        $missingRole = Join-Path $aiRoot 'absent-role.toml'
        $missingRead = Join-Path $reportRoot 'absent-design.md'
        $missingTarget = Join-Path $exec 'src\absent.txt'
        $path = Write-OrderFile -Override @{ role_file = $missingRole; required_reads = @($missingRead); targets = @($missingTarget) }
        $details = Get-PreStartDetails -Path $path
        Assert-Equal 3 ($details.Count)
        Assert-Equal @('missing', 'missing', 'missing') @($details | ForEach-Object { $_.reason })
        Assert-Equal @($missingRole, $missingRead, $missingTarget) @($details | ForEach-Object { $_.path })
    }
    Test-Case 'ORDER-UNKNOWN-KEY 未知鍵 required_read 以 RunDispatchFileInvalid 拒絕且訊息含鍵名' {
        $setting = New-OrderSetting -Remove @('required_reads')
        $setting['required_read'] = @($designFile)
        $path = Write-OrderFile -RawJson (ConvertTo-Json -InputObject $setting -Depth 6)
        $null = Assert-Throws -Code 'RunDispatchFileInvalid' -MessageContains 'required_read' -Script { Read-RunDispatchFile -Path $path }
    }
    Test-Case 'ORDER-TASK-TYPE 未受理的 task_type 以 RunTaskTypeUnsupported 拒絕（含大小寫不同的 Test）' {
        foreach ($type in @('Test', 'Review', 'edit', 'survey')) {
            $path = Write-OrderFile -Override @{ task_type = $type } -Name ('type-' + $type + '.md')
            $null = Assert-Throws -Code 'RunTaskTypeUnsupported' -MessageContains $type -Script { Read-RunDispatchFile -Path $path }
        }
    }
    Test-Case 'ORDER-TASK-SETTING review、factcheck、generate、test 通過解析並帶出各自的設定' {
        $expected = @{
            review = @{ search = $false; generated_images = $false; report_check = 'review-manifest'; executor_label = '審查者'; exclusive_profile = $null; mcp = $false }
            factcheck = @{ search = $true; generated_images = $false; report_check = $null; executor_label = '執行者'; exclusive_profile = $null; mcp = $false }
            generate = @{ search = $false; generated_images = $true; report_check = $null; executor_label = '執行者'; exclusive_profile = $null; mcp = $false }
            test = @{ search = $false; generated_images = $false; report_check = $null; executor_label = '執行者'; exclusive_profile = 'test'; mcp = $true }
        }
        Assert-Equal @('review', 'factcheck', 'generate', 'test') @((Get-RunTaskTypeSetting).Keys)
        foreach ($type in @('review', 'factcheck', 'generate', 'test')) {
            $override = @{ task_type = $type; profile = $(if ($type -ceq 'review') { 'review' } elseif ($type -ceq 'test') { 'test' } else { 'factcheck' }) }
            $order = Read-RunDispatchFile -Path (Write-OrderFile -Override $override -Name ('setting-' + $type + '.md'))
            Assert-Equal $type $order.task_type
            foreach ($key in $expected[$type].Keys) {
                Assert-Equal $expected[$type][$key] $order.task_setting.$key ($type + '.' + $key)
            }
            Test-RunPreStart -Order $order -AiAgentsRoot $aiRoot
        }
    }
    Test-Case 'ORDER-TEST-PROFILE-BINDING test 只接受檔位 test，其他類型不接受檔位 test（結束碼 2）' {
        foreach ($profileName in @('review', 'factcheck')) {
            $caught = Assert-Throws -Code 'RunTaskProfileMismatch' -Script { Read-RunDispatchFile -Path (Write-OrderFile -Override @{ task_type = 'test'; profile = $profileName } -Name 'test-bind-1.md') }
            Assert-Equal 2 ([int]$caught.Data['ExitCode'])
        }
        foreach ($type in @('review', 'factcheck', 'generate')) {
            $caught = Assert-Throws -Code 'RunTaskProfileMismatch' -Script { Read-RunDispatchFile -Path (Write-OrderFile -Override @{ task_type = $type; profile = 'test' } -Name ('test-bind-' + $type + '.md')) }
            Assert-Equal 2 ([int]$caught.Data['ExitCode'])
        }
    }
    $contextDirectory = Join-Path $root 'main\.local\ai-sessions\test-context'
    $contextFile = Join-Path $contextDirectory 'test-context.md'
    Write-TestUtf8 -Path $contextFile -Text "# 測試環境`n"
    Test-Case 'ORDER-TEST-CONTEXT test_context_file 只限 test：test 解析並通過啟動前檢查（檔案可在可讀根目錄之外），其他類型以 RunDispatchFileInvalid 拒絕' {
        $order = Read-RunDispatchFile -Path (Write-OrderFile -Override @{ task_type = 'test'; profile = 'test'; test_context_file = $contextFile } -Name 'ctx-ok.md')
        Assert-Equal $contextFile $order.test_context_file
        Test-RunPreStart -Order $order -AiAgentsRoot $aiRoot
        $noContext = Read-RunDispatchFile -Path (Write-OrderFile -Override @{ task_type = 'test'; profile = 'test' } -Name 'ctx-none.md')
        Assert-True ($null -eq $noContext.test_context_file) '未填時應為 null'
        foreach ($type in @('review', 'factcheck', 'generate')) {
            $profileName = if ($type -ceq 'review') { 'review' } else { 'factcheck' }
            $null = Assert-Throws -Code 'RunDispatchFileInvalid' -MessageContains 'test_context_file' -Script { Read-RunDispatchFile -Path (Write-OrderFile -Override @{ task_type = $type; profile = $profileName; test_context_file = $contextFile } -Name ('ctx-' + $type + '.md')) }
        }
        foreach ($value in @('', 5, (,@($contextFile)))) {
            $null = Assert-Throws -Code 'RunDispatchFileInvalid' -MessageContains 'test_context_file' -Script { Read-RunDispatchFile -Path (Write-OrderFile -Override @{ task_type = 'test'; profile = 'test'; test_context_file = $value } -Name 'ctx-type.md') }
        }
    }
    Test-Case 'ORDER-TEST-EXTERNAL-URLS external_urls 只限 test：解析後去掉結尾 /，沒有欄位時為空陣列；其他類型與不合格的值以 RunDispatchFileInvalid 拒絕' {
        $order = Read-RunDispatchFile -Path (Write-OrderFile -Override @{ task_type = 'test'; profile = 'test'; external_urls = @('https://example.com/') } -Name 'url-ok.md')
        Assert-Equal @('https://example.com') @($order.external_urls)
        $none = Read-RunDispatchFile -Path (Write-OrderFile -Override @{ task_type = 'test'; profile = 'test' } -Name 'url-none.md')
        Assert-True ($none.external_urls -is [string[]] -and $none.external_urls.Count -eq 0) '未填時應為空陣列'
        foreach ($type in @('review', 'factcheck', 'generate')) {
            $profileName = if ($type -ceq 'review') { 'review' } else { 'factcheck' }
            $null = Assert-Throws -Code 'RunDispatchFileInvalid' -MessageContains 'external_urls' -Script { Read-RunDispatchFile -Path (Write-OrderFile -Override @{ task_type = $type; profile = $profileName; external_urls = @('https://example.com') } -Name ('url-' + $type + '.md')) }
        }
        foreach ($value in @('https://example.com', @(), @('http://example.com'), @('https://a.localhost'), @('https://example.com', 'https://example.com/'), @(5))) {
            $null = Assert-Throws -Code 'RunDispatchFileInvalid' -MessageContains 'external_urls' -Script { Read-RunDispatchFile -Path (Write-OrderFile -Override @{ task_type = 'test'; profile = 'test'; external_urls = $value } -Name 'url-bad.md') }
        }
    }
    Test-Case 'ORDER-TEST-CONTEXT-PATH test_context_file 的檔名與位置固定為 .local\ai-sessions\test-context\test-context.md，且必須存在；機密樣式檔名與不存在的檔案被拒' {
        $otherFile = Join-Path $contextDirectory 'notes.md'
        Write-TestUtf8 -Path $otherFile -Text 'x'
        $envFile = Join-Path $contextDirectory '.env'
        Write-TestUtf8 -Path $envFile -Text 'SECRET=1'
        $missing = Join-Path $contextDirectory 'absent\test-context.md'
        $cases = @(
            @{ path = $otherFile; reason = 'not-test-context-path' }
            @{ path = $envFile; reason = 'not-test-context-path' }
            @{ path = $missing; reason = 'missing' }
            @{ path = 'relative\test-context.md'; reason = 'not-absolute' }
        )
        foreach ($case in $cases) {
            $details = Get-PreStartDetails -Path (Write-OrderFile -Override @{ task_type = 'test'; profile = 'test'; test_context_file = $case.path } -Name 'ctx-bad.md')
            Assert-True (@($details | Where-Object { $_.path -ceq $case.path -and $_.reason -ceq $case.reason }).Count -eq 1) ($case.path + ' 應以 ' + $case.reason + ' 拒絕：' + ((ConvertTo-Json -InputObject $details -Compress)))
        }
    }
    Test-Case 'ORDER-SCHEMA-TYPE schema 為陣列時拒絕（同類型別漏洞）' {
        $schemaValues = [System.Collections.Generic.List[object]]::new()
        foreach ($item in @(@('ai-agents.codex-run-order.v1'), @())) { $schemaValues.Add($item); $schemaValues.Add(@(, $item)) }
        foreach ($value in $schemaValues) {
            $null = Assert-Throws -Code 'RunDispatchFileInvalid' -MessageContains 'schema' -Script { Read-RunDispatchFile -Path (Write-OrderFile -Override @{ schema = $value } -Name 'schema-type.md') }
        }
    }
    Test-Case 'ORDER-ADVISE-REMOVED task_type advise 以 RunTaskTypeUnsupported 拒絕（結束碼 2）；已移除的 evidence 欄位以 RunDispatchFileInvalid 拒絕為未知欄位' {
        $caught = Assert-Throws -Code 'RunTaskTypeUnsupported' -MessageContains 'advise' -Script { Read-RunDispatchFile -Path (Write-OrderFile -Override @{ task_type = 'advise'; profile = 'review' } -Name 'advise-removed.md') }
        Assert-Equal 2 ([int]$caught.Data['ExitCode'])
        foreach ($key in @('advisor_request_source', 'evidence_file', 'question_ids')) {
            $null = Assert-Throws -Code 'RunDispatchFileInvalid' -MessageContains ('未知欄位：' + $key) -Script { Read-RunDispatchFile -Path (Write-OrderFile -Override @{ $key = 'x' } -Name ('removed-key-' + $key + '.md')) }
        }
    }
    Test-Case 'ORDER-INVALID-SHAPES 結構錯誤逐項以 RunDispatchFileInvalid 拒絕' {
        $null = Assert-Throws -Code 'RunDispatchFileInvalid' -Script { Read-RunDispatchFile -Path (Join-Path $root 'absent.md') }
        $noHeading = Join-Path $reportRoot 'no-heading.md'
        Write-TestUtf8 -Path $noHeading -Text "# x`n`n## 任務`n"
        $null = Assert-Throws -Code 'RunDispatchFileInvalid' -Script { Read-RunDispatchFile -Path $noHeading }
        $noBlock = Join-Path $reportRoot 'no-block.md'
        Write-TestUtf8 -Path $noBlock -Text "# x`n`n## 派遣設定`n`n沒有區塊`n"
        $null = Assert-Throws -Code 'RunDispatchFileInvalid' -Script { Read-RunDispatchFile -Path $noBlock }
        $null = Assert-Throws -Code 'RunDispatchFileInvalid' -Script { Read-RunDispatchFile -Path (Write-OrderFile -RawJson '{ not json') }
        foreach ($override in @(
                @{ line_slug = 'Bad_Slug' }, @{ dispatch_slug = 'a b' }, @{ profile = 'deep' }, @{ report_name = 'a\b.md' }, @{ report_name = '..' },
                @{ targets = @() }, @{ targets = 'x' }, @{ required_reads = 'x' }, @{ schema = 'v0' }, @{ cycle = 'x' },
                @{ cycle = [ordered]@{ id = 'x'; round = 0; role = 'review' } }, @{ cycle = [ordered]@{ id = 'x'; round = 1; role = 'review'; extra = 1 } })) {
            $path = Write-OrderFile -Override $override
            $null = Assert-Throws -Code 'RunDispatchFileInvalid' -Script { Read-RunDispatchFile -Path $path }
        }
        foreach ($remove in @('targets', 'required_reads', 'report_name', 'role_file')) {
            $path = Write-OrderFile -Remove @($remove)
            $null = Assert-Throws -Code 'RunDispatchFileInvalid' -MessageContains $remove -Script { Read-RunDispatchFile -Path $path }
        }
    }
    Test-Case 'ORDER-DENIED-PATTERN 路徑為 .env 或 secrets.json 時為 denied-pattern' {
        $envFile = Join-Path $exec '.env'
        $secretsFile = Join-Path $exec 'src\secrets.json'
        Write-TestUtf8 -Path $envFile -Text 'A=1'
        Write-TestUtf8 -Path $secretsFile -Text '{}'
        $details = Get-PreStartDetails -Path (Write-OrderFile -Override @{ required_reads = @($envFile); targets = @($secretsFile) })
        Assert-Equal 2 ($details.Count)
        Assert-Equal @('denied-pattern', 'denied-pattern') @($details | ForEach-Object { $_.reason })
    }
    Test-Case 'ORDER-DENIED-PATTERN-NAMES 六種樣式的檔名判定' {
        foreach ($name in @('.env', '.env.local', 'a.pem', 'b.key', 'secrets.json', 'auth-state.json')) { Assert-True (Test-RunDenyPatternName -Name $name) ($name + ' 應被拒') }
        foreach ($name in @('env.txt', 'readme.md', 'keys.md', 'secret.txt', 'auth-state.md', 'my-auth-state.json')) { Assert-True (-not (Test-RunDenyPatternName -Name $name)) ($name + ' 不應被拒') }
    }
    Test-Case 'ORDER-UNSAFE-CHAR execution_root 含 & 時為 unsafe-char' {
        $unsafeRoot = Join-Path $root 'a&b'
        $null = New-Item -ItemType Directory -Path $unsafeRoot -Force
        $details = Get-PreStartDetails -Path (Write-OrderFile -Override @{ execution_root = $unsafeRoot; role_file = $roleFile; targets = @($roleFile); required_reads = @() })
        Assert-True (@($details | Where-Object { $_.reason -eq 'unsafe-char' -and $_.path -eq $unsafeRoot }).Count -eq 1) '缺少 unsafe-char'
        Assert-True (-not (Test-RunPathCmdSafe -Path 'C:\a&b')) '& 應不安全'
        Assert-True (Test-RunPathCmdSafe -Path 'C:\Program Files (x86)\a') '括號與空白應安全'
        foreach ($char in @('|', '<', '>', '^', '%', '"', "'")) { Assert-True (-not (Test-RunPathCmdSafe -Path ('C:\a' + $char + 'b'))) ($char + ' 應不安全') }
    }
    Test-Case 'ORDER-UNSAFE-QUOTE 路徑含單引號時在啟動前檢查階段以 unsafe-char 拒絕（execution_root、report_line_root、~\.ai-agents），不建立輸出目錄' {
        $quoteRoot = Join-Path $root "q'uote"
        $null = New-Item -ItemType Directory -Path (Join-Path $quoteRoot 'src') -Force
        $quoteRole = Join-Path $quoteRoot 'role.toml'
        Write-TestUtf8 -Path $quoteRole -Text 'x'
        $execDetails = Get-PreStartDetails -Path (Write-OrderFile -Override @{ execution_root = $quoteRoot; role_file = $quoteRole; targets = @($quoteRole); required_reads = @() })
        Assert-True (@($execDetails | Where-Object { $_.reason -eq 'unsafe-char' -and $_.path -eq $quoteRoot }).Count -eq 1) 'execution_root 缺少 unsafe-char'
        $quoteReport = Join-Path $root "report'q"
        $null = New-Item -ItemType Directory -Path $quoteReport -Force
        $reportDetails = Get-PreStartDetails -Path (Write-OrderFile -Override @{ report_line_root = $quoteReport; required_reads = @() })
        Assert-True (@($reportDetails | Where-Object { $_.reason -eq 'unsafe-char' -and $_.path -eq $quoteReport }).Count -eq 1) 'report_line_root 缺少 unsafe-char'
        $quoteAi = Join-Path $root "ai'q"
        $null = New-Item -ItemType Directory -Path $quoteAi -Force
        $order = Read-RunDispatchFile -Path (Write-OrderFile -Override @{ required_reads = @() })
        $caught = Assert-Throws -Code 'RunPathsInvalid' -Script { Test-RunPreStart -Order $order -AiAgentsRoot $quoteAi }
        Assert-True (@($caught.Data['Details'] | Where-Object { $_.reason -eq 'unsafe-char' -and $_.path -eq $quoteAi }).Count -eq 1) 'ai-agents 路徑缺少 unsafe-char'
        Assert-Equal 2 ($caught.Data['ExitCode'])
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $reportRoot 'runs'))) '不應建立輸出目錄'
    }
    Test-Case 'ORDER-OUTSIDE-ROOTS 路徑在三個可讀根目錄之外時為 outside-readable-roots' {
        $outsideFile = Join-Path $outside 'x.txt'
        Write-TestUtf8 -Path $outsideFile -Text 'x'
        $details = Get-PreStartDetails -Path (Write-OrderFile -Override @{ required_reads = @($outsideFile) })
        Assert-Equal 1 ($details.Count)
        Assert-Equal 'outside-readable-roots' $details[0].reason
        Assert-Equal $outsideFile $details[0].path
    }
    Test-Case 'ORDER-NOT-ABSOLUTE 相對路徑為 not-absolute' {
        $details = Get-PreStartDetails -Path (Write-OrderFile -Override @{ required_reads = @('docs\design.md') })
        Assert-Equal 1 ($details.Count)
        Assert-Equal 'not-absolute' $details[0].reason
    }
    Test-Case 'ORDER-ROOTS-MISSING execution_root 與 report_line_root 不存在時為 missing' {
        $ghostExec = Join-Path $root 'ghost-exec'
        $path = Write-OrderFile -Override @{ execution_root = $ghostExec; role_file = $roleFile; targets = @($roleFile); required_reads = @() }
        $details = Get-PreStartDetails -Path $path
        Assert-True (@($details | Where-Object { $_.reason -eq 'missing' -and $_.path -eq $ghostExec }).Count -eq 1) 'execution_root 缺少 missing'
    }
    Test-Case 'ORDER-NO-OUTPUT-DIR 啟動前檢查不建立任何輸出目錄' {
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $reportRoot 'runs'))) 'report_line_root 下出現 runs'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $exec 'runs'))) 'execution_root 下出現 runs'
    }
    Test-Case 'ORDER-ROLES 三個審查角色的派遣檔都通過解析與啟動前檢查，角色規則檔以輸出目錄與 manifest 為契約' {
        $agentsDirectory = Join-Path (Split-Path -Parent $scriptsRoot) 'agents\shared'
        foreach ($role in @(@('reviewer', 'review-report.md'), @('frontend-reviewer', 'frontend-reviewer-report.md'), @('contract-auditor', 'contract-auditor-report.md'))) {
            $roleCopy = Join-Path $aiRoot ($role[0] + '.md')
            Copy-Item -LiteralPath (Join-Path $agentsDirectory ($role[0] + '.md')) -Destination $roleCopy -Force
            $order = Read-RunDispatchFile -Path (Write-OrderFile -Override @{ role_file = $roleCopy; report_name = $role[1] } -Name ($role[0] + '.md'))
            Assert-Equal $role[1] $order.report_name
            Test-RunPreStart -Order $order -AiAgentsRoot $aiRoot
            $roleText = [IO.File]::ReadAllText($roleCopy)
            Assert-True ($roleText.Contains('輸出目錄')) ($role[0] + '.md 未宣告寫入範圍為輸出目錄')
            Assert-True ($roleText.Contains('Finding manifest')) ($role[0] + '.md 未宣告 Finding manifest')
            Assert-True ($roleText.Contains('報告檔:')) ($role[0] + '.md 未宣告報告檔落點')
        }
    }
    Test-Case 'ORDER-SINGLE-READ order 的 dispatch_file_sha256 等於檔案雜湊，含 BOM 的派遣檔解析結果與不含 BOM 者相同' {
        $path = Write-OrderFile -Name 'single-read.md'
        $order = Read-RunDispatchFile -Path $path
        Assert-Equal (Get-RunSha256File -Path $path) $order.dispatch_file_sha256
        $bomPath = Join-Path $reportRoot 'single-read-bom.md'
        [IO.File]::WriteAllBytes($bomPath, [byte[]]([byte[]](0xEF, 0xBB, 0xBF) + [IO.File]::ReadAllBytes($path)))
        $bomOrder = Read-RunDispatchFile -Path $bomPath
        Assert-Equal (Get-RunSha256File -Path $bomPath) $bomOrder.dispatch_file_sha256
        Assert-Equal $order.dispatch_slug $bomOrder.dispatch_slug
        Assert-Equal @($order.targets) @($bomOrder.targets)
    }
    Test-Case 'ORDER-SINGLE-READ-SENTINEL order 的雜湊與解析結果都取自同一次 Read-RunDispatchFileContent 呼叫（子範圍覆寫回傳哨兵值）' {
        $path = Write-OrderFile -Name 'single-read-sentinel.md'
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
            Read-RunDispatchFile -Path $path
        }
        Assert-Equal 1 $script:readCalls 'Read-RunDispatchFileContent 應只被呼叫一次'
        Assert-Equal $sentinelSha $order.dispatch_file_sha256
        Assert-Equal 'sentinel-slug' $order.dispatch_slug
    }
    Test-Case 'ORDER-NO-REREAD codex 的 70-run 不再以派遣檔路徑另行讀取或計算雜湊，雜湊取自 order' {
        $runLines = @(Get-Content -LiteralPath (Join-Path $moduleRoot '70-run.ps1') | Where-Object { $_ -notmatch '^\s*#' })
        $hits = @($runLines | Select-String -Pattern '(ReadAllText|ReadAllBytes|Get-RunSha256File|Get-FileHash|Get-Content).*(\$dispatchPath|dispatch_file_path)')
        Assert-Equal 0 $hits.Count ('發現另行讀取：' + (@($hits | ForEach-Object { $_.Line.Trim() }) -join '; '))
        Assert-True (@($runLines | Select-String -SimpleMatch '$order.dispatch_file_sha256').Count -ge 1) '應取自 order.dispatch_file_sha256'
    }
    Test-Case 'ORDER-NO-LEGACY-REFERENCE 新模組不引用現行模組' {
        $hits = @(Get-ChildItem -LiteralPath $moduleRoot, $commonRoot -File | Select-String -Pattern 'scripts/dispatch|dispatch-evidence|common-runtime')
        Assert-Equal 0 ($hits.Count) ('發現引用：' + (@($hits | ForEach-Object { $_.Path + ':' + $_.LineNumber }) -join '; '))
    }
    Test-Case 'COMMON-HELPERS 通用函式行為' {
        Assert-True ((New-RunId) -cmatch '^\d{8}T\d{9}Z-[0-9a-f]{6}$') 'runId 格式'
        Assert-True ((New-RunId) -cne (New-RunId)) 'runId 應不重複'
        Assert-Equal '\u4e2d\u6587' ((ConvertTo-AsciiJson -InputObject '中文' -Compress).Trim('"')) 'ASCII 跳脫'
        Assert-Equal (Get-RunSha256Text -Text 'abc') 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
        $hashFile = Join-Path $root 'h.txt'
        [IO.File]::WriteAllBytes($hashFile, [Text.Encoding]::ASCII.GetBytes('abc'))
        Assert-Equal (Get-RunSha256File -Path $hashFile) (Get-RunSha256Text -Text 'abc')
        Assert-True (Test-RunPathUnder -Path 'C:\a\b\c' -Root 'C:\A\B') 'under'
        Assert-True (Test-RunPathUnder -Path 'C:\a\b' -Root 'C:\a\b\') 'equal'
        Assert-True (-not (Test-RunPathUnder -Path 'C:\a\bc' -Root 'C:\a\b')) 'prefix 不算 under'
        $jsonPath = Join-Path $root 'out\x.json'
        Write-RunJsonAtomic -Path $jsonPath -InputObject ([ordered]@{ a = 1 })
        Write-RunJsonAtomic -Path $jsonPath -InputObject ([ordered]@{ a = 2 })
        Assert-Equal 2 ((Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json).a)
        Assert-Equal 1 (@(Get-ChildItem -LiteralPath (Join-Path $root "out")).Count) '不應殘留暫存檔'
        $error = New-RunError -Code 'X' -Message 'm' -ExitCode 3 -Details @('d')
        Assert-Equal 'X' $error.Data['Code']
        Assert-Equal 3 $error.Data['ExitCode']
    }
}
finally {
    $exitCode = Complete-TestRun
}
exit $exitCode
