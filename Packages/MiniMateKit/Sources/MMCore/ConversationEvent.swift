/// 助手说话被打断的触发来源（003 US4）。
public enum BargeInReason: String, CaseIterable, Codable, Sendable {
    /// 1a：注视小瓜期间插话或服务端打断，随后进入 Listening 开启新轮。
    case userBargeIn
    /// 1b：未注视期间命中端侧停口令，仅停播结束旧轮，不开启新轮。
    case stopPhrase
}

/// 对话事件。M1 仅由调试面板注入，M2 由 ConversationEngine 产出。
public enum ConversationEvent: Sendable, Equatable {
    case userSpeechStarted
    case userSpeechEnded
    case userTranscript(String, isFinal: Bool)
    case userEmotion(UserEmotion)
    case assistantEmotion(EmotionTag)
    case assistantAction(ActionTag)
    case assistantText(String)
    case assistantSpeechStarted
    case assistantSpeechEnded
    /// 003 US4：助手正在说话时被用户打断（用于触发内部嘟嘴反馈，E-2 / 1b 均适用）。
    case assistantSpeechInterrupted(BargeInReason)
    /// 0–1 音频电平，驱动口型。
    case assistantAudioLevel(Float)
    /// 005：模型输出的 App 指令，情绪状态机忽略。
    case assistantCommand(AssistantCommand)
    /// 005：非对话轮次的形象提示（emotion-state-machine.md EM-1–EM-5）。
    case assistantCue(AvatarCue)
    /// 005：结束当前保持中的提示。
    case assistantCueEnded
    /// 005：暂缓回复被静默抑制或丢弃、未进入播报即结束本轮（通知情绪状态机退出 Listening / Thinking，不触发 assistantSpeech* 或 pout）。
    case assistantReplyDiscarded
    /// 003：实时会话连接状态变化，不属于对话轮次（conversation-engine.md E-4）。
    case connectionStateChanged(ConnectionState)
    /// 003：收音闸门状态变化（驱动静音姿态与调试面板显示，E-4）。
    case gateStateChanged(GateState)
}
