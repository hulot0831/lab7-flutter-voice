# Lab7 APP 接口契约（protocol_app.md）

> 面向后续 Flutter 与 Android(Kotlin) / iOS(Swift) / 鸿蒙(ArkTS) 三套原生客户端。
> 本契约对应 `lab7_basic/main.py` 实现的 B3 正式服务（协议版本 `1.1`），
> 由 `scripts/selfcheck.py` 对实际运行服务逐项验收（B1–B10）。

## 1. 连接与启动

| 用途 | 地址（本机默认） | 说明 |
|---|---|---|
| APP REST + 流式识别 | `http://127.0.0.1:8776` | 手机/模拟器访问；`--lan` 后监听 `0.0.0.0`，改用电脑 LAN IP |
| APP 流式 ASR | `ws://127.0.0.1:8776/ws/asr` | WebSocket |
| ESP32 设备网关 | `ws://127.0.0.1:8775/ws` | **设备专用，不是 APP 接口**（见附录 A） |

启动（Mac，使用 Lab6 虚拟环境）：

```bash
lab6/.venv/bin/python lab7_basic/main.py --mock   # 离线 mock，不加载模型，数据 runtime/mock/
lab6/.venv/bin/python lab7_basic/main.py          # 真实模型，数据 runtime/real/
lab6/.venv/bin/python lab7_basic/main.py --lan    # 开放局域网
# 或 bash lab7_basic/start.sh --mock -d ；停止 bash lab7_basic/stop.sh
```

- 请求/响应体除 `POST /api/asr`、`POST /api/tts` 为二进制外，均为 `application/json; charset=utf-8`。
- 请求体上限 32 MB。
- **mock 与 real 的 SQLite 数据库、CSV/HTML 报告目录完全隔离**：
  `lab7_basic/runtime/mock/` 与 `lab7_basic/runtime/real/`，切换模式不会混数据。

## 2. 通用约定

### 2.1 统一错误体

所有 4xx/5xx 返回：

```json
{ "code": 400, "error": "invalid text" }
```

常见：`400` 参数/JSON/枚举/指标非法；`404` 记录或语料不存在；`500` 服务内部错误。

### 2.2 列表与分页

`GET /api/{meetings|translations|lifelogs}?limit=50&offset=0&q=关键词`

- `limit` 1–200（默认 50），`offset ≥ 0`；非法返回 `400 invalid limit or offset`。
- 统一返回 `{ "items": [ ... ], "count": 12 }`，`count` 为过滤后总数（不是本页条数）。
- `lifelogs` 额外支持 `category=工作|学习|健康|家庭|财务|旅行|其他`，非法分类返回 400。
- 数组字段（`decisions/actions/keywords/tags`）服务端已解析为 JSON 数组。

### 2.3 指标口径

- 音频统一 **16 kHz / 16 bit / 单声道 PCM s16le**；码率 32000 字节/秒。
- `audio_ms = bytes / 32`（毫秒）；`rtf = total_ms / audio_ms`。
- CER 由服务端统一计算：中文按字、英文按词（`cer(ref, hyp)`）。
  例：`cer("今天开会","今天散会") = 0.25`。
- `engine` 枚举：`app`（端侧识别，`bytes` 按课件口径上报 `0`）、`server`（服务端识别，上报真实字节）。
- `kind` 枚举：`asr`、`tts`。
- `platform` 建议：`android` / `ios` / `windows` / `macos` / `linux`；模拟器填 `*-sim`。

## 3. 端点

### 3.1 健康检查 `GET /api/health` → B1

```json
{
  "mode": "real",
  "engines": { "asr": "Sherpa streaming ONNX (...)", "tts": "macOS say Tingting (...)",
               "llm": "Qwen3.5-2B-Q4_K_M.gguf", "llm_url": "http://127.0.0.1:53xxx",
               "llm_reused": false },
  "protocol_version": "1.1", "app_port": 8776, "device_port": 8775,
  "device_enabled": true, "device_count": 0, "devices": [],
  "llm_url": "http://127.0.0.1:53xxx", "uptime": 12.34
}
```

- 无设备注入的旧测试形态为 `device_enabled=false, devices=[]`（正式 main.py 恒注入网关）。
- `devices[]` 元素含 `device_id/device/version/sample_rate/connected_s/frames_sent/...` 诊断字段。

### 3.2 一次性识别 `POST /api/asr` → B2

- 请求：原始 PCM body；或 `POST /api/asr?format=wav` 发送完整 WAV（服务端校验 1/2/16000 并去头）。
- 空 body、奇数长度 PCM、非法 WAV 返回 400。

```json
{ "text": "识别文本", "ms": 83.21, "audio_ms": 6250.0, "rtf": 0.0133, "bytes": 200000 }
```

### 3.3 流式识别 `WS /ws/asr` → B3

客户端发送：

1. 文本帧 `{"type":"start","sample_rate":16000}`（必须；否则服务端以 1008 关闭）；
2. 若干二进制帧（建议 640 B = 20 ms）；
3. 文本帧 `{"type":"stop"}`。

服务端依次推送：

