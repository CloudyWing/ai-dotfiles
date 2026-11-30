#Requires -Version 7.0
# 權限設定參數、exec 引數組成、MXC 偵測與 codex 執行檔解析。依賴 00-common.ps1、20-process.ps1。

$script:RunPermissionProfileName = 'dispatch_review'
$script:RunGlobScanMaxDepth = 6

function Get-RunCodexPath {
    [CmdletBinding()]
    param(
        [string]$ConfiguredPath
    )

    if (-not [string]::IsNullOrWhiteSpace($ConfiguredPath)) {
        if (-not [IO.Path]::IsPathFullyQualified($ConfiguredPath) -or -not [IO.File]::Exists($ConfiguredPath)) {
            throw (New-RunError -Code 'RunCodexNotFound' -Message ('codex 執行檔不存在：' + $ConfiguredPath) -ExitCode 3)
        }
        return $ConfiguredPath
    }
    $name = if ([OperatingSystem]::IsWindows()) { 'codex.cmd' } else { 'codex' }
    $command = Get-Command -Name $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $command) {
        throw (New-RunError -Code 'RunCodexNotFound' -Message ('PATH 上找不到 ' + $name + '。') -ExitCode 3)
    }
    return [string]$command.Source
}

function Test-RunMxc {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$CodexPath,

        [Parameter(Mandatory)]
        [string]$CodexHome,

        [ValidateRange(1, 600)]
        [int]$TimeoutSeconds = 120
    )

    # 以 codex sandbox 執行一個無害命令偵測 MXC，不呼叫服務端。stdout 含 MXC_OK 且結束碼 0 才算可用。
    $arguments = @('-c', 'windows.sandbox="mxc"', 'sandbox', '--include-managed-config', '--permission-profile', ':workspace', '--', 'cmd.exe', '/d', '/c', 'echo', 'MXC_OK')
    $startInfo = New-RunProcessStartInfo -FileName $CodexPath -Argument $arguments -WorkingDirectory ([IO.Path]::GetTempPath())
    $null = Remove-RunSecretEnvironmentVariable -StartInfo $startInfo
    $startInfo.EnvironmentVariables['CODEX_HOME'] = $CodexHome
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        try {
            $null = Invoke-RunWithoutStdHandleInheritance -ScriptBlock { $process.Start() }
        }
        catch {
            return $false
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.Close()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            try { $process.Kill($true) } catch { $null = $_ }
            return $false
        }
        $process.WaitForExit()
        # 孫行程若握著輸出管線，Result 會無限期阻塞；最多再等 5 秒，取不到輸出視為探針失敗。
        if (-not $stdoutTask.Wait(5000)) { return $false }
        return ($process.ExitCode -eq 0) -and $stdoutTask.Result.Contains('MXC_OK')
    }
    finally {
        $process.Dispose()
    }
}

function Assert-RunPermissionArgument {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]]$Argument
    )

    # 同時傳入 --sandbox 會改用舊式沙盒設定，使權限設定失效。
    foreach ($item in $Argument) {
        if ($item -ceq '--sandbox' -or $item -ceq '-s' -or $item.StartsWith('--sandbox=', [StringComparison]::Ordinal)) {
            throw (New-RunError -Code 'RunPermissionArgumentInvalid' -Message '參數含 --sandbox，會改用舊式沙盒設定。' -ExitCode 3)
        }
    }
}

function Get-RunProjectDocFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$StartDirectory
    )

    # Codex 建立 session 時從工作目錄往上找專案說明檔（AGENTS.override.md、AGENTS.md），到含 .git 的專案根目錄為止；
    # 找不到 .git 時只看工作目錄本身。讀取這些檔案受權限設定限制，因此只開放實際存在的那幾個檔案為 read。
    # 工作目錄本身（輸出目錄）已是可讀可寫，不列入。
    $separators = [char[]]@('\', '/')
    $start = [IO.Path]::GetFullPath($StartDirectory).TrimEnd($separators)
    $chain = New-Object 'System.Collections.Generic.List[string]'
    $current = $start
    $found = $false
    while ($true) {
        $chain.Add($current)
        if (Test-Path -LiteralPath (Join-Path $current '.git')) { $found = $true; break }
        $parent = [IO.Path]::GetDirectoryName($current)
        if ([string]::IsNullOrEmpty($parent) -or $parent.Length -le 2) { break }
        $current = $parent.TrimEnd($separators)
    }
    $files = New-Object 'System.Collections.Generic.List[string]'
    if ($found) {
        foreach ($directory in @($chain | Select-Object -Skip 1)) {
            foreach ($name in @('AGENTS.override.md', 'AGENTS.md')) {
                $candidate = Join-Path $directory $name
                if ([IO.File]::Exists($candidate)) { $files.Add($candidate) }
            }
        }
    }
    return [string[]]@($files.ToArray())
}

