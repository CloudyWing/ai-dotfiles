#Requires -Version 7.0
# 派遣檔解析與啟動前檢查。依賴 run-common\00-common.ps1 與 57-test-target-rule.ps1。

# 57 在本檔載入：本檔另由 Write-ClaudeRunRecord.ps1 逐檔列名載入，該腳本的清單不含 57。
. (Join-Path $PSScriptRoot '..\run-common\57-test-target-rule.ps1')

function Get-RunTaskTypeSetting {
    [CmdletBinding()]
    param(
        [string]$TaskType
    )

    # 新入口受理的 task_type 與各自的差異。不帶參數時回傳全部設定，帶參數且不受理時回傳 $null。
    # search：在 exec 前加 --search（Codex 的官方查證工具，不開 shell 網路）。
    # generated_images：把選定帳號 CODEX_HOME 下的 generated_images 列為可讀，影像先產在該處再由 Codex 複製到輸出目錄。
    # report_check：成功後對報告做的結構檢查，review-manifest 為 Test-RunReviewReport，$null 為只檢查報告存在且非空。
    # executor_label：prompt 中標明實際執行者那一行的標籤，由執行端照抄到報告。
    # exclusive_profile：該類型只接受的檔位；$null 表示不限，但不得使用其他類型的專屬檔位。
    # mcp：測試取證。檔位設定檔掛上 MCP 伺服器（Playwright、FlaUI），入口對 Codex 行程設定 PLAYWRIGHT_MCP_OUTPUT_DIR 為輸出目錄，
    #   派遣檔可選填 test_context_file（測試環境資料檔，列為檔案單位唯讀）與 external_urls（本機以外的受測網站），來源雜湊排除 <execution_root>\.playwright-mcp
    #   （MCP 工具不受命令沙盒約束，明確檔名的截圖仍會寫到工作目錄根下）。命令沙盒維持唯讀。
    $settings = [ordered]@{
        review = [pscustomobject]@{ search = $false; generated_images = $false; report_check = 'review-manifest'; executor_label = '審查者'; exclusive_profile = $null; mcp = $false }
        factcheck = [pscustomobject]@{ search = $true; generated_images = $false; report_check = $null; executor_label = '執行者'; exclusive_profile = $null; mcp = $false }
        generate = [pscustomobject]@{ search = $false; generated_images = $true; report_check = $null; executor_label = '執行者'; exclusive_profile = $null; mcp = $false }
        test = [pscustomobject]@{ search = $false; generated_images = $false; report_check = $null; executor_label = '執行者'; exclusive_profile = 'test'; mcp = $true }
    }
    if (-not $PSBoundParameters.ContainsKey('TaskType')) { return $settings }
    # OrderedDictionary 的鍵查詢不分大小寫，先以區分大小寫的比對確認受理。
    if ([string]::IsNullOrEmpty($TaskType) -or @($settings.Keys) -cnotcontains $TaskType) { return $null }
    return $settings[$TaskType]
}

