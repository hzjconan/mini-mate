# Contract: RealtimeTextSession（厂商适配器）

**Module**: `MMConversation/Realtime` | **Feature**: `003-m2-voice-conversation`

## 接口

```swift
public protocol RealtimeTextSession: Sendable {
    /// 建立 WebSocket 并完成会话配置：只输出文字、按厂商要求配置轮次检测与 instructions。
    func connect(instructions: String) async throws

    /// 推送一段音频（已转换为厂商要求的格式）。
    func send(_ audio: AudioChunk) async throws

    /// Manual 模式下提交当前未提交输入音频并请求生成回答。
    /// 若本轮没有任何已成功 append 的音频，必须空操作，不得发送空 commit。
    func finishUserTurn() async throws

    /// 取消当前正在生成的回答（打断）。
    func cancelResponse() async

    /// 丢弃服务端尚未 commit 的输入音频缓冲。
    func clearInputBuffer() async

    /// 009 增补：在不重建连接的前提下完整替换会话 instructions。
    /// 成功仅表示服务端已确认（ack），不承诺逐字回显；不支持的实现可抛 `.unsupportedConfiguration`。
    func updateInstructions(_ instructions: String) async throws

    var output: AsyncThrowingStream<RealtimeOutput, Error> { get }

    func close() async
}

public enum RealtimeError: Error {
    case authFailed
    case rateLimited
    case unsupportedConfiguration(String)   // 如不支持只输出文字
    case notConnected
    case network(underlying: String)
    case server(code: String, message: String)
}
```

## 适配器必须满足的能力

| 编号 | 能力 | 对应验证 |
|---|---|---|
| A-1 | 会话可配置为只输出文字（不生成语音） | V4 |
| A-2 | 支持客户端显式结束一轮输入并触发回答（Manual turn commit/create），或提供等价的可靠轮次提交机制 | M2b 真机对话 |
| A-3 | 支持流式文字增量输出 | — |
| A-4 | 支持取消当前回答 | 打断 |
| A-5 | 支持会话级 instructions | 人格与标签协议 |
| A-6 | （可选）提供用户输入转写 | V7 |

不满足 A-1 的厂商只能用于方案 C。`speechStarted` / `speechEnded` 这类服务端 VAD 事件可保留为兼容输出，但当前主力配置不得依赖它们触发回答。

## 行为约定

| 编号 | 约定 |
|---|---|
| RS-1 | 鉴权信息只存在于请求头 / 首条消息中，MUST NOT 出现在日志、错误描述或测试夹具中 |
| RS-2 | 厂商原始消息到 `RealtimeOutput` 的映射在适配器内完成，上层不处理厂商 JSON |
| RS-3 | 未识别的消息类型忽略并以 debug 级别记录类型名（不记录内容） |
| RS-4 | `send` 在未连接时抛错，不缓存（重连由引擎负责） |
| RS-5 | 每个适配器 MUST 有基于录制夹具的解码测试 |
| RS-6 | `finishUserTurn()` 必须先提交所有已接收输入；若适配器内部做音频转换，必须先 flush 转换尾音并成功 append，再按厂商协议提交输入并创建回答；空输入不得产生空 commit |
| RS-7 | `cancelResponse()` 只取消回答生成，不得隐式清空未 commit 输入；interrupt/route-change/reconnect 等丢弃边界必须显式 `clearInputBuffer()` 或关闭 session |
| RS-8 | append、commit/create、clear 在适配器内必须按发送顺序线性化；in-flight append 不得在 clear 之后复活为未提交音频 |
| RS-9 | 输入转写 partial 若厂商提供累积快照语义，必须按厂商权威字段还原完整快照，不得把增量字段误当作整段快照 |
| RS-10（来源 009，additive，不改变既有行为语义） | `updateInstructions` 必须完整替换 instructions 且保留会话其他配置；mid-session 出站帧与 append/commit/create/clear 按发送顺序 FIFO 线性化；同时最多一个 in-flight update；收到 ack、服务端错误、close、连接错误或调用方取消时必须唤醒等待者且不得泄漏 continuation |

## 厂商附录

M2a 已选定阿里百炼 realtime；未选中的厂商附录与适配器代码不再保留。

### 阿里百炼 Qwen-Omni realtime（M2a + M2b 实测）

| 项 | 值 |
|---|---|
| Endpoint | 用户在 Profile 中配置业务空间服务基址，形如 `wss://{WorkspaceId}.cn-beijing.maas.aliyuncs.com`；适配器拼接 `/api-ws/v1/realtime` 并以 query 传递百分号编码后的 `model` |
| 鉴权 | WebSocket 握手请求头 `Authorization: Bearer <API Key>`；Key 只来自环境变量 / Keychain，不进入日志或夹具 |
| 模型名 | 实测 `qwen3.8-omni-flash-realtime` |
| 只输出文字的配置 | `session.update` 中 `session.modalities = ["text"]`；M2a 两轮实测意外音频事件均为 0 |
| 输入音频格式 | PCM `s16le`、16 kHz、mono；适配器将输入重采样/转换为该格式，并按最多 100 ms（1600 samples）分包发送 `input_audio_buffer.append` |
| 轮次提交配置 | `session.turn_detection = null`（Manual 模式）。本地闸门关闭后由客户端显式发送 `input_audio_buffer.commit` → `response.create`；空音频不发送 commit |
| 为什么不用 `server_vad` | 阿里文档将 `server_vad` 定位为客户端持续发送音频的场景；本项目 PV-1 本地闸门只在人声打开时上传，关闭后立即停发，服务端经常拿不到完整静音尾，真机出现过长时间不 commit/不回答。Manual 模式与隐私闸门一致 |
| 取消回答的消息 | `response.cancel` |
| 丢弃未提交输入 | `input_audio_buffer.clear`；interrupt、route change、reconnect/new session 边界必须丢弃旧输入，避免残音污染下一轮 |
| 用户转写事件 | `conversation.item.input_audio_transcription.delta/text/completed`；M2a 实测 9/9 条样本有正确转写 |
| 用户转写 partial 口径 | Qwen-Omni partial 使用累积快照 `text + stash`；即使消息中同时存在 `delta` 字段也不得优先使用 `delta`。final 优先 `transcript`，再回退 `text` |
| 其他观察 | 转写完成事件可能带粗粒度 `emotion` 字段；当前实现只把它作为厂商私有信息忽略，不作为 `<user:…>` 的唯一事实源 |
