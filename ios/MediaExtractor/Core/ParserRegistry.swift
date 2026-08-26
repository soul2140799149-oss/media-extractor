import Foundation

public struct ParserRegistry: Sendable {
    private let providers: [Platform: any MediaProvider]

    public init(providers: [any MediaProvider]) {
        var mapped: [Platform: any MediaProvider] = [:]
        for provider in providers {
            mapped[provider.platform] = provider
        }
        self.providers = mapped
    }

    public func provider(for platform: Platform) -> (any MediaProvider)? {
        providers[platform]
    }
}
