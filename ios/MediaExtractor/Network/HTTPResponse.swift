import Foundation

public struct RedirectHop: Codable, Equatable, Sendable {
    public var statusCode: Int
    public var sourceURL: URL
    public var targetURL: URL

    public init(statusCode: Int, sourceURL: URL, targetURL: URL) {
        self.statusCode = statusCode
        self.sourceURL = sourceURL
        self.targetURL = targetURL
    }
}

public struct HTTPResponse: Sendable {
    public var finalURL: URL
    public var statusCode: Int
    public var headers: [String: String]
    public var body: Data
    public var redirectChain: [RedirectHop]

    public init(
        finalURL: URL,
        statusCode: Int,
        headers: [String: String],
        body: Data,
        redirectChain: [RedirectHop] = []
    ) {
        self.finalURL = finalURL
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
        self.redirectChain = redirectChain
    }

    public var contentType: String? {
        header(named: "Content-Type")?.split(separator: ";", maxSplits: 1).first.map(String.init)?.lowercased()
    }

    public func header(named name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    public func text(defaultEncoding: String.Encoding = .utf8) -> String {
        String(data: body, encoding: defaultEncoding) ?? String(decoding: body, as: UTF8.self)
    }
}

public struct HTTPDownloadedFile: Sendable {
    public var fileURL: URL
    public var finalURL: URL
    public var statusCode: Int
    public var headers: [String: String]
    public var redirectChain: [RedirectHop]

    public init(
        fileURL: URL,
        finalURL: URL,
        statusCode: Int,
        headers: [String: String],
        redirectChain: [RedirectHop]
    ) {
        self.fileURL = fileURL
        self.finalURL = finalURL
        self.statusCode = statusCode
        self.headers = headers
        self.redirectChain = redirectChain
    }

    public var contentType: String? {
        headers.first { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }?
            .value.split(separator: ";", maxSplits: 1).first.map(String.init)?.lowercased()
    }
}
