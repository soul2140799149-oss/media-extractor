import Foundation

struct XiaohongshuParsedPage {
    var note: [String: Any]?
    var title: String
    var parserPath: String
    var stateCount: Int
    var targetNoteID: String?
    var sawNoteMap: Bool
    var suspectedDiscovery: Bool
}
