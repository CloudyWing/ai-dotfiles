#Requires -Version 7.0
# 入口命令 shim：只轉送引數。不得加入 param 或 CmdletBinding，否則 -WhatIf 等共通參數會被本檔吃掉而不轉送。
& (Join-Path $PSScriptRoot '..\scripts\entry\Invoke-EntryCommand.ps1') @args
exit $LASTEXITCODE
