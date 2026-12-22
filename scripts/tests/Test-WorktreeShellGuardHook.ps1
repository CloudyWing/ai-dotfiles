#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
# 判定邏輯在 hooks\core\worktree-shell-guard.ts，由 tests\run-hook.ts 的 worktree-shell 模式以 stdin 與 stdout 形式執行。
# 判定方式是路徑比對：命令全文出現主 checkout 內且不在本工作樹內的絕對路徑就拒絕，不解析重新導向、命令引數、別名與變數。
# 輸入沿用 classic 形式的欄位（tool_name、tool_input.command、cwd、agent_id）；register.ts 的 tool.call 註冊在 register.test.ts 驗證。
$runHookPath = Join-Path $repositoryRoot 'claude-plugins\ai-agents-hooks\tests\run-hook.ts'
$corePath = Join-Path $repositoryRoot 'claude-plugins\ai-agents-hooks\hooks\core\worktree-shell-guard.ts'
$hostGuardPath = Join-Path $repositoryRoot 'claude-plugins\ai-agents-hooks\hooks\core\host-guard.ts'
$registerPath = Join-Path $repositoryRoot 'claude-plugins\ai-agents-hooks\hooks\register.ts'
$hooksJsonPath = Join-Path $repositoryRoot 'claude-plugins\ai-agents-hooks\hooks\hooks.json'
$passed = 0
$failed = 0

function Test-Case {
    param([string]$Id, [scriptblock]$Check)
    try {
        & $Check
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

function Invoke-Hook {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$InputText)

    $startInfo = New-Object Diagnostics.ProcessStartInfo
    $startInfo.FileName = 'node'
    $startInfo.Arguments = '--no-warnings "' + $runHookPath + '" worktree-shell'
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($startInfo)
    try {
        $errorTask = $process.StandardError.ReadToEndAsync()
        $outputStream = New-Object IO.MemoryStream
        $copyTask = $process.StandardOutput.BaseStream.CopyToAsync($outputStream)
        $inputBytes = (New-Object Text.UTF8Encoding($false)).GetBytes($InputText)
        $process.StandardInput.BaseStream.Write($inputBytes, 0, $inputBytes.Length)
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(60000)) { try { $process.Kill() } catch { }; throw 'hook process timeout' }
        $copyTask.Wait()
        $errorTask.Wait()
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Stdout = $outputStream.ToArray(); Stderr = $errorTask.Result }
    }
    finally { $process.Dispose() }
}

function New-HookInput {
    param(
        [string]$ToolName = 'Bash',
        [Parameter(Mandatory)][AllowEmptyString()][string]$Command,
        [Parameter(Mandatory)][string]$Cwd,
        [string]$AgentId = 'agent-1'
    )
    $event = [ordered]@{ hook_event_name = 'PreToolUse'; tool_name = $ToolName; tool_input = [ordered]@{ command = $Command }; cwd = $Cwd }
    if ($AgentId -ne '') { $event['agent_id'] = $AgentId }
    return ($event | ConvertTo-Json -Compress -Depth 4)
}

function Assert-Allowed {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$InputText)
    $result = Invoke-Hook -InputText $InputText
    Assert-True ($result.ExitCode -eq 0 -and $result.Stdout.Length -eq 0 -and $result.Stderr.Length -eq 0) ("應放行但 exit=$($result.ExitCode) stdout=$([Text.Encoding]::UTF8.GetString($result.Stdout)) stderr=$($result.Stderr)；輸入：$InputText")
}

function Get-DenyReason {
    param([Parameter(Mandatory)][string]$InputText)
    $result = Invoke-Hook -InputText $InputText
    Assert-True ($result.ExitCode -eq 0 -and $result.Stderr.Length -eq 0) ("拒絕案例 exit=$($result.ExitCode) stderr=$($result.Stderr)；輸入：$InputText")
    Assert-True ($result.Stdout.Length -gt 0) "應輸出 deny JSON 但 stdout 為空；輸入：$InputText"
    $parsed = [Text.Encoding]::UTF8.GetString($result.Stdout) | ConvertFrom-Json
    Assert-True ($parsed.hookSpecificOutput.permissionDecision -ceq 'deny') 'permissionDecision 不是 deny'
    return [string]$parsed.hookSpecificOutput.permissionDecisionReason
}

