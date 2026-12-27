# Lab7 B3 停止脚本（Windows PowerShell 5.1+ 兼容入口）
#
# 只停止 runtime\<mode>\server.pid 中由 start.ps1 / main.py 启动的进程；
# 停止前用 Win32_Process.CommandLine 校验该 PID 确实是 lab7_basic\main.py，
# 避免 PID 复用误杀。不按端口/进程名做广谱 Stop-Process。
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File .\lab7_basic\stop.ps1
#   powershell -ExecutionPolicy Bypass -File .\lab7_basic\stop.ps1 -Mock
#   powershell -ExecutionPolicy Bypass -File .\lab7_basic\stop.ps1 -Real
param(
    [switch]$Mock,
    [switch]$Real
)

$Dir = Split-Path -Parent $MyInvocation.MyCommand.Path

if ($Mock) { $Modes = @("mock") }
elseif ($Real) { $Modes = @("real") }
else { $Modes = @("mock", "real") }

foreach ($Mode in $Modes) {
    $PidFile = Join-Path $Dir ("runtime\" + $Mode + "\server.pid")
    if (-not (Test-Path $PidFile)) {
        Write-Host "[stop] $Mode：无 server.pid（$PidFile）"
        continue
    }
    $ProcId = 0
    [void][int]::TryParse((Get-Content $PidFile -First 1), [ref]$ProcId)
    if ($ProcId -le 0) {
        Remove-Item $PidFile -Force
        continue
    }
    $Proc = Get-Process -Id $ProcId -ErrorAction SilentlyContinue
    if (-not $Proc) {
        Write-Host "[stop] $Mode pid=$ProcId 已不在运行，清理 pid 文件"
        Remove-Item $PidFile -Force
        continue
    }
    # 安全校验：命令行必须包含 lab7_basic 与 main.py
    $Cim = Get-CimInstance Win32_Process -Filter "ProcessId = $ProcId" -ErrorAction SilentlyContinue
    if ($Cim -and $Cim.CommandLine -and
        ($Cim.CommandLine -like "*lab7_basic*main.py*")) {
        Write-Host "[stop] 停止 $Mode 服务 pid=$ProcId"
        Stop-Process -Id $ProcId -Force
        Start-Sleep -Seconds 1
        Write-Host "[stop] $Mode pid=$ProcId 已发送停止"
    } else {
        Write-Warning "[stop] 跳过 pid=$ProcId：命令行不匹配 lab7_basic\main.py（PID 可能已被复用），请人工确认"
    }
    Remove-Item $PidFile -Force -ErrorAction SilentlyContinue
}
