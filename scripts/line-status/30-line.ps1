#Requires -Version 7.0
# 線狀態彙整的線記錄與交接檢查點摘要函式。只定義函式，不單獨執行；由 Get-LineStatus.ps1 依檔名排序 dot-source，
# 使用同一次載入的其他 line-status 函式，以及 Get-LineStatus.ps1 設定的 $script: 狀態。

function Get-NextStepSummary {
    param([AllowEmptyCollection()][string[]]$Parts)

    foreach ($part in $Parts) {
        # 判定行只接受新格式「[派工] 」與舊格式「[派工判定: 」開頭，一般敘述即使以「派工判定」起頭也不略過。
        $lead = $part -replace '^\s*(?:\d+[.、)）]\s*)?', ''
        if ($lead -match '^`?\[(?:派工\] |派工判定: )') { continue }
        $value = $part -replace '^[`\[\s]+', '' -replace '^\d+[.、)）]\s*', ''
        if ($value -match '^(Developer 派工|P\d+[=＝:：])') { continue }
        $value = ($value -replace '\s+', ' ').Trim()
        if (-not $value) { continue }
        $end = $value.IndexOf('。')
        if ($end -ge 0) { $value = $value.Substring(0, $end + 1) }
        if ($value.Length -gt 160) { $value = $value.Substring(0, 159) + '…' }
        return $value
    }
    return $null
}

function Get-CheckpointSummary {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $summary = [ordered]@{
        Path            = $Path
        Type            = $null
        NextStop        = $null
        NextStepSummary = $null
        UpdatedUtc      = $null
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }

    $summary.UpdatedUtc = (Get-Item -LiteralPath $Path).LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $lines = @(Get-Content -LiteralPath $Path -Encoding UTF8)

    foreach ($line in $lines) {
        if ($line -match '^\s*-\s*檢查點類型[：:]\s*(.+)$') {
            $summary.Type = $Matches[1].Replace('`', '').Trim()
            break
        }
        if ($line -match '^\s*\|\s*檢查點類型\s*\|\s*(.+?)\s*\|\s*$') {
            $summary.Type = $Matches[1].Replace('`', '').Trim()
            break
        }
    }

    $nextStopIndexes = @(for ($index = 0; $index -lt $lines.Count; $index++) {
            if ($lines[$index] -match '^\s*-\s*下一站[：:]') {
                $index
            }
        })
    if ($nextStopIndexes.Count -gt 0) {
        $lastIndex = $nextStopIndexes[-1]
        $parts = New-Object -TypeName System.Collections.Generic.List[string]
        $value = ($lines[$lastIndex] -replace '^\s*-\s*下一站[：:]\s*', '').Trim()
        if ($value.Length -gt 0) {
            $parts.Add($value)
        }
        for ($index = $lastIndex + 1; $index -lt $lines.Count; $index++) {
            if ($lines[$index] -notmatch '^\s+\S') {
                break
            }
            $parts.Add(($lines[$index].Trim() -replace '^[-*]\s*', ''))
        }
        $summary.NextStop = $parts -join ' / '
        $summary.NextStepSummary = Get-NextStepSummary -Parts @($parts.ToArray())
    }
    else {
        $tableLine = @($lines | Where-Object { $_ -match '^\s*\|\s*下一站\s*\|' })
        if ($tableLine.Count -gt 0 -and $tableLine[0] -match '^\s*\|\s*下一站\s*\|\s*(.+?)\s*\|\s*$') {
            $summary.NextStop = $Matches[1].Trim()
            $summary.NextStepSummary = Get-NextStepSummary -Parts @($summary.NextStop)
        }
        else {
            $isInSection = $false
            $parts = New-Object -TypeName System.Collections.Generic.List[string]
            foreach ($line in $lines) {
                if ($line -match '^#{2,}\s*下一站') {
                    $isInSection = $true
                    continue
                }
                if ($isInSection -and $line -match '^#{1,}\s') {
                    break
                }
                if ($isInSection -and $line.Trim().Length -gt 0) {
                    $parts.Add(($line.Trim() -replace '^[-*]\s*', ''))
                }
            }
            if ($parts.Count -gt 0) {
                $summary.NextStop = $parts -join ' / '
                $summary.NextStepSummary = Get-NextStepSummary -Parts @($parts.ToArray())
            }
        }
    }

    return [pscustomobject]$summary
}

