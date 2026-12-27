#!/usr/bin/env python3
"""Lab7 B3 正式常驻服务入口（单进程、双端口）。

用法（Mac，使用 Lab6 已建好的虚拟环境）：
  # mock 全链路自检模式（不加载真实模型，数据在 runtime/mock/）
  lab6/.venv/bin/python lab7_basic/main.py --mock

  # 真实模型模式（Sherpa + say Tingting + Qwen3.5-2B；数据在 runtime/real/）
  lab6/.venv/bin/python lab7_basic/main.py

  # 局域网联调（监听 0.0.0.0，手机/ESP32 可经本机 LAN IP 接入）
  lab6/.venv/bin/python lab7_basic/main.py --lan

端口固定：APP REST+WS 8776；ESP32 设备 WS 8775。
默认仅绑定 127.0.0.1；--lan 或 --host 0.0.0.0 才对局域网开放。
"""
from __future__ import annotations

import argparse
import asyncio
import signal
import sys
from pathlib import Path

# 以文件路径直接运行时确保能 import 同目录模块
sys.path.insert(0, str(Path(__file__).resolve().parent))

from service import (  # noqa: E402
    DEFAULT_APP_PORT, DEFAULT_DEVICE_PORT, ServerStack, resolve_data_dir)


def parse_args(argv=None):
    p = argparse.ArgumentParser(description="Lab7 B3 正式服务端（APP:8776 + ESP32:8775）")
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--mock", action="store_true",
                      help="使用离线脚本化 mock 引擎（不加载模型，数据隔离到 runtime/mock）")
    mode.add_argument("--real", action="store_true",
                      help="使用真实本地模型（默认；数据隔离到 runtime/real）")
    p.add_argument("--lan", action="store_true",
                   help="监听 0.0.0.0，允许局域网内手机/ESP32 接入（默认仅本机 127.0.0.1）")
    p.add_argument("--host", default=None,
                   help="显式指定绑定地址，覆盖 --lan 与默认值")
    p.add_argument("--app-port", type=int, default=DEFAULT_APP_PORT, help="APP 端口，默认 8776")
    p.add_argument("--device-port", type=int, default=DEFAULT_DEVICE_PORT,
                   help="ESP32 设备 WS 端口，默认 8775")
    p.add_argument("--data-dir", default=None,
                   help="覆盖数据/报告目录（默认按模式使用 runtime/mock 或 runtime/real）")
    p.add_argument("--no-pace", action="store_true",
                   help="设备 PCM 帧不按实时节奏限速（测试用，正式联调勿开）")
    return p.parse_args(argv)


async def amain(args) -> int:
    mode = "mock" if args.mock else "real"
    if args.host:
        host = args.host
    else:
        host = "0.0.0.0" if args.lan else "127.0.0.1"
    data_dir = resolve_data_dir(mode, args.data_dir)

    stack = ServerStack(
        mode=mode, host=host,
        app_port=args.app_port, device_port=args.device_port,
        data_dir=data_dir, pace_device=not args.no_pace)

    stop_event = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig_name in ("SIGINT", "SIGTERM"):
        sig = getattr(signal, sig_name, None)
        if sig is None:
            continue
        try:
            loop.add_signal_handler(sig, stop_event.set)
        except NotImplementedError:
            # Windows 事件循环不支持 add_signal_handler；依赖 KeyboardInterrupt。
            signal.signal(sig, lambda *_: stop_event.set())

    try:
        await stack.start()
    except Exception as exc:  # noqa: BLE001
        print(f"[B3] 启动失败: {type(exc).__name__}: {exc}", file=sys.stderr)
        await stack.stop()
        return 2

    print(stack.listening_summary(), flush=True)
    print("[B3] 健康检查: curl -s http://127.0.0.1:%d/api/health" % args.app_port, flush=True)
    print("[B3] 按 Ctrl+C 停止（stop.sh 仅终止本服务写入的 server.pid）", flush=True)

    try:
        await stop_event.wait()
    except (KeyboardInterrupt, asyncio.CancelledError):
        pass
    finally:
        print("\n[B3] 正在停止服务并清理子进程 ...", flush=True)
        await stack.stop()
        print("[B3] 已停止。", flush=True)
    return 0


def main():
    args = parse_args()
    try:
        return asyncio.run(amain(args))
    except KeyboardInterrupt:
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