function Get-RunGitSandboxSetting {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ExecutionRoot
    )

    # 沙盒內的 git 在下列三種執行目錄會失敗，入口在沙盒外解出所需的唯讀範圍與環境變數，由呼叫端併入權限計畫與子行程環境。
    #   linked worktree 根目錄：.git 是指標檔，git-dir 與 common-dir 位於執行目錄之外，開放兩者為唯讀即可。
    #   submodule：除了開放 .git\modules\<name>，沙盒還拒絕 git 依 core.worktree 做的 chdir，需以 GIT_DIR 與 GIT_WORK_TREE 明確指定，git 才不必 chdir。
    #   repository 的子目錄：沙盒內找不到 repository，開放工作樹根目錄的 .git 後又因目錄擁有者不符被判為 dubious ownership，
    #     以環境變數只對工作樹根目錄設定 safe.directory；只設 GIT_DIR 不可行，git 會把子目錄當成工作樹根，pathspec 與 HEAD:./path 都不對。
    #   linked worktree 的子目錄：工作樹根目錄的 .git 指標檔在執行目錄之外，git 的目錄探索讀不到它，同 submodule 以 GIT_DIR 與 GIT_WORK_TREE 明確指定（不需 safe.directory）。
    # 錨點是 git 回報的工作樹根目錄（show-toplevel），驗證都以錨點為準：
    #   .git 是目錄：git-dir 必須就是 <錨點>\.git。
    #   .git 是指標檔且 git-dir 等於 common-dir（submodule）：其 config 的 core.worktree 必須指回錨點。
    #   .git 是指標檔且兩者不同（linked worktree）：git-dir 必須是 <common-dir>\worktrees\<name>，其 gitdir 回指檔必須指回 <錨點>\.git。
    # 回指驗證的目的：.git 指標檔可指向任意目錄，只憑 git 解得出路徑會讓不相關 repository 的物件庫進入可讀範圍。
    # 任何解析或驗證失敗（不是 git 工作目錄、git 不存在、結束碼非 0、執行目錄不在工作樹內、回指不符、探測出錯）都回傳空設定，不拋例外。
    # 要加入的路徑是磁碟根目錄或含引號、控制字元時：只有唯讀範圍時剔除該路徑；同時有環境變數時整份設定改為空，避免只套用一半。
    $separators = [char[]]@('\', '/')
    $unsafePattern = "['`"\x00-\x1f]"
    $normalize = { param([string]$Value) [IO.Path]::GetFullPath($Value).TrimEnd($separators) }
    $sameFullPath = { param([string]$Left, [string]$Right) [string]::Equals((& $normalize $Left), (& $normalize $Right), [StringComparison]::OrdinalIgnoreCase) }
    $emptySetting = { [pscustomobject]@{ ReadRoots = [string[]]@(); Environment = @{} } }
    try {
        $output = @(& git -C $ExecutionRoot rev-parse --path-format=absolute --show-toplevel --git-dir --git-common-dir 2>$null)
        if ($LASTEXITCODE -ne 0) { return (& $emptySetting) }
        $paths = @($output | ForEach-Object { ([string]$_).Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($paths.Count -ne 3) { return (& $emptySetting) }
        foreach ($path in $paths) { if (-not [IO.Path]::IsPathFullyQualified($path)) { return (& $emptySetting) } }
        $anchor = & $normalize $paths[0]
        $gitDir = & $normalize $paths[1]
        $commonDir = & $normalize $paths[2]
        $execution = & $normalize $ExecutionRoot
        if (-not (Test-RunPathUnder -Path $execution -Root $anchor)) { return (& $emptySetting) }
        $dotGit = Join-Path $anchor '.git'
        $isSubmodule = $false
        $isLinkedWorktree = $false
        $candidates = @()
        if (Test-Path -LiteralPath $dotGit -PathType Container) {
            if (-not (& $sameFullPath $gitDir $dotGit) -or -not (& $sameFullPath $commonDir $dotGit)) { return (& $emptySetting) }
            $candidates = @($dotGit)
        }
        elseif (Test-Path -LiteralPath $dotGit -PathType Leaf) {
            if (& $sameFullPath $gitDir $commonDir) {
                # submodule：git-dir 即 common-dir，其 config 的 core.worktree（相對路徑以 git-dir 為基準）必須指回錨點。
                $configPath = Join-Path $gitDir 'config'
                if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) { return (& $emptySetting) }
                $workTree = @(& git config --file $configPath --get core.worktree 2>$null)
                if ($LASTEXITCODE -ne 0 -or $workTree.Count -eq 0) { return (& $emptySetting) }
                $workTreeText = ([string]$workTree[-1]).Trim()
                if ([string]::IsNullOrWhiteSpace($workTreeText)) { return (& $emptySetting) }
                if (-not [IO.Path]::IsPathFullyQualified($workTreeText)) { $workTreeText = [IO.Path]::Combine($gitDir, $workTreeText) }
                if (-not (& $sameFullPath $workTreeText $anchor)) { return (& $emptySetting) }
                $isSubmodule = $true
            }
            else {
                # linked worktree：git-dir 必須是 <common-dir>\worktrees\<name>，且其 gitdir 回指檔必須指回 <錨點>\.git。
                $worktreesDir = Split-Path -Path $gitDir -Parent
                if ([string]::IsNullOrEmpty($worktreesDir) -or -not [string]::Equals((Split-Path -Path $worktreesDir -Leaf), 'worktrees', [StringComparison]::OrdinalIgnoreCase)) { return (& $emptySetting) }
                $worktreesParent = Split-Path -Path $worktreesDir -Parent
                if ([string]::IsNullOrEmpty($worktreesParent) -or -not (& $sameFullPath $worktreesParent $commonDir)) { return (& $emptySetting) }
                $backRefPath = Join-Path $gitDir 'gitdir'
                if (-not (Test-Path -LiteralPath $backRefPath -PathType Leaf)) { return (& $emptySetting) }
                $backRef = ([string](Get-Content -LiteralPath $backRefPath -Raw -Encoding UTF8)).Trim()
                if ([string]::IsNullOrWhiteSpace($backRef)) { return (& $emptySetting) }
                if (-not [IO.Path]::IsPathFullyQualified($backRef)) { $backRef = [IO.Path]::Combine($gitDir, $backRef) }
                if (-not (& $sameFullPath $backRef $dotGit)) { return (& $emptySetting) }
                $isLinkedWorktree = $true
            }
            $candidates = @($gitDir, $commonDir)
        }
        else { return (& $emptySetting) }

        $environment = @{}
        if ($isSubmodule) {
            $environment['GIT_DIR'] = $gitDir
            $environment['GIT_WORK_TREE'] = $anchor
        }
        elseif (-not (& $sameFullPath $anchor $execution)) {
            if ($isLinkedWorktree) {
                $environment['GIT_DIR'] = $gitDir
                $environment['GIT_WORK_TREE'] = $anchor
            }
            else {
                $environment['GIT_CONFIG_COUNT'] = '1'
                $environment['GIT_CONFIG_KEY_0'] = 'safe.directory'
                $environment['GIT_CONFIG_VALUE_0'] = $anchor.Replace('\', '/')
            }
        }
        foreach ($name in @($environment.Keys)) {
            if (([string]$environment[$name]) -match $unsafePattern) { return (& $emptySetting) }
        }

        $result = New-Object 'System.Collections.Generic.List[string]'
        foreach ($full in $candidates) {
            # 與 Get-RunPermissionPlan 的拒絕規則一致：磁碟根目錄、含引號或控制字元的路徑剔除，避免權限計畫因此拋錯而中止派工。
            if ($full.Length -le 2 -or $full -match $unsafePattern) {
                if ($environment.Count -gt 0) { return (& $emptySetting) }
                continue
            }
            if (Test-RunPathUnder -Path $full -Root $execution) { continue }
            if (@($result | Where-Object { [string]::Equals($_, $full, [StringComparison]::OrdinalIgnoreCase) }).Count -eq 0) { $result.Add($full) }
        }
        return [pscustomobject]@{ ReadRoots = [string[]]@($result.ToArray()); Environment = $environment }
    }
    catch { return (& $emptySetting) }
}

function Resolve-RunGitEnvironment {
    [CmdletBinding()]
    param(
        # Get-RunGitSandboxSetting 的 Environment。
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [hashtable]$Setting,

        # 已決定要傳給 Codex 行程的額外環境變數（可能已含同名鍵）。
        [hashtable]$ExtraEnvironment = @{},

        # 父行程環境變數；未提供時讀取目前行程。測試用。
        [hashtable]$ParentEnvironment
    )

    # 把 git 沙盒設定的環境變數併入子行程環境，回傳實際要套用的鍵值與警告。純函式，不寫入任何環境。
    #   GIT_DIR、GIT_WORK_TREE：父行程或額外設定已有其中任何一個時，不論 Setting 含哪些變數，整份都不套用（只套一半會讓 git 指向錯的 repository），並警告。
    #   GIT_CONFIG_COUNT：追加而非覆寫。既有筆數 n（額外設定優先於父行程；未設為 0）之後接新項目，COUNT 設為 n+保留筆數；筆數不是非負整數時整份不套用，並警告。
    #     預定寫入的索引（n 到 n+保留筆數-1）已有 GIT_CONFIG_KEY_k 或 GIT_CONFIG_VALUE_k 時，整份同樣不套用並警告，避免覆寫既有設定；鍵存在就算占用，值為空字串者也算。
    $applied = @{}
    $warnings = New-Object 'System.Collections.Generic.List[string]'
    $readValue = {
        param([string]$Name)
        if ($ExtraEnvironment.ContainsKey($Name)) { return [string]$ExtraEnvironment[$Name] }
        if ($null -ne $ParentEnvironment) {
            if ($ParentEnvironment.ContainsKey($Name)) { return [string]$ParentEnvironment[$Name] }
            return $null
        }
        return [Environment]::GetEnvironmentVariable($Name)
    }
    if ($Setting.Count -eq 0) { return [pscustomobject]@{ Environment = @{}; Warning = [string[]]@() } }
    $conflicts = @(@('GIT_DIR', 'GIT_WORK_TREE') | Where-Object { -not [string]::IsNullOrEmpty((& $readValue $_)) })
    if ($conflicts.Count -gt 0) {
        $warnings.Add('環境變數 ' + ($conflicts -join '、') + ' 已存在，不覆寫也不套用 git 沙盒的環境變數，沙盒內的 git 命令可能失敗')
        return [pscustomobject]@{ Environment = @{}; Warning = [string[]]@($warnings.ToArray()) }
    }
    foreach ($name in @('GIT_DIR', 'GIT_WORK_TREE')) {
        if ($Setting.ContainsKey($name)) { $applied[$name] = [string]$Setting[$name] }
    }
    if ($Setting.ContainsKey('GIT_CONFIG_COUNT')) {
        $settingCountText = [string]$Setting['GIT_CONFIG_COUNT']
        $settingCount = 0
        if ($settingCountText -cnotmatch '^[0-9]{1,6}$' -or -not [int]::TryParse($settingCountText, [ref]$settingCount) -or $settingCount -lt 1) {
            $warnings.Add('git 沙盒設定的 GIT_CONFIG_COUNT 不合法，不套用 git 沙盒的環境變數，沙盒內的 git 命令可能失敗')
            return [pscustomobject]@{ Environment = @{}; Warning = [string[]]@($warnings.ToArray()) }
        }
        $existingText = (& $readValue 'GIT_CONFIG_COUNT')
        $existing = 0
        if (-not [string]::IsNullOrWhiteSpace($existingText)) {
            $existingText = $existingText.Trim()
            if ($existingText -cnotmatch '^[0-9]{1,6}$' -or -not [int]::TryParse($existingText, [ref]$existing)) {
                $warnings.Add('既有的 GIT_CONFIG_COUNT 不是非負整數，不覆寫也不套用 git 沙盒的環境變數，沙盒內的 git 命令可能失敗')
                return [pscustomobject]@{ Environment = @{}; Warning = [string[]]@($warnings.ToArray()) }
            }
        }
        for ($i = 0; $i -lt $settingCount; $i++) {
            foreach ($prefix in @('GIT_CONFIG_KEY_', 'GIT_CONFIG_VALUE_')) {
                $occupiedName = $prefix + ($existing + $i)
                if ($null -ne (& $readValue $occupiedName)) {
                    $warnings.Add('環境變數 ' + $occupiedName + ' 已存在，不覆寫也不套用 git 沙盒的環境變數，沙盒內的 git 命令可能失敗')
                    return [pscustomobject]@{ Environment = @{}; Warning = [string[]]@($warnings.ToArray()) }
                }
            }
        }
        for ($i = 0; $i -lt $settingCount; $i++) {
            $applied['GIT_CONFIG_KEY_' + ($existing + $i)] = [string]$Setting['GIT_CONFIG_KEY_' + $i]
            $applied['GIT_CONFIG_VALUE_' + ($existing + $i)] = [string]$Setting['GIT_CONFIG_VALUE_' + $i]
        }
        $applied['GIT_CONFIG_COUNT'] = [string]($existing + $settingCount)
    }
    return [pscustomobject]@{ Environment = $applied; Warning = [string[]]@($warnings.ToArray()) }
}

function Get-RunGitMetadataReadRoot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ExecutionRoot
    )

    # Get-RunGitSandboxSetting 的唯讀範圍部分；失敗時回傳空陣列，不拋例外。
    return [string[]]@((Get-RunGitSandboxSetting -ExecutionRoot $ExecutionRoot).ReadRoots)
}

