# Lab7 B3 B1–B10 自检 PowerShell 兼容入口（Windows PowerShell 5.1+）
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File .\lab7_basic\selfcheck.ps1 -Mode mock
#   powershell -ExecutionPolicy Bypass -File .\lab7_basic\selfcheck.ps1 -Mode real
#   powershell -ExecutionPolicy Bypass -File .\lab7_basic\selfcheck.ps1 -Mode mock -NoSpawn
#
# 其余参数原样传给 scripts\selfcheck.py（-AppPort/-DevicePort/-DataDir 等需按
# selfcheck.py 的 argparse 名称以 --app-port 形式透传，或直接调用 python）。
param(
    [ValidateSet("mock", "real")]
    [string]$Mode = "mock",
    [switch]$NoSpawn,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$PassArgs
)

$ErrorActionPreference = "Stop"
$Dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root = Split-Path -Parent $Dir

$Python = Join-Path $Root "lab6\.venv\Scripts\python.exe"
if (-not (Test-Path $Python)) { $Python = "python" }

$Stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$Evidence = Join-Path $Dir "evidence\B3"
New-Item -ItemType Directory -Force -Path $Evidence | Out-Null
$Log = Join-Path $Evidence ("selfcheck_" + $Mode + "_wrapper_" + $Stamp + ".log")

$PyArgs = @("-B", "-u", (Join-Path $Dir "scripts\selfcheck.py"), "--mode", $Mode)
if ($NoSpawn) { $PyArgs += "--no-spawn" }
if ($PassArgs) { $PyArgs += $PassArgs }

Write-Host "[selfcheck] mode=$Mode python=$Python"
Write-Host "[selfcheck] wrapper log: $Log"
& $Python @PyArgs 2>&1 | Tee-Object -FilePath $Log
$Code = $LASTEXITCODE
Write-Host "[selfcheck] exit=$Code；结构化证据见 evidence\B3\selfcheck_${Mode}_latest.json"
exit $Code
