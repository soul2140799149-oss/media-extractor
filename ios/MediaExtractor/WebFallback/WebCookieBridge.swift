import Foundation

public struct WebCookieBridge {
    public init() {}

    public func requestHeaders(cookies: [HTTPCookie], for url: URL) -> [String: String] {
        let host = (url.host ?? "").lowercased()
        let path = url.path.isEmpty ? "/" : url.path
        let matching = cookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let domainMatches = host == domain || host.hasSuffix("." + domain)
            let pathMatches = path.hasPrefix(cookie.path.isEmpty ? "/" : cookie.path)
            return domainMatches && pathMatches && (!cookie.isSecure || url.scheme == "https")
        }
        return HTTPCookie.requestHeaderFields(with: matching)
    }
}
