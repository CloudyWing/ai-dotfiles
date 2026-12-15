#Requires -Version 7.0
# 將 JSON 文字中的非 ASCII 字元轉成 \uXXXX 跳脫，讓輸出在任何主控台編碼下都是純 ASCII。
# 選派入口（Select-DispatchExecutor.ps1）與線狀態彙整（Get-LineStatus.ps1）共用本檔，兩者不各自實作。
# 本檔只定義函式，載入時不設定任何變數，函式不依賴呼叫端的變數，不載入其他檔案，不寫檔、不呼叫網路、不讀取環境變數、不啟動外部行程
# （Test-SelectDispatchExecutor.ps1 的 S03、S06 同時檢查本檔）。
# 本檔是字串簽章（-Json）；run-common\00-common.ps1 另有物件簽章（-InputObject）的同名函式，兩者不在同一個行程內同時載入，
# 載入本檔的腳本（選派入口與 Get-LineStatus.ps1）不載入 run-common\00-common.ps1。

function ConvertTo-AsciiJson {
    param([string]$Json)

    return [regex]::Replace($Json, '[^\u0000-\u007F]', [System.Text.RegularExpressions.MatchEvaluator] { param($match) '\u{0:x4}' -f [int][char]$match.Value[0] })
}
