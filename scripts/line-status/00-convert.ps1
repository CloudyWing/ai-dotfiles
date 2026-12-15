#Requires -Version 7.0
# 線狀態彙整的值的讀取與轉換（屬性讀取、UTC 時間、文字與數值轉換）函式。只定義函式，不單獨執行；由 Get-LineStatus.ps1 依檔名排序 dot-source，
# 使用同一次載入的其他 line-status 函式，以及 Get-LineStatus.ps1 設定的 $script: 狀態。

function Get-ObjectValue {
    param(
        [AllowNull()]
        [object]$Object,

        [Parameter(Mandatory)]
        [string]$Name
    )

    if ($Object -isnot [pscustomobject]) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }

    return $property.Value
}

function ConvertTo-UtcDateTime {
    param(
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value) { return $null }
    if ($Value -is [DateTime]) { return ([DateTime]$Value).ToUniversalTime() }
    if ($Value -is [DateTimeOffset]) { return ([DateTimeOffset]$Value).UtcDateTime }
    $text = [string]$Value
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    $parsed = [DateTimeOffset]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal
    if ([DateTimeOffset]::TryParse($text, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
        return $parsed.UtcDateTime
    }

    return $null
}

function ConvertTo-IsoUtcText {
    param(
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value) { return $null }

    return ([DateTime]$Value).ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-TextOrNull {
    param(
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value -or $Value -is [pscustomobject] -or $Value -is [array]) { return $null }
    $text = [string]$Value
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }

    return $text
}

function ConvertTo-NumberOrNull {
    param(
        [AllowNull()]
        [object]$Value
    )

    # 只接受 JSON 數值；字串、布林、日期、物件與無法轉成有限 double 的值都視為沒有該欄位。
    if ($null -eq $Value -or $Value -is [bool]) { return $null }
    $isNumber = $Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal] -or $Value -is [single] -or
        $Value -is [int16] -or $Value -is [byte] -or $Value -is [System.Numerics.BigInteger]
    if (-not $isNumber) { return $null }
    try {
        $number = [double]$Value
    }
    catch {
        return $null
    }
    if ([double]::IsNaN($number) -or [double]::IsInfinity($number)) { return $null }

    return $number
}

function ConvertTo-CountOrNull {
    param(
        [AllowNull()]
        [object]$Value,

        [int]$Minimum = 0
    )

    $number = ConvertTo-NumberOrNull -Value $Value
    if ($null -eq $number -or $number -lt $Minimum -or $number -gt [int]::MaxValue -or [math]::Floor($number) -ne $number) { return $null }

    return [int]$number
}
