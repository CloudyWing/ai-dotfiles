#Requires -Version 7.0
# 入口命令（wing-ai）的使用者 PATH：讀取、判定、寫入使用者 PATH 的 <repo>\bin，並廣播環境變更。
# 只定義函式，由 Setup（步驟 10b 與 -Check）與測試以 dot-source 載入。
# 環境變數 AI_AGENTS_USER_ENVIRONMENT_KEY 只供測試：有值時讀寫改指向該登錄機碼（例如 HKCU:\Software\ai-agents-tests\<guid>），
# 沒有值時使用真實的 HKCU:\Environment。
# 寫入時以未展開的原值與原型別寫回，保留使用者既有 PATH 內的 %VAR% 與 REG_EXPAND_SZ 型別，
# 不使用 .NET 的環境變數寫入 API（它會以 REG_SZ 寫回並展開變數）。

function Get-EntryUserEnvironmentKey {
    [CmdletBinding()]
    param()

    if (-not [string]::IsNullOrWhiteSpace($env:AI_AGENTS_USER_ENVIRONMENT_KEY)) { return $env:AI_AGENTS_USER_ENVIRONMENT_KEY }
    return 'HKCU:\Environment'
}

function ConvertTo-EntryRegistrySubKey {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$KeyPath)

    if ($KeyPath -notmatch '^(?i)HKCU:\\(?<sub>.+)$') { throw ('只支援 HKCU: 底下的機碼：' + $KeyPath) }
    return $Matches['sub']
}

function Get-EntryUserPathValue {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$KeyPath)

    # 以 DoNotExpandEnvironmentNames 讀取未展開的原值；值不存在時為空字串與 ExpandString。
    $subKey = ConvertTo-EntryRegistrySubKey -KeyPath $KeyPath
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($subKey, $false)
    if ($null -eq $key) { return [pscustomobject]@{ Value = ''; Kind = [Microsoft.Win32.RegistryValueKind]::ExpandString } }
    try {
        $value = $key.GetValue('Path', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($null -eq $value) { return [pscustomobject]@{ Value = ''; Kind = [Microsoft.Win32.RegistryValueKind]::ExpandString } }
        return [pscustomobject]@{ Value = [string]$value; Kind = $key.GetValueKind('Path') }
    }
    finally { $key.Dispose() }
}

function Get-EntryPathState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$EntryDirectory,
        [AllowEmptyString()][string]$PathValue = ''
    )

    # 純函式，不讀登錄。每段去頭尾空白與結尾分隔符、展開環境變數後，與入口目錄不分大小寫比對；任一段相等為 ok。
    $expected = $EntryDirectory.Trim().TrimEnd([char[]]@([char]92))
    foreach ($segment in $PathValue.Split(';')) {
        $text = $segment.Trim()
        if ([string]::IsNullOrEmpty($text)) { continue }
        $expanded = [System.Environment]::ExpandEnvironmentVariables($text).TrimEnd([char[]]@([char]92))
        if ([System.String]::Equals($expanded, $expected, [System.StringComparison]::OrdinalIgnoreCase)) { return 'ok' }
    }
    return 'missing'
}

function Send-EntryEnvironmentChange {
    [CmdletBinding()]
    param()

    # 廣播 WM_SETTINGCHANGE，讓新開的程式讀到新的環境變數。失敗只回報警告。
    try {
        if (-not ('AiAgents.EntryNativeMethods' -as [type])) {
            Add-Type -Namespace 'AiAgents' -Name 'EntryNativeMethods' -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true, CharSet = System.Runtime.InteropServices.CharSet.Auto)]
public static extern System.IntPtr SendMessageTimeout(System.IntPtr hWnd, uint Msg, System.UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out System.UIntPtr lpdwResult);
'@
        }
        $result = [System.UIntPtr]::Zero
        $broadcast = [System.IntPtr]0xffff
        $null = [AiAgents.EntryNativeMethods]::SendMessageTimeout($broadcast, 0x1A, [System.UIntPtr]::Zero, 'Environment', 0x2, 5000, [ref]$result)
    }
    catch {
        Write-Warning ('廣播環境變更失敗：' + $_.Exception.Message)
    }
}

function Add-EntryUserPath {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$EntryDirectory,
        [Parameter(Mandatory)][string]$KeyPath
    )

    # 回傳 ok（已在 PATH）、added、would-add、failed。
    try {
        $current = Get-EntryUserPathValue -KeyPath $KeyPath
        if ((Get-EntryPathState -EntryDirectory $EntryDirectory -PathValue $current.Value) -ceq 'ok') { return 'ok' }
        if (-not $PSCmdlet.ShouldProcess($KeyPath, ('把 ' + $EntryDirectory + ' 加入使用者 PATH'))) { return 'would-add' }
        $newValue = if ([string]::IsNullOrWhiteSpace($current.Value)) { $EntryDirectory } else { $current.Value.TrimEnd(';') + ';' + $EntryDirectory }
        $subKey = ConvertTo-EntryRegistrySubKey -KeyPath $KeyPath
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($subKey)
        try { $key.SetValue('Path', $newValue, $current.Kind) }
        finally { $key.Dispose() }
        if ($KeyPath -ieq 'HKCU:\Environment') { Send-EntryEnvironmentChange }
        return 'added'
    }
    catch {
        Write-Warning ('寫入使用者 PATH 失敗：' + $_.Exception.Message)
        return 'failed'
    }
}
