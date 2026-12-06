#Requires -Version 7.0
# agy 入口的派遣檔解析與啟動前檢查。派遣檔格式與 codex-run 相同（schema ai-agents.codex-run-order.v1），
# 差異只在 profile（取 antigravity 執行者 id）與受理的 task_type。依賴 codex-run\00-common.ps1 與 lib\executor-registry.ps1。

function Get-AgyTaskTypeSetting {
    [CmdletBinding()]
    param(
        [string]$TaskType
    )

    # 入口受理的 task_type 與各自的差異。不帶參數時回傳全部設定，帶參數且不受理時回傳 $null。
    # executor_label：prompt 中標明實際執行者那一行的標籤，由 agy 照抄到報告「## 總覽」第一行。
    # report_check：成功後對報告做的結構檢查，review-manifest 為 Test-RunReviewReport，$null 為只檢查報告存在且非空。
    # evidence_only：evidence 全文內嵌 prompt、agy 不讀任何檔、輸出目錄為工作目錄；派遣檔須宣告 advisor_request_source、evidence_file、question_ids，結束時檢查報告含每個題號。
    # add_dir_roots：--add-dir 的範圍，ai-agents 為 ~\.ai-agents，report_line_root 為派遣檔的 report_line_root。
    # read_instructions：prompt 要求先以讀檔工具讀完 ~\.ai-agents\instructions.md 全文（全域規則載入時被截斷，見 design 7 B12）。
    # inventory：沙盒外產生 worktree-inventory.md（審查）。
    # mcp：測試取證。入口依登錄表 mcpServers 在輸出目錄下的 workspace 產生 .agents\mcp_config.json（伺服器名 aia-<登錄表名稱>），注入設定檔另含 mcp(...) allow，cwd 為 workspace；派遣檔可選填 test_context_file。
    # images：影像產生。agy 的影像子代理把影像存在 agy 對話目錄（~\.gemini\antigravity-cli\brain\<conversation_id>），入口成功後複製到輸出目錄的 images；沒有取得影像為 failed image-missing。
    # structured：以 --json-schema 取得結構化輸出（design：{files:[{path,content}],summary}），入口把 files 寫入 Demo 目的地、summary 存成報告。
    $settings = [ordered]@{
        review = [pscustomobject]@{ report_check = 'review-manifest'; executor_label = '審查者'; evidence_only = $false; add_dir_roots = @('ai-agents', 'report_line_root'); read_instructions = $true; inventory = $true; structured = $false; images = $false; mcp = $false }
        factcheck = [pscustomobject]@{ report_check = $null; executor_label = '執行者'; evidence_only = $false; add_dir_roots = @('ai-agents', 'report_line_root'); read_instructions = $true; inventory = $false; structured = $false; images = $false; mcp = $false }
        advise = [pscustomobject]@{ report_check = $null; executor_label = '執行者'; evidence_only = $true; add_dir_roots = @(); read_instructions = $false; inventory = $false; structured = $false; images = $false; mcp = $false }
        design = [pscustomobject]@{ report_check = $null; executor_label = '執行者'; evidence_only = $false; add_dir_roots = @('ai-agents', 'report_line_root'); read_instructions = $false; inventory = $false; structured = $true; images = $false; mcp = $false }
        generate = [pscustomobject]@{ report_check = $null; executor_label = '執行者'; evidence_only = $false; add_dir_roots = @(); read_instructions = $false; inventory = $false; structured = $false; images = $true; mcp = $false }
        test = [pscustomobject]@{ report_check = $null; executor_label = '執行者'; evidence_only = $false; add_dir_roots = @('execution_root', 'ai-agents', 'report_line_root'); read_instructions = $false; inventory = $false; structured = $false; images = $false; mcp = $true }
    }
    if (-not $PSBoundParameters.ContainsKey('TaskType')) { return $settings }
    # OrderedDictionary 的鍵查詢不分大小寫，先以區分大小寫的比對確認受理。
    if ([string]::IsNullOrEmpty($TaskType) -or @($settings.Keys) -cnotcontains $TaskType) { return $null }
    return $settings[$TaskType]
}

