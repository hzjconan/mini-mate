import SwiftUI

@main
struct MiniMateApp: App {
    @State private var composition: AppComposition

    init() {
        #if DEBUG
        // Shared daily store. Collection remains off until this launch’s explicit opt-in.
        if !ProcessInfo.processInfo.arguments.contains("-offlineIntentCalibration"),
           ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" {
            _composition = State(initialValue: AppComposition(offerFinalCollection: true))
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
