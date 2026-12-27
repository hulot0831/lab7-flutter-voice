#!/usr/bin/env bash
# Voice Lab（lab7_basic/app）平台工程引导脚本 —— macOS / Linux
#
# 用途：仅保留 lib/、pubspec.yaml、scripts/ 等源码时，重新生成缺失的
#       macos / android / ios 平台工程，恢复三端必要权限配置，并拉取依赖。
# 特性：幂等。已存在的平台目录不会重新生成；lib/ 等业务代码绝不覆盖。
#
# 用法：
#   bash bootstrap.sh           # 补齐缺失平台 + pub get + 权限配置
#   bash bootstrap.sh --check   # 额外执行 flutter analyze

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$SCRIPT_DIR"
LAB7_ROOT="$(cd "$APP_DIR/.." && pwd)"
ENV_SH="$LAB7_ROOT/evidence/env/lab7_env.sh"

# 1. 载入课程统一环境（含工具链 flutter / pod / pub 镜像），若存在
if [[ -f "$ENV_SH" ]]; then
  # shellcheck disable=SC1090
  source "$ENV_SH"
fi

if ! command -v flutter >/dev/null 2>&1; then
  echo "[bootstrap] 未找到 flutter，请先安装 Flutter 或检查环境脚本：$ENV_SH" >&2
  exit 127
fi

cd "$APP_DIR"

# 2. 源码完整性检查，避免在错误目录执行 flutter create
for f in pubspec.yaml lib/main.dart scripts/configure_native.dart; do
  if [[ ! -f "$f" ]]; then
    echo "[bootstrap] 缺少必要文件：$f" >&2
    echo "[bootstrap] $APP_DIR 不是保留的 Voice Lab 源码根，已中止（未做任何修改）。" >&2
    exit 1
  fi
done

# 3. 只为缺失的平台目录执行 create；已存在的原生工程（含手工窗口/签名配置）保持不动
ALL_PLATFORMS=(macos android ios)
MISSING=()
for p in "${ALL_PLATFORMS[@]}"; do
  if [[ ! -d "$p" ]]; then
    MISSING+=("$p")
  fi
done

if [[ ${#MISSING[@]} -gt 0 ]]; then
  PLATFORMS_CSV="$(IFS=,; echo "${MISSING[*]}")"
  echo "[bootstrap] 缺失平台目录：${MISSING[*]}"
  echo "[bootstrap] flutter create --project-name voice_lab --org cn.lab7 --platforms=$PLATFORMS_CSV ."
  flutter create --project-name voice_lab --org cn.lab7 --platforms="$PLATFORMS_CSV" .
else
  echo "[bootstrap] macos/android/ios 平台目录均已存在，跳过 flutter create（保护已有原生配置）。"
fi

# 4. 恢复依赖
echo "[bootstrap] flutter pub get"
flutter pub get

# 5. 幂等写入：macOS 网络/麦克风 entitlement 与用途说明、
#    Android 网络/录音/明文局域网 HTTP、iOS 麦克风/语音识别/局域网 HTTP
echo "[bootstrap] dart run scripts/configure_native.dart"
dart run scripts/configure_native.dart

# 6. 可选静态检查
if [[ "${1:-}" == "--check" ]]; then
  echo "[bootstrap] flutter analyze"
  flutter analyze
fi

echo ""
echo "[bootstrap] 完成。常用命令："
echo "  运行 macOS 应用： cd \"$APP_DIR\" && flutter run -d macos"
echo "  构建 macOS 应用： cd \"$APP_DIR\" && flutter build macos --debug"
LAB7_ROOT="$(cd "$APP_DIR/../.." && pwd)"
if [[ -f "$LAB7_ROOT/lab7_basic/main.py" ]]; then
  echo "  启动 mock 后端：  cd \"$LAB7_ROOT\" && lab6/.venv/bin/python lab7_basic/main.py --mock --data-dir lab7_basic/runtime/flutter_dev_mock"
  echo "  启动 real 后端：  cd \"$LAB7_ROOT\" && lab6/.venv/bin/python lab7_basic/main.py --real --data-dir lab7_basic/runtime/flutter_dev_real"
else
  echo "  （当前为独立源码副本，未找到 $LAB7_ROOT/lab7_basic/main.py；"
  echo "   服务端联调请在完整 AIOT/lab7_basic 工程的 app/ 目录运行本脚本。）"
fi
