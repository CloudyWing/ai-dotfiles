#Requires -Version 7.0
# agy 入口由輸出產生報告與 evidence-only 的雜湊與題號檢查。依賴 codex-run\00-common.ps1。
# Get-AgyEvidenceSnapshot、Get-AgyMissingQuestionId 與 codex-run\70-run.ps1 的同名邏輯各自維護，不共用（Codex 入口不改）。

$script:AgyEvidenceBeginPrefix = '<<<EVIDENCE-BEGIN'
$script:AgyEvidenceEndMarker = '<<<EVIDENCE-END>>>'

function Get-AgyEvidenceSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    # 一次讀入 evidence 檔：位元組長度、SHA-256 與解碼後的全文（去除 BOM）。內嵌與雜湊用同一份位元組，避免兩次讀取之間檔案被改。
    $bytes = [IO.File]::ReadAllBytes($Path)
    $text = (New-Object System.Text.UTF8Encoding -ArgumentList @($false)).GetString($bytes)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    return [pscustomobject]@{
        path = $Path
        bytes = [long]$bytes.Length
        sha256 = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        text = $text
    }
}

function Test-AgyEvidenceInline {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [Parameter(Mandatory)][object]$Evidence
    )

    # 取出 prompt 內嵌的 evidence 區段，與 evidence 檔全文逐字比對。
    $begin = $Prompt.IndexOf($script:AgyEvidenceBeginPrefix, [StringComparison]::Ordinal)
    if ($begin -lt 0) { return $false }
    $lineEnd = $Prompt.IndexOf("`n", $begin, [StringComparison]::Ordinal)
    if ($lineEnd -lt 0) { return $false }
    $end = $Prompt.LastIndexOf("`n" + $script:AgyEvidenceEndMarker, [StringComparison]::Ordinal)
    if ($end -lt $lineEnd) { return $false }
    $embedded = $Prompt.Substring($lineEnd + 1, $end - $lineEnd - 1)
    return $embedded -ceq [string]$Evidence.text
}

function Get-AgyMissingQuestionId {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReportPath,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$QuestionId
    )

    # 報告須含每一個題號（整個詞，前後不是字母數字、底線或連字號）。報告不存在時全部視為缺少。
    $text = if ([IO.File]::Exists($ReportPath)) { [IO.File]::ReadAllText($ReportPath, (New-Object System.Text.UTF8Encoding -ArgumentList @($false))) } else { '' }
    return [string[]]@($QuestionId | Where-Object { $text -cnotmatch ('(?<![A-Za-z0-9_-])' + [regex]::Escape($_) + '(?![A-Za-z0-9_-])') })
}

function Write-AgyReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReportPath,

        # agy result.response 的全文。
        [Parameter(Mandatory)][AllowEmptyString()][string]$Response
    )

    # agy 不寫任何檔，報告由入口取 result.response 寫入輸出目錄的 report_name。UTF-8 無 BOM，原子取代。回傳 { path; bytes }。
    $directory = Split-Path -Parent $ReportPath
    if (-not [IO.Directory]::Exists($directory)) { $null = [IO.Directory]::CreateDirectory($directory) }
    $text = if ($Response.EndsWith("`n")) { $Response } else { $Response + "`n" }
    $temp = Join-Path $directory ('.agy-report-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($temp, $text, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
        [IO.File]::Move($temp, $ReportPath, $true)
    }
    finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
    return [pscustomobject]@{ path = $ReportPath; bytes = [long](New-Object System.IO.FileInfo -ArgumentList @($ReportPath)).Length }
}

# design 的 Demo 檔寫入限制（design 2.3 路徑 C）。png 等二進位格式不在白名單，因為結構化輸出只能以文字傳遞。
$script:AgyDemoExtensions = @('.html', '.css', '.js', '.json', '.svg', '.md')
$script:AgyDemoMaxFiles = 20
$script:AgyDemoMaxBytes = 2MB

function ConvertTo-AgyDemoFileList {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$StructuredOutput
    )

    # 取出結構化輸出 files 並整理成 { path; content } 陣列。缺少 files 或不是陣列時回傳空陣列，元素形狀不合者保留原值交由 Test-AgyDemoFile 判定。
    if ($null -eq $StructuredOutput -or $StructuredOutput -isnot [pscustomobject]) { return , @() }
    $property = $StructuredOutput.PSObject.Properties['files']
    if ($null -eq $property -or $null -eq $property.Value) { return , @() }
    return , @($property.Value)
}

