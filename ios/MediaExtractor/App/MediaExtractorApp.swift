import SwiftUI

@main
struct MediaExtractorApp: App {
    @StateObject private var environment = AppEnvironment()

    var body: some Scene {
        WindowGroup {
            HomeView(environment: environment)
        }
    }
}