function Get-RunPermissionPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ExecutionRoot,

        [Parameter(Mandatory)]
        [string]$OutputDirectory,

        [string]$AiAgentsRoot = (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.ai-agents'),

        # 該線的報告目錄。審查第 2 輪以上要讀前輪報告，因此列入可讀範圍。
        [string]$ReportLineRoot,

        # 依 task_type 追加的可讀根目錄，例如影像產生時選定帳號的 generated_images。
        [AllowEmptyCollection()]
        [string[]]$ExtraReadRoot = @(),

        # 不開放工作目錄：可讀與可寫根目錄都只有輸出目錄，其餘路徑參數不使用。evidence-only 的顧問使用，--cd 同樣指向輸出目錄。
        [switch]$OutputOnly,

        # 以檔案單位開放唯讀的檔案（例如測試環境資料檔，位於可讀根目錄之外）。不開放其所在目錄。
        [AllowEmptyCollection()]
        [string[]]$ReadFile = @()
    )

    $separators = [char[]]@('\', '/')
    $normalized = @()
    $pathList = @($ExecutionRoot, $AiAgentsRoot, $OutputDirectory)
    if (-not [string]::IsNullOrWhiteSpace($ReportLineRoot)) { $pathList += $ReportLineRoot }
    $pathList += @($ExtraReadRoot | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($OutputOnly) { $pathList = @($OutputDirectory, $OutputDirectory, $OutputDirectory) }
    foreach ($path in $pathList) {
        if (-not [IO.Path]::IsPathFullyQualified($path)) {
            throw (New-RunError -Code 'RunPermissionArgumentInvalid' -Message ('權限設定的路徑必須是絕對路徑：' + $path) -ExitCode 3)
        }
        $full = [IO.Path]::GetFullPath($path).TrimEnd($separators)
        if ($full.Length -le 2 -or $full -match "['`"\x00-\x1f]") {
            throw (New-RunError -Code 'RunPermissionArgumentInvalid' -Message ('權限設定不接受磁碟根目錄或含引號、控制字元的路徑：' + $path) -ExitCode 3)
        }
        $normalized += $full
    }
    # 路徑相同（不分大小寫）時只保留一份，避免 filesystem 內出現重複的 TOML 鍵。
    $readRoots = New-Object 'System.Collections.Generic.List[string]'
    # 第 3 項是輸出目錄（可寫），其餘都是可讀根目錄。
    $candidates = @($normalized[0], $normalized[1])
    if ($normalized.Count -gt 3) { $candidates += @($normalized[3..($normalized.Count - 1)]) }
    if ($OutputOnly) { $candidates = @($normalized[2]) }
    foreach ($candidate in $candidates) {
        if (@($readRoots | Where-Object { [string]::Equals($_, $candidate, [StringComparison]::OrdinalIgnoreCase) }).Count -eq 0) { $readRoots.Add($candidate) }
    }
    $plan = [pscustomobject]@{
        name = $script:RunPermissionProfileName
        read_roots = [string[]]@($readRoots.ToArray())
        write_roots = [string[]]@($normalized[2])
        deny_patterns = [string[]]@(Get-RunDenyPattern)
        glob_scan_max_depth = $script:RunGlobScanMaxDepth
    }
    # OutputOnly 只多開放 Codex 啟動時會載入的專案說明檔（檔案單位的 read），不開放其所在目錄。其他類型的計畫不含此欄位。
    $explicitReadFiles = New-Object 'System.Collections.Generic.List[string]'
    foreach ($file in @($ReadFile | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
        if (-not [IO.Path]::IsPathFullyQualified($file)) {
            throw (New-RunError -Code 'RunPermissionArgumentInvalid' -Message ('權限設定的路徑必須是絕對路徑：' + $file) -ExitCode 3)
        }
        $fullFile = [IO.Path]::GetFullPath($file)
        if ($fullFile -match "['`"\x00-\x1f]") {
            throw (New-RunError -Code 'RunPermissionArgumentInvalid' -Message ('權限設定不接受含引號、控制字元的路徑：' + $file) -ExitCode 3)
        }
        $explicitReadFiles.Add($fullFile)
    }
    # 不含 read_files 欄位的計畫維持原形（只有 OutputOnly 或有明確檔案時才加）。
    if ($OutputOnly -or $explicitReadFiles.Count -gt 0) {
        $readFiles = New-Object 'System.Collections.Generic.List[string]'
        if ($OutputOnly) { foreach ($doc in @(Get-RunProjectDocFile -StartDirectory $OutputDirectory)) { $readFiles.Add($doc) } }
        foreach ($fullFile in $explicitReadFiles) {
            if (@($readFiles | Where-Object { [string]::Equals($_, $fullFile, [StringComparison]::OrdinalIgnoreCase) }).Count -eq 0) { $readFiles.Add($fullFile) }
        }
        $plan | Add-Member -NotePropertyName read_files -NotePropertyValue ([string[]]@($readFiles.ToArray()))
    }
    return $plan
}

