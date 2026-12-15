#Requires -Version 7.0
# post-edit-write 檢查的測試：Markdown 排版候選與 BOM 規範。判定在 hooks\core\post-edit-write.ts，
# 由 tests\run-hook.ts 以命令型 hook 的 stdin 形式執行。post-edit-write 模式的 stdout 是 debug log 的診斷行；
# post-edit-write-context 模式的 stdout 是送給模型的 additionalContext（破折號與 BOM 的警告，沒有時無輸出）。
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$runHook = Join-Path $repoRoot 'claude-plugins\ai-agents-hooks\tests\run-hook.ts'
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$utf8Bom = [System.Text.UTF8Encoding]::new($true)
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

function Invoke-Check {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$StdinText, [string]$Mode = 'post-edit-write')
    $startInfo = [System.Diagnostics.ProcessStartInfo]::new('node')
    foreach ($argument in @('--no-warnings', $runHook, $Mode)) { $startInfo.ArgumentList.Add($argument) }
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.UseShellExecute = $false
    $startInfo.StandardOutputEncoding = $utf8NoBom
    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $stdinBytes = $utf8NoBom.GetBytes($StdinText)
        $process.StandardInput.BaseStream.Write($stdinBytes, 0, $stdinBytes.Length)
        $process.StandardInput.Close()
        $output = $process.StandardOutput.ReadToEnd()
        $errorText = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        if ($process.ExitCode -ne 0 -or $errorText.Length -ne 0) { throw "exit=$($process.ExitCode) stderr=$errorText" }
        return @($output -split '\r?\n' | Where-Object { $_ -ne '' })
    }
    finally {
        $process.Dispose()
    }
}

function New-Input {
    param([string]$Tool, [string]$FilePath, [string]$Content, [string]$NewString)
    $toolInput = [ordered]@{ file_path = $FilePath }
    if ($PSBoundParameters.ContainsKey('Content')) { $toolInput['content'] = $Content }
    if ($PSBoundParameters.ContainsKey('NewString')) { $toolInput['new_string'] = $NewString }
    return ([ordered]@{ tool_name = $Tool; tool_input = $toolInput } | ConvertTo-Json -Compress -Depth 4)
}

