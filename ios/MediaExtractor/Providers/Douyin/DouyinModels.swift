import Foundation

struct DouyinParsedPage {
    var item: [String: Any]?
    var title: String
    var parserPath: String
    var stateCount: Int
    var fallbackImages: [URL]
    var fallbackVideo: URL?
    var workID: String?
}