function New-RunPermissionArgument {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ExecutionRoot,

        [Parameter(Mandatory)]
        [string]$OutputDirectory,

        [string]$AiAgentsRoot = (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.ai-agents'),

        [string]$ReportLineRoot,

        [AllowEmptyCollection()]
        [string[]]$ExtraReadRoot = @(),

        [switch]$OutputOnly,

        [AllowEmptyCollection()]
        [string[]]$ReadFile = @()
    )

    # 路徑以 TOML literal 鍵（單引號）表達，避免反斜線與 cmd.exe 的引號轉手問題。
    # 禁止讀取的樣式放在 :workspace_roots 之下，相對於 --cd 指定的工作目錄，沙盒行程啟動時列舉一次。
    # 工作目錄之外的可讀根目錄（~\.ai-agents、report_line_root、ExtraReadRoot）以「該目錄為鍵的子表」表達：「.」為 read，並附同一組 deny 樣式。
    # 子表寫法經 codex sandbox 實測可使這些目錄內的機密樣式檔被拒；只給 "read" 字串時機密樣式檔可讀。
    $plan = Get-RunPermissionPlan -ExecutionRoot $ExecutionRoot -OutputDirectory $OutputDirectory -AiAgentsRoot $AiAgentsRoot -ReportLineRoot $ReportLineRoot -ExtraReadRoot $ExtraReadRoot -OutputOnly:$OutputOnly -ReadFile $ReadFile
    $entries = New-Object 'System.Collections.Generic.List[string]'
    $entries.Add('":minimal"="read"')
    $entries.Add('glob_scan_max_depth=' + $plan.glob_scan_max_depth)
    $denyEntries = @($plan.deny_patterns | ForEach-Object { '"**/' + $_ + '"="deny"' })
    $emittedRoots = New-Object 'System.Collections.Generic.List[string]'
    # OutputOnly 的可讀根目錄即輸出目錄，由下方的 write 項涵蓋，不另列 read 項（同一路徑不可有兩個 TOML 鍵）。
    foreach ($path in @($plan.read_roots | Where-Object { -not $OutputOnly })) {
        # 在已列出根目錄之下的路徑已被涵蓋，不重複加。執行目錄（第一項）一律列出。
        if (@($emittedRoots | Where-Object { Test-RunPathUnder -Path $path -Root $_ }).Count -gt 0) { continue }
        if ($emittedRoots.Count -eq 0) { $entries.Add("'" + $path + "'=`"read`"") }
        else { $entries.Add("'" + $path + "'={`".`"=`"read`", " + ($denyEntries -join ', ') + '}') }
        $emittedRoots.Add($path)
    }
    foreach ($path in $plan.write_roots) { $entries.Add("'" + $path + "'=`"write`"") }
    if ($null -ne $plan.PSObject.Properties['read_files']) { foreach ($file in @($plan.read_files)) { $entries.Add("'" + $file + "'=`"read`"") } }
    $workspaceEntries = New-Object 'System.Collections.Generic.List[string]'
    $workspaceEntries.Add('"."="read"')
    foreach ($denyEntry in $denyEntries) { $workspaceEntries.Add($denyEntry) }
    $entries.Add('":workspace_roots"={' + ($workspaceEntries -join ', ') + '}')
    $filesystem = '{' + ($entries -join ', ') + '}'

    $arguments = [string[]]@(
        '-c', 'windows.sandbox="mxc"',
        '-c', ('default_permissions="' + $plan.name + '"'),
        '-c', ('permissions.' + $plan.name + '.filesystem=' + $filesystem)
    )
    Assert-RunPermissionArgument -Argument $arguments
    return $arguments
}

function New-RunExecArgument {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ExecutionRoot,

        [Parameter(Mandatory)]
        [string]$Profile,

        [Parameter(Mandatory)]
        [string]$OutputDirectory,

        [Parameter(Mandatory)]
        [string]$LastMessagePath,

        [Parameter(Mandatory)]
        [bool]$IsGitRepository,

        [string]$AiAgentsRoot = (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.ai-agents'),

        [string]$ReportLineRoot,

        # 備援 model。提供時以 -c model= 覆寫檔位設定檔的 model，其餘設定沿用檔位。
        [string]$ModelOverride,

        [AllowEmptyCollection()]
        [string[]]$ExtraReadRoot = @(),

        # 加 --search（Codex 的官方查證工具，不開 shell 網路）。屬父層選項，放在 exec 之前。
        [switch]$Search,

        # 不開放工作目錄，--cd 指向輸出目錄（ExecutionRoot 參數請傳輸出目錄）。
        [switch]$OutputOnly,

        [AllowEmptyCollection()]
        [string[]]$ReadFile = @()
    )

    # 父層選項（--cd、--profile、-c、--search）在 exec 之前；exec 之後為 --json、--output-last-message，prompt 以 - 從 stdin 讀入。
    $arguments = New-Object 'System.Collections.Generic.List[string]'
    $arguments.Add('--cd')
    $arguments.Add($ExecutionRoot)
    $arguments.Add('--profile')
    $arguments.Add($Profile)
    if (-not [string]::IsNullOrWhiteSpace($ModelOverride)) {
        if ($ModelOverride -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
            throw (New-RunError -Code 'RunModelOverrideInvalid' -Message ('備援 model 名稱不合法：' + $ModelOverride) -ExitCode 2)
        }
        $arguments.Add('-c')
        $arguments.Add('model="' + $ModelOverride + '"')
    }
    foreach ($item in (New-RunPermissionArgument -ExecutionRoot $ExecutionRoot -OutputDirectory $OutputDirectory -AiAgentsRoot $AiAgentsRoot -ReportLineRoot $ReportLineRoot -ExtraReadRoot $ExtraReadRoot -OutputOnly:$OutputOnly -ReadFile $ReadFile)) { $arguments.Add($item) }
    if ($Search) { $arguments.Add('--search') }
    $arguments.Add('exec')
    if (-not $IsGitRepository) { $arguments.Add('--skip-git-repo-check') }
    $arguments.Add('--json')
    $arguments.Add('--output-last-message')
    $arguments.Add($LastMessagePath)
    $arguments.Add('-')
    $result = [string[]]@($arguments.ToArray())
    Assert-RunPermissionArgument -Argument $result
    return $result
}
