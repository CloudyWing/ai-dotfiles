#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)

$repositoryRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$register = Join-Path $repositoryRoot 'scripts\Register-InstallApproval.ps1'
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

function Invoke-Register {
    param([string]$Directory, [string[]]$Arguments)
    Push-Location -LiteralPath $Directory
    try {
        $output = (& pwsh -NoProfile -File $register @Arguments 2>&1 | ForEach-Object { "$_" }) -join "`n"
        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
    }
    finally { Pop-Location }
}

function Get-Entry {
    return @(([IO.File]::ReadAllText($script:listPath) | ConvertFrom-Json).entries)
}

function Write-TestFile {
    param([string]$Path, [string]$Content)
    [void](New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force)
    [IO.File]::WriteAllText($Path, $Content, (New-Object Text.UTF8Encoding($false)))
}

$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('ia-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$savedEnvironment = @{}
foreach ($name in @('LOCALAPPDATA', 'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM', 'GIT_CEILING_DIRECTORIES')) { $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name) }
try {
    [void](New-Item -ItemType Directory -Path (Join-Path $tempRoot 'local') -Force)
    Write-TestFile (Join-Path $tempRoot 'gitconfig') "[user]`n`tname = test`n`temail = test@example.invalid`n"
    $env:LOCALAPPDATA = Join-Path $tempRoot 'local'
    $env:GIT_CONFIG_GLOBAL = Join-Path $tempRoot 'gitconfig'
    $env:GIT_CONFIG_NOSYSTEM = '1'
    $env:GIT_CEILING_DIRECTORIES = $tempRoot
    $script:listPath = Join-Path $env:LOCALAPPDATA 'ai-agents\install-approvals.json'
    $work = Join-Path $tempRoot 'work'
    $linked = Join-Path $tempRoot 'linked'
    $plain = Join-Path $tempRoot 'plain'
    [void](New-Item -ItemType Directory -Path $plain)
    & git init -q -b main $work
    & git -C $work commit -q --allow-empty -m 'first'
    & git -C $work worktree add -q --detach $linked
    $item = 'nuget|Dapper|2.1.66|default'

    Test-Case 'I01 格式不合法時結束碼 1 且不寫清單' {
        foreach ($value in @('nuget|Dapper|2.1.66', 'brew|x|1.0|default', 'npm|vue|^3.5|default', 'npm|vue|latest|default', 'npm||1.0.0|default', ';')) {
            $result = Invoke-Register $work @('-Items', $value)
            Assert-True ($result.ExitCode -eq 1) "[$value] 結束碼 $($result.ExitCode)：$($result.Output)"
        }
        Assert-True (-not (Test-Path -LiteralPath $script:listPath)) '不應建立清單'
    }

    Test-Case 'I02 找不到線或線已結案時結束碼 1' {
        $result = Invoke-Register $work @('-Items', $item, '-Line', 'missing-line')
        Assert-True ($result.ExitCode -eq 1 -and $result.Output.Contains('missing-line')) "$($result.ExitCode) $($result.Output)"
        Write-TestFile (Join-Path $work '.local\ai-sessions\handoff\done-line\line.json') '{}'
        Write-TestFile (Join-Path $work '.local\ai-sessions\report\done-line\closure-report.md') 'done'
        $closed = Invoke-Register $work @('-Items', $item, '-Line', 'done-line')
        Assert-True ($closed.ExitCode -eq 1) "$($closed.ExitCode) $($closed.Output)"
    }

    Test-Case 'I03 連結工作樹登記的索引鍵與主工作樹相同，線可在任一工作樹' {
        Write-TestFile (Join-Path $work '.local\ai-sessions\handoff\demo\line.json') '{}'
        $result = Invoke-Register $linked @('-Items', "$item;npm|vue|remove|default", '-Line', 'demo')
        Assert-True ($result.ExitCode -eq 0) "$($result.ExitCode) $($result.Output)"
        $entry = (Get-Entry)[-1]
        $expected = (& git -C $work rev-parse --path-format=absolute --git-common-dir).Replace('\', '/').ToLowerInvariant()
        Assert-True ($entry.key -ceq $expected) "$($entry.key) 不等於 $expected"
        Assert-True ($entry.line -ceq 'demo' -and @($entry.items).Count -eq 2 -and $entry.closureReport.EndsWith('report\demo\closure-report.md')) ($entry | ConvertTo-Json -Depth 4)
    }

    Test-Case 'I04 非 Git 目錄用目錄的絕對路徑' {
        $result = Invoke-Register $plain @('-Items', $item)
        Assert-True ($result.ExitCode -eq 0) $result.Output
        Assert-True ((Get-Entry)[-1].key -ceq $plain.Replace('\', '/').ToLowerInvariant()) (Get-Entry)[-1].key
    }

    Test-Case 'I05 寫入時移除已失效的項目' {
        $document = [ordered]@{ entries = @(
                [ordered]@{ key = 'old'; line = $null; lineJson = $null; closureReport = $null; createdAt = [DateTimeOffset]::Now.AddHours(-25).ToString('o'); items = @() }
                [ordered]@{ key = 'fresh'; line = $null; lineJson = $null; closureReport = $null; createdAt = [DateTimeOffset]::Now.AddHours(-23).ToString('o'); items = @() }
                [ordered]@{ key = 'gone'; line = 'x'; lineJson = (Join-Path $tempRoot 'none\line.json'); closureReport = $null; createdAt = [DateTimeOffset]::Now.ToString('o'); items = @() }) }
        Write-TestFile $script:listPath (ConvertTo-Json -InputObject $document -Depth 5)
        $result = Invoke-Register $plain @('-Items', $item)
        Assert-True ($result.ExitCode -eq 0) $result.Output
        $keys = @(Get-Entry | ForEach-Object { $_.key })
        Assert-True ($keys.Count -eq 2 -and $keys[0] -ceq 'fresh') ($keys -join ',')
    }

    Test-Case 'I06 清單損毀時改名為 .bad 並重建' {
        Write-TestFile $script:listPath '{ not json'
        $result = Invoke-Register $plain @('-Items', $item)
        Assert-True ($result.ExitCode -eq 0 -and (Test-Path -LiteralPath "$($script:listPath).bad")) $result.Output
        Assert-True (@(Get-Entry).Count -eq 1) '重建後應只有本次項目'
    }

    Test-Case 'I07 清單被占用超過 5 秒時結束碼 2' {
        $lock = [IO.File]::Open("$($script:listPath).lock", [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        try {
            $result = Invoke-Register $plain @('-Items', $item)
            Assert-True ($result.ExitCode -eq 2) "$($result.ExitCode) $($result.Output)"
        }
        finally { $lock.Dispose() }
    }

    Test-Case 'I08 單一項目的 items 仍是陣列（F-010）' {
        $result = Invoke-Register $plain @('-Items', $item)
        Assert-True ($result.ExitCode -eq 0) $result.Output
        Assert-True ([IO.File]::ReadAllText($script:listPath) -cmatch '"items":\s*\[') ([IO.File]::ReadAllText($script:listPath))
    }

    Test-Case 'I09 帶帳號密碼或查詢字串的來源不寫清單，輸出不含憑證（F-002）' {
        $before = [IO.File]::ReadAllText($script:listPath)
        foreach ($value in @('pip|demo|1.0.0|https://someone:s3cret@example.invalid/simple', 'pip|demo|1.0.0|https://example.invalid/simple?token=s3cret',
                'npm|https://s3cret@example.invalid/demo.tgz|1.0.0|default', 'pip|demo|https://someone:s3cret@example.invalid')) {
            $result = Invoke-Register $plain @('-Items', $value)
            Assert-True ($result.ExitCode -eq 1 -and $result.Output.Contains('example.invalid') -and -not $result.Output.Contains('s3cret')) "$($result.ExitCode) $($result.Output)"
        }
        Assert-True ([IO.File]::ReadAllText($script:listPath) -ceq $before) '清單被改寫'
    }
}
finally {
    foreach ($name in $savedEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name]) }
    if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Output ('TOTAL passed={0} failed={1}' -f $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
