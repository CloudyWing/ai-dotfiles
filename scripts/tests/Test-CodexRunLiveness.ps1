#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
$scriptsRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'codex-run-fixtures\TestHelpers.ps1')
. (Join-Path $scriptsRoot 'run-common\15-liveness.ps1')

$started = New-Object 'System.Collections.Generic.List[System.Diagnostics.Process]'

function Start-SleepProcess {
    # 以隱藏視窗啟動一個會睡眠 300 秒的 pwsh，登記後由 finally 統一終止。
    $process = Start-Process -FilePath 'pwsh' -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep 300') -PassThru -WindowStyle Hidden
    $started.Add($process)
    return $process
}

function Stop-TestProcess {
    param([Parameter(Mandatory)][System.Diagnostics.Process]$Process)

    try { $Process.Kill($true) } catch { $null = $_ }
    $null = $Process.WaitForExit(10000)
}

function New-TestProcessesRecord {
    param([object]$Owner = $null, [object]$Child = $null, [string]$Machine = [Environment]::MachineName)

    return [ordered]@{
        machine = $Machine
        owner = $Owner
        child = $Child
        capture_error = $null
    }
}

try {
    $now = [DateTime]::UtcNow

    # ---------- L01 自身行程識別 ----------
    Test-Case L01 {
        $identity = Get-RunProcessIdentity -ProcessId $PID
        $self = Get-Process -Id $PID
        Assert-Equal $self.Id $identity['pid']
        Assert-Equal $self.ProcessName $identity['name']
        Assert-Equal $self.StartTime.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture) $identity['start_utc']
        $byObject = Get-RunProcessIdentity -Process $self
        Assert-Equal $identity['start_utc'] $byObject['start_utc']
        Assert-Equal $null (Get-RunProcessIdentity -ProcessId 2147483000)
    }

    # ---------- L02 存活行程判為 alive ----------
    $alive = Start-SleepProcess
    $aliveIdentity = $null
    for ($attempt = 0; $attempt -lt 50 -and $null -eq $aliveIdentity; $attempt++) {
        $aliveIdentity = Get-RunProcessIdentity -ProcessId $alive.Id
        if ($null -eq $aliveIdentity) { Start-Sleep -Milliseconds 100 }
    }
    Test-Case L02 {
        Assert-True ($null -ne $aliveIdentity) '存活行程取不到識別'
        Assert-Equal 'alive' (Test-RunProcessAlive -Identity $aliveIdentity)
        Assert-Equal 'alive' (Test-RunProcessAlive -Identity ([pscustomobject]$aliveIdentity))
    }

    # ---------- L03 已終止行程判為 gone ----------
    $doomed = Start-SleepProcess
    $doomedIdentity = $null
    for ($attempt = 0; $attempt -lt 50 -and $null -eq $doomedIdentity; $attempt++) {
        $doomedIdentity = Get-RunProcessIdentity -ProcessId $doomed.Id
        if ($null -eq $doomedIdentity) { Start-Sleep -Milliseconds 100 }
    }
    Stop-TestProcess -Process $doomed
    Test-Case L03 {
        Assert-True ($null -ne $doomedIdentity) '行程在終止前取不到識別'
        Assert-Equal 'gone' (Test-RunProcessAlive -Identity $doomedIdentity)
    }

    # ---------- L04 PID 重用防護與容差邊界 ----------
    Test-Case L04 {
        $recorded = [DateTime]::Parse($aliveIdentity['start_utc'], [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
        foreach ($offset in @(3600.0, -3600.0)) {
            $shifted = [ordered]@{ pid = $aliveIdentity['pid']; name = $aliveIdentity['name']; start_utc = $recorded.AddSeconds($offset).ToString('o', [Globalization.CultureInfo]::InvariantCulture) }
            Assert-Equal 'gone' (Test-RunProcessAlive -Identity $shifted) ('偏移 ' + $offset + ' 秒應判為 gone（PID 重用）')
        }
        foreach ($offset in @(0.5, -0.5)) {
            $shifted = [ordered]@{ pid = $aliveIdentity['pid']; name = $aliveIdentity['name']; start_utc = $recorded.AddSeconds($offset).ToString('o', [Globalization.CultureInfo]::InvariantCulture) }
            Assert-Equal 'alive' (Test-RunProcessAlive -Identity $shifted) ('偏移 ' + $offset + ' 秒在容差內應判為 alive')
        }
        $edge = [ordered]@{ pid = $aliveIdentity['pid']; start_utc = $recorded.AddSeconds(1.5).ToString('o', [Globalization.CultureInfo]::InvariantCulture) }
        Assert-Equal 'gone' (Test-RunProcessAlive -Identity $edge) '偏移 1.5 秒超過容差應判為 gone'
    }

    # ---------- L05 unknown ----------
    Test-Case L05 {
        Assert-Equal 'unknown' (Test-RunProcessAlive -Identity $null) '識別為 null'
        Assert-Equal 'unknown' (Test-RunProcessAlive -Identity ([ordered]@{ pid = 0; start_utc = $aliveIdentity['start_utc'] })) 'pid 為 0'
        Assert-Equal 'unknown' (Test-RunProcessAlive -Identity ([ordered]@{ pid = -5; start_utc = $aliveIdentity['start_utc'] })) 'pid 為負數'
        Assert-Equal 'unknown' (Test-RunProcessAlive -Identity ([ordered]@{ pid = [string]$aliveIdentity['pid']; start_utc = $aliveIdentity['start_utc'] })) 'pid 為字串'
        Assert-Equal 'unknown' (Test-RunProcessAlive -Identity ([ordered]@{ pid = $aliveIdentity['pid']; start_utc = 'not-a-time' })) 'start_utc 無法解析'
        Assert-Equal 'unknown' (Test-RunProcessAlive -Identity ([ordered]@{ pid = $aliveIdentity['pid'] })) '缺少 start_utc'
        Assert-Equal 'unknown' (Test-RunProcessAlive -Identity ([ordered]@{ start_utc = $aliveIdentity['start_utc'] })) '缺少 pid'
        $other = New-TestProcessesRecord -Owner ([ordered]@{ role = 'entry'; pid = $aliveIdentity['pid']; name = 'pwsh'; start_utc = $aliveIdentity['start_utc'] }) -Machine 'SOME-OTHER-MACHINE'
        $liveness = Get-RunProcessesLiveness -Processes $other
        Assert-Equal 'unknown' $liveness.Owner 'machine 不同'
        Assert-Equal $null $liveness.Child
        $sameMachine = New-TestProcessesRecord -Owner ([ordered]@{ role = 'entry'; pid = $aliveIdentity['pid']; name = 'pwsh'; start_utc = $aliveIdentity['start_utc'] }) -Machine ([Environment]::MachineName.ToLowerInvariant())
        Assert-Equal 'alive' (Get-RunProcessesLiveness -Processes $sameMachine).Owner 'machine 大小寫不同仍視為同一台'
        Assert-Equal 'unknown' (Get-RunProcessesLiveness -Processes ([ordered]@{ owner = $aliveIdentity })).Owner '缺少 machine'
        Assert-Equal 'unknown' (Get-RunProcessesLiveness -Processes 'text').Owner 'processes 型別錯誤'
        Assert-Equal 'unknown' (Get-RunProcessesLiveness -Processes $null).Owner 'processes 為 null'
    }
    Test-Case L05-denied {
        # 行程存在但 StartTime 不可讀（權限不足）：以重新定義快照函式注入。
        function Get-RunProcessSnapshot { param([int]$ProcessId) [pscustomobject]@{ Status = 'denied'; StartUtc = $null } }
        Assert-Equal 'unknown' (Test-RunProcessAlive -Identity $aliveIdentity)
        $record = New-TestProcessesRecord -Owner ([ordered]@{ role = 'entry'; pid = $aliveIdentity['pid']; name = 'pwsh'; start_utc = $aliveIdentity['start_utc'] })
        $state = Get-RunRecordState -Result $null -Processes $record -StartedUtc $now.AddHours(-5) -NowUtc $now -LastActivityUtc $now.AddHours(-30) -AbandonAfterSeconds 86400
        Assert-Equal 'abandoned' $state.State 'unknown 走既有時限判定，不判 pending'
        Assert-Equal 'unknown' $state.OwnerLiveness
    }
    Test-Case L05-missing {
        function Get-RunProcessSnapshot { param([int]$ProcessId) [pscustomobject]@{ Status = 'missing'; StartUtc = $null } }
        Assert-Equal 'gone' (Test-RunProcessAlive -Identity $aliveIdentity)
    }

    # ---------- L06 Get-RunRecordState 狀態表 ----------
    $goneOwner = [ordered]@{ role = 'entry'; pid = $doomedIdentity['pid']; name = $doomedIdentity['name']; start_utc = $doomedIdentity['start_utc'] }
    $aliveOwner = [ordered]@{ role = 'entry'; pid = $aliveIdentity['pid']; name = $aliveIdentity['name']; start_utc = $aliveIdentity['start_utc'] }
    Test-Case L06 {
        # ended
        $ended = Get-RunRecordState -Result 'success' -Processes (New-TestProcessesRecord -Owner $goneOwner) -StartedUtc $now.AddHours(-1) -NowUtc $now
        Assert-Equal 'ended' $ended.State
        Assert-Equal $null $ended.OwnerLiveness
        Assert-Equal $null $ended.ChildLiveness
        foreach ($result in @('failed', 'rejected')) { Assert-Equal 'ended' (Get-RunRecordState -Result $result -Processes $null -StartedUtc $now -NowUtc $now).State }

        # owner 消失且 child 存活：pending，距最後活動 25 小時仍為 pending
        $childAlive = New-TestProcessesRecord -Owner $goneOwner -Child $aliveOwner
        $pendingAlive = Get-RunRecordState -Result $null -Processes $childAlive -StartedUtc $now.AddHours(-26) -NowUtc $now -LastActivityUtc $now.AddHours(-25) -AbandonAfterSeconds 86400
        Assert-Equal 'pending' $pendingAlive.State
        Assert-Equal 'gone' $pendingAlive.OwnerLiveness
        Assert-Equal 'alive' $pendingAlive.ChildLiveness

        # owner 消失、child 已消失：與無 child 相同，25 小時為 abandoned
        $childGone = New-TestProcessesRecord -Owner $goneOwner -Child ([ordered]@{ pid = $doomedIdentity['pid']; name = 'cmd'; start_utc = $doomedIdentity['start_utc'] })
        $goneState = Get-RunRecordState -Result $null -Processes $childGone -StartedUtc $now.AddHours(-26) -NowUtc $now -LastActivityUtc $now.AddHours(-25) -AbandonAfterSeconds 86400
        Assert-Equal 'abandoned' $goneState.State
        Assert-Equal 'gone' $goneState.ChildLiveness

        # owner 消失、無 child：25 小時 abandoned，23 小時 pending
        $noChild = New-TestProcessesRecord -Owner $goneOwner
        $abandoned = Get-RunRecordState -Result $null -Processes $noChild -StartedUtc $now.AddHours(-26) -NowUtc $now -LastActivityUtc $now.AddHours(-25) -AbandonAfterSeconds 86400
        Assert-Equal 'abandoned' $abandoned.State
        Assert-Equal $null $abandoned.ChildLiveness
        $pending = Get-RunRecordState -Result $null -Processes $noChild -StartedUtc $now.AddHours(-26) -NowUtc $now -LastActivityUtc $now.AddHours(-23) -AbandonAfterSeconds 86400
        Assert-Equal 'pending' $pending.State
        Assert-Equal 'gone' $pending.OwnerLiveness
        Assert-Equal $null $pending.ChildLiveness

        # owner 存活或 unknown：沿用 overdue 與 running
        foreach ($processes in @((New-TestProcessesRecord -Owner $aliveOwner), $null, (New-TestProcessesRecord -Owner $aliveOwner -Machine 'OTHER-PC'))) {
            $overdue = Get-RunRecordState -Result $null -Processes $processes -StartedUtc $now.AddHours(-2) -NowUtc $now -LastActivityUtc $now.AddHours(-2) -LimitSeconds 1860 -SilenceSeconds 60 -AbandonAfterSeconds 86400
            Assert-Equal 'overdue' $overdue.State
            $running = Get-RunRecordState -Result $null -Processes $processes -StartedUtc $now.AddHours(-2) -NowUtc $now -LastActivityUtc $now.AddSeconds(-10) -LimitSeconds 1860 -SilenceSeconds 60 -AbandonAfterSeconds 86400
            Assert-Equal 'running' $running.State
            $young = Get-RunRecordState -Result $null -Processes $processes -StartedUtc $now.AddSeconds(-100) -NowUtc $now -LastActivityUtc $now.AddSeconds(-100) -LimitSeconds 1860 -SilenceSeconds 60 -AbandonAfterSeconds 86400
            Assert-Equal 'running' $young.State
            $old = Get-RunRecordState -Result $null -Processes $processes -StartedUtc $now.AddHours(-30) -NowUtc $now -LastActivityUtc $now.AddHours(-30) -LimitSeconds 1860 -SilenceSeconds 60 -AbandonAfterSeconds 86400
            Assert-Equal 'abandoned' $old.State
        }
        Assert-Equal 'alive' (Get-RunRecordState -Result $null -Processes (New-TestProcessesRecord -Owner $aliveOwner) -StartedUtc $now.AddHours(-2) -NowUtc $now).OwnerLiveness

        # 省略時限參數時不出現 overdue 與 abandoned
        $noLimit = Get-RunRecordState -Result $null -Processes (New-TestProcessesRecord -Owner $aliveOwner) -StartedUtc $now.AddHours(-100) -NowUtc $now
        Assert-Equal 'running' $noLimit.State
        $noAbandon = Get-RunRecordState -Result $null -Processes $null -StartedUtc $now.AddHours(-100) -NowUtc $now -LastActivityUtc $now.AddHours(-100)
        Assert-Equal 'running' $noAbandon.State
        $onlyLimit = Get-RunRecordState -Result $null -Processes $null -StartedUtc $now.AddHours(-100) -NowUtc $now -LimitSeconds 100
        Assert-Equal 'running' $onlyLimit.State
    }

    # ---------- L07 祖先走查 ----------
    function New-TestTableRow {
        param([int]$ProcessId, [int]$ParentProcessId, [string]$Name, [DateTime]$Created)
        return [pscustomobject]@{ Pid = $ProcessId; ParentPid = $ParentProcessId; Name = $Name; CreatedUtc = $Created }
    }
    Test-Case L07-nearest {
        $base = [DateTime]::UtcNow.AddHours(-5)
        $rows = @(
            (New-TestTableRow 900001 900002 'pwsh.exe' $base.AddMinutes(30)),
            (New-TestTableRow 900002 $alive.Id 'cmd.exe' $base.AddMinutes(20)),
            (New-TestTableRow $alive.Id 900004 'Claude.exe' $base.AddMinutes(10)),
            (New-TestTableRow 900004 900005 'claude.exe' $base.AddMinutes(5)),
            (New-TestTableRow 900005 0 'explorer.exe' $base)
        )
        function Get-RunProcessTable { return $rows }
        $found = Find-RunHostProcess -Name 'claude' -StartProcessId 900001
        Assert-Equal $null $found.Error
        Assert-Equal $alive.Id $found.Identity['pid'] '取最近的同名祖先，不取較遠的同名行程'
        $chain = @(Get-RunAncestorChain -StartProcessId 900001)
        Assert-Equal @($alive.Id, 900004, 900005) @($chain | Select-Object -Skip 1 | ForEach-Object { $_.Pid }) '祖先由近到遠'
        Assert-Equal 900002 $chain[0].Pid
        $withExe = Find-RunHostProcess -Name 'Claude.exe' -StartProcessId 900001
        Assert-Equal $alive.Id $withExe.Identity['pid'] '名稱含 .exe 與大小寫不同仍相符'
    }
    Test-Case L07-newer-parent {
        $base = [DateTime]::UtcNow.AddHours(-5)
        $rows = @(
            (New-TestTableRow 900001 900002 'pwsh.exe' $base.AddMinutes(30)),
            (New-TestTableRow 900002 900003 'cmd.exe' $base.AddMinutes(60)),
            (New-TestTableRow 900003 0 'claude.exe' $base)
        )
        function Get-RunProcessTable { return $rows }
        $found = Find-RunHostProcess -Name 'claude' -StartProcessId 900001
        Assert-Equal $null $found.Identity
        Assert-True (-not [string]::IsNullOrWhiteSpace($found.Error)) '父行程較晚建立時 Error 不得為空'
        Assert-True ($found.Error.Contains('重用')) 'Error 說明 PID 可能已被重用'
        Assert-Equal 0 @(Get-RunAncestorChain -StartProcessId 900001).Count '父行程較晚建立時鏈在該處停止'
    }
    Test-Case L07-depth {
        $base = [DateTime]::UtcNow.AddHours(-5)
        $rows = New-Object 'System.Collections.Generic.List[object]'
        $length = 40
        for ($level = 0; $level -lt $length; $level++) {
            $name = if ($level -eq 35) { 'claude.exe' } else { 'node.exe' }
            $rows.Add((New-TestTableRow (800000 + $level) $(if ($level -eq $length - 1) { 0 } else { 800000 + $level + 1 }) $name $base.AddMinutes(-$level)))
        }
        function Get-RunProcessTable { return $rows.ToArray() }
        Assert-Equal 32 @(Get-RunAncestorChain -StartProcessId 800000).Count '最多走查 32 層'
        $found = Find-RunHostProcess -Name 'claude' -StartProcessId 800000
        Assert-Equal $null $found.Identity '第 35 層的同名行程超出深度上限'
        Assert-True ($found.Error.Contains('32')) 'Error 說明深度上限'
    }
    Test-Case L07-no-match {
        $base = [DateTime]::UtcNow.AddHours(-5)
        $rows = @(
            (New-TestTableRow 900001 900002 'pwsh.exe' $base.AddMinutes(30)),
            (New-TestTableRow 900002 0 'cmd.exe' $base)
        )
        function Get-RunProcessTable { return $rows }
        $found = Find-RunHostProcess -Name 'claude' -StartProcessId 900001
        Assert-Equal $null $found.Identity
        Assert-True (-not [string]::IsNullOrWhiteSpace($found.Error)) '沒有同名祖先時 Error 不得為空'
    }
    Test-Case L07-table-failure {
        function Get-RunProcessTable { throw 'CIM 查詢失敗測試' }
        $found = Find-RunHostProcess -Name 'claude' -StartProcessId 900001
        Assert-Equal $null $found.Identity
        Assert-True ($found.Error.Contains('CIM 查詢失敗測試')) 'Error 帶出行程表錯誤'
    }
    Test-Case L07-real-table {
        $parentId = [int](Get-CimInstance -ClassName Win32_Process -Filter ('ProcessId=' + $PID) -Property ParentProcessId).ParentProcessId
        $chain = @(Get-RunAncestorChain -StartProcessId $PID)
        if ($parentId -gt 0 -and $chain.Count -gt 0) { Assert-Equal $parentId $chain[0].Pid '第一個祖先是父行程' }
        foreach ($ancestor in $chain) { Assert-True ($ancestor.Pid -ne $PID) '祖先不含自身' }
    }

    # ---------- L08 processes 紀錄與兩種讀法 ----------
    Test-Case L08 {
        $record = New-RunProcessesRecord -OwnerRole 'entry' -Owner $aliveIdentity -CaptureError $null
        Assert-Equal ([Environment]::MachineName) $record['machine']
        Assert-Equal 'entry' $record['owner']['role']
        Assert-Equal $aliveIdentity['pid'] $record['owner']['pid']
        Assert-Equal $null $record['child']
        Assert-Equal $null $record['capture_error']
        $missing = New-RunProcessesRecord -OwnerRole 'claude-host' -Owner $null -CaptureError '找不到宿主'
        Assert-Equal $null $missing['owner']
        Assert-Equal '找不到宿主' $missing['capture_error']
        Assert-Equal 'unknown' (Get-RunProcessesLiveness -Processes $missing).Owner

        # JSON 往返：ConvertFrom-Json 預設把 start_utc 轉成 DateTime，-AsHashtable 同樣；兩種讀法都要判為 alive。
        $json = ConvertTo-Json -InputObject $record -Depth 6
        $asObject = ConvertFrom-Json -InputObject $json
        $asTable = ConvertFrom-Json -InputObject $json -AsHashtable
        Assert-Equal 'alive' (Get-RunProcessesLiveness -Processes $asObject).Owner 'pscustomobject 讀法'
        Assert-Equal 'alive' (Get-RunProcessesLiveness -Processes $asTable).Owner 'hashtable 讀法'
    }
}
finally {
    foreach ($process in $started) { Stop-TestProcess -Process $process }
    $exitCode = Complete-TestRun
}
exit $exitCode
