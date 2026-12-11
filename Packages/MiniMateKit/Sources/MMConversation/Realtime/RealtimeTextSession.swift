import Foundation
import MMAudio

/// 实时语音会话错误（RS-1：严禁在错误关联值中携带 API Key 或原始鉴权头）。
public enum RealtimeError: Error, Sendable, Equatable {
    case authFailed
    case rateLimited
    case unsupportedConfiguration(String)
    case notConnected
    case network(underlying: String)
    case server(code: String, message: String)
    case contentFiltered(reason: String)
}

/// 实时语音会话输出事件。
public enum RealtimeOutput: Sendable, Equatable {
    case speechStarted
    case speechEnded
    case userTranscript(String, isFinal: Bool)
    case textDelta(String)
    case responseDone
    case error(RealtimeError)
}

/// 方案 B 实时语音输入、纯文字输出的会话抽象（contracts/realtime-session.md）。
public protocol RealtimeTextSession: Sendable {
    /// 建立 WebSocket 并完成会话配置：只输出文字、按厂商要求配置轮次检测与 instructions。
    func connect(instructions: String) async throws
    /// 推送一段音频（已转换为厂商要求的格式）；未连接时抛 `RealtimeError.notConnected`（RS-4）。
    func send(_ audio: AudioChunk) async throws
    /// Manual 模式下提交当前未提交输入音频并请求生成回答。
    /// 若本轮没有任何已成功 append 的音频，应保持空操作，不得向服务端发送空 commit。
    func finishUserTurn() async throws
    /// 取消当前正在生成的回答（打断）。
    func cancelResponse() async
    /// 清空服务端尚未处理的输入音频缓冲。
    func clearInputBuffer() async
    /// 009：在不重建连接的前提下完整替换会话 instructions；成功仅表示服务端 ack。
    func updateInstructions(_ instructions: String) async throws
    var output: AsyncThrowingStream<RealtimeOutput, Error> { get }
    func close() async
}

public extension RealtimeTextSession {
    func updateInstructions(_ instructions: String) async throws {
        throw RealtimeError.unsupportedConfiguration("instructions update unsupported")
    }
}