- `{"type":"ready"}`
- 0..N 条 `{"type":"partial","text":"..."}` 和/或 `{"type":"segment","text":"..."}`
- 结束帧 `{"type":"final","text":"全文","ms":123.4}`

### 3.4 语音合成 `POST /api/tts` → B4

请求：`{"text":"要合成的中文"}`（空/非字符串 → 400）。
响应：`200`，`Content-Type: application/octet-stream`，body 为 **raw PCM s16le 16k mono**（无 WAV 头；客户端自行加 44 字节头或用 AudioTrack 播放）。计时响应头：

| Header | 含义 |
|---|---|
| `X-TTS-First-Ms` | 首块/合成耗时（macOS `say` 为整段合成时间） |
| `X-TTS-Ms` | 总耗时 |
| `X-Audio-Ms` | 音频时长（`len(pcm)/32`） |
| `X-RTF` | `X-TTS-Ms / X-Audio-Ms` |

### 3.5 会议纪要 `POST /api/meeting/summarize` → B5

请求：

```json
{ "title": "周会（可选）", "transcript": "会议转写全文（必填）",
  "duration_ms": 180000, "asr_engine": "app" }
```

响应（落库 meetings，含 `id`）：

```json
{ "id": 3, "summary": "……", "decisions": ["……"],
  "actions": [ { "task": "……", "owner": "", "due": "" } ],
  "keywords": ["……"], "input": "原文", "ms": 2310.5, "degraded": false }
```

`degraded=true` 表示模型两次尝试均未给出合法 JSON，服务端已用确定性结构降级（摘要保留原文），客户端应提示。

### 3.6 翻译 `POST /api/translate` → B6

请求：`{"text":"……","target":"en|zh","asr_engine":"app"}`；`target` 非法 → 400。

```json
{ "id": 7, "source": "zh", "target": "en", "translation": "……",
  "same_language": false, "ms": 900.1, "degraded": false }
```

- 语种由 CJK/拉丁字符占比在服务端检测（`source` 以模型/检测结果为准）。
- 当检测语种与 `target` 相同（如 zh→zh），**不调用模型**，原样返回且 `"same_language": true`。

### 3.7 生活记录 `POST /api/lifelog/parse` → B7

请求：`{"text":"今天跑步五公里，心情不错"}`。

```json
{ "id": 4, "title": "……", "category": "健康",
  "tags": ["跑步"], "mood": "不错",
  "actions": [ { "task": "", "owner": "", "due": "" } ],
  "input": "原文", "ms": 800.0, "degraded": false }
```

`category` 服务端归一到七分类枚举：**工作 / 学习 / 健康 / 家庭 / 财务 / 旅行 / 其他**（模型给出枚举外值时归“其他”）。

`GET /api/lifelogs/stats` → `{ "items": [ {"category":"工作","count":2}, ... 七项（含0） ], "count": 9 }`。

### 3.8 记录读写

| 方法与路径 | 说明 |
|---|---|
| `GET /api/meetings/{id}` / `translations/{id}` / `lifelogs/{id}` | 详情；非法 id → 400，不存在 → 404 |
| `DELETE /api/meetings/{id}` 等 | `{"ok":true,"id":id}`；不存在 → 404 |
| `GET /api/meetings?limit=&offset=&q=` 等 | 列表，见 2.2 |

### 3.9 对比指标上报 `POST /api/bench/submit` → B8

请求字段（**14 个规范指标键**，服务端另存 `id/notes`；`notes` 不进 CSV payload）：

```json
{
  "item_id": "zh_01",
  "platform": "android", "device": "Pixel-8", "engine": "app", "kind": "asr",
  "ref_text": "参考文本", "text": "识别文本", "model": "端侧模型名（可选）",
  "first_ms": 120.0, "total_ms": 120.0, "audio_ms": 5000.0,
  "bytes": 0,
  "notes": "可选备注，独立列保存"
}
```

规则：`engine∈{app,server}`、`kind∈{asr,tts}`；`item_id` 接受非空 str/int/float（布尔拒绝）；
`bytes≥0` 整数；`audio_ms/first_ms/total_ms` 必须为正数且 `first_ms ≤ total_ms`；
`asr` 行服务端计算 `cer`，`tts` 行 `cer` 为空。响应为落库后的完整行（含 `id/ok/cer/rtf`）。

### 3.10 对比报告 `GET /api/bench/report` → B8

- 无任何指标时 `400 {"code":400,"error":"no measurements"}`（缺数据不造假）。
- 有数据时返回：

```json
{ "csv": "compare_mock.csv", "html": "compare_mock.html",
  "groups_csv": "compare_mock_groups.csv", "count": 12,
  "groups": [ {"engine":"app","kind":"asr","n":3,"cer_mean":0.08, "...": "..." } ],
  "missing": [] }
```

- 文件写入当前模式数据目录（`runtime/mock/` 或 `runtime/real/`），UTF-8-BOM CSV（Excel 友好）。
- `GET /api/bench/report?format=html` 直接返回 `text/html` 报告（含 `<meter>` 明细与 SVG/`<rect class='bar'>` 柱状图）。

### 3.11 自建语料

