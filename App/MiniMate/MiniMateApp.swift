import SwiftUI

@main
struct MiniMateApp: App {
    @State private var composition: AppComposition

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
        }
    }
}