function Resolve-AgyDemoDestination {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ReportLineRoot,

        [Parameter(Mandatory)]
        [string]$DispatchSlug
    )

    # design 的 Demo 目的地固定為 <report_line_root>\..\..\ui-demo\<dispatch_slug>，不新增派遣檔欄位。
    # report_line_root 須是絕對路徑且結尾符合 \.local\ai-sessions\report\<line_slug>，否則 RunDemoDestinationInvalid 結束碼 2；
    # dispatch_slug 須符合 slug 格式。回傳 { destination; ui_demo_root; lock_path; backups_root }，本函式只計算路徑，不碰檔案系統。
    if ($DispatchSlug -cnotmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$') {
        throw (New-RunError -Code 'RunDemoDestinationInvalid' -Message ('dispatch_slug 不符合 slug 格式，無法決定 Demo 目的地：' + $DispatchSlug) -ExitCode 2)
    }
    if (-not [IO.Path]::IsPathFullyQualified($ReportLineRoot)) {
        throw (New-RunError -Code 'RunDemoDestinationInvalid' -Message ('report_line_root 不是絕對路徑，無法決定 Demo 目的地：' + $ReportLineRoot) -ExitCode 2)
    }
    $full = [IO.Path]::GetFullPath($ReportLineRoot).TrimEnd([char[]]@('\', '/'))
    $match = [regex]::Match($full, '(?i)^(?<sessions>.+[\\/]\.local[\\/]ai-sessions)[\\/]report[\\/][a-z0-9]+(?:-[a-z0-9]+)*$')
    if (-not $match.Success) {
        throw (New-RunError -Code 'RunDemoDestinationInvalid' -Message ('report_line_root 結尾須為 \.local\ai-sessions\report\<line_slug>，無法決定 Demo 目的地：' + $ReportLineRoot) -ExitCode 2)
    }
    $sessionsRoot = $match.Groups['sessions'].Value
    $uiDemoRoot = Join-Path $sessionsRoot 'ui-demo'
    return [pscustomobject]@{
        destination = Join-Path $uiDemoRoot $DispatchSlug
        ui_demo_root = $uiDemoRoot
        lock_path = Join-Path $uiDemoRoot ($DispatchSlug + '.lock')
        backups_root = Join-Path $sessionsRoot 'backups'
    }
}

function Read-AgyDispatchFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$RegistryPath
    )

    if (-not [IO.File]::Exists($Path)) {
        throw (New-RunError -Code 'RunDispatchFileInvalid' -Message ('派遣檔不存在：' + $Path) -ExitCode 2)
    }
    $text = [IO.File]::ReadAllText($Path, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }

    $heading = [regex]::Match($text, '(?m)^##[ \t]+派遣設定[ \t]*\r?$')
    if (-not $heading.Success) {
        throw (New-RunError -Code 'RunDispatchFileInvalid' -Message '派遣檔缺少「## 派遣設定」標題。' -ExitCode 2)
    }
    $section = $text.Substring($heading.Index + $heading.Length)
    $nextHeading = [regex]::Match($section, '(?m)^##[ \t]+')
    if ($nextHeading.Success) { $section = $section.Substring(0, $nextHeading.Index) }
    $block = [regex]::Match($section, '(?ms)^```json[ \t]*\r?\n(?<json>.*?)^```[ \t]*\r?$')
    if (-not $block.Success) {
        throw (New-RunError -Code 'RunDispatchFileInvalid' -Message '「## 派遣設定」之下沒有 json 區塊。' -ExitCode 2)
    }
    try {
        $document = ConvertFrom-Json -InputObject $block.Groups['json'].Value -Depth 20
    }
    catch {
        throw (New-RunError -Code 'RunDispatchFileInvalid' -Message ('派遣設定的 JSON 無法解析：' + $_.Exception.Message) -ExitCode 2)
    }
    if ($document -isnot [pscustomobject]) {
        throw (New-RunError -Code 'RunDispatchFileInvalid' -Message '派遣設定必須是 JSON 物件。' -ExitCode 2)
    }

    $errors = New-Object 'System.Collections.Generic.List[string]'
    $knownKeys = @('schema', 'line_slug', 'dispatch_slug', 'task_type', 'profile', 'role_file', 'execution_root', 'report_line_root', 'report_name', 'targets', 'required_reads', 'cycle', 'advisor_request_source', 'evidence_file', 'question_ids', 'test_context_file')
    $evidenceKeys = @('advisor_request_source', 'evidence_file', 'question_ids')
    $requiredKeys = @($knownKeys | Where-Object { $_ -cne 'cycle' -and $_ -cne 'test_context_file' -and $evidenceKeys -cnotcontains $_ })
    $presentKeys = @($document.PSObject.Properties | ForEach-Object { $_.Name })
    foreach ($key in $presentKeys) {
        if ($knownKeys -cnotcontains $key) { $errors.Add('未知欄位：' + $key) }
    }
    foreach ($key in $requiredKeys) {
        if ($presentKeys -cnotcontains $key) { $errors.Add('缺少欄位：' + $key) }
    }

    function Get-FieldValue([string]$Name) {
        $property = $document.PSObject.Properties[$Name]
        if ($null -eq $property) { return $null }
        return , $property.Value
    }
    $slugPattern = '^[a-z0-9]+(?:-[a-z0-9]+)*$'
    $schemaValue = Get-FieldValue 'schema'
    if ($presentKeys -ccontains 'schema' -and ($schemaValue -isnot [string] -or $schemaValue -cne 'ai-agents.codex-run-order.v1')) {
        $errors.Add('schema 必須是 ai-agents.codex-run-order.v1。')
    }
    foreach ($slugField in @('line_slug', 'dispatch_slug')) {
        $value = Get-FieldValue $slugField
        if ($presentKeys -ccontains $slugField -and ($value -isnot [string] -or $value -cnotmatch $slugPattern)) {
            $errors.Add($slugField + ' 必須符合 ' + $slugPattern)
        }
    }
    $taskType = Get-FieldValue 'task_type'
    if ($presentKeys -ccontains 'task_type' -and ($taskType -isnot [string] -or [string]::IsNullOrWhiteSpace($taskType))) {
        $errors.Add('task_type 必須是非空字串。')
    }
    $profile = Get-FieldValue 'profile'
    if ($presentKeys -ccontains 'profile' -and ($profile -isnot [string] -or [string]::IsNullOrWhiteSpace($profile))) {
        $errors.Add('profile 必須是非空字串（antigravity 執行者 id）。')
    }
    foreach ($stringField in @('role_file', 'execution_root', 'report_line_root', 'report_name')) {
        $value = Get-FieldValue $stringField
        if ($presentKeys -ccontains $stringField -and ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value))) {
            $errors.Add($stringField + ' 必須是非空字串。')
        }
    }
    $reportName = Get-FieldValue 'report_name'
    if ($reportName -is [string] -and -not [string]::IsNullOrWhiteSpace($reportName) -and
        ($reportName -match '[\\/:]' -or $reportName -ceq '.' -or $reportName -ceq '..')) {
        $errors.Add('report_name 只能是檔名，不含路徑分隔字元。')
    }
    foreach ($arrayField in @('targets', 'required_reads')) {
        if ($presentKeys -cnotcontains $arrayField) { continue }
        $value = Get-FieldValue $arrayField
        if ($value -isnot [array]) {
            $errors.Add($arrayField + ' 必須是陣列。')
            continue
        }
        if (@($value | Where-Object { $_ -isnot [string] -or [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) {
            $errors.Add($arrayField + ' 的每個元素必須是非空字串。')
        }
        if ($arrayField -ceq 'targets' -and @($value).Count -eq 0) {
            $errors.Add('targets 不可為空。')
        }
    }
    $cycle = $null
    if ($presentKeys -ccontains 'cycle') {
        $cycleValue = Get-FieldValue 'cycle'
        if ($cycleValue -isnot [pscustomobject]) {
            $errors.Add('cycle 必須是物件。')
        }
        else {
            $cycleKeys = @($cycleValue.PSObject.Properties | ForEach-Object { $_.Name })
            foreach ($key in $cycleKeys) {
                if (@('id', 'round', 'role') -cnotcontains $key) { $errors.Add('cycle 的未知欄位：' + $key) }
            }
            foreach ($key in @('id', 'round', 'role')) {
                if ($cycleKeys -cnotcontains $key) { $errors.Add('cycle 缺少欄位：' + $key) }
            }
            if ($cycleKeys -ccontains 'id' -and ($cycleValue.id -isnot [string] -or [string]::IsNullOrWhiteSpace($cycleValue.id))) { $errors.Add('cycle.id 必須是非空字串。') }
            if ($cycleKeys -ccontains 'role' -and ($cycleValue.role -isnot [string] -or [string]::IsNullOrWhiteSpace($cycleValue.role))) { $errors.Add('cycle.role 必須是非空字串。') }
            if ($cycleKeys -ccontains 'round' -and (($cycleValue.round -isnot [int] -and $cycleValue.round -isnot [long]) -or [long]$cycleValue.round -lt 1)) { $errors.Add('cycle.round 必須是正整數。') }
            $cycle = $cycleValue
        }
    }
    if ($errors.Count -gt 0) {
        throw (New-RunError -Code 'RunDispatchFileInvalid' -Message ('派遣檔無效：' + ($errors -join '；')) -ExitCode 2 -Details @($errors.ToArray()))
    }
    $taskSetting = Get-AgyTaskTypeSetting -TaskType $taskType
    if ($null -eq $taskSetting) {
        throw (New-RunError -Code 'RunTaskTypeUnsupported' -Message ('task_type 只接受 ' + (@((Get-AgyTaskTypeSetting).Keys) -join '、') + '，收到：' + $taskType) -ExitCode 2)
    }
    # profile 必須是登錄表中 platform 為 antigravity 且 accepts 含 task_type 的執行者 id。
    try { $registry = Read-ExecutorRegistry -Path $RegistryPath }
    catch { throw (New-RunError -Code 'RunDispatchFileInvalid' -Message ('派遣檔無效：無法讀取執行者登錄表：' + $_.Exception.Message) -ExitCode 2) }
    $matched = @($registry.Executors | Where-Object { $_.Platform -ceq 'antigravity' -and $_.Id -ceq [string]$profile })
    if ($matched.Count -eq 0) {
        $known = @($registry.Executors | Where-Object { $_.Platform -ceq 'antigravity' } | ForEach-Object { [string]$_.Id })
        throw (New-RunError -Code 'RunDispatchFileInvalid' -Message ('派遣檔無效：profile 必須是登錄表內 antigravity 執行者的 id（' + $(if ($known.Count -gt 0) { $known -join '、' } else { '登錄表沒有 antigravity 執行者' }) + '），收到：' + $profile) -ExitCode 2)
    }
    if (@($matched[0].Accepts) -cnotcontains [string]$taskType) {
        throw (New-RunError -Code 'RunTaskProfileMismatch' -Message ('執行者 ' + $profile + ' 不受理 task_type ' + $taskType + '。') -ExitCode 2)
    }
    $executor = [pscustomobject]@{ id = [string]$matched[0].Id; display = [string]$matched[0].Display; model = [string]$matched[0].Model; effort = [string]$matched[0].Effort; mcp_servers = $matched[0].McpServers }

    if ($taskSetting.evidence_only) {
        # 授權：顧問每次都要使用者當輪授權，缺少或不是 user-explicit 時停止，不啟動 agy。
        $source = Get-FieldValue 'advisor_request_source'
        if ($presentKeys -cnotcontains 'advisor_request_source' -or $source -isnot [string] -or $source -cne 'user-explicit') {
            throw (New-RunError -Code 'RunAdvisorAuthorizationRequired' -Message ('task_type ' + $taskType + ' 須由使用者當輪授權：advisor_request_source 必須是 user-explicit。') -ExitCode 2)
        }
        $evidenceErrors = New-Object 'System.Collections.Generic.List[string]'
        foreach ($key in @('evidence_file', 'question_ids')) {
            if ($presentKeys -cnotcontains $key) { $evidenceErrors.Add('缺少欄位：' + $key) }
        }
        $evidenceFile = Get-FieldValue 'evidence_file'
        if ($presentKeys -ccontains 'evidence_file' -and ($evidenceFile -isnot [string] -or [string]::IsNullOrWhiteSpace($evidenceFile))) { $evidenceErrors.Add('evidence_file 必須是非空字串。') }
        $questionValue = Get-FieldValue 'question_ids'
        if ($presentKeys -ccontains 'question_ids') {
            if ($questionValue -isnot [array] -or @($questionValue).Count -eq 0 -or @($questionValue | Where-Object { $_ -isnot [string] -or [string]::IsNullOrWhiteSpace($_) -or $_ -match '\s' }).Count -gt 0) {
                $evidenceErrors.Add('question_ids 必須是非空陣列，每個元素是不含空白的非空字串。')
            }
        }
        if (@($document.required_reads).Count -gt 0) { $evidenceErrors.Add('task_type ' + $taskType + ' 不開放讀檔，required_reads 必須是空陣列。') }
        if ($evidenceErrors.Count -gt 0) {
            throw (New-RunError -Code 'RunDispatchFileInvalid' -Message ('派遣檔無效：' + ($evidenceErrors -join '；')) -ExitCode 2 -Details @($evidenceErrors.ToArray()))
        }
    }
    else {
        $strayKeys = @($evidenceKeys | Where-Object { $presentKeys -ccontains $_ })
        if ($strayKeys.Count -gt 0) {
            throw (New-RunError -Code 'RunDispatchFileInvalid' -Message ('派遣檔無效：task_type ' + $taskType + ' 不得出現欄位 ' + ($strayKeys -join '、') + '。') -ExitCode 2 -Details @($strayKeys | ForEach-Object { '不適用欄位：' + $_ }))
        }
    }

    $testContextFile = $null
    if ($presentKeys -ccontains 'test_context_file') {
        $contextValue = Get-FieldValue 'test_context_file'
        if (-not $taskSetting.mcp) {
            throw (New-RunError -Code 'RunDispatchFileInvalid' -Message ('派遣檔無效：task_type ' + $taskType + ' 不得出現欄位 test_context_file。') -ExitCode 2 -Details @('不適用欄位：test_context_file'))
        }
        if ($contextValue -isnot [string] -or [string]::IsNullOrWhiteSpace($contextValue)) {
            throw (New-RunError -Code 'RunDispatchFileInvalid' -Message '派遣檔無效：test_context_file 必須是非空字串。' -ExitCode 2 -Details @('test_context_file 必須是非空字串。'))
        }
        $testContextFile = [string]$contextValue
    }

    return [pscustomobject]@{
        schema = [string]$schemaValue
        line_slug = [string](Get-FieldValue 'line_slug')
        dispatch_slug = [string](Get-FieldValue 'dispatch_slug')
        task_type = [string]$taskType
        profile = [string]$profile
        role_file = [string](Get-FieldValue 'role_file')
        execution_root = [string](Get-FieldValue 'execution_root')
        report_line_root = [string](Get-FieldValue 'report_line_root')
        report_name = [string]$reportName
        targets = [string[]]@($document.targets)
        required_reads = [string[]]@($document.required_reads)
        cycle = $cycle
        advisor_request_source = if ($taskSetting.evidence_only) { [string](Get-FieldValue 'advisor_request_source') } else { $null }
        evidence_file = if ($taskSetting.evidence_only) { [string](Get-FieldValue 'evidence_file') } else { $null }
        question_ids = if ($taskSetting.evidence_only) { [string[]]@($document.question_ids) } else { [string[]]@() }
        test_context_file = $testContextFile
        dispatch_file_path = $Path
        task_setting = $taskSetting
        executor = $executor
    }
}

function Test-AgyPreStart {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Order,

        [string]$AiAgentsRoot = (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.ai-agents')
    )

    # 逐一檢查後一次丟出 RunPathsInvalid。路徑規則與 Test-RunPreStart 相同。本函式只讀取檔案系統，不建立任何目錄或檔案。
    $problems = New-Object 'System.Collections.Generic.List[object]'
    function Add-Problem([string]$Path, [string]$Reason) {
        if (@($problems | Where-Object { $_.path -ceq $Path -and $_.reason -ceq $Reason }).Count -gt 0) { return }
        $problems.Add([pscustomobject]@{ path = $Path; reason = $Reason })
    }
    function Test-Absolute([string]$Path) {
        return [IO.Path]::IsPathFullyQualified($Path)
    }

    $executionRoot = [string]$Order.execution_root
    $reportLineRoot = [string]$Order.report_line_root
    foreach ($rootEntry in @(@($executionRoot, 'execution_root'), @($reportLineRoot, 'report_line_root'))) {
        $rootPath = [string]$rootEntry[0]
        if (-not (Test-Absolute $rootPath)) { Add-Problem $rootPath 'not-absolute'; continue }
        if (-not [IO.Directory]::Exists($rootPath)) { Add-Problem $rootPath 'missing' }
        if (-not (Test-RunPathCmdSafe -Path $rootPath)) { Add-Problem $rootPath 'unsafe-char' }
    }
    if (-not (Test-RunPathCmdSafe -Path ([string]$Order.report_name))) {
        Add-Problem ([string]$Order.report_name) 'unsafe-char'
    }
    if ((Test-Absolute $AiAgentsRoot) -and -not (Test-RunPathCmdSafe -Path $AiAgentsRoot)) { Add-Problem $AiAgentsRoot 'unsafe-char' }
    if ($Order.task_setting.structured -and (Test-Absolute $reportLineRoot)) {
        try {
            $demo = Resolve-AgyDemoDestination -ReportLineRoot $reportLineRoot -DispatchSlug ([string]$Order.dispatch_slug)
            if (-not (Test-RunPathCmdSafe -Path $demo.destination)) { Add-Problem $demo.destination 'unsafe-char' }
        }
        catch {
            if (-not ($_.Exception.Data.Contains('Code') -and [string]$_.Exception.Data['Code'] -ceq 'RunDemoDestinationInvalid')) { throw }
            Add-Problem $reportLineRoot 'demo-destination-invalid'
        }
    }

    $readableRoots = @()
    foreach ($root in @($executionRoot, $AiAgentsRoot, $reportLineRoot)) {
        if (Test-Absolute $root) { $readableRoots += $root }
    }
    $checkedPaths = New-Object 'System.Collections.Generic.List[string]'
    $checkedPaths.Add([string]$Order.role_file)
    foreach ($read in @($Order.required_reads)) { $checkedPaths.Add([string]$read) }
    foreach ($target in @($Order.targets)) { $checkedPaths.Add([string]$target) }
    $checkedPaths.Add([string]$Order.dispatch_file_path)
    if ($Order.task_setting.evidence_only) {
        # evidence 檔只檢查存在且非空，不驗證內容格式。
        $evidencePath = [string]$Order.evidence_file
        $checkedPaths.Add($evidencePath)
        if ((Test-Absolute $evidencePath) -and [IO.File]::Exists($evidencePath) -and (New-Object System.IO.FileInfo -ArgumentList @($evidencePath)).Length -eq 0) { Add-Problem $evidencePath 'empty' }
    }
    # 測試環境資料檔位於專案層固定位置（通常在主 checkout，線工作樹與 ~\.ai-agents 之外），不受可讀根目錄限制，改檢查固定的路徑形態。
    # agy 沒有檔案單位的授權，入口把它所在的目錄（只放測試環境資料）加入 --add-dir，見 Invoke-AgyAttempt。
    if (-not [string]::IsNullOrWhiteSpace([string]$Order.test_context_file)) {
        $testContextPath = [string]$Order.test_context_file
        if (-not (Test-Absolute $testContextPath)) { Add-Problem $testContextPath 'not-absolute' }
        else {
            if (-not [IO.File]::Exists($testContextPath)) { Add-Problem $testContextPath 'missing' }
            if ($testContextPath -cnotmatch '[\\/]\.local[\\/]ai-sessions[\\/]test-context[\\/]test-context\.md$') { Add-Problem $testContextPath 'not-test-context-path' }
            if (-not (Test-RunPathCmdSafe -Path $testContextPath)) { Add-Problem $testContextPath 'unsafe-char' }
        }
    }
    foreach ($path in $checkedPaths) {
        if (-not (Test-Absolute $path)) { Add-Problem $path 'not-absolute'; continue }
        $exists = [IO.File]::Exists($path) -or [IO.Directory]::Exists($path)
        if (-not $exists) { Add-Problem $path 'missing' }
        $leaf = [IO.Path]::GetFileName($path.TrimEnd([char[]]@('\', '/')))
        if (Test-RunDenyPatternName -Name $leaf) { Add-Problem $path 'denied-pattern' }
        $inside = $false
        foreach ($root in $readableRoots) {
            if (Test-RunPathUnder -Path $path -Root $root) { $inside = $true; break }
        }
        if (-not $inside) { Add-Problem $path 'outside-readable-roots' }
    }

    if ($problems.Count -gt 0) {
        $lines = @($problems | ForEach-Object { $_.path + ' (' + $_.reason + ')' })
        throw (New-RunError -Code 'RunPathsInvalid' -Message ('啟動前檢查有 ' + $problems.Count + ' 個問題：' + ($lines -join '；')) -ExitCode 2 -Details @($problems.ToArray()))
    }
}
