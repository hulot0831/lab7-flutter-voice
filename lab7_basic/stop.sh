#!/bin/bash
# Lab7 B3 停止脚本（macOS / Linux）。
#
# 只停止本项目 start.sh / main.py 写入 runtime/<mode>/server.pid（或 start.pid）
# 的进程；杀之前校验该 PID 的命令行确实包含 lab7_basic/main.py，避免 PID 复用
# 误杀。绝不按端口或进程名大范围 pkill。
#
# 用法：
#   bash lab7_basic/stop.sh            # 停止 runtime/mock 与 runtime/real 下记录的服务
#   bash lab7_basic/stop.sh --mock     # 只停 mock
#   bash lab7_basic/stop.sh --real     # 只停 real
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

WHICH="all"
for a in "$@"; do
  case "$a" in
    --mock) WHICH="mock" ;;
    --real) WHICH="real" ;;
  esac
done

stop_one() {
  local mode="$1"
  local rundir="$DIR/runtime/$mode"
  local stopped=0
  for name in server.pid start.pid; do
    local pidfile="$rundir/$name"
    [ -f "$pidfile" ] || continue
    local pid
    pid="$(cat "$pidfile" 2>/dev/null | tr -d '[:space:]')"
    if [ -z "$pid" ]; then
      rm -f "$pidfile"
      continue
    fi
    if ! kill -0 "$pid" 2>/dev/null; then
      echo "[stop] $mode $name pid=$pid 已不在运行，清理 pid 文件"
      rm -f "$pidfile"
      continue
    fi
    # 安全校验：只杀命令行包含 lab7_basic/main.py 的进程
    if ! ps -p "$pid" -o command= 2>/dev/null | grep -q "lab7_basic/main.py"; then
      echo "[stop] 跳过 pid=${pid}：命令行不是 lab7_basic/main.py（可能 PID 已被复用），请人工确认"
      rm -f "$pidfile"
      continue
    fi
    echo "[stop] 停止 $mode 服务 pid=${pid}（TERM，等待优雅退出）"
    kill -TERM "$pid" 2>/dev/null || true
    for i in $(seq 1 20); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.4
    done
    if kill -0 "$pid" 2>/dev/null; then
      echo "[stop] pid=$pid 未在 8s 内退出，发送 KILL"
      kill -KILL "$pid" 2>/dev/null || true
    fi
    echo "[stop] $mode pid=$pid 已停止"
    stopped=1
    rm -f "$pidfile"
  done
  if [ "$stopped" = "0" ]; then
    echo "[stop] ${mode}：未找到运行中的 pid 记录（${rundir}）"
  fi
}

if [ "$WHICH" = "all" ]; then
  stop_one mock
  stop_one real
else
  stop_one "$WHICH"
fi
