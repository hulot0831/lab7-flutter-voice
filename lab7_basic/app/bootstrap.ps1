<#
.SYNOPSIS
    Voice Lab（lab7_basic/app）平台工程引导脚本 —— Windows PowerShell 5.1+ / pwsh 7

.DESCRIPTION
    仅保留 lib\、pubspec.yaml、scripts\ 等源码时，重新生成缺失的
    android / ios / macos 平台工程，恢复三端必要权限配置，并拉取依赖。
    幂等：已存在的平台目录不会重新生成；lib\ 等业务代码绝不覆盖。
    注意：ios/macos 的实际编译运行只能在 macOS 主机上完成；Windows 侧可生成
    平台目录并完成 Android 开发。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1
    powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1 -Platforms android
#>
[CmdletBinding()]
param(
    [string[]]$Platforms = @('android', 'ios', 'macos'),
    [switch]$Check
)

$ErrorActionPreference = 'Stop'

$AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $AppDir

# 1. 检查 flutter
$flutter = Get-Command flutter -ErrorAction SilentlyContinue
if (-not $flutter) {
    Write-Error "[bootstrap] 未找到 flutter，请先安装 Flutter 并将 bin 目录加入 PATH。macOS/Linux 课程环境可 source lab7_basic/evidence/env/lab7_env.sh。"
    exit 127
}

# 2. 源码完整性检查
foreach ($f in @('pubspec.yaml', 'lib\main.dart', 'scripts\configure_native.dart')) {
    if (-not (Test-Path (Join-Path $AppDir $f))) {
        Write-Error "[bootstrap] 缺少必要文件：$f。$AppDir 不是保留的 Voice Lab 源码根，已中止（未做任何修改）。"
        exit 1
    }
}

# 3. 只为缺失平台执行 flutter create
$missing = @()
foreach ($p in $Platforms) {
    if (-not (Test-Path (Join-Path $AppDir $p))) {
        $missing += $p
    }
}

if ($missing.Count -gt 0) {
    $csv = ($missing -join ',')
    Write-Host "[bootstrap] 缺失平台目录：$($missing -join ', ')"
    Write-Host "[bootstrap] flutter create --project-name voice_lab --org cn.lab7 --platforms=$csv ."
    flutter create --project-name voice_lab --org cn.lab7 --platforms=$csv .
    if ($LASTEXITCODE -ne 0) { throw "[bootstrap] flutter create 失败（exit $LASTEXITCODE）" }
}
else {
    Write-Host "[bootstrap] 指定的平台目录均已存在，跳过 flutter create（保护已有原生配置）。"
}

# 4. 依赖
Write-Host "[bootstrap] flutter pub get"
flutter pub get
if ($LASTEXITCODE -ne 0) { throw "[bootstrap] flutter pub get 失败（exit $LASTEXITCODE）" }

# 5. 原生权限配置（幂等）
Write-Host "[bootstrap] dart run scripts/configure_native.dart"
dart run scripts/configure_native.dart
if ($LASTEXITCODE -ne 0) { throw "[bootstrap] configure_native.dart 执行失败（exit $LASTEXITCODE）" }

# 6. 可选静态检查
if ($Check) {
    Write-Host "[bootstrap] flutter analyze"
    flutter analyze
    if ($LASTEXITCODE -ne 0) { throw "[bootstrap] flutter analyze 发现问题（exit $LASTEXITCODE）" }
}

Write-Host ""
Write-Host "[bootstrap] 完成。"
Write-Host "  运行应用（连接设备/模拟器后）：flutter run"
Write-Host "  构建 Android APK：            flutter build apk --debug"
Write-Host "  iOS / macOS 构建请在 Mac 上执行 bash bootstrap.sh 后运行 flutter build ios/macos"