function Assert-Denied {
    param([Parameter(Mandatory)][string]$InputText)
    [void](Get-DenyReason -InputText $InputText)
}

function Write-GitFile {
    param([string]$Directory, [string]$Content)
    New-Item -ItemType Directory -Path $Directory -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $Directory '.git'), $Content, (New-Object Text.UTF8Encoding($false)))
}

$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('wsg-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
try {
    # 假的主 checkout（.git 為目錄）與三種連結工作樹：位於主 checkout 之下、位於主 checkout 之外、gitdir 為相對路徑。
    $main = Join-Path $tempRoot 'main'
    $worktree = Join-Path $main '.claude\worktrees\wt'
    $outside = Join-Path $tempRoot 'wt-outside'
    $relative = Join-Path $main '.claude\worktrees\rel'
    $plain = Join-Path $tempRoot 'plain'
    $submodule = Join-Path $tempRoot 'submodule'
    $nonRepo = Join-Path $tempRoot 'nonrepo'
    New-Item -ItemType Directory -Path (Join-Path $main '.git\worktrees\wt') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $plain '.git') -Force | Out-Null
    New-Item -ItemType Directory -Path $nonRepo -Force | Out-Null
    $mainSlash = $main.Replace('\', '/')
    Write-GitFile -Directory $worktree -Content ("gitdir: $mainSlash/.git/worktrees/wt`n")
    Write-GitFile -Directory $outside -Content ("gitdir: $main\.git\worktrees\wt-outside`r`n")
    Write-GitFile -Directory $relative -Content "gitdir: ../../../.git/worktrees/rel`n"
    Write-GitFile -Directory $submodule -Content "gitdir: ../.git/modules/sub`n"
    New-Item -ItemType Directory -Path (Join-Path $worktree 'src\deep') -Force | Out-Null
    $worktreeSub = Join-Path $worktree 'src\deep'
    # 路徑的各種寫法：{M} 主根（反斜線）、{S} 主根（正斜線）、{P} 主根（/c/ 形式）、{U} 主根（大寫）、{D} 主根（雙反斜線）；
    # {W} 本工作樹（反斜線）、{SW} 本工作樹（正斜線）、{PW} 本工作樹（/c/ 形式）、{UW} 本工作樹（大寫）；{T} 暫存根目錄。
    $mainPosix = '/' + $main.Substring(0, 1).ToLowerInvariant() + $main.Substring(2).Replace('\', '/')
    $worktreePosix = '/' + $worktree.Substring(0, 1).ToLowerInvariant() + $worktree.Substring(2).Replace('\', '/')
    $mainUpper = $main.ToUpperInvariant()
    $mainSlashForm = $main.Replace('\', '/')
    $mainDoubled = $main.Replace('\', '\\')

    function Expand-Template {
        param([string]$Template)
        return $Template.Replace('{M}', $main).Replace('{W}', $worktree).Replace('{P}', $mainPosix).Replace('{U}', $mainUpper).Replace('{S}', $mainSlashForm).Replace('{D}', $mainDoubled).Replace('{SW}', $worktree.Replace('\', '/')).Replace('{PW}', $worktreePosix).Replace('{UW}', $worktree.ToUpperInvariant()).Replace('{T}', $tempRoot)
    }

    Test-Case 'P01 判定邏輯檔為 UTF-8 無 BOM、CRLF，register.ts 於 tool.call 註冊，且 classic.PreToolUse 仍只有 host-guard 一個註冊' {
        $bytes = [IO.File]::ReadAllBytes($corePath)
        Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) '含 UTF-8 BOM'
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        Assert-True (-not [regex]::IsMatch($text, '(?<!\r)\n')) '含單獨 LF 行尾'
        $registerText = Get-Content -LiteralPath $registerPath -Raw -Encoding UTF8
        Assert-True ($registerText.Contains("import { worktreeShellDenyReason } from './core/worktree-shell-guard'")) 'register.ts 未匯入 worktreeShellDenyReason'
        Assert-True ($registerText.Contains("on('tool.call', { tool: ['Bash', 'PowerShell'] }")) 'register.ts 未在 tool.call 以 Bash 與 PowerShell 的 matcher 註冊'
        Assert-True ([regex]::Matches($registerText, "on\('classic\.PreToolUse'").Count -eq 1) 'classic.PreToolUse 註冊數不是 1'
    }

    Test-Case 'P02 hooks.json 不變：只列 register.ts 模組' {
        $hooks = Get-Content -LiteralPath $hooksJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-True (@($hooks.PSObject.Properties.Name).Count -eq 1 -and @($hooks.modules).Count -eq 1 -and $hooks.modules[0] -ceq './register.ts') 'hooks.json 內容不符'
    }

    Test-Case 'P03 host-guard.ts 不匯出 splitCommandSegments、splitSegmentTokens、tokenFileName（與基準 c59c206 相同）' {
        $hostGuardText = Get-Content -LiteralPath $hostGuardPath -Raw -Encoding UTF8
        foreach ($name in 'splitCommandSegments', 'splitSegmentTokens', 'tokenFileName') {
            Assert-True (-not $hostGuardText.Contains("export function $name")) "host-guard.ts 仍匯出 $name"
        }
    }

    Test-Case 'P04 worktree-shell-guard.ts 不含重導向、命令分類、heredoc 與變數的解析' {
        $coreText = Get-Content -LiteralPath $corePath -Raw -Encoding UTF8
        foreach ($name in 'findWriteTargets', 'tokenizeSegment', 'stringVariables', 'HEREDOC', 'HERE_STRING', 'splitCommandSegments') {
            Assert-True (-not $coreText.Contains($name)) "worktree-shell-guard.ts 仍含 $name"
        }
    }

    # 應拒絕：subagent（agent_id 非空）、cwd 在連結工作樹，命令全文出現主 checkout 內且不在本工作樹內的路徑。
    $denyCases = @(
        @{ Id = 'D01'; Tool = 'Bash'; Command = 'echo x > {M}\a.txt' }
        @{ Id = 'D02'; Tool = 'Bash'; Command = 'echo x >> {S}/a.txt' }
        @{ Id = 'D03'; Tool = 'Bash'; Command = 'echo x > {P}/a.txt' }
        @{ Id = 'D04'; Tool = 'Bash'; Command = 'echo x > {U}\A.TXT' }
        @{ Id = 'D05'; Tool = 'Bash'; Command = 'echo x > {S}\docs/a.txt' }
        @{ Id = 'D06'; Tool = 'Bash'; Command = 'ls {M}' }
        @{ Id = 'D07'; Tool = 'Bash'; Command = 'ls {S}' }
        @{ Id = 'D08'; Tool = 'Bash'; Command = 'cd {P}' }
        @{ Id = 'D09'; Tool = 'Bash'; Command = 'cat {S}/a.txt' }
        @{ Id = 'D10'; Tool = 'PowerShell'; Command = 'Get-Content {M}\a.txt' }
        @{ Id = 'D11'; Tool = 'PowerShell'; Command = 'Set-Content -Path {M}\a.txt -Value hi' }
        @{ Id = 'D12'; Tool = 'PowerShell'; Command = 'Write-Output ''{M}\a.txt''' }
        @{ Id = 'D13'; Tool = 'Bash'; Command = 'git commit -m "docs {S}/a.txt"' }
        @{ Id = 'D14'; Tool = 'Bash'; Command = "cat > {W}/x.sh <<'EOF'`necho {S}/y`nEOF" }
        @{ Id = 'D15'; Tool = 'Bash'; Command = "cat > {W}/x.sh <<EOF`necho {S}/y`nEOF" }
        @{ Id = 'D16'; Tool = 'Bash'; Command = "cat > {W}/x.sh <<\EOF`necho {S}/y`nEOF" }
        @{ Id = 'D17'; Tool = 'PowerShell'; Command = "`$c = @'`nit's a body > {M}\ignored`n'@`n`$c | Set-Content {W}\ok.md" }
        @{ Id = 'D18'; Tool = 'PowerShell'; Command = "`$c = @`"`nbody {M}\ignored`n`"@`n`$c | Set-Content {W}\ok.md" }
        @{ Id = 'D19'; Tool = 'Bash'; Command = 'cp {W}/a.txt {S}/b.txt 2>&1' }
        @{ Id = 'D20'; Tool = 'Bash'; Command = 'cp {W}/a.txt {S}/b.txt 2>/dev/null' }
        @{ Id = 'D21'; Tool = 'PowerShell'; Command = 'Copy-Item {W}\a.txt {M}\b.txt > $null' }
        @{ Id = 'D22'; Tool = 'Bash'; Command = '> {W}/out.log rm {S}/a.txt' }
        @{ Id = 'D23'; Tool = 'PowerShell'; Command = "`$p = '{M}\a.txt'; Set-Content `$p 'u'; `$p = '{W}\a.txt'" }
        @{ Id = 'D24'; Tool = 'PowerShell'; Command = "`$p = '{W}\a.txt'; Set-Content `$p 'u'; `$p = '{M}\a.txt'; Get-Content `$p" }
        @{ Id = 'D25'; Tool = 'Bash'; Command = 'echo x>{S}/a.txt' }
        @{ Id = 'D26'; Tool = 'Bash'; Command = 'echo "hi">>{S}/a.txt' }
        @{ Id = 'D27'; Tool = 'PowerShell'; Command = 'Add-Content -Value ''if ($ok) {'' -Path {M}\a.ps1' }
        @{ Id = 'D28'; Tool = 'Bash'; Command = 'cp --target-directory {S}/dir {W}/a.txt' }
        @{ Id = 'D29'; Tool = 'Bash'; Command = "cat > {W}/x.ps1 <<\EOF`n[IO.File]::WriteAllText('{M}\a.txt', 'x')`nEOF" }
        @{ Id = 'D30'; Tool = 'PowerShell'; Command = '[IO.File]::WriteAllText(''{M}\a.txt'', ''x'')' }
        @{ Id = 'D31'; Tool = 'PowerShell'; Command = 'Set-Content {W}\..\..\..\a.txt x' }
        @{ Id = 'D32'; Tool = 'Bash'; Command = 'echo x > {M}\..\main\a.txt' }
        @{ Id = 'D33'; Tool = 'Bash'; Command = 'echo x > {D}\\a.txt' }
        @{ Id = 'D34'; Tool = 'Bash'; Command = 'tar --file={S}/a.tar x' }
        @{ Id = 'D35'; Tool = 'Bash'; Command = 'cd /tmp; echo x > {S}/a.txt' }
        @{ Id = 'D36'; Tool = 'Bash'; Command = 'cp {S}/a.txt {W}/b.txt' }
        @{ Id = 'D37'; Tool = 'PowerShell'; Command = 'Copy-Item -Path {M}\a.txt -Destination {W}\b.txt' }
        @{ Id = 'D38'; Tool = 'PowerShell'; Command = 'Set-Content -Path {W}\a.txt -Value {M}\b.txt' }
        @{ Id = 'D39'; Tool = 'PowerShell'; Command = 'Get-Content {W}\a.txt | Set-Content {M}\b.txt' }
        @{ Id = 'D40'; Tool = 'PowerShell'; Command = '$null = New-Item -ItemType Directory {M}\x' }
        @{ Id = 'D41'; Tool = 'Bash'; Command = 'echo x >"{M}\a b.txt"' }
        @{ Id = 'D42'; Tool = 'Bash'; Command = 'echo {S}.' }
        @{ Id = 'D43'; Tool = 'Bash'; Command = 'echo {S}/' }
        @{ Id = 'D44'; Tool = 'Bash'; Command = 'cat file:///{S}/a.txt' }
        @{ Id = 'D45'; Tool = 'Bash'; Command = 'cat {S}2/a.txt {S}/b.txt' }
        @{ Id = 'D46'; Tool = 'Bash'; Command = 'echo x > {SW}/../../../a.txt' }
        @{ Id = 'D47'; Tool = 'Bash'; Command = 'cat {M}.bak/a.txt; cat {M}' }
    )
    foreach ($case in $denyCases) {
        $capturedCase = $case
        Test-Case ('{0} 拒絕：{1}' -f $capturedCase.Id, (Expand-Template $capturedCase.Command) -replace '\r?\n', ' / ') {
            Assert-Denied -InputText (New-HookInput -ToolName $capturedCase.Tool -Command (Expand-Template $capturedCase.Command) -Cwd $worktree)
        }
    }

    Test-Case 'D50 拒絕：cwd 在工作樹的子目錄' {
        Assert-Denied -InputText (New-HookInput -Command (Expand-Template 'echo x > {S}/a.txt') -Cwd $worktreeSub)
    }
    Test-Case 'D51 拒絕：連結工作樹位於主 checkout 之外（gitdir 為絕對路徑、CRLF 行尾）' {
        Assert-Denied -InputText (New-HookInput -Command (Expand-Template 'echo x > {S}/a.txt') -Cwd $outside)
    }
    Test-Case 'D52 拒絕：gitdir 為相對路徑' {
        Assert-Denied -InputText (New-HookInput -Command (Expand-Template 'echo x > {S}/a.txt') -Cwd $relative)
    }
    Test-Case 'D53 拒絕：命令含同在主 checkout 之下的另一個工作樹內的路徑' {
        Assert-Denied -InputText (New-HookInput -Command ('echo x > ' + $main.Replace('\', '/') + '/.claude/worktrees/other/a.txt') -Cwd $worktree)
    }
    Test-Case 'D54 拒絕：名稱以本工作樹名稱為前綴的相鄰工作樹（wt2）算其他工作樹' {
        $reason = Get-DenyReason -InputText (New-HookInput -Command (Expand-Template 'cat {W}2\a.txt') -Cwd $worktree)
        Assert-True ($reason.Contains('其他工作樹')) "缺少其他工作樹說明：$reason"
    }

    Test-Case 'D55 拒絕理由：命令含其他工作樹的路徑時寫明屬於其他工作樹，不建議工作樹內巢狀的 .claude/worktrees 路徑' {
        $reason = Get-DenyReason -InputText (New-HookInput -Command ('echo x > ' + $main.Replace('\', '/') + '/.claude/worktrees/other/a.txt') -Cwd $worktree)
        Assert-True ($reason.Contains('其他工作樹') -and $reason.Contains('連結工作樹')) "缺少其他工作樹說明：$reason"
        Assert-True ($reason.Contains('worktrees/other/a.txt')) "缺少命中的路徑：$reason"
        Assert-True (-not $reason.Contains('位於主 checkout')) "不應稱位於主 checkout：$reason"
        Assert-True (-not $reason.Contains('worktrees/wt/.claude')) "不應建議巢狀的 .claude/worktrees 路徑：$reason"
        Assert-True ($reason.Contains('停止並回報協調者')) "缺少停止回報說明：$reason"
    }

    Test-Case 'D56 拒絕理由：寫明連結工作樹、主 checkout、命中的路徑、對應路徑與停止回報' {
        $reason = Get-DenyReason -InputText (New-HookInput -Command (Expand-Template 'echo x > {M}\docs\a.txt') -Cwd $worktree)
        Assert-True ($reason.Contains('連結工作樹') -and $reason.Contains('主 checkout')) "缺少連結工作樹或主 checkout 說明：$reason"
        Assert-True ($reason.Contains((Expand-Template '{M}\docs\a.txt'))) "缺少命中的路徑：$reason"
        Assert-True ($reason.Contains('工作樹內的對應路徑') -and $reason.Contains(($worktree.Replace('\', '/') + '/docs/a.txt'))) "缺少工作樹內對應路徑的建議：$reason"
        Assert-True ($reason.Contains('停止並回報協調者') -and $reason.Contains('不要改用其他工具')) "缺少停止回報與不換方式重試的說明：$reason"
    }

    Test-Case 'D57 拒絕理由：命中主根本身時，對應路徑為工作樹根目錄' {
        $reason = Get-DenyReason -InputText (New-HookInput -Command (Expand-Template 'ls {M}') -Cwd $worktree)
        Assert-True ($reason.Contains('例如 ' + $worktree.Replace('\', '/') + '）')) "對應路徑不是工作樹根目錄：$reason"
    }

    Test-Case 'D58 拒絕理由：命中多個路徑時全部列出' {
        $reason = Get-DenyReason -InputText (New-HookInput -Command (Expand-Template 'cp {S}/a.txt {S}/b.txt') -Cwd $worktree)
        Assert-True ($reason.Contains('a.txt') -and $reason.Contains('b.txt')) "未列出全部命中的路徑：$reason"
    }

    Test-Case 'S01 淺層探針：違規輸入的 stdout 為單行純 ASCII、無 BOM、可解析的 deny JSON' {
        $result = Invoke-Hook -InputText (New-HookInput -Command (Expand-Template 'echo x > {M}\a.txt') -Cwd $worktree)
        $bytes = $result.Stdout
        Assert-True ($result.ExitCode -eq 0 -and $bytes.Length -gt 0) 'exit code 非 0 或 stdout 為空'
        Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191)) 'stdout 含 BOM'
        foreach ($byte in $bytes) { Assert-True ($byte -lt 128) 'stdout 含非 ASCII 位元組' }
        $outputText = [Text.Encoding]::ASCII.GetString($bytes)
        Assert-True (@($outputText.Trim() -split '\r?\n').Count -eq 1) 'stdout 不是單行'
        $parsed = $outputText | ConvertFrom-Json -ErrorAction Stop
        Assert-True ($parsed.hookSpecificOutput.hookEventName -ceq 'PreToolUse' -and $parsed.hookSpecificOutput.permissionDecision -ceq 'deny') 'hookEventName 或 permissionDecision 不符'
    }

    # 應放行。
    $allowCases = @(
        @{ Id = 'A01'; Tool = 'Bash'; Command = 'echo x > {S}/a.txt'; Cwd = $main; Note = 'cwd 在主 checkout（非連結工作樹）' }
        @{ Id = 'A02'; Tool = 'Bash'; Command = 'echo x > {S}/a.txt'; Cwd = $plain; Note = 'cwd 在一般 repo（.git 為目錄）' }
        @{ Id = 'A03'; Tool = 'Bash'; Command = 'echo x > {S}/a.txt'; Cwd = $submodule; Note = 'gitdir 不指向 worktrees（submodule）' }
        @{ Id = 'A04'; Tool = 'Bash'; Command = 'echo x > {S}/a.txt'; Cwd = $nonRepo; Note = 'cwd 不在任何 repo' }
        @{ Id = 'A05'; Tool = 'Bash'; Command = 'echo x > {S}/a.txt'; AgentId = ''; Note = '主執行緒（沒有 agent_id）' }
        @{ Id = 'A06'; Tool = 'Bash'; Command = 'echo x > {W}\a.txt'; Note = '只含本工作樹路徑（反斜線）' }
        @{ Id = 'A07'; Tool = 'Bash'; Command = 'cat {SW}/src/deep/a.txt'; Note = '只含本工作樹路徑（正斜線）' }
        @{ Id = 'A08'; Tool = 'Bash'; Command = 'cat {PW}/a.txt'; Note = '只含本工作樹路徑（/c/ 形式）' }
        @{ Id = 'A09'; Tool = 'Bash'; Command = 'cat {UW}\A.TXT'; Note = '只含本工作樹路徑（大寫）' }
        @{ Id = 'A10'; Tool = 'Bash'; Command = 'ls {W}'; Note = '本工作樹根目錄本身' }
        @{ Id = 'A11'; Tool = 'Bash'; Command = 'cp {SW}/a.txt {W}\b.txt 2>&1'; Note = '多個本工作樹路徑與重導向' }
        @{ Id = 'A12'; Tool = 'Bash'; Command = 'cat {M}2/a.txt'; Note = '相鄰名稱：<主根>2' }
        @{ Id = 'A13'; Tool = 'Bash'; Command = 'cat {S}-old/a.txt'; Note = '相鄰名稱：<主根>-old' }
        @{ Id = 'A14'; Tool = 'Bash'; Command = 'cat {S}.bak/a.txt'; Note = '相鄰名稱：<主根>.bak' }
        @{ Id = 'A15'; Tool = 'Bash'; Command = 'cat {P}_x/a.txt'; Note = '相鄰名稱：/c/ 形式的 <主根>_x' }
        @{ Id = 'A16'; Tool = 'Bash'; Command = 'echo x > a.txt'; Note = '相對路徑' }
        @{ Id = 'A17'; Tool = 'Bash'; Command = 'echo x > ..\..\a.txt'; Note = '以 .. 組成的相對路徑' }
        @{ Id = 'A18'; Tool = 'Bash'; Command = "p='{T}'; echo x > `$p/main/a.txt"; Note = 'Bash 變數組成的路徑（已知限制，放行）' }
        @{ Id = 'A19'; Tool = 'PowerShell'; Command = "`$p = Join-Path '{T}' 'main'; Set-Content `"`$p\a.txt`" x"; Note = 'PowerShell 變數組成的路徑（已知限制，放行）' }
        @{ Id = 'A20'; Tool = 'PowerShell'; Command = "Set-Content ('{T}' + '\main\a.txt') x"; Note = '字串連接組成的路徑（已知限制，放行）' }
        @{ Id = 'A21'; Tool = 'Bash'; Command = 'echo x > /tmp/a.txt'; Note = '非磁碟機路徑' }
        @{ Id = 'A22'; Tool = 'Bash'; Command = 'echo x > {T}\other\a.txt'; Note = '與主根無關的磁碟機路徑' }
        @{ Id = 'A23'; Tool = 'Bash'; Command = 'cat {T}\a.txt'; Note = '主根的上層目錄' }
        @{ Id = 'A24'; Tool = 'Bash'; Command = 'echo x > {M}\..\other\a.txt'; Note = '經 .. 折疊後離開主根' }
        @{ Id = 'A25'; Tool = 'Bash'; Command = "cat > {W}/x.ps1 <<\EOF`n[IO.File]::WriteAllText('{W}\a.txt', 'x')`nEOF"; Note = '外部 F-007：<<\EOF heredoc 寫入本工作樹，本文只含本工作樹路徑' }
        @{ Id = 'A26'; Tool = 'Bash'; Command = "cat > {W}/x.sh <<'EOF'`necho hi`nEOF"; Note = 'heredoc 本文不含路徑' }
        @{ Id = 'A27'; Tool = 'PowerShell'; Command = "`$c = @'`nbody text`n'@`n`$c | Set-Content {W}\ok.md"; Note = 'here-string 本文不含路徑' }
        @{ Id = 'A28'; Tool = 'PowerShell'; Command = "`$p = '{W}\a.txt'`nSet-Content `$p x"; Note = '變數指定為本工作樹路徑' }
        @{ Id = 'A29'; Tool = 'Bash'; Command = '   '; Note = '空白命令' }
        @{ Id = 'A30'; Tool = 'Bash'; Command = 'git status'; Note = '一般命令' }
    )
    foreach ($case in $allowCases) {
        $capturedCase = $case
        Test-Case ('{0} 放行：{1}' -f $capturedCase.Id, $capturedCase.Note) {
            $cwd = if ($capturedCase.ContainsKey('Cwd')) { $capturedCase.Cwd } else { $worktree }
            $agentId = if ($capturedCase.ContainsKey('AgentId')) { $capturedCase.AgentId } else { 'agent-1' }
            Assert-Allowed -InputText (New-HookInput -ToolName $capturedCase.Tool -Command (Expand-Template $capturedCase.Command) -Cwd $cwd -AgentId $agentId)
        }
    }

    Test-Case 'A40 放行：agent_id 為空字串' {
        Assert-Allowed -InputText ('{"tool_name":"Bash","tool_input":{"command":"echo x > ' + $mainSlashForm + '/a.txt"},"cwd":"' + $worktree.Replace('\', '\\') + '","agent_id":""}')
    }
    Test-Case 'A41 放行：tool_name 不是 Bash 或 PowerShell' {
        Assert-Allowed -InputText (New-HookInput -ToolName 'Edit' -Command (Expand-Template 'echo x > {S}/a.txt') -Cwd $worktree)
    }
    Test-Case 'A42 放行：缺少 cwd' {
        Assert-Allowed -InputText ('{"tool_name":"Bash","tool_input":{"command":"echo x > ' + $mainSlashForm + '/a.txt"},"agent_id":"agent-1"}')
    }
    Test-Case 'A43 放行：stdin 為損毀 JSON 或空' {
        Assert-Allowed -InputText '{"tool_name":"Bash","tool_input":{'
        Assert-Allowed -InputText ''
    }
    Test-Case 'A44 放行：cwd 不存在的路徑' {
        Assert-Allowed -InputText (New-HookInput -Command (Expand-Template 'echo x > {S}/a.txt') -Cwd (Join-Path $tempRoot 'missing\dir'))
    }
    Test-Case 'A45 放行：command 型別不是字串' {
        Assert-Allowed -InputText ('{"tool_name":"Bash","tool_input":{"command":123},"cwd":"' + $worktree.Replace('\', '\\') + '","agent_id":"agent-1"}')
    }
}
finally {
    if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Output ("PASSED {0} FAILED {1}" -f $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
