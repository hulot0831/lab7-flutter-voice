#!/bin/bash
# Lab7 B3 正式服务启动脚本（macOS / Linux）。
#
# 用法：
#   bash lab7_basic/start.sh --mock            # 前台运行 mock 全链路（Ctrl+C 停止）
#   bash lab7_basic/start.sh                  # 前台运行真实模型模式（默认 real）
#   bash lab7_basic/start.sh --mock -d        # 后台守护运行，PID/日志写入 runtime/mock/
#   bash lab7_basic/start.sh --lan -d         # 后台运行并监听 0.0.0.0（局域网联调）
#
# 所有额外参数原样传给 main.py（--host/--app-port/--device-port/--data-dir/--no-pace）。
# 端口固定：APP 8776（REST + /ws/asr），ESP32 8775（设备 WS）。
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
PY="$ROOT/lab6/.venv/bin/python"
if [ ! -x "$PY" ]; then
  PY="$(command -v python3)"
  echo "[start] 未找到 lab6/.venv，回退到 $PY（需已安装 aiohttp/sherpa_onnx 等依赖）"
fi

MODE="real"
DAEMON=0
APP_PORT=8776
ARGS=()
for a in "$@"; do
  case "$a" in
    --mock) MODE="mock"; ARGS+=("$a") ;;
    --real) MODE="real"; ARGS+=("$a") ;;
    -d|--daemon) DAEMON=1 ;;
    -f|--foreground) DAEMON=0 ;;
    *)
      case "$PREV" in
        --app-port) APP_PORT="$a" ;;
      esac
      ARGS+=("$a")
      ;;
  esac
  PREV="$a"
done

RUNDIR="$DIR/runtime/$MODE"
mkdir -p "$RUNDIR" "$DIR/evidence/B3"

if [ "$DAEMON" != "1" ]; then
  echo "[start] 前台启动 mode=$MODE（Ctrl+C 停止）；后台运行请加 -d"
  exec "$PY" -B -u "$DIR/main.py" "${ARGS[@]+"${ARGS[@]}"}"
fi

LOG="$RUNDIR/server.log"
nohup "$PY" -B -u "$DIR/main.py" "${ARGS[@]+"${ARGS[@]}"}" >>"$LOG" 2>&1 &
PID=$!
echo "$PID" > "$RUNDIR/start.pid"
# main.py 完成启动后也会写 server.pid（同一 PID）；这里先落一份启动 pid
echo "$PID" > "$RUNDIR/server.pid"
echo "[start] 后台启动 mode=$MODE pid=$PID"
echo "[start] 日志: $LOG"

# real 模式冷启动需加载 Sherpa 并可能自起 llama-server，等待上限 180s
for i in $(seq 1 360); do
  if ! kill -0 "$PID" 2>/dev/null; then
    echo "[start] 进程已退出，日志末尾："
    tail -30 "$LOG"
    exit 1
  fi
  if curl -sf "http://127.0.0.1:$APP_PORT/api/health" >/dev/null 2>&1; then
    echo "[start] 健康检查通过: http://127.0.0.1:$APP_PORT/api/health"
    curl -s "http://127.0.0.1:$APP_PORT/api/health" | "$PY" -m json.tool 2>/dev/null | head -20 || true
    echo "[start] 停止: bash lab7_basic/stop.sh --$MODE"
    exit 0
  fi
  sleep 0.5
done
echo "[start] 等待健康检查超时，日志末尾："
tail -30 "$LOG"
exit 1