function Get-LineRecord {
    param(
        [Parameter(Mandatory)]
        [string]$Root,

        [Parameter(Mandatory)]
        [System.IO.FileInfo]$LineFile
    )

    $record = [ordered]@{
        LineSlug             = $LineFile.Directory.Name
        Kind                 = $null
        SemanticLabel        = $null
        WorkRoot             = $Root
        CheckpointType       = $null
        NextStop             = $null
        NextStepSummary      = $null
        CheckpointUpdatedUtc = $null
        CreatedUtc           = $null
        HasRequirementSummary = $false
        HasDesign            = $false
        ReportUpdatedUtc     = $null
        HasClosureReport     = $false
        Error                = $null
    }

    try {
        $line = Get-Content -LiteralPath $LineFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        $slugProperty = $line.PSObject.Properties['line-slug']
        if ($null -ne $slugProperty -and -not [string]::IsNullOrWhiteSpace([string]$slugProperty.Value)) {
            $record.LineSlug = [string]$slugProperty.Value
        }
        $kindProperty = $line.PSObject.Properties['kind']
        if ($null -ne $kindProperty -and -not [string]::IsNullOrWhiteSpace([string]$kindProperty.Value)) {
            $record.Kind = [string]$kindProperty.Value
        }
        else {
            $record.Kind = 'workflow'
        }
        $labelProperty = $line.PSObject.Properties['semantic-label']
        if ($null -ne $labelProperty) {
            $record.SemanticLabel = [string]$labelProperty.Value
        }
    }
    catch {
        $record.Error = ('line.json 解析失敗：{0}' -f $_.Exception.Message)
    }

    # 面板判定階段與最後活動時間用的原始訊號。line.json 解析失敗時維持 false 與 null；單一訊號讀取失敗只讓該欄位維持預設值。
    if ($null -eq $record.Error) {
        $createdUtc = $null
        try {
            $createdProperty = $line.PSObject.Properties['created-at-utc']
            if ($null -ne $createdProperty) { $createdUtc = ConvertTo-UtcDateTime -Value $createdProperty.Value }
            if ($null -eq $createdUtc) { $createdUtc = $LineFile.LastWriteTimeUtc }
            $record.CreatedUtc = ConvertTo-IsoUtcText -Value $createdUtc
        }
        catch { $record.CreatedUtc = $null }
        $handoffDirectory = $LineFile.Directory.FullName
        try { $record.HasRequirementSummary = Test-Path -LiteralPath (Join-Path -Path $handoffDirectory -ChildPath 'requirement-summary.md') -PathType Leaf }
        catch { $record.HasRequirementSummary = $false }
        try { $record.HasDesign = Test-Path -LiteralPath (Join-Path -Path $handoffDirectory -ChildPath 'design.md') -PathType Leaf }
        catch { $record.HasDesign = $false }
        # 報告目錄只計直屬檔案，不含 runs 子目錄；派工的活動時間由派工紀錄另行提供。
        try {
            $reportDirectory = Join-Path -Path $Root -ChildPath ('.local\ai-sessions\report\{0}' -f $LineFile.Directory.Name)
            if (Test-Path -LiteralPath $reportDirectory -PathType Container) {
                $latest = @(Get-ChildItem -LiteralPath $reportDirectory -File -ErrorAction Stop | Sort-Object -Property LastWriteTimeUtc -Descending | Select-Object -First 1)
                if ($latest.Count -gt 0) { $record.ReportUpdatedUtc = ConvertTo-IsoUtcText -Value $latest[0].LastWriteTimeUtc }
            }
        }
        catch { $record.ReportUpdatedUtc = $null }
        # 結案訊號只認驗收報告與結案報告兩個固定檔名，只看報告目錄的直屬檔案；其他檔名與 runs 子目錄內的同名檔不算。
        try {
            $closureDirectory = Join-Path -Path $Root -ChildPath ('.local\ai-sessions\report\{0}' -f $LineFile.Directory.Name)
            foreach ($closureName in @('intent-acceptance.md', 'closure-report.md')) {
                if (Test-Path -LiteralPath (Join-Path -Path $closureDirectory -ChildPath $closureName) -PathType Leaf) { $record.HasClosureReport = $true; break }
            }
        }
        catch { $record.HasClosureReport = $false }
    }

    $checkpointPath = Join-Path -Path $Root -ChildPath ('.local\ai-sessions\report\{0}\handoff-checkpoint.md' -f $LineFile.Directory.Name)
    try {
        $checkpoint = Get-CheckpointSummary -Path $checkpointPath
        if ($null -ne $checkpoint) {
            $record.CheckpointType = $checkpoint.Type
            $record.NextStop = $checkpoint.NextStop
            $record.NextStepSummary = $checkpoint.NextStepSummary
            $record.CheckpointUpdatedUtc = $checkpoint.UpdatedUtc
        }
    }
    catch {
        $record.Error = ('handoff-checkpoint.md 解析失敗：{0}' -f $_.Exception.Message)
    }

    return [pscustomobject]$record
}
