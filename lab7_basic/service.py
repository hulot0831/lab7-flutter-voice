"""B3 正式服务装配：单进程双端口 + mock/real 完全隔离。

端口（课件 P69）：
  * 8776  APP：REST + /ws/asr（api.build 产出的 aiohttp Application）
  * 8775  ESP32：设备 WebSocket 网关（devices.build_device_app）

隔离约定：
  * --mock 数据目录 lab7_basic/runtime/mock/：独立 lab7.db、compare_mock.*、llama 不启动；
  * real   数据目录 lab7_basic/runtime/real/：独立 lab7.db、compare_real.*；
  * 两者均不写 lab7_basic/lab7.db（B1 旧库）与 runs/ 历史实验目录。

真实 LLM 复用顺序：先探测课件约定的 8080/8081 兼容 llama-server（命中则复用，
本进程退出时不关闭外部服务）；否则用 tasks.local_model 在随机本地端口自起
llama-server（Qwen3.5-2B），退出时只终止本进程自己拉起的子进程。
"""
from __future__ import annotations

import asyncio
import json
import os
import socket
import time
from contextlib import asynccontextmanager
from pathlib import Path

from aiohttp import ClientSession, ClientTimeout, web

import api
import mock_stack
from devices import DeviceGateway, DeviceRegistry, build_device_app
from tasks import MODEL, local_model
from voice import MacSayTTS

BASE_DIR = Path(__file__).resolve().parent
RUNTIME_DIR = BASE_DIR / "runtime"
DEFAULT_APP_PORT = 8776
DEFAULT_DEVICE_PORT = 8775
LLM_PROBE_PORTS = (8080, 8081)


def resolve_data_dir(mode: str, override: str | os.PathLike | None = None) -> Path:
    if override:
        path = Path(override).expanduser().resolve()
    else:
        path = RUNTIME_DIR / ("mock" if mode == "mock" else "real")
    path.mkdir(parents=True, exist_ok=True)
    return path


def port_free(host: str, port: int) -> bool:
    """绑定前探测端口是否空闲（仅用于给出清晰报错，不做杀进程）。"""
    probe_host = "127.0.0.1" if host in ("0.0.0.0", "::") else host
    family = socket.AF_INET
    with socket.socket(family, socket.SOCK_STREAM) as sock:
        sock.settimeout(0.3)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            sock.bind((probe_host, port))
        except OSError:
            return False
    return True


async def probe_external_llm(ports=LLM_PROBE_PORTS) -> str | None:
    """探测已运行的 OpenAI/llama.cpp 兼容服务；命中 /health 200 则返回 base_url。"""
    timeout = ClientTimeout(total=1.2)
    for port in ports:
        base = f"http://127.0.0.1:{port}"
        try:
            async with ClientSession(timeout=timeout) as session:
                async with session.get(f"{base}/health") as resp:
                    if resp.status == 200:
                        return base
        except Exception:
            continue
    return None


