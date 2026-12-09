import Foundation

/// 口型 Vision 通道的热降频策略；与手势检测互相独立。
enum MouthVisionRatePolicy {
    static func rate(for thermalState: ProcessInfo.ThermalState) -> Double {
        switch thermalState {
        case .nominal, .fair:
            return 12
        case .serious:
            return 8
        case .critical:
            return 0
        @unknown default:
            return 8
        }
    }
}