$root = Join-Path ([System.IO.Path]::GetTempPath()) ('post-edit-write-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
try {
    $dash = [string][char]0x2014 + [char]0x2014
    $mdPath = Join-Path $root 'doc.md'
    $writtenLine = "[post-edit-write hook] $mdPath was written. Please run check-markdown skill to verify Markdown formatting."

    Test-Case 'E01 乾淨的 .md 只輸出 check-markdown 提示' {
        [System.IO.File]::WriteAllText($mdPath, "# 標題`n`n一般段落。`n", $utf8NoBom)
        $lines = @(Invoke-Check (New-Input 'Write' $mdPath))
        Assert-True ($lines.Count -eq 1 -and $lines[0] -ceq $writtenLine) ('輸出不符：' + ($lines -join ' / '))
    }

    Test-Case 'E02 Edit 與 Write 同樣檢查，tool_name 不分大小寫' {
        $lines = @(Invoke-Check (New-Input 'edit' $mdPath))
        Assert-True ($lines.Count -eq 1 -and $lines[0] -ceq $writtenLine) ('輸出不符：' + ($lines -join ' / '))
    }

    Test-Case 'E03 全形破折號列出行號，圍欄區塊與行內 code 內的不算' {
        $text = "第一行`n這裡${dash}轉折`n``````text`n區塊內${dash}不算`n```````n行內 ``a${dash}b`` 不算`n"
        [System.IO.File]::WriteAllText($mdPath, $text, $utf8NoBom)
        $lines = @(Invoke-Check (New-Input 'Write' $mdPath -Content $text))
        $expected = @(
            $writtenLine,
            "[post-edit-write hook] WARNING: $mdPath contains forbidden full-width dash (two consecutive U+2014) in the text written by this operation. Replace with comma/semicolon or split into separate sentences, changing only these written lines (line numbers are relative to the written text):",
            "  written line 2: 這裡${dash}轉折"
        )
        Assert-True (($lines -join "`n") -ceq ($expected -join "`n")) ('輸出不符：' + ($lines -join ' / '))
    }

    Test-Case 'E04 散文式冒號候選列出，白名單引言與非句尾結尾不列' {
        $text = "這是重點：所有請求都會驗證。`n設定如下：所有請求都會驗證。`n標籤：值`n"
        [System.IO.File]::WriteAllText($mdPath, $text, $utf8NoBom)
        $lines = @(Invoke-Check (New-Input 'Write' $mdPath -Content $text))
        Assert-True ($lines.Count -eq 3) ('行數不符：' + ($lines -join ' / '))
        Assert-True ($lines[1].StartsWith("[post-edit-write hook] REVIEW: $mdPath has candidate prose-colon lines in the text written by this operation", [StringComparison]::Ordinal)) ('REVIEW 行不符：' + $lines[1])
        Assert-True ($lines[2] -ceq '  written line 1: 這是重點：所有請求都會驗證。') ('候選行不符：' + $lines[2])
    }

    Test-Case 'E04b 行首白名單標籤冒號不遮蔽同行後段的散文冒號，該行列為候選' {
        $text = "說明：先執行建置：所有請求都會驗證。`n"
        [System.IO.File]::WriteAllText($mdPath, $text, $utf8NoBom)
        $lines = @(Invoke-Check (New-Input 'Write' $mdPath -Content $text))
        Assert-True ($lines.Count -eq 3) ('行數不符：' + ($lines -join ' / '))
        Assert-True ($lines[1].StartsWith("[post-edit-write hook] REVIEW: $mdPath has candidate prose-colon lines in the text written by this operation", [StringComparison]::Ordinal)) ('REVIEW 行不符：' + $lines[1])
        Assert-True ($lines[2] -ceq '  written line 1: 說明：先執行建置：所有請求都會驗證。') ('候選行不符：' + $lines[2])
    }

    Test-Case 'E04c 只有行首白名單標籤冒號的完整句不列候選' {
        $text = "說明：所有請求都會驗證。`n"
        [System.IO.File]::WriteAllText($mdPath, $text, $utf8NoBom)
        $lines = @(Invoke-Check (New-Input 'Write' $mdPath -Content $text))
        Assert-True ($lines.Count -eq 1 -and $lines[0] -ceq $writtenLine) ('輸出不符：' + ($lines -join ' / '))
    }

    Test-Case 'E04d 第一個冒號左側非 CJK 不算位置，第二個冒號仍列為候選' {
        $text = "A：先執行建置：所有請求都會驗證。`n"
        [System.IO.File]::WriteAllText($mdPath, $text, $utf8NoBom)
        $lines = @(Invoke-Check (New-Input 'Write' $mdPath -Content $text))
        Assert-True ($lines.Count -eq 3) ('行數不符：' + ($lines -join ' / '))
        Assert-True ($lines[2] -ceq '  written line 1: A：先執行建置：所有請求都會驗證。') ('候選行不符：' + $lines[2])
    }

    Test-Case 'E05 破折號與冒號同時出現時先列破折號' {
        $text = "這是重點：所有請求${dash}都會驗證。`n"
        [System.IO.File]::WriteAllText($mdPath, $text, $utf8NoBom)
        $lines = @(Invoke-Check (New-Input 'Write' $mdPath -Content $text))
        Assert-True ($lines.Count -eq 5 -and $lines[1].Contains('forbidden full-width dash') -and $lines[3].Contains('candidate prose-colon')) ('輸出不符：' + ($lines -join ' / '))
    }

    Test-Case 'E06 .md 帶 BOM 時提示不應有 BOM' {
        [System.IO.File]::WriteAllText($mdPath, "內容`n", $utf8Bom)
        $lines = @(Invoke-Check (New-Input 'Write' $mdPath))
        Assert-True ($lines.Count -eq 2 -and $lines[1] -ceq "[post-edit-write hook] WARNING: $mdPath has unexpected UTF-8 BOM. '.md' files should not have BOM. Please rewrite the file as UTF-8 without BOM.") ('輸出不符：' + ($lines -join ' / '))
    }

    Test-Case 'E07 .ps1、.psm1 與 .csv 缺 BOM 時提示，帶 BOM 時不輸出' {
        foreach ($extension in @('.ps1', '.psm1', '.csv')) {
            $path = Join-Path $root ('a' + $extension)
            [System.IO.File]::WriteAllText($path, "x`n", $utf8NoBom)
            $lines = @(Invoke-Check (New-Input 'Write' $path))
            Assert-True ($lines.Count -eq 1 -and $lines[0] -ceq "[post-edit-write hook] WARNING: $path is missing UTF-8 BOM. '$extension' files require BOM. Please rewrite the file as UTF-8 with BOM.") ("$extension 缺 BOM 的輸出不符：" + ($lines -join ' / '))
            [System.IO.File]::WriteAllText($path, "x`n", $utf8Bom)
            $lines = @(Invoke-Check (New-Input 'Write' $path))
            Assert-True ($lines.Count -eq 0) ("$extension 帶 BOM 不應輸出：" + ($lines -join ' / '))
        }
    }

    Test-Case 'E08 不應有 BOM 的副檔名帶 BOM 時提示，副檔名不分大小寫' {
        foreach ($extension in @('.json', '.xml', '.yaml', '.yml', '.sh', '.TXT', '.ts', '.tsx', '.js', '.vue', '.toml', '.csx')) {
            $path = Join-Path $root ('b' + $extension)
            [System.IO.File]::WriteAllText($path, "x`n", $utf8Bom)
            $lines = @(Invoke-Check (New-Input 'Write' $path))
            $lower = $extension.ToLowerInvariant()
            Assert-True ($lines.Count -eq 1 -and $lines[0] -ceq "[post-edit-write hook] WARNING: $path has unexpected UTF-8 BOM. '$lower' files should not have BOM. Please rewrite the file as UTF-8 without BOM.") ("$extension 的輸出不符：" + ($lines -join ' / '))
        }
    }

    Test-Case 'E09 其他副檔名不輸出' {
        $path = Join-Path $root 'c.cs'
        [System.IO.File]::WriteAllText($path, "x`n", $utf8Bom)
        $lines = @(Invoke-Check (New-Input 'Write' $path))
        Assert-True ($lines.Count -eq 0) ('不應輸出：' + ($lines -join ' / '))
    }

    Test-Case 'E10 .md 檔案不存在時只輸出 check-markdown 提示' {
        $path = Join-Path $root 'missing.md'
        $lines = @(Invoke-Check (New-Input 'Write' $path))
        Assert-True ($lines.Count -eq 1 -and $lines[0] -ceq "[post-edit-write hook] $path was written. Please run check-markdown skill to verify Markdown formatting.") ('輸出不符：' + ($lines -join ' / '))
    }

    Test-Case 'E10b 規則與 hook 的須帶 BOM 清單一致：instructions.md Encoding Strategy 的 PowerShell 條與 CSV 條，等於 post-edit-write.ts 的 ALWAYS_BOM' {
        $hookText = [System.IO.File]::ReadAllText((Join-Path $repoRoot 'claude-plugins\ai-agents-hooks\hooks\core\post-edit-write.ts'), $utf8NoBom)
        $hookMatch = [regex]::Match($hookText, "const ALWAYS_BOM = \[(?<items>[^\]]*)\]")
        Assert-True $hookMatch.Success 'post-edit-write.ts 找不到 ALWAYS_BOM 陣列'
        $hookSet = @([regex]::Matches($hookMatch.Groups['items'].Value, "'\.(?<ext>[A-Za-z0-9]+)'") | ForEach-Object { $_.Groups['ext'].Value.ToLowerInvariant() } | Sort-Object -Unique)
        $ruleLines = @([System.IO.File]::ReadAllLines((Join-Path $repoRoot 'instructions.md'), $utf8NoBom) | Where-Object { $_.StartsWith('  - **PowerShell', [StringComparison]::Ordinal) -or $_.StartsWith('  - **CSV', [StringComparison]::Ordinal) })
        Assert-True ($ruleLines.Count -eq 2) ('instructions.md 應恰有兩行以「  - **PowerShell」與「  - **CSV」開頭，實際 ' + $ruleLines.Count)
        $ruleSet = @($ruleLines | ForEach-Object { [regex]::Matches($_, '`\*\.(?<ext>[A-Za-z0-9]+)`') } | ForEach-Object { $_.Groups['ext'].Value.ToLowerInvariant() } | Sort-Object -Unique)
        Assert-True ($ruleSet.Count -gt 0 -and $hookSet.Count -gt 0) '兩側都應取得至少一個副檔名'
        Assert-True (($ruleSet -join ',') -ceq ($hookSet -join ',')) ('清單不一致：規則 [' + ($ruleSet -join ',') + '] hook [' + ($hookSet -join ',') + ']')
    }

    Test-Case 'E11 非 Edit 或 Write、缺 file_path 與非 JSON 的輸入不輸出' {
        foreach ($inputText in @((New-Input 'Read' $mdPath), '{"tool_name":"Write","tool_input":{}}', 'not json', '')) {
            $lines = @(Invoke-Check $inputText)
            Assert-True ($lines.Count -eq 0) ("不應輸出：$inputText → " + ($lines -join ' / '))
        }
    }

    Test-Case 'C01 含破折號的 .md 回傳含 WARNING 的 additionalContext，不含泛用提示' {
        $text = "第一行`n這裡${dash}轉折`n"
        [System.IO.File]::WriteAllText($mdPath, $text, $utf8NoBom)
        $lines = @(Invoke-Check (New-Input 'Write' $mdPath -Content $text) 'post-edit-write-context')
        Assert-True ($lines.Count -eq 1) ('輸出行數不符：' + ($lines -join ' / '))
        $output = $lines[0] | ConvertFrom-Json
        Assert-True ($output.hookSpecificOutput.hookEventName -ceq 'PostToolUse') 'hookEventName 不符'
        $context = [string]$output.hookSpecificOutput.additionalContext
        Assert-True ($context.Contains("[post-edit-write hook] WARNING: $mdPath contains forbidden full-width dash")) ('缺少 WARNING：' + $context)
        Assert-True ($context.Contains("  written line 2: 這裡${dash}轉折")) ('缺少逐行清單：' + $context)
        Assert-True (-not $context.Contains('was written. Please run check-markdown skill')) ('不應含泛用提示：' + $context)
    }

    Test-Case 'C02 乾淨的 .md 不回傳 additionalContext，泛用提示仍在 debug log' {
        [System.IO.File]::WriteAllText($mdPath, "# 標題`n`n一般段落。`n", $utf8NoBom)
        $context = @(Invoke-Check (New-Input 'Write' $mdPath) 'post-edit-write-context')
        Assert-True ($context.Count -eq 0) ('不應回傳 additionalContext：' + ($context -join ' / '))
        $log = @(Invoke-Check (New-Input 'Write' $mdPath))
        Assert-True ($log.Count -eq 1 -and $log[0] -ceq $writtenLine) ('debug log 不符：' + ($log -join ' / '))
    }

    Test-Case 'C03 .ps1 缺 BOM 回傳 WARNING，帶 BOM 時不回傳' {
        $path = Join-Path $root 'ctx.ps1'
        [System.IO.File]::WriteAllText($path, "x`n", $utf8NoBom)
        $lines = @(Invoke-Check (New-Input 'Write' $path) 'post-edit-write-context')
        Assert-True ($lines.Count -eq 1) ('輸出行數不符：' + ($lines -join ' / '))
        $context = [string](($lines[0] | ConvertFrom-Json).hookSpecificOutput.additionalContext)
        Assert-True ($context -ceq "[post-edit-write hook] WARNING: $path is missing UTF-8 BOM. '.ps1' files require BOM. Please rewrite the file as UTF-8 with BOM.") ('WARNING 不符：' + $context)
        [System.IO.File]::WriteAllText($path, "x`n", $utf8Bom)
        $lines = @(Invoke-Check (New-Input 'Write' $path) 'post-edit-write-context')
        Assert-True ($lines.Count -eq 0) ('帶 BOM 不應回傳：' + ($lines -join ' / '))
    }

    Test-Case 'C04 散文冒號 REVIEW 與其逐行清單不在 additionalContext，仍在 debug log' {
        $text = "這是重點：所有請求都會驗證。`n"
        [System.IO.File]::WriteAllText($mdPath, $text, $utf8NoBom)
        $context = @(Invoke-Check (New-Input 'Write' $mdPath -Content $text) 'post-edit-write-context')
        Assert-True ($context.Count -eq 0) ('不應回傳 additionalContext：' + ($context -join ' / '))
        $log = @(Invoke-Check (New-Input 'Write' $mdPath -Content $text))
        Assert-True ($log.Count -eq 3 -and $log[1].StartsWith("[post-edit-write hook] REVIEW: $mdPath has candidate prose-colon lines", [StringComparison]::Ordinal) -and $log[2] -ceq '  written line 1: 這是重點：所有請求都會驗證。') ('debug log 不符：' + ($log -join ' / '))
    }

    Test-Case 'C05 破折號與冒號同時出現時，additionalContext 只含破折號的 WARNING' {
        $text = "這是重點：所有請求${dash}都會驗證。`n"
        [System.IO.File]::WriteAllText($mdPath, $text, $utf8NoBom)
        $lines = @(Invoke-Check (New-Input 'Write' $mdPath -Content $text) 'post-edit-write-context')
        Assert-True ($lines.Count -eq 1) ('輸出行數不符：' + ($lines -join ' / '))
        $context = [string](($lines[0] | ConvertFrom-Json).hookSpecificOutput.additionalContext)
        Assert-True ($context.Contains('forbidden full-width dash') -and -not $context.Contains('prose-colon')) ('內容不符：' + $context)
    }

    Test-Case 'C06 Edit 既有含破折號的檔案：new_string 乾淨時不回傳，new_string 含破折號時只回傳本次寫入的行' {
        [System.IO.File]::WriteAllText($mdPath, "作者原文${dash}保留`n改好的一行`n", $utf8NoBom)
        $clean = @(Invoke-Check (New-Input 'Edit' $mdPath -NewString '改好的一行') 'post-edit-write-context')
        Assert-True ($clean.Count -eq 0) ('new_string 乾淨不應回傳：' + ($clean -join ' / '))
        $cleanLog = @(Invoke-Check (New-Input 'Edit' $mdPath -NewString '改好的一行'))
        Assert-True ($cleanLog.Count -eq 1 -and $cleanLog[0] -ceq $writtenLine) ('debug log 不符：' + ($cleanLog -join ' / '))
        $dirty = @(Invoke-Check (New-Input 'Edit' $mdPath -NewString "新的${dash}一行") 'post-edit-write-context')
        Assert-True ($dirty.Count -eq 1) ('輸出行數不符：' + ($dirty -join ' / '))
        $context = [string](($dirty[0] | ConvertFrom-Json).hookSpecificOutput.additionalContext)
        Assert-True ($context.Contains("  written line 1: 新的${dash}一行") -and -not $context.Contains('作者原文')) ('內容不符：' + $context)
    }

    Test-Case 'C08 Edit 片段位於既有圍欄區塊內時不回傳，位於區塊外時回傳' {
        $fence = '```'
        $line = "新的${dash}一行"
        [System.IO.File]::WriteAllText($mdPath, "# 標題`n`n${fence}text`n前`n${line}`n後`n${fence}`n", $utf8NoBom)
        $inside = @(Invoke-Check (New-Input 'Edit' $mdPath -NewString $line) 'post-edit-write-context')
        Assert-True ($inside.Count -eq 0) ('圍欄區塊內不應回傳：' + ($inside -join ' / '))
        [System.IO.File]::WriteAllText($mdPath, "# 標題`n`n${fence}text`n前`n${fence}`n`n${line}`n", $utf8NoBom)
        $outside = @(Invoke-Check (New-Input 'Edit' $mdPath -NewString $line) 'post-edit-write-context')
        Assert-True ($outside.Count -eq 1) ('圍欄區塊外應回傳：' + ($outside -join ' / '))
        $context = [string](($outside[0] | ConvertFrom-Json).hookSpecificOutput.additionalContext)
        Assert-True ($context.Contains("  written line 1: $line")) ('內容不符：' + $context)
    }

    Test-Case 'C09 Edit 片段內含圍欄標記時，以檔案前綴為起始狀態判定' {
        $fence = '```'
        $piece = "結束`n${fence}`n正文${dash}破折號"
        [System.IO.File]::WriteAllText($mdPath, "# 標題`n`n${fence}text`n前`n${piece}`n${fence}`n", $utf8NoBom)
        $lines = @(Invoke-Check (New-Input 'Edit' $mdPath -NewString $piece) 'post-edit-write-context')
        Assert-True ($lines.Count -eq 1) ('輸出行數不符：' + ($lines -join ' / '))
        $context = [string](($lines[0] | ConvertFrom-Json).hookSpecificOutput.additionalContext)
        Assert-True ($context.Contains("  written line 3: 正文${dash}破折號") -and -not $context.Contains('written line 1')) ('內容不符：' + $context)
    }

    Test-Case 'C07 取不到寫入文字（Write 缺 content）時不掃描破折號，仍有泛用提示' {
        [System.IO.File]::WriteAllText($mdPath, "第一行${dash}轉折`n", $utf8NoBom)
        $context = @(Invoke-Check (New-Input 'Write' $mdPath) 'post-edit-write-context')
        Assert-True ($context.Count -eq 0) ('不應回傳：' + ($context -join ' / '))
        $log = @(Invoke-Check (New-Input 'Write' $mdPath))
        Assert-True ($log.Count -eq 1 -and $log[0] -ceq $writtenLine) ('debug log 不符：' + ($log -join ' / '))
    }
}
finally {
    try { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction Stop } catch { Write-Warning "temp cleanup failed: $root" }
}

Write-Output ("PASSED {0} FAILED {1}" -f $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
