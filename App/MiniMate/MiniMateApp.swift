import SwiftUI

@main
struct MiniMateApp: App {
    @State private var composition: AppComposition
    #if DEBUG
    @Environment(\.scenePhase) private var phase
    #endif

    init() {
        let process = ProcessInfo.processInfo
        let dailyStore = !process.arguments.contains("-offlineIntentCalibration")
            && process.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1"
        _composition = State(initialValue: AppComposition(offerFinalCollection: dailyStore))
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(composition)
                #if DEBUG
                .onChange(of: phase, initial: true) { _, phase in
                    composition.setTurnPreviewActive(phase == .active)
                    if phase == .background { composition.memoryRequestPreview.setEnabled(false) }
                    if phase == .active { composition.memoryRequestPreview.setEnabled(true) }
                }
                #endif
        }
    }
}