- `GET /api/bench/corpus` → `{ "source": "B2 自建语料声明…", "self_built": true, "teacher_corpus": false, "sample_rate":16000, "count":8, "items":[ {"item_id":"zh_01","scene":"会议通知","ref_text":"…","wav_url":"/api/bench/corpus/zh_01/audio","available":true,"bytes":…,"duration_ms":…} ] }`
- `GET /api/bench/corpus/{item_id}/audio` → `audio/wav`（16k/16bit/mono）；未知 id 或缺文件 → 404。

### 3.12 设备联动 `POST /api/device/say` → B10（APP 侧唯一设备接口）

```json
{ "text": "会议纪要已生成，共三条待办", "deviceId": "esp32s3-3cdc75fdadac" }
```

- `deviceId` 省略/空串 = 向**所有在线设备**广播；指定 id 不在线或当前无设备：
  `200 {"ok":true,"delivered":0,"requested":"…","devices":[],"results":[],"reason":"device not online | no online device"}`。
- 成功：`{"ok":true,"delivered":1,"requested":"esp32s3-…","devices":["esp32s3-…"],
  "results":[{"device_id":"…","frames":88,"bytes":56000,"playback_done":true}],
  "audio_bytes":56000,"sample_rate":16000,"audio_format":"pcm_s16le_16k_mono",
  "downlink":"tts_start+binary+pcm+tts_end"}`。
- `text` 缺失/空白 → `400 invalid text`。
- 该接口只负责“手机生成文本 → 服务端合成 → 设备播放”，APP 不需要处理音频帧。

## 4. 客户端接入要点（Flutter / 原生）

1. 录音统一采集 **16 kHz / 16 bit / 单声道 PCM**；流式场景按 20 ms（640 B）组帧。
2. 端侧识别可用时走端侧引擎并以 `engine=app, bytes=0` 上报；不可用时回退 `POST /api/asr` 或 `/ws/asr`，以 `engine=server` 上报真实 `bytes`，UI 顶部提示“已使用服务器识别”。
3. 播放 `POST /api/tts` 返回的裸 PCM：Android `AudioTrack`（ENCODING_PCM_16BIT, MONO, 16000）、iOS `AVAudioEngine`/`AVAudioPlayer`（需加 WAV 头或用 PCM buffer）。
4. 所有列表页面兼容 `{items,count}`；写操作后用返回的 `id` 拉详情或直接用响应体渲染。
5. 错误处理统一读 `error/code`；网络不可达时提示检查 `--lan`、网段、防火墙与明文 HTTP 配置（Android `usesCleartextTraffic`、iOS ATS）。
6. 模拟器/自测数据必须在 `platform/device/notes` 标注 `sim`/`SIMULATED`，不得冒充真机指标。

## 附录 A：ESP32 设备网关协议（端口 8775，固件已实现，勿改固件）

> 依据 `lab6/firmware/main/ws.c`、`app_main.c` 核对。课件 P75 曾写“复用第 6 课 text 消息”，
> 但**现行固件文本分支没有下行 `text` 处理**；实际可用的是音频通道，本服务严格按此实现。

1. 设备连接 `ws://<host>:8775/ws` 后发送 hello：

   ```json
   {"type":"hello","device":"esp32s3","deviceId":"esp32s3-<6字节MAC hex>",
    "secret":"<共享密钥，可为空>","version":"1.1","sample_rate":16000}
   ```

   服务端回：`{"type":"ready","protocol_version":"1.1","sample_rate":16000,"deviceId":"…"}`。
   设置环境变量 `LAB7_DEVICE_SECRET` 后启用 secret 校验，失败以 close code `4401` 关闭。
2. 下行播报序列（服务端→设备）：
   - 文本 `{"type":"tts_start","format":"pcm_s16le","sample_rate":16000}`；
   - 若干**二进制帧**，每帧 ≤ 640 B（20 ms），服务端按约 0.85× 实时节奏下发；
   - 文本 `{"type":"tts_end"}`。
3. 设备播放缓冲排空后回文本 `{"type":"playback_done"}`；服务端据此置 `results[].playback_done=true`
   （等待超时按发送成功计，不视为失败）。
4. 设备上行二进制为麦克风 PCM（B3 仅做字节计数）；支持 `ping`→`pong`、`playback_done`、`text`（仅记录诊断）。
5. 同 `deviceId` 新连接注册时，旧连接被 close code `1008` 顶替；断开自动从在线列表清理。
6. `GET http://<host>:8775/api/devices` → `{"count":n,"devices":[…快照…]}`（运维/自检用，非 APP 业务接口）。

## 附录 B：模拟与证据边界

- `tools/app_sim.py --all`：PC 上的**手机客户端模拟器**（43 项断言），不是真实手机。
- `test_b3_devices.py`：aiohttp WS 客户端**模拟 ESP32**（49 项断言），日志与报告均标注
  “模拟设备，不是真实 ESP32 硬件播报验收”。
- `scripts/selfcheck.py --mode mock|real`：对实际端口跑 B1–B10，证据落 `evidence/B3/`。
- 真实 ESP32 出声、Flutter/原生客户端属于后续 B4+ 真机验收，本契约不预先标记为通过。
