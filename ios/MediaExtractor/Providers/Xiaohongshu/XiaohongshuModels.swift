import Foundation

enum XiaohongshuSourceKind: String, Codable, Sendable {
    case shortLink
    case contextualLongLink
    case bareLongLink
}

enum XiaohongshuSecurityState: String, Codable, Sendable {
    case none
    case redirect
    case blockedBody
    case emptyShell
}

struct XHSContext: Sendable {
    var originalInputURL: URL
    var originalShortURL: URL?
    var redirectedURL: URL
    var requestURL: URL
    var noteID: String?
    var xsecToken: String?
    var xsecSource: String?
    var sourceKind: XiaohongshuSourceKind
    var obtainedAt: Date

    init(originalInputURL: URL, redirectedURL: URL, requestURL: URL? = nil, obtainedAt: Date = Date()) {
        let isShort = URLSafetyPolicy.isXiaohongshuShortlink(originalInputURL)
        let items = URLComponents(url: redirectedURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let token = items.first { $0.name.caseInsensitiveCompare("xsec_token") == .orderedSame }?.value
        let source = items.first { $0.name.caseInsensitiveCompare("xsec_source") == .orderedSame }?.value
        self.originalInputURL = originalInputURL
        self.originalShortURL = isShort ? originalInputURL : nil
        self.redirectedURL = redirectedURL
        self.requestURL = requestURL ?? redirectedURL
        self.noteID = XiaohongshuHTMLParser.noteID(from: redirectedURL)
        self.xsecToken = token
        self.xsecSource = source
        if isShort {
            self.sourceKind = .shortLink
        } else if token != nil || source != nil {
            self.sourceKind = .contextualLongLink
        } else {
            self.sourceKind = .bareLongLink
        }
        self.obtainedAt = obtainedAt
    }
}

struct XiaohongshuParsedPage {
    var note: [String: Any]?
    var title: String
    var parserPath: String
    var stateCount: Int
    var targetNoteID: String?
    var sawNoteMap: Bool
    var suspectedDiscovery: Bool
    var securityState: XiaohongshuSecurityState
    var context: XHSContext
}
