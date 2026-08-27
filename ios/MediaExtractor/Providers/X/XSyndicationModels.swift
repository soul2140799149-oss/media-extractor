import Foundation

struct XSyndicationTweet: Decodable {
    let idStr: String?
    let typeName: String?
    let text: String?
    let mediaDetails: [XMediaDetail]?
    let video: XTopLevelVideo?
    let quotedTweet: XQuotedTweet?

    enum CodingKeys: String, CodingKey {
        case idStr = "id_str"
        case typeName = "__typename"
        case text
        case mediaDetails
        case video
        case quotedTweet = "quoted_tweet"
    }
}

struct XQuotedTweet: Decodable {
    let idStr: String?
    let mediaDetails: [XMediaDetail]?
    let video: XTopLevelVideo?

    enum CodingKeys: String, CodingKey {
        case idStr = "id_str"
        case mediaDetails
        case video
    }
}

struct XMediaDetail: Decodable {
    let idStr: String?
    let type: String?
    let mediaURL: String?
    let videoInfo: XVideoInfo?

    enum CodingKeys: String, CodingKey {
        case idStr = "id_str"
        case type
        case mediaURL = "media_url_https"
        case videoInfo = "video_info"
    }
}

struct XVideoInfo: Decodable {
    let durationMillis: Double?
    let variants: [XVariant]?

    enum CodingKeys: String, CodingKey {
        case durationMillis = "duration_millis"
        case variants
    }
}

struct XVariant: Decodable {
    let bitrate: Int?
    let contentType: String?
    let url: String?

    enum CodingKeys: String, CodingKey {
        case bitrate
        case contentType = "content_type"
        case url
    }
}

struct XTopLevelVideo: Decodable {
    let poster: String?
    let durationMs: Double?
    let variants: [XTopLevelVariant]?
    let videoID: XTopLevelVideoID?

    enum CodingKeys: String, CodingKey {
        case poster
        case durationMs
        case variants
        case videoID = "videoId"
    }
}

struct XTopLevelVariant: Decodable {
    let type: String?
    let src: String?
}

struct XTopLevelVideoID: Decodable {
    let id: String?
}

enum XSyndicationDecoderPath: String, Sendable {
    case codable
    case jsonSerialization = "json_serialization_fallback"
}

struct XSyndicationDecodedPayload {
    let payload: [String: Any]
    let decoderPath: XSyndicationDecoderPath
    let decoderError: String?
}

enum XSyndicationDecoder {
    static func decode(_ data: Data) throws -> XSyndicationDecodedPayload {
        do {
            _ = try JSONDecoder().decode(XSyndicationTweet.self, from: data)
            guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw MediaError.parse("X Syndication JSON 顶层结构无效。")
            }
            return XSyndicationDecodedPayload(payload: payload, decoderPath: .codable, decoderError: nil)
        } catch let decodingError as DecodingError {
            guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw MediaError.parse("X Syndication 返回了损坏的 JSON。")
            }
            return XSyndicationDecodedPayload(
                payload: payload,
                decoderPath: .jsonSerialization,
                decoderError: safeDescription(decodingError)
            )
        } catch let error as MediaError {
            throw error
        } catch {
            guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw MediaError.parse("X Syndication 返回了损坏的 JSON。")
            }
            return XSyndicationDecodedPayload(
                payload: payload,
                decoderPath: .jsonSerialization,
                decoderError: String(describing: type(of: error))
            )
        }
    }

    private static func safeDescription(_ error: DecodingError) -> String {
        switch error {
        case let .keyNotFound(key, context):
            return "keyNotFound:\(codingPath(context.codingPath + [key]))"
        case let .typeMismatch(_, context):
            return "typeMismatch:\(codingPath(context.codingPath))"
        case let .valueNotFound(_, context):
            return "valueNotFound:\(codingPath(context.codingPath))"
        case let .dataCorrupted(context):
            return "dataCorrupted:\(codingPath(context.codingPath))"
        @unknown default:
            return "unknownDecodingError"
        }
    }

    private static func codingPath(_ path: [CodingKey]) -> String {
        let value = path.map(\.stringValue).joined(separator: ".")
        return value.isEmpty ? "root" : value
    }
}