function Read-RunDispatchFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not [IO.File]::Exists($Path)) {
        throw (New-RunError -Code 'RunDispatchFileInvalid' -Message ('派遣檔不存在：' + $Path) -ExitCode 2)
    }
    # 派遣檔只讀這一次：雜湊與派遣設定都取自同一份位元組。
    $content = Read-RunDispatchFileContent -Path $Path
    $text = [string]$content.text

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
    $knownKeys = @('schema', 'line_slug', 'dispatch_slug', 'task_type', 'profile', 'role_file', 'execution_root', 'report_line_root', 'report_name', 'targets', 'required_reads', 'cycle', 'test_context_file', 'external_urls')
    $requiredKeys = @($knownKeys | Where-Object { $_ -cne 'cycle' -and $_ -cne 'test_context_file' -and $_ -cne 'external_urls' })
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
    # 型別先檢查：-cne 對陣列是篩選而不是比較，陣列值會被當成不成立而放行。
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
    if ($presentKeys -ccontains 'profile') {
        # 檔位名稱只由登錄表決定（依賴 45-profile-sync.ps1，由入口一併載入）。
        $profileNames = @()
        try { $profileNames = @(Get-CodexProfileName -RegistryPath (Get-CodexProfileRegistryPath)) }
        catch { $errors.Add('無法由登錄表取得檔位清單：' + $_.Exception.Message) }
        if ($profileNames.Count -gt 0 -and $profileNames -cnotcontains $profile) {
            $errors.Add('profile 必須是登錄表內的檔位之一（' + ($profileNames -join '、') + '）。')
        }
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
    $taskSetting = Get-RunTaskTypeSetting -TaskType $taskType
    if ($null -eq $taskSetting) {
        throw (New-RunError -Code 'RunTaskTypeUnsupported' -Message ('task_type 只接受 ' + (@((Get-RunTaskTypeSetting).Keys) -join '、') + '，收到：' + $taskType) -ExitCode 2)
    }
    # 類型與檔位綁定：專屬檔位只接受對應類型，其他類型不得使用任何類型的專屬檔位。
    $exclusiveProfiles = @((Get-RunTaskTypeSetting).Values | Where-Object { $null -ne $_.exclusive_profile } | ForEach-Object { [string]$_.exclusive_profile })
    if ($null -ne $taskSetting.exclusive_profile -and [string]$profile -cne [string]$taskSetting.exclusive_profile) {
        throw (New-RunError -Code 'RunTaskProfileMismatch' -Message ('task_type ' + $taskType + ' 只接受檔位 ' + $taskSetting.exclusive_profile + '，收到：' + $profile) -ExitCode 2)
    }
    if ($null -eq $taskSetting.exclusive_profile -and $exclusiveProfiles -ccontains [string]$profile) {
        throw (New-RunError -Code 'RunTaskProfileMismatch' -Message ('檔位 ' + $profile + ' 只接受專屬的 task_type，收到：' + $taskType) -ExitCode 2)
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

    # 沒有此欄位時維持空陣列；值的格式由 run-common\57-test-target-rule.ps1 判定。
    [string[]]$externalUrls = @()
    if ($presentKeys -ccontains 'external_urls') {
        $urlValue = Get-FieldValue 'external_urls'
        if (-not $taskSetting.mcp) {
            throw (New-RunError -Code 'RunDispatchFileInvalid' -Message ('派遣檔無效：task_type ' + $taskType + ' 不得出現欄位 external_urls。') -ExitCode 2 -Details @('不適用欄位：external_urls'))
        }
        $urlProblems = @(Test-RunTestExternalUrl -Value $urlValue)
        if ($urlProblems.Count -gt 0) {
            throw (New-RunError -Code 'RunDispatchFileInvalid' -Message ('派遣檔無效：' + ($urlProblems -join '；')) -ExitCode 2 -Details $urlProblems)
        }
        $externalUrls = @($urlValue | ForEach-Object { $_.TrimEnd('/') })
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
        test_context_file = $testContextFile
        external_urls = $externalUrls
        dispatch_file_path = $Path
        dispatch_file_sha256 = [string]$content.sha256
        task_setting = $taskSetting
    }
}

function Test-RunPreStart {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Order,

        [string]$AiAgentsRoot = (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.ai-agents')
    )

    # 逐一檢查後一次丟出 RunPathsInvalid。本函式只讀取檔案系統，不建立任何目錄或檔案。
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
    # 權限設定的參數也含 ~\.ai-agents 的路徑，含不安全字元時在此拒絕，不留到建立輸出目錄之後。
    if ((Test-Absolute $AiAgentsRoot) -and -not (Test-RunPathCmdSafe -Path $AiAgentsRoot)) { Add-Problem $AiAgentsRoot 'unsafe-char' }

    $readableRoots = @()
    foreach ($root in @($executionRoot, $AiAgentsRoot, $reportLineRoot)) {
        if (Test-Absolute $root) { $readableRoots += $root }
    }
    $checkedPaths = New-Object 'System.Collections.Generic.List[string]'
    $checkedPaths.Add([string]$Order.role_file)
    foreach ($read in @($Order.required_reads)) { $checkedPaths.Add([string]$read) }
    foreach ($target in @($Order.targets)) { $checkedPaths.Add([string]$target) }
    $checkedPaths.Add([string]$Order.dispatch_file_path)
    # 測試環境資料檔位於專案層固定位置（通常在主 checkout，線工作樹與 ~\.ai-agents 之外），不受可讀根目錄限制，改檢查固定的路徑形態。
    # 權限設定以檔案單位開放唯讀（見 Get-RunPermissionPlan 的 ReadFile）。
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
