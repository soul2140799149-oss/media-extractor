import Foundation

public actor CookieStore {
    public static let shared = CookieStore(storage: .shared)

    private let storage: HTTPCookieStorage

    public init(storage: HTTPCookieStorage = .shared) {
        self.storage = storage
    }

    public func cookies(for url: URL) -> [HTTPCookie] {
        storage.cookies(for: url) ?? []
    }

    public func set(_ cookies: [HTTPCookie]) {
        for cookie in cookies {
            storage.setCookie(cookie)
        }
    }

    public func removeAll() {
        for cookie in storage.cookies ?? [] {
            storage.deleteCookie(cookie)
        }
    }
}
