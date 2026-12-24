#Requires -Version 7.0
[CmdletBinding()]
param()

# 入口命令共用函式的單元測試：scripts\entry\00-common.ps1、10-path.ps1、20-setup-run.ps1、25-elevate.ps1 與 Invoke-SetupRunner.ps1。
# 使用者 PATH 的讀寫一律導向 HKCU:\Software\ai-agents-tests\<PID>-<啟動時間>-<guid> 暫存機碼（環境變數 AI_AGENTS_USER_ENVIRONMENT_KEY 的測試接縫），不碰真實的 HKCU:\Environment。
# 不執行真實 Setup；Invoke-EntrySetupCheck 與 Invoke-SetupRunner.ps1 都在暫存 repo 複本內，搭配輸出固定結果的假 Setup。
# 暫存根目錄使用 $env:LOCALAPPDATA\Temp，避免 8.3 短檔名造成路徑比對失敗。

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$entryRoot = Join-Path $repoRoot 'scripts\entry'
. (Join-Path $entryRoot '00-common.ps1')
. (Join-Path $entryRoot '10-path.ps1')
. (Join-Path $entryRoot '20-setup-run.ps1')
. (Join-Path $entryRoot '25-elevate.ps1')

$pwshCommand = Get-Command -Name 'pwsh' -ErrorAction Stop
$pwshPath = if ([string]::IsNullOrWhiteSpace($pwshCommand.Source)) { $pwshCommand.Path } else { $pwshCommand.Source }
$gitPath = (Get-Command -Name 'git' -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$tempBase = Join-Path (Join-Path $env:LOCALAPPDATA 'Temp') ('entry-common-' + [guid]::NewGuid().ToString('N'))
$testKeyParent = 'HKCU:\Software\ai-agents-tests'
$failed = 0
$passed = 0
$createdKeys = New-Object System.Collections.Generic.List[string]

# 測試行程被強制終止（例如套件逾時）時 finally 不會執行，殘留的暫存機碼由下一次執行回收。
# 子機碼名稱為 <PID>-<行程啟動時間的 FileTimeUtc>-<guid>。建立者已結束（PID 不存在或啟動時間不符）或名稱不符此格式者視為殘留；
# 建立者仍在執行時保留，讓同時執行的其他測試不受影響。
function Get-TestRegistryKeyPath {
    $current = [Diagnostics.Process]::GetCurrentProcess()
    return ('{0}\{1}-{2}-{3}' -f $testKeyParent, $current.Id, $current.StartTime.ToFileTimeUtc(), [guid]::NewGuid().ToString('N'))
}

function Remove-StaleTestRegistryKey {
    if (-not (Test-Path -LiteralPath $testKeyParent)) { return }
    foreach ($key in @(Get-ChildItem -LiteralPath $testKeyParent -ErrorAction SilentlyContinue)) {
        $ownerAlive = $false
        if ($key.PSChildName -match '^(?<owner>\d+)-(?<start>\d+)-[0-9a-f]{32}$') {
            $owner = Get-Process -Id ([int]$Matches['owner']) -ErrorAction SilentlyContinue
            # 讀不到啟動時間（其他使用者的行程）時視為仍在執行，不刪除。
            try { $ownerAlive = ($null -ne $owner) -and ($owner.StartTime.ToFileTimeUtc() -eq [long]$Matches['start']) } catch { $ownerAlive = $true }
        }
        if (-not $ownerAlive) { Remove-Item -LiteralPath $key.PSPath -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
function Test-Case {
    param([string]$Id, [scriptblock]$Check)
    try {
        $output = @(& $Check)
        $result = if ($output.Count -gt 0) { $output[-1] } else { $false }
        if (-not $result) { throw '條件不成立' }
        $script:passed++
        Write-Output "PASS $Id"
    }
    catch {
        $script:failed++
        Write-Output "FAIL $Id $($_.Exception.Message)"
    }
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message = '')
    if ($Expected -cne $Actual) { throw ("預期 [$Expected]，實際 [$Actual] $Message") }
}

function New-TestDirectory {
    param([string]$Name)
    $path = Join-Path $tempBase ($Name + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path $path -Force
    return $path
}

function New-TestRegistryKey {
    $path = Get-TestRegistryKeyPath
    $null = New-Item -Path $path -Force
    $script:createdKeys.Add($path)
    return $path
}

function Set-TestPathValue {
    param([string]$KeyPath, [string]$Value, [Microsoft.Win32.RegistryValueKind]$Kind)
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($KeyPath.Substring('HKCU:\'.Length))
    try { $key.SetValue('Path', $Value, $Kind) } finally { $key.Dispose() }
}

function Write-TestFile {
    param([string]$Path, [string]$Text)
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($false)))
}

function Invoke-TestChild {
    param([string]$ScriptText, [string]$StdIn = '', [int]$TimeoutSeconds = 60)
    $scriptPath = Join-Path $tempBase ('child-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.ps1')
    [IO.File]::WriteAllText($scriptPath, $ScriptText, (New-Object Text.UTF8Encoding($true)))
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $pwshPath
    foreach ($argument in @('-NoProfile', '-NonInteractive', '-File', $scriptPath)) { $startInfo.ArgumentList.Add($argument) }
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [Text.Encoding]::UTF8
    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if ($StdIn.Length -gt 0) { $process.StandardInput.Write($StdIn) }
        $process.StandardInput.Close()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) { try { $process.Kill($true) } catch { }; throw '子行程逾時' }
        $process.WaitForExit()
        return [pscustomobject]@{ ExitCode = $process.ExitCode; StdOut = $stdoutTask.GetAwaiter().GetResult(); StdErr = $stderrTask.GetAwaiter().GetResult() }
    }
    finally { $process.Dispose() }
}

function New-FakeSetupRepo {
    # 暫存 repo 複本：scripts\entry 的檔案與一支輸出固定內容的假 Setup。
    param([string]$SetupBody)
    $root = New-TestDirectory -Name 'fakerepo'
    $null = New-Item -ItemType Directory -Path (Join-Path $root 'scripts\entry') -Force
    Copy-Item -LiteralPath (Join-Path $entryRoot 'Invoke-SetupRunner.ps1') -Destination (Join-Path $root 'scripts\entry\Invoke-SetupRunner.ps1')
    [IO.File]::WriteAllText((Join-Path $root 'scripts\Setup-AIGlobalConfig.ps1'), $SetupBody, (New-Object Text.UTF8Encoding($true)))
    return $root
}

try {
    Remove-StaleTestRegistryKey
    $null = New-Item -ItemType Directory -Path $tempBase -Force
    $user = [System.Environment]::GetFolderPath('UserProfile')
    $entryDirectory = Join-Path $user '.ai-agents\bin'

    Test-Case 'P01 Get-EntryPathState 含入口目錄（變數、結尾分隔符、空段）為 ok' {
        $value = 'C:\a;%USERPROFILE%\.ai-agents\bin\;'
        Assert-Equal 'ok' (Get-EntryPathState -EntryDirectory $entryDirectory -PathValue $value)
        Assert-Equal 'ok' (Get-EntryPathState -EntryDirectory $entryDirectory.ToUpperInvariant() -PathValue ('C:\a;' + $entryDirectory))
        $true
    }
    Test-Case 'P02 Get-EntryPathState 不含入口目錄為 missing，前綴相同的目錄不誤判' {
        Assert-Equal 'missing' (Get-EntryPathState -EntryDirectory $entryDirectory -PathValue 'C:\a;C:\b')
        Assert-Equal 'missing' (Get-EntryPathState -EntryDirectory $entryDirectory -PathValue 'C:\Users\x\.ai-agents\bin-old')
        Assert-Equal 'missing' (Get-EntryPathState -EntryDirectory $entryDirectory -PathValue ($entryDirectory + '-old'))
        Assert-Equal 'missing' (Get-EntryPathState -EntryDirectory $entryDirectory -PathValue '')
        $true
    }
    Test-Case 'P03 Add-EntryUserPath 保留 REG_EXPAND_SZ 原值與型別，重複執行不變' {
        $key = New-TestRegistryKey
        Set-TestPathValue -KeyPath $key -Value '%SystemRoot%\x' -Kind ExpandString
        Assert-Equal 'added' (Add-EntryUserPath -EntryDirectory $entryDirectory -KeyPath $key)
        $read = Get-EntryUserPathValue -KeyPath $key
        Assert-Equal ('%SystemRoot%\x;' + $entryDirectory) $read.Value
        Assert-Equal 'ExpandString' ([string]$read.Kind)
        Assert-Equal 'ok' (Add-EntryUserPath -EntryDirectory $entryDirectory -KeyPath $key)
        $again = Get-EntryUserPathValue -KeyPath $key
        Assert-Equal $read.Value $again.Value
        Assert-Equal 'ExpandString' ([string]$again.Kind)
        $true
    }
    Test-Case 'P04 Add-EntryUserPath 原值為 REG_SZ 時維持 REG_SZ；原值結尾有分號不產生空段' {
        $key = New-TestRegistryKey
        Set-TestPathValue -KeyPath $key -Value 'C:\a;' -Kind String
        Assert-Equal 'added' (Add-EntryUserPath -EntryDirectory $entryDirectory -KeyPath $key)
        $read = Get-EntryUserPathValue -KeyPath $key
        Assert-Equal ('C:\a;' + $entryDirectory) $read.Value
        Assert-Equal 'String' ([string]$read.Kind)
        $true
    }
    Test-Case 'P05 Path 值不存在時只寫入口目錄，型別為 ExpandString' {
        $key = New-TestRegistryKey
        $missing = Get-EntryUserPathValue -KeyPath $key
        Assert-Equal '' $missing.Value
        Assert-Equal 'ExpandString' ([string]$missing.Kind)
        Assert-Equal 'added' (Add-EntryUserPath -EntryDirectory $entryDirectory -KeyPath $key)
        $read = Get-EntryUserPathValue -KeyPath $key
        Assert-Equal $entryDirectory $read.Value
        Assert-Equal 'ExpandString' ([string]$read.Kind)
        $true
    }
    Test-Case 'P06 Add-EntryUserPath -WhatIf 回傳 would-add 且不寫入' {
        $key = New-TestRegistryKey
        Set-TestPathValue -KeyPath $key -Value 'C:\a' -Kind ExpandString
        Assert-Equal 'would-add' (Add-EntryUserPath -EntryDirectory $entryDirectory -KeyPath $key -WhatIf)
        Assert-Equal 'C:\a' (Get-EntryUserPathValue -KeyPath $key).Value
        $true
    }
    Test-Case 'P07 Get-EntryUserEnvironmentKey 依環境變數導向暫存機碼，未設定時為 HKCU:\Environment' {
        $saved = $env:AI_AGENTS_USER_ENVIRONMENT_KEY
        try {
            $env:AI_AGENTS_USER_ENVIRONMENT_KEY = $null
            Assert-Equal 'HKCU:\Environment' (Get-EntryUserEnvironmentKey)
            $env:AI_AGENTS_USER_ENVIRONMENT_KEY = 'HKCU:\Software\ai-agents-tests\x'
            Assert-Equal 'HKCU:\Software\ai-agents-tests\x' (Get-EntryUserEnvironmentKey)
        }
        finally { $env:AI_AGENTS_USER_ENVIRONMENT_KEY = $saved }
        $true
    }

    Test-Case 'R01 Test-EntryExpectedRoot 正規化斜線、結尾分隔符與大小寫' {
        $profilePath = Join-Path $env:LOCALAPPDATA 'Temp\x-user'
        Assert-True (Test-EntryExpectedRoot -RepoRoot (Join-Path $profilePath '.ai-agents') -UserProfile $profilePath) '相同路徑應為 true'
        Assert-True (Test-EntryExpectedRoot -RepoRoot (((Join-Path $profilePath '.AI-Agents') + '\').Replace('\', '/')) -UserProfile $profilePath) '斜線、結尾分隔符與大小寫不影響'
        Assert-True (-not (Test-EntryExpectedRoot -RepoRoot (Join-Path $profilePath '.ai-agents.wt\x') -UserProfile $profilePath)) '其他路徑應為 false'
        Assert-True (-not (Test-EntryExpectedRoot -RepoRoot (Join-Path $profilePath '.ai-agents-old') -UserProfile $profilePath)) '前綴相同的路徑應為 false'
        $true
    }
    Test-Case 'R02 Test-EntryMainCheckout 主 checkout 為 true，連結 worktree 與非 git 目錄為 false' {
        $main = New-TestDirectory -Name 'main'
        $null = & $gitPath -C $main init -q
        Assert-Equal 0 $LASTEXITCODE
        $null = & $gitPath -C $main -c user.name=t -c user.email=t@t.invalid commit -q --allow-empty -m init
        Assert-Equal 0 $LASTEXITCODE
        $worktree = Join-Path (New-TestDirectory -Name 'wtparent') 'wt'
        $null = & $gitPath -C $main worktree add -q $worktree
        Assert-Equal 0 $LASTEXITCODE
        Assert-True (Test-EntryMainCheckout -RepoRoot $main -GitPath $gitPath) '主 checkout 應為 true'
        Assert-True (-not (Test-EntryMainCheckout -RepoRoot $worktree -GitPath $gitPath)) '連結 worktree 應為 false'
        Assert-True (-not (Test-EntryMainCheckout -RepoRoot (New-TestDirectory -Name 'notgit') -GitPath $gitPath)) '非 git 目錄應為 false'
        $true
    }
    Test-Case 'R03 Get-EntryApplicationPath 找到 git，找不到的名稱回傳 $null' {
        Assert-True (-not [string]::IsNullOrWhiteSpace((Get-EntryApplicationPath -Name 'git'))) 'git 應可解析'
        Assert-True ($null -eq (Get-EntryApplicationPath -Name 'no-such-command-for-entry-test')) '不存在的命令應為 $null'
        $true
    }
    Test-Case 'R04 Update-EntryProcessPath 以 Machine 加 User 的 Path 重設目前行程' {
        $saved = $env:Path
        try {
            $env:Path = 'C:\only-this'
            Update-EntryProcessPath
            $machine = [System.Environment]::GetEnvironmentVariable('Path', 'Machine')
            Assert-True ($env:Path.StartsWith($machine, [StringComparison]::OrdinalIgnoreCase)) 'Machine Path 應在前'
            Assert-True (-not $env:Path.Contains('C:\only-this')) '舊值應被取代'
        }
        finally { $env:Path = $saved }
        $true
    }

    Test-Case 'A01 Read-EntryAnswer 空行回傳預設值，輸入值去頭尾空白，EOF 回傳 $null' {
        $script = ". '$($entryRoot)\00-common.ps1'; `$a = Read-EntryAnswer -Prompt 'q1' -Default 'dflt'; `$b = Read-EntryAnswer -Prompt 'q2' -Default 'dflt'; `$c = Read-EntryAnswer -Prompt 'q3' -Default 'dflt'; `$d = Read-EntryAnswer -Prompt 'q4'; 'A=' + `$a; 'B=' + `$b; 'C=[' + (`$null -eq `$c) + ']'; 'D=[' + `$d + ']'"
        $run = Invoke-TestChild -ScriptText $script -StdIn "`n  typed  `n"
        Assert-Equal 0 $run.ExitCode $run.StdErr
        Assert-True ($run.StdOut -match '(?m)^A=dflt\r?$') ('A：' + $run.StdOut)
        Assert-True ($run.StdOut -match '(?m)^B=typed\r?$') ('B：' + $run.StdOut)
        Assert-True ($run.StdOut -match '(?m)^C=\[True\]\r?$') ('C（EOF）：' + $run.StdOut)
        Assert-True ($run.StdOut -match '(?m)^D=\[\]\r?$') ('D（EOF，無預設）：' + $run.StdOut)
        $true
    }
    Test-Case 'A02 Read-EntryConfirmation 只有 y 或 yes 為 true，空白、其他輸入與 EOF 為 false' {
        $script = ". '$($entryRoot)\00-common.ps1'; 'R=' + ((@('1', '2', '3', '4', '5', '6') | ForEach-Object { [string](Read-EntryConfirmation -Prompt `$_) }) -join ',')"
        $run = Invoke-TestChild -ScriptText $script -StdIn "y`nYES`n`nno`nmaybe`n"
        Assert-Equal 0 $run.ExitCode $run.StdErr
        Assert-True ($run.StdOut -match '(?m)R=True,True,False,False,False,False') ('輸出：' + $run.StdOut)
        $true
    }

    $fixedSetup = @'
Write-Host '{"mode":"check","allOk":false,"summary":{"total":3,"ok":0,"missing":3},"items":[{"category":"link","path":"~\\.claude\\skills","status":"missing","label":"缺少"},{"category":"long-paths","path":"HKLM:\\x","status":"missing","label":"缺少"},{"category":"zz-new-category","path":"p","status":"mismatch","label":"內容不符"}],"notes":[]}'
exit 1
'@
    Test-Case 'S01 Invoke-EntrySetupCheck 解析 JSON，Result.allOk 與 ExitCode 相符' {
        $okRepo = New-FakeSetupRepo -SetupBody "Write-Host '{`"mode`":`"check`",`"allOk`":true,`"summary`":{`"total`":1},`"items`":[{`"category`":`"link`",`"path`":`"x`",`"status`":`"ok`",`"label`":`"符合`"}],`"notes`":[]}'`nexit 0"
        $ok = Invoke-EntrySetupCheck -RepoRoot $okRepo -PwshPath $pwshPath
        Assert-Equal '' $ok.Error
        Assert-Equal 0 $ok.ExitCode
        Assert-True ($ok.Result.allOk -eq $true) 'allOk 應為 true'
        $badRepo = New-FakeSetupRepo -SetupBody $fixedSetup
        $bad = Invoke-EntrySetupCheck -RepoRoot $badRepo -PwshPath $pwshPath
        Assert-Equal '' $bad.Error
        Assert-Equal 1 $bad.ExitCode
        Assert-True ($bad.Result.allOk -eq $false) 'allOk 應為 false'
        $true
    }
    Test-Case 'S02 Invoke-EntrySetupCheck 非 JSON 輸出回傳 Error=parse 並保留原始輸出' {
        $repo = New-FakeSetupRepo -SetupBody "Write-Host 'not json at all'`nexit 1"
        $run = Invoke-EntrySetupCheck -RepoRoot $repo -PwshPath $pwshPath
        Assert-Equal 'parse' $run.Error
        Assert-True ($run.RawOutput.Contains('not json at all')) '應保留原始輸出'
        Assert-True ($null -eq $run.Result) 'Result 應為 $null'
        $true
    }
    Test-Case 'S03 Invoke-EntrySetupCheck 逾時時終止子行程並回傳 Error=timeout' {
        $repo = New-FakeSetupRepo -SetupBody "Start-Sleep -Seconds 30`nexit 0"
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $run = Invoke-EntrySetupCheck -RepoRoot $repo -PwshPath $pwshPath -TimeoutSeconds 2
        $watch.Stop()
        Assert-Equal 'timeout' $run.Error
        Assert-True ($watch.Elapsed.TotalSeconds -lt 20) ('應在逾時後立即返回，實際 ' + $watch.Elapsed.TotalSeconds + ' 秒')
        $true
    }
    Test-Case 'S04 Invoke-EntrySetupCheck 以暫存 repo 的 Setup 為準，結束碼非 0 或 1 時標記 Error' {
        $repo = New-FakeSetupRepo -SetupBody "Write-Host '{`"mode`":`"check`",`"allOk`":false,`"items`":[]}'`nexit 7"
        $run = Invoke-EntrySetupCheck -RepoRoot $repo -PwshPath $pwshPath
        Assert-Equal 7 $run.ExitCode
        Assert-Equal 'exit-7' $run.Error
        $true
    }
    Test-Case 'S05 Get-EntrySetupIssue：link 為 Fixable，long-paths 與未列出的新類別為不可修正，ok 項目不列入' {
        $repo = New-FakeSetupRepo -SetupBody $fixedSetup
        $result = (Invoke-EntrySetupCheck -RepoRoot $repo -PwshPath $pwshPath).Result
        $issues = @(Get-EntrySetupIssue -Result $result)
        Assert-Equal 3 $issues.Count
        Assert-True (@($issues | Where-Object { $_.category -ceq 'link' })[0].Fixable -eq $true) 'link 應為 Fixable'
        Assert-True (@($issues | Where-Object { $_.category -ceq 'long-paths' })[0].Fixable -eq $false) 'long-paths 應為不可修正'
        Assert-True (@($issues | Where-Object { $_.category -ceq 'zz-new-category' })[0].Fixable -eq $false) '新類別應為不可修正'
        $withOk = [pscustomobject]@{ items = @([pscustomobject]@{ category = 'link'; path = 'a'; status = 'ok'; label = '符合' }) }
        Assert-Equal 0 @(Get-EntrySetupIssue -Result $withOk).Count
        foreach ($category in @('tool-dir', 'link', 'orphan', 'plugin-marketplace', 'plugin', 'legacy-hook', 'claude-settings', 'git-hooks-path', 'git-excludes', 'codex-profile-link', 'codex-profile-orphan', 'codex-mcp-command', 'entry-path')) {
            $item = [pscustomobject]@{ category = $category; path = 'p'; status = 'missing'; label = '缺少' }
            Assert-True (@(Get-EntrySetupIssue -Result ([pscustomobject]@{ items = @($item) }))[0].Fixable -eq $true) ($category + ' 應為 Fixable')
        }
        foreach ($category in @('prerequisite', 'long-paths', 'config-root', 'codex-machine', 'codex-profile-generated', 'agy-cli', 'agy-permissions', 'agy-legacy-link')) {
            $item = [pscustomobject]@{ category = $category; path = 'p'; status = 'missing'; label = '缺少' }
            Assert-True (@(Get-EntrySetupIssue -Result ([pscustomobject]@{ items = @($item) }))[0].Fixable -eq $false) ($category + ' 應為不可修正')
        }
        $true
    }
    Test-Case 'S06 Format-EntrySetupIssue 每筆一行，不可修正者標註，使用者目錄以 ~ 顯示' {
        $issues = @(
            [pscustomobject]@{ category = 'link'; path = (Join-Path $env:USERPROFILE '.claude\skills'); status = 'missing'; label = '缺少'; Fixable = $true }
            [pscustomobject]@{ category = 'long-paths'; path = 'HKLM:\x'; status = 'missing'; label = '缺少'; Fixable = $false }
        )
        $lines = @(Format-EntrySetupIssue -Issue $issues 6>&1 | ForEach-Object { [string]$_ })
        Assert-Equal 2 $lines.Count
        Assert-True ($lines[0].Contains('[缺少]') -and $lines[0].Contains('符號連結') -and $lines[0].Contains('~\.claude\skills')) ('第一行：' + $lines[0])
        Assert-True (-not $lines[0].Contains('Setup 無法修正')) '可修正者不標註'
        Assert-True ($lines[1].Contains('Setup 無法修正，需手動處理')) ('第二行：' + $lines[1])
        $true
    }

    Test-Case 'E01 Invoke-SetupRunner.ps1 搭配假 Setup（輸出一行並 exit 3）：記錄檔含該行，.exit 旁檔為 3' {
        $repo = New-FakeSetupRepo -SetupBody "Write-Host 'fake setup line'`nexit 3"
        $logPath = Join-Path $tempBase ('runner-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.log')
        $null = & $pwshPath -NoProfile -File (Join-Path $repo 'scripts\entry\Invoke-SetupRunner.ps1') -LogPath $logPath
        Assert-Equal 3 $LASTEXITCODE
        Assert-True ([IO.File]::ReadAllText($logPath).Contains('fake setup line')) '記錄檔應含假 Setup 的輸出'
        Assert-Equal '3' ([IO.File]::ReadAllText($logPath + '.exit').Trim())
        $true
    }
    Test-Case 'E02 Invoke-EntryElevatedSetup 未帶 -Elevate（已提權的情境）以隱藏的子行程執行包裝腳本，印出記錄並清除暫存檔' {
        $repo = New-FakeSetupRepo -SetupBody "Write-Host 'fake setup line two'`nexit 4"
        # 暫存目錄導向本檔專用的目錄，不計入同時執行的其他測試建立的檔案。
        $privateTemp = New-TestDirectory -Name 'elevated-temp'
        $savedTmp = $env:TMP
        $savedTemp = $env:TEMP
        try {
            $env:TMP = $privateTemp
            $env:TEMP = $privateTemp
            $output = @(Invoke-EntryElevatedSetup -RepoRoot $repo -PwshPath $pwshPath 6>&1)
        }
        finally {
            $env:TMP = $savedTmp
            $env:TEMP = $savedTemp
        }
        $result = $output | Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] } | Select-Object -Last 1
        $text = (@($output | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { [string]$_ }) -join "`n")
        Assert-Equal 'completed' $result.Status
        Assert-Equal 4 $result.ExitCode
        Assert-True ($text.Contains('fake setup line two')) ('應印出記錄檔內容：' + $text)
        $remaining = @(Get-ChildItem -LiteralPath $privateTemp -Filter 'ai-agents-setup-*' -ErrorAction SilentlyContinue)
        Assert-True ($remaining.Count -eq 0) '記錄檔與 .exit 旁檔應已刪除'
        $true
    }
    Test-Case 'E02b Invoke-EntryElevatedSetup 提權啟動拋出 Win32Exception(1223)（使用者拒絕 UAC）判為 declined，其他 Win32Exception 與一般例外判為 failed，並把提權旗標傳給啟動接縫' {
        $repo = New-FakeSetupRepo -SetupBody 'exit 0'
        $seen = [pscustomobject]@{ Elevate = $null }
        $declinedStarter = { param($file, $arguments, $elevate) $seen.Elevate = $elevate; throw (New-Object System.ComponentModel.Win32Exception(1223)) }.GetNewClosure()
        $declined = Invoke-EntryElevatedSetup -RepoRoot $repo -PwshPath $pwshPath -Elevate -ProcessStarter $declinedStarter
        Assert-Equal 'declined' $declined.Status
        Assert-Equal $true $seen.Elevate
        $otherWin32 = Invoke-EntryElevatedSetup -RepoRoot $repo -PwshPath $pwshPath -Elevate -WarningAction SilentlyContinue -ProcessStarter { param($file, $arguments, $elevate) throw (New-Object System.ComponentModel.Win32Exception(5)) }
        Assert-Equal 'failed' $otherWin32.Status
        $wrapped = Invoke-EntryElevatedSetup -RepoRoot $repo -PwshPath $pwshPath -Elevate -WarningAction SilentlyContinue -ProcessStarter { param($file, $arguments, $elevate) throw (New-Object System.InvalidOperationException('wrapped')) }
        Assert-Equal 'failed' $wrapped.Status
        $true
    }
    Test-Case 'E03 Test-EntryProcessElevated 回傳 bool' {
        (Test-EntryProcessElevated) -is [bool]
    }

    Test-Case 'N01 scripts\entry 不使用 .NET 的環境變數寫入 API 改寫 Path' {
        $hits = @(Get-ChildItem -LiteralPath $entryRoot -Filter '*.ps1' -File | Select-String -Pattern "SetEnvironmentVariable\(\s*'Path'")
        Assert-Equal 0 $hits.Count (($hits | ForEach-Object { $_.Path + ':' + $_.LineNumber }) -join ',')
        $true
    }
    Test-Case 'N02 hook 載入的檔案（00-common.ps1、20-setup-run.ps1）不含提權、寫檔與刪檔字樣' {
        $files = @((Join-Path $entryRoot '00-common.ps1'), (Join-Path $entryRoot '20-setup-run.ps1'))
        $hits = @($files | ForEach-Object { Select-String -LiteralPath $_ -Pattern 'RunAs|Start-Process|Remove-Item|Set-Content|Out-File' })
        Assert-Equal 0 $hits.Count (($hits | ForEach-Object { $_.Path + ':' + $_.LineNumber }) -join ',')
        $true
    }
}
catch {
    $failed++
    Write-Output "FAIL test-entry-common $($_.Exception.Message)"
}
finally {
    if (Test-Path -LiteralPath $tempBase) {
        foreach ($item in @(Get-ChildItem -LiteralPath $tempBase -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint })) {
            try { $item.Delete() } catch { $null = $_ }
        }
        Remove-Item -LiteralPath $tempBase -Recurse -Force -ErrorAction SilentlyContinue
    }
    # 刪除本檔建立的暫存機碼；父機碼沒有其他子機碼時一併刪除。
    if (Test-Path -LiteralPath $testKeyParent) {
        foreach ($createdKey in $createdKeys) { Remove-Item -LiteralPath $createdKey -Recurse -Force -ErrorAction SilentlyContinue }
        if (@(Get-ChildItem -LiteralPath $testKeyParent -ErrorAction SilentlyContinue).Count -eq 0) { Remove-Item -LiteralPath $testKeyParent -Force -ErrorAction SilentlyContinue }
    }
}
# 只檢查本檔建立的機碼，父機碼可能仍由同時執行的其他測試使用。
$remainingKeys = @($createdKeys | Where-Object { Test-Path -LiteralPath $_ })
if ($remainingKeys.Count -gt 0) { $failed++; Write-Output "FAIL N03 測試機碼未清除：$($remainingKeys -join '、')" }
else { $passed++; Write-Output 'PASS N03 測試機碼已清除' }
Write-Output "PASSED: $passed"
Write-Output "FAILED: $failed"
if ($failed -gt 0) { exit 1 }
exit 0
