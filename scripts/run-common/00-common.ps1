#Requires -Version 7.0
# 派工新入口的通用函式與常數。由 scripts\Invoke-CodexRun.ps1 與 scripts\Invoke-AgyRun.ps1 依檔名排序 dot-source，不單獨執行。

function New-RunError {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Code,

        [Parameter(Mandatory)]
        [string]$Message,

        [ValidateRange(1, 255)]
        [int]$ExitCode = 1,

        [AllowNull()]
        [object[]]$Details = @()
    )

    # 帶 Code、ExitCode、Details 的例外。以 throw (New-RunError ...) 使用，呼叫端從 Exception.Data 取值。
    $exception = New-Object System.InvalidOperationException -ArgumentList @($Code + '：' + $Message)
    $exception.Data['Code'] = $Code
    $exception.Data['ExitCode'] = $ExitCode
    $exception.Data['Details'] = @($Details)
    return $exception
}

function ConvertTo-AsciiJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [object]$InputObject,

        [ValidateRange(1, 100)]
        [int]$Depth = 10,

        [switch]$Compress
    )

    $json = ConvertTo-Json -InputObject $InputObject -Depth $Depth -Compress:$Compress
    return [regex]::Replace($json, '[^\x00-\x7F]', { param($match) '\u' + ([int][char]$match.Value).ToString('x4') })
}

function Write-RunJsonAtomic {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [AllowNull()]
        [object]$InputObject,

        [ValidateRange(1, 100)]
        [int]$Depth = 10
    )

    # UTF-8 無 BOM，先寫同目錄暫存檔再取代目標，讀取端不會看到寫到一半的檔案。
    $directory = Split-Path -Parent $Path
    if (-not [IO.Directory]::Exists($directory)) { $null = [IO.Directory]::CreateDirectory($directory) }
    $json = ConvertTo-Json -InputObject $InputObject -Depth $Depth
    $temp = Join-Path $directory ('.run-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($temp, $json + "`n", (New-Object System.Text.UTF8Encoding -ArgumentList @($false)))
        [IO.File]::Move($temp, $Path, $true)
    }
    finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

function Enter-RunFileLock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [ValidateRange(1, 600)]
        [int]$TimeoutSeconds = 20
    )

    # 以獨占開啟鎖檔取得跨行程的排他鎖，呼叫端在 finally 對回傳的串流 Dispose 以釋放。鎖檔本身不刪除，避免刪除與重新取得之間的競爭。
    $directory = Split-Path -Parent $Path
    if (-not [IO.Directory]::Exists($directory)) { $null = [IO.Directory]::CreateDirectory($directory) }
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ($true) {
        try {
            return New-Object System.IO.FileStream -ArgumentList @($Path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        }
        catch [System.IO.IOException] {
            if ([DateTime]::UtcNow -ge $deadline) { throw (New-RunError -Code 'RunLockTimeout' -Message ('等待排他鎖逾時：' + $Path) -ExitCode 1) }
            Start-Sleep -Milliseconds 50
        }
    }
}

function Get-RunSha256File {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $stream = New-Object System.IO.FileStream -ArgumentList @($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        return [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant()
    }
    finally {
        $stream.Dispose()
    }
}

function Read-RunDispatchFileContent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    # 一次讀入全部位元組，雜湊與文字都由這份位元組產生，使兩者出自同一次讀取。
    # 文字依 BOM 判定編碼（無 BOM 時為 UTF-8），結果與 [IO.File]::ReadAllText(Path, UTF8Encoding(false)) 相同，再去除開頭的 U+FEFF。
    # 共用模式為 FileShare.Read，與 ReadAllText 相同：他人持有寫入 handle 時開檔失敗，不讀入寫到一半的內容。
    $stream = New-Object System.IO.FileStream -ArgumentList @($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        $buffer = New-Object System.IO.MemoryStream
        try {
            $stream.CopyTo($buffer)
            [byte[]]$bytes = $buffer.ToArray()
        }
        finally {
            $buffer.Dispose()
        }
    }
    finally {
        $stream.Dispose()
    }

    $sha256 = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    $memory = New-Object System.IO.MemoryStream -ArgumentList @(, $bytes)
    try {
        $reader = New-Object System.IO.StreamReader -ArgumentList @($memory, (New-Object System.Text.UTF8Encoding -ArgumentList @($false)), $true)
        try {
            $text = $reader.ReadToEnd()
        }
        finally {
            $reader.Dispose()
        }
    }
    finally {
        $memory.Dispose()
    }
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }

    return [pscustomobject]@{ sha256 = $sha256; text = $text }
}

function Get-RunSha256Text {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Text
    )

    $bytes = (New-Object System.Text.UTF8Encoding -ArgumentList @($false)).GetBytes($Text)
    return [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function New-RunId {
    [CmdletBinding()]
    param()

    $random = [Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(3)).ToLowerInvariant()
    return [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfff', [Globalization.CultureInfo]::InvariantCulture) + 'Z-' + $random
}

function Test-RunPathUnder {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Root
    )

    # 路徑等於根目錄或在根目錄之下時為 true，不分大小寫，不依賴結尾分隔字元。
    $separators = [char[]]@([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $fullPath = [IO.Path]::GetFullPath($Path).TrimEnd($separators)
    $fullRoot = [IO.Path]::GetFullPath($Root).TrimEnd($separators)
    if ($fullPath.Equals($fullRoot, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $fullPath.StartsWith($fullRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)
}

function Test-RunPathCmdSafe {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Path
    )

    # 參數經 codex.cmd 轉手時會被 cmd.exe 解讀的字元，以及權限設定以 TOML literal 鍵（單引號）表達路徑時無法表達的單引號。
    return -not [regex]::IsMatch($Path, '[&|<>^%"'']')
}

function Get-RunDenyPattern {
    [CmdletBinding()]
    param()

    # 檔名樣式。權限設定的 deny 鍵與來源雜湊、啟動前檢查共用同一份。
    return [string[]]@('.env', '.env.*', '*.pem', '*.key', 'secrets.*', 'auth-state.json')
}

function Test-RunDenyPatternName {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Name
    )

    if ([string]::IsNullOrEmpty($Name)) { return $false }
    foreach ($pattern in (Get-RunDenyPattern)) {
        if ($Name -like $pattern) { return $true }
    }
    return $false
}

function Get-RunJsonProperty {
    param(
        [AllowNull()][object]$Object,
        [Parameter(Mandatory)][string]$Name
    )

    if ($null -eq $Object -or $Object -isnot [pscustomobject]) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}