class ServerStack:
    """持有两个 aiohttp runner、设备网关注册表、LLM 会话与生命周期清理。"""

    def __init__(self, mode: str = "real", host: str = "127.0.0.1",
                 app_port: int = DEFAULT_APP_PORT, device_port: int = DEFAULT_DEVICE_PORT,
                 data_dir: Path | None = None, pace_device: bool = True):
        assert mode in ("mock", "real")
        self.mode = mode
        self.host = host
        self.app_port = app_port
        self.device_port = device_port
        self.data_dir = data_dir or resolve_data_dir(mode)
        self.pace_device = pace_device
        self.registry = DeviceRegistry()
        self.gateway: DeviceGateway | None = None
        self.app_runner: web.AppRunner | None = None
        self.device_runner: web.AppRunner | None = None
        self._llm_cm = None
        self._llm_session: ClientSession | None = None
        self._external_llm = False
        self.llm_url = ""
        self.started_at = time.time()

    # ---------- 启动 ----------

    async def _start_llm(self):
        if self.mode == "mock":
            # mock_generate 不使用 session；传占位对象，避免任何网络/模型加载。
            api.generate = mock_stack.mock_generate
            return object(), {"mode": "mock",
                              "engines": {"asr": "mock-deterministic",
                                          "tts": "mock-sine-220hz",
                                          "llm": "mock-scripted"},
                              "llm_url": ""}
        # real：优先复用已存在的 llama.cpp 兼容服务
        external = await probe_external_llm()
        if external:
            self._external_llm = True
            self.llm_url = external
            self._llm_session = ClientSession(base_url=external,
                                              timeout=ClientTimeout(total=120))
            session = self._llm_session
        else:
            # local_model 是 async context manager；手动进入并在 stop() 退出，
            # 仅终止它自己 Popen 的 llama-server。
            self._llm_cm = local_model(self.data_dir)
            session = await self._llm_cm.__aenter__()
            # 随机端口由 tasks.local_model 选择；从 session 取 base URL 仅用于展示
            self.llm_url = str(getattr(session, "_base_url", "")) or "local llama-server"
        info = {"mode": "real",
                "engines": {"asr": "Sherpa streaming ONNX (lab6/models/sherpa)",
                            "tts": "macOS say Tingting (lab6 MacSayTTS)",
                            "llm": MODEL,
                            "llm_url": self.llm_url,
                            "llm_reused": bool(external)},
                "llm_url": self.llm_url}
        return session, info

    async def start(self):
        self.data_dir.mkdir(parents=True, exist_ok=True)
        for label, port in (("APP", self.app_port), ("ESP32", self.device_port)):
            if not port_free(self.host, port):
                raise RuntimeError(
                    f"{label} 端口 {port} 已被占用；请先运行 lab7_basic/stop.sh 或"
                    f"用 --app-port/--device-port 换端口（不会替你结束未知进程）。")

        session, engine_info = await self._start_llm()

        if self.mode == "mock":
            speech_app = mock_stack.build_mock_speech_app()
            device_tts = mock_stack.MockTTS()
        else:
            speech_app = None  # api.build 内调用真实 voice.speech_app()（warm Sherpa）
            device_tts = MacSayTTS({"say_voice": "Tingting"})

        self.gateway = DeviceGateway(self.registry, device_tts, pace=self.pace_device)

        app = await api.build(
            self.data_dir, session,
            db_path=self.data_dir / "lab7.db",
            device_gateway=self.gateway,
            engine_info=engine_info,
            speech=speech_app,
            app_port=self.app_port,
            device_port=self.device_port)

        device_app = build_device_app(self.registry, self.gateway)

        self.app_runner = web.AppRunner(app, access_log=None)
        self.device_runner = web.AppRunner(device_app, access_log=None)
        await self.app_runner.setup()
        await self.device_runner.setup()
        await web.TCPSite(self.app_runner, self.host, self.app_port).start()
        await web.TCPSite(self.device_runner, self.host, self.device_port).start()

        self._write_pidfile(engine_info)
        return self

    def _write_pidfile(self, engine_info):
        payload = {
            "pid": os.getpid(), "mode": self.mode, "host": self.host,
            "app_port": self.app_port, "device_port": self.device_port,
            "data_dir": str(self.data_dir), "started_at": self.started_at,
            "llm_url": self.llm_url, "external_llm": self._external_llm,
            "engines": engine_info.get("engines", {}),
        }
        (self.data_dir / "server.json").write_text(
            json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        (self.data_dir / "server.pid").write_text(str(os.getpid()), encoding="utf-8")

    def listening_summary(self) -> str:
        scope = "局域网(0.0.0.0)" if self.host in ("0.0.0.0", "::") else "仅本机(127.0.0.1)"
        return (
            f"[B3] mode={self.mode} 监听范围={scope}\n"
            f"[B3] APP  REST+WS  http://{self._display_host()}:{self.app_port}  "
            f"(WS /ws/asr)\n"
            f"[B3] ESP32 网关    ws://{self._display_host()}:{self.device_port}/ws\n"
            f"[B3] 数据/报告目录 {self.data_dir}\n"
            f"[B3] LLM           {self.llm_url or 'mock-scripted'}"
            + ("（复用外部已运行服务，退出不关闭它）" if self._external_llm else "")
        )

    def _display_host(self) -> str:
        return "127.0.0.1" if self.host in ("0.0.0.0", "::") else self.host

    # ---------- 停止 ----------

    async def stop(self):
        errors = []
        for runner in (self.app_runner, self.device_runner):
            if runner is not None:
                try:
                    await runner.cleanup()
                except Exception as exc:  # noqa: BLE001
                    errors.append(repr(exc))
        self.app_runner = self.device_runner = None

        if self._llm_cm is not None:
            try:
                await self._llm_cm.__aexit__(None, None, None)
            except Exception as exc:  # noqa: BLE001
                errors.append(repr(exc))
            self._llm_cm = None
        if self._llm_session is not None and not self._llm_session.closed:
            try:
                await self._llm_session.close()
            except Exception as exc:  # noqa: BLE001
                errors.append(repr(exc))
            self._llm_session = None

        for name in ("server.pid",):
            try:
                (self.data_dir / name).unlink(missing_ok=True)
            except OSError:
                pass
        if errors:
            print("[B3] cleanup warnings:", "; ".join(errors))


@asynccontextmanager
async def running_stack(**kwargs):
    """测试/自检可选的异步上下文（正式入口 main.py 直接用 start/stop）。"""
    stack = ServerStack(**kwargs)
    await stack.start()
    try:
        yield stack
    finally:
        await stack.stop()
