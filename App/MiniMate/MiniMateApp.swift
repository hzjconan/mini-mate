import SwiftUI

@main
struct MiniMateApp: App {
    @State private var composition: AppComposition

    init() {
        #if DEBUG
        // Temporary Phase 4 entry. Starting Debug selects only the store.
        // Online collection still requires a separate, per-launch opt-in.
        if !ProcessInfo.processInfo.arguments.contains("-offlineIntentCalibration"),
           ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" {
            _composition = State(initialValue: AppComposition(useAcceptanceLibrary: true))
            return
        }
        #endif
        _composition = State(initialValue: AppComposition())
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(composition)
        }
    }
}
