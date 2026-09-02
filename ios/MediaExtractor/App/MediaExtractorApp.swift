import SwiftUI

@main
struct MediaExtractorApp: App {
    @StateObject private var environment = AppEnvironment()
    private let lifecycleTrace = ExtractionLifecycleTrace()

    init() {
        lifecycleTrace.record(event: "app_init")
    }

    var body: some Scene {
        WindowGroup {
            HomeView(environment: environment)
        }
    }
}
