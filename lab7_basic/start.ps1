# Lab7 B3 正式服务启动脚本（Windows PowerShell 5.1+ 兼容入口）
#
# 用法（在 lab7_basic 目录或仓库根目录）：
#   powershell -ExecutionPolicy Bypass -File .\lab7_basic\start.ps1 -Mock
#   powershell -ExecutionPolicy Bypass -File .\lab7_basic\start.ps1            # real
#   powershell -ExecutionPolicy Bypass -File .\lab7_basic\start.ps1 -Lan -Daemon
#
# 端口固定：APP 8776（REST + /ws/asr），ESP32 8775（设备 WS）。
# 注意：Windows 上建议使用课程虚拟环境 lab6\.venv\Scripts\python.exe；
#       真实语音引擎（Sherpa / 系统 TTS）以课程 Windows 环境实际安装为准。
param(
    [switch]$Mock,
    [switch]$Real,
    [switch]$Lan,
    [switch]$Daemon,
    [string]$HostAddr = "",
    [int]$AppPort = 8776,
    [int]$DevicePort = 8775,
    [string]$DataDir = ""
)

$ErrorActionPreference = "Stop"
$Dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root = Split-Path -Parent $Dir

$Python = Join-Path $Root "lab6\.venv\Scripts\python.exe"
if (-not (Test-Path $Python)) {
    Write-Warning "未找到 $Python，回退到 PATH 中的 python（需已安装 aiohttp 等依赖）"
    $Python = "python"
}

if ($Mock) { $Mode = "mock" } else { $Mode = "real" }
$RunDir = Join-Path $Dir ("runtime\" + $Mode)
New-Item -ItemType Directory -Force -Path $RunDir | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $Dir "evidence\B3") | Out-Null

$ArgList = @("-B", "-u", (Join-Path $Dir "main.py"))
if ($Mock) { $ArgList += "--mock" }
if ($Lan) { $ArgList += "--lan" }
if ($HostAddr -ne "") { $ArgList += @("--host", $HostAddr) }
$ArgList += @("--app-port", $AppPort, "--device-port", $DevicePort)
if ($DataDir -ne "") { $ArgList += @("--data-dir", $DataDir) }

if (-not $Daemon) {
    Write-Host "[start] 前台启动 mode=$Mode（Ctrl+C 停止；后台运行请加 -Daemon）"
    & $Python @ArgList
    exit $LASTEXITCODE
}

$OutLog = Join-Path $RunDir "server.log"
$ErrLog = Join-Path $RunDir "server.err.log"
$Proc = Start-Process -FilePath $Python -ArgumentList $ArgList -WorkingDirectory $Root `
    -RedirectStandardOutput $OutLog -RedirectStandardError $ErrLog `
    -WindowStyle Hidden -PassThru
Set-Content -Path (Join-Path $RunDir "server.pid") -Value $Proc.Id -Encoding ascii
Write-Host "[start] 后台启动 mode=$Mode pid=$($Proc.Id)"
Write-Host "[start] 日志: $OutLog / $ErrLog"

$HealthUrl = "http://127.0.0.1:$AppPort/api/health"
for ($i = 0; $i -lt 100; $i++) {
    if ($Proc.HasExited) {
        Write-Error "[start] 进程已退出，详见 $ErrLog"
        if (Test-Path $ErrLog) { Get-Content $ErrLog -Tail 30 }
        exit 1
    }
    try {
        $resp = Invoke-RestMethod -Uri $HealthUrl -TimeoutSec 2 -ErrorAction Stop
        Write-Host "[start] 健康检查通过: $HealthUrl"
        $resp | ConvertTo-Json -Depth 6
        Write-Host "[start] 停止: powershell -File .\lab7_basic\stop.ps1 -$Mode"
        exit 0
    } catch {
        Start-Sleep -Milliseconds 500
    }
}
Write-Error "[start] 等待健康检查超时，详见 $OutLog / $ErrLog"
exit 1
