import Foundation

public enum FaceTrackingRate: String, Sendable, Equatable {
    case full
    case reduced
}

public enum RenderRate: String, Sendable, Equatable {
    case full
    case reduced
}

public struct PowerConditions: Sendable, Equatable {
    public var tier: PresenceTier
    public var thermalState: ProcessInfo.ThermalState
    public var isLowPowerModeEnabled: Bool
    public var isPhotoFlowLocked: Bool
    public var configuredGestureHz: Double
    public var supportsReducedFaceTrackingRate: Bool
    public var supportsReducedRenderRate: Bool

    public init(
        tier: PresenceTier = .present,
        thermalState: ProcessInfo.ThermalState = .nominal,
        isLowPowerModeEnabled: Bool = false,
        isPhotoFlowLocked: Bool = false,
        configuredGestureHz: Double = 12,
        supportsReducedFaceTrackingRate: Bool = false,
        supportsReducedRenderRate: Bool = false
    ) {
        self.tier = tier
        self.thermalState = thermalState
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.isPhotoFlowLocked = isPhotoFlowLocked
        self.configuredGestureHz = configuredGestureHz
        self.supportsReducedFaceTrackingRate = supportsReducedFaceTrackingRate
        self.supportsReducedRenderRate = supportsReducedRenderRate
    }
}

public struct PowerProfile: Sendable, Equatable {
    public var gestureCeilingHz: Double
    public var gestureScoutHz: Double
    public var faceTrackingRate: FaceTrackingRate
    public var renderRate: RenderRate
    public var isDisplayDimmed: Bool
    public var usesAwayBackground: Bool

    public init(
        gestureCeilingHz: Double,
        gestureScoutHz: Double,
        faceTrackingRate: FaceTrackingRate,
        renderRate: RenderRate,
        isDisplayDimmed: Bool,
        usesAwayBackground: Bool
    ) {
        self.gestureCeilingHz = gestureCeilingHz
        self.gestureScoutHz = gestureScoutHz
        self.faceTrackingRate = faceTrackingRate
        self.renderRate = renderRate
        self.isDisplayDimmed = isDisplayDimmed
        self.usesAwayBackground = usesAwayBackground
    }
}

public enum PowerProfileResolver {
    public static let presentCeilingHz: Double = 15
    public static let presentScoutHz: Double = 3
    public static let awayCeilingHz: Double = 2
    public static let awayScoutHz: Double = 2
    public static let lowPowerCeilingHz: Double = 5
    public static let lowPowerScoutHz: Double = 2

    public static func resolve(_ c: PowerConditions) -> PowerProfile {
        let tier: PresenceTier = c.isPhotoFlowLocked ? .present : c.tier
        let configured: Double = c.configuredGestureHz.isFinite
            ? min(max(c.configuredGestureHz, 0), 15)
            : 0
        let (tierCeiling, tierScout): (Double, Double) = tier == .present
            ? (presentCeilingHz, presentScoutHz)
            : (awayCeilingHz, awayScoutHz)
        let (lpCeiling, lpScout): (Double, Double) = c.isLowPowerModeEnabled
            ? (lowPowerCeilingHz, lowPowerScoutHz)
            : (15, 15)

        let ceiling = min(configured, tierCeiling, thermalCeilingHz(for: c.thermalState), lpCeiling)
        let scout = min(tierScout, lpScout, ceiling)

        let thermalHot: Bool
        switch c.thermalState {
        case .nominal, .fair:
            thermalHot = false
        case .serious, .critical:
            thermalHot = true
        @unknown default:
            thermalHot = true
        }

        let faceTrackingRate: FaceTrackingRate = (
            c.supportsReducedFaceTrackingRate
                && !c.isPhotoFlowLocked
                && (tier == .away || thermalHot || c.isLowPowerModeEnabled)
        ) ? .reduced : .full

        let renderRate: RenderRate = (c.supportsReducedRenderRate && tier == .away) ? .reduced : .full
        let isAway = (tier == .away)

        return PowerProfile(
            gestureCeilingHz: ceiling,
            gestureScoutHz: scout,
            faceTrackingRate: faceTrackingRate,
            renderRate: renderRate,
            isDisplayDimmed: isAway,
            usesAwayBackground: isAway
        )
    }

    /// 必须与 MMPerception.ThermalGesturePolicy 保持一致。
    private static func thermalCeilingHz(for state: ProcessInfo.ThermalState) -> Double {
        switch state {
        case .nominal: return 15
        case .fair: return 15
        case .serious: return 5
        case .critical: return 0
        @unknown default: return 5
        }
    }
}
