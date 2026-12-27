#!/bin/bash
# Lab7 B3 自检入口（macOS / Linux）：运行 scripts/selfcheck.py 并留存控制台日志。
#
# 用法：
#   bash lab7_basic/selfcheck.sh --mode mock     # 自动起停 mock 服务跑 B1–B10
#   bash lab7_basic/selfcheck.sh --mode real     # 真实模型（首次会加载 Sherpa/Qwen）
#   bash lab7_basic/selfcheck.sh --mode mock --no-spawn   # 对接已用 start.sh 启动的服务
#
# selfcheck.py 自身还会写 evidence/B3/selfcheck_<mode>_<ts>.{json,log} 与 latest。
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
PY="$ROOT/lab6/.venv/bin/python"
if [ ! -x "$PY" ]; then
  PY="$(command -v python3)"
fi

MODE="mock"
case " $* " in
  *" --mode real "*|*"--mode=real"*) MODE="real" ;;
esac

TS="$(date +%Y%m%d-%H%M%S)"
LOG="$DIR/evidence/B3/selfcheck_${MODE}_wrapper_${TS}.log"
mkdir -p "$DIR/evidence/B3"

echo "[selfcheck] mode=$MODE python=$PY"
echo "[selfcheck] wrapper log: $LOG"
"$PY" -B -u "$DIR/scripts/selfcheck.py" "$@" 2>&1 | tee "$LOG"
CODE="${PIPESTATUS[0]}"
echo "[selfcheck] exit=${CODE}；结构化证据见 evidence/B3/selfcheck_${MODE}_latest.json"
exit "$CODE"