function Test-AgyDemoFile {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$File
    )

    # 驗證 Demo 檔清單，整批通過才可寫入。回傳 { valid; problems }，problems 為字串陣列。本函式不碰檔案系統。
    # 規則：每筆含字串 path 與字串 content；path 為相對路徑，不含 ..、空白段、磁碟機代號、開頭分隔字元、Windows 不允許的字元、保留裝置名稱，
    # 副檔名在白名單內；以不分大小寫比對不得重複；檔數與內容總位元組數不得超過上限。
    $problems = New-Object 'System.Collections.Generic.List[string]'
    $items = @($File)
    if ($items.Count -gt $script:AgyDemoMaxFiles) { $problems.Add('檔數 ' + $items.Count + ' 超過上限 ' + $script:AgyDemoMaxFiles) }
    $utf8 = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
    $totalBytes = [long]0
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList @([StringComparer]::OrdinalIgnoreCase)
    $reservedNames = @('CON', 'PRN', 'AUX', 'NUL', 'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9', 'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9')
    $index = 0
    foreach ($item in $items) {
        $index++
        $label = '第 ' + $index + ' 筆'
        if ($item -isnot [pscustomobject]) { $problems.Add($label + '不是物件'); continue }
        $pathProperty = $item.PSObject.Properties['path']
        $contentProperty = $item.PSObject.Properties['content']
        if ($null -eq $pathProperty -or $pathProperty.Value -isnot [string] -or [string]::IsNullOrWhiteSpace([string]$pathProperty.Value)) { $problems.Add($label + '缺少非空字串 path'); continue }
        $path = [string]$pathProperty.Value
        $label = $label + '（' + $path + '）'
        if ($null -eq $contentProperty -or $contentProperty.Value -isnot [string]) { $problems.Add($label + '缺少字串 content'); continue }
        $totalBytes += [long]$utf8.GetByteCount([string]$contentProperty.Value)
        $pathProblem = $null
        if ($path -match '[\x00-\x1f]') { $pathProblem = '含控制字元' }
        elseif ($path -match '^[A-Za-z]:' -or $path.StartsWith('\') -or $path.StartsWith('/')) { $pathProblem = '不是相對路徑' }
        elseif ($path -match '[<>:"|?*]') { $pathProblem = '含 Windows 不允許的字元' }
        else {
            $segments = $path -split '[\\/]'
            foreach ($segment in $segments) {
                if ($segment.Length -eq 0) { $pathProblem = '含空白路徑段'; break }
                if ($segment -ceq '.' -or $segment -ceq '..') { $pathProblem = '含 . 或 .. 路徑段'; break }
                if ($segment.EndsWith(' ') -or $segment.EndsWith('.')) { $pathProblem = '路徑段以空白或句點結尾'; break }
                if ($reservedNames -contains ([IO.Path]::GetFileNameWithoutExtension($segment).Split('.')[0]).ToUpperInvariant()) { $pathProblem = '含保留裝置名稱'; break }
            }
        }
        if ($null -ne $pathProblem) { $problems.Add($label + $pathProblem); continue }
        $extension = [IO.Path]::GetExtension($path).ToLowerInvariant()
        if ($script:AgyDemoExtensions -cnotcontains $extension) { $problems.Add($label + '副檔名不在白名單（' + ($script:AgyDemoExtensions -join ' ') + '）'); continue }
        $normalized = ($path -replace '/', '\')
        if (-not $seen.Add($normalized)) { $problems.Add($label + '路徑重複') }
    }
    if ($totalBytes -gt $script:AgyDemoMaxBytes) { $problems.Add('內容總大小 ' + $totalBytes + ' 位元組超過上限 ' + $script:AgyDemoMaxBytes) }
    return [pscustomobject]@{ valid = ($problems.Count -eq 0); problems = [string[]]@($problems.ToArray()); total_bytes = $totalBytes; file_count = $items.Count }
}

function Write-AgyDemoFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Destination,

        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$File,

        [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow
    )

    # 把 Demo 檔寫入 Destination.destination（Resolve-AgyDemoDestination 的回傳）。回傳 { written; reason; problems; files; backup_path }。
    # reason 為 $null（成功）、demo-empty、demo-path-invalid、demo-locked。流程：驗證整批（不合格不寫任何檔）、以 ui-demo\<dispatch_slug>.lock 排他、
    # 先寫入同層暫存目錄、既有目的地先複製備份到 backups\<yyyyMMdd-HHmmss>\ui-demo\<dispatch_slug>\（含 manifest.txt），最後以整個目錄取代。任何一步失敗都保留既有目的地原樣。
    $items = @($File)
    if ($items.Count -eq 0) { return [pscustomobject]@{ written = $false; reason = 'demo-empty'; problems = @(); files = @(); backup_path = $null } }
    $check = Test-AgyDemoFile -File $items
    if (-not $check.valid) { return [pscustomobject]@{ written = $false; reason = 'demo-path-invalid'; problems = $check.problems; files = @(); backup_path = $null } }

    $uiDemoRoot = [string]$Destination.ui_demo_root
    $destinationPath = [string]$Destination.destination
    if (-not [IO.Directory]::Exists($uiDemoRoot)) { $null = [IO.Directory]::CreateDirectory($uiDemoRoot) }
    $lock = $null
    try {
        try { $lock = New-Object System.IO.FileStream -ArgumentList @([string]$Destination.lock_path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
        catch [System.IO.IOException] { return [pscustomobject]@{ written = $false; reason = 'demo-locked'; problems = @('Demo 目的地正被另一個行程寫入：' + $destinationPath); files = @(); backup_path = $null } }

        $utf8 = New-Object System.Text.UTF8Encoding -ArgumentList @($false)
        $staging = $destinationPath + '.staging-' + [guid]::NewGuid().ToString('N')
        $written = New-Object 'System.Collections.Generic.List[object]'
        $backupPath = $null
        try {
            $null = [IO.Directory]::CreateDirectory($staging)
            foreach ($item in $items) {
                $relative = ([string]$item.path) -replace '/', '\'
                $target = [IO.Path]::GetFullPath((Join-Path $staging $relative))
                if (-not $target.StartsWith($staging + '\', [StringComparison]::OrdinalIgnoreCase)) { throw ('路徑逃逸暫存目錄：' + $relative) }
                $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $target))
                $bytes = $utf8.GetBytes([string]$item.content)
                [IO.File]::WriteAllBytes($target, $bytes)
                $written.Add([pscustomobject]@{ path = $relative; bytes = [long]$bytes.Length; sha256 = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() })
            }
            if ([IO.Directory]::Exists($destinationPath)) {
                $stamp = $NowUtc.ToLocalTime().ToString('yyyyMMdd-HHmmss', [Globalization.CultureInfo]::InvariantCulture)
                $backupRoot = Join-Path ([string]$Destination.backups_root) $stamp
                $backupPath = Join-Path $backupRoot ('ui-demo\' + (Split-Path -Leaf $destinationPath))
                $counter = 1
                while ([IO.Directory]::Exists($backupPath)) {
                    $counter++
                    $backupRoot = Join-Path ([string]$Destination.backups_root) ($stamp + '-' + $counter)
                    $backupPath = Join-Path $backupRoot ('ui-demo\' + (Split-Path -Leaf $destinationPath))
                }
                $backupParent = Split-Path -Parent $backupPath
                $null = [IO.Directory]::CreateDirectory($backupParent)
                Copy-Item -LiteralPath $destinationPath -Destination $backupParent -Recurse -Force
                $manifest = $NowUtc.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture) + ' agy-run design 覆寫前備份：' + $destinationPath + ' -> ' + $backupPath
                [IO.File]::WriteAllText((Join-Path $backupRoot 'manifest.txt'), $manifest + "`n", $utf8)
                [IO.Directory]::Delete($destinationPath, $true)
            }
            [IO.Directory]::Move($staging, $destinationPath)
        }
        finally {
            if ([IO.Directory]::Exists($staging)) { [IO.Directory]::Delete($staging, $true) }
        }
        return [pscustomobject]@{ written = $true; reason = $null; problems = @(); files = @($written.ToArray()); backup_path = $backupPath }
    }
    finally {
        if ($null -ne $lock) { $lock.Dispose() }
    }
}

# generate 的影像取得限制。入口只收錄這些格式（依檔頭位元組判定），其他檔案不複製。
$script:AgyImageExtensions = @('.jpg', '.jpeg', '.png', '.webp')
$script:AgyImageMaxFiles = 10
$script:AgyImageMaxBytes = 20MB

function Get-AgyGeneratedImage {
    [CmdletBinding()]
    param(
        # agy 狀態目錄（settings.json 所在的 antigravity-cli 目錄）。
        [Parameter(Mandatory)]
        [string]$AgyStateRoot,

        [AllowNull()]
        [AllowEmptyString()]
        [string]$ConversationId
    )

    # 取得影像子代理存在 <AgyStateRoot>\brain\<conversation_id> 頂層的影像檔（副檔名在白名單內且檔頭位元組吻合）。
    # 子目錄（.system_generated、.user_uploaded、scratch）不收錄，因為其中是 MCP 截圖與工作暫存。conversation_id 每次執行不同，不另以時間篩選。
    # 回傳 { images; skipped }，images 依檔名排序，每筆含 name、source、bytes、sha256。conversation_id 不是 GUID 樣式或目錄不存在時 images 為空。
    $images = New-Object 'System.Collections.Generic.List[object]'
    $skipped = New-Object 'System.Collections.Generic.List[string]'
    if ([string]::IsNullOrWhiteSpace($ConversationId) -or $ConversationId -cnotmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,63}$') { return [pscustomobject]@{ images = @(); skipped = @() } }
    $directory = Join-Path (Join-Path $AgyStateRoot 'brain') $ConversationId
    if (-not [IO.Directory]::Exists($directory)) { return [pscustomobject]@{ images = @(); skipped = @() } }
    foreach ($file in @(Get-ChildItem -LiteralPath $directory -File | Sort-Object -Property Name)) {
        $extension = $file.Extension.ToLowerInvariant()
        if ($script:AgyImageExtensions -cnotcontains $extension) { $skipped.Add($file.Name + '（副檔名不在白名單）'); continue }
        if ($file.Length -le 0 -or $file.Length -gt $script:AgyImageMaxBytes) { $skipped.Add($file.Name + '（大小不合格）'); continue }
        $bytes = [IO.File]::ReadAllBytes($file.FullName)
        $isJpeg = $bytes.Length -ge 3 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xD8 -and $bytes[2] -eq 0xFF
        $isPng = $bytes.Length -ge 8 -and $bytes[0] -eq 0x89 -and $bytes[1] -eq 0x50 -and $bytes[2] -eq 0x4E -and $bytes[3] -eq 0x47
        $isWebp = $bytes.Length -ge 12 -and $bytes[0] -eq 0x52 -and $bytes[1] -eq 0x49 -and $bytes[2] -eq 0x46 -and $bytes[3] -eq 0x46 -and $bytes[8] -eq 0x57 -and $bytes[9] -eq 0x45 -and $bytes[10] -eq 0x42 -and $bytes[11] -eq 0x50
        if (-not ($isJpeg -or $isPng -or $isWebp)) { $skipped.Add($file.Name + '（檔頭不是影像）'); continue }
        if ($images.Count -ge $script:AgyImageMaxFiles) { $skipped.Add($file.Name + '（超過 ' + $script:AgyImageMaxFiles + ' 張上限）'); continue }
        $images.Add([pscustomobject]@{ name = $file.Name; source = $file.FullName; bytes = [long]$bytes.Length; sha256 = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() })
    }
    return [pscustomobject]@{ images = @($images.ToArray()); skipped = [string[]]@($skipped.ToArray()) }
}

function Copy-AgyGeneratedImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Image,

        [Parameter(Mandatory)]
        [string]$OutputDirectory
    )

    # 把 Get-AgyGeneratedImage 取得的影像複製到 <OutputDirectory>\images，複製後重算雜湊，與來源不同時丟出例外。回傳 { name; path; bytes; sha256; source }。
    $target = Join-Path $OutputDirectory 'images'
    $copied = New-Object 'System.Collections.Generic.List[object]'
    if (@($Image).Count -eq 0) { return @() }
    $null = [IO.Directory]::CreateDirectory($target)
    foreach ($item in @($Image)) {
        $destination = Join-Path $target ([string]$item.name)
        [IO.File]::Copy([string]$item.source, $destination, $true)
        $hash = Get-RunSha256File -Path $destination
        if ($hash -cne [string]$item.sha256) { throw ('影像複製後雜湊不一致：' + $destination) }
        $copied.Add([pscustomobject]@{ name = [string]$item.name; path = $destination; bytes = [long]$item.bytes; sha256 = $hash; source = [string]$item.source })
    }
    return @($copied.ToArray())
}
