import Foundation
import ImageIO

public struct ImageValidationResult: Equatable, Sendable {
    public var actualUTI: String
    public var width: Int
    public var height: Int

    public init(actualUTI: String, width: Int, height: Int) {
        self.actualUTI = actualUTI
        self.width = width
        self.height = height
    }
}

public struct MediaValidator: Sendable {
    public init() {}

    @discardableResult
    public func validateImage(data: Data, contentType: String?) throws -> ImageValidationResult {
        guard !data.isEmpty else { throw MediaError.mediaValidation("图片响应为空。") }
        if let contentType,
           !contentType.lowercased().hasPrefix("image/"),
           contentType.lowercased() != "application/octet-stream" {
            throw MediaError.invalidContentType(contentType)
        }
        let prefix = data.prefix(256)
        if Self.looksLikeErrorDocument(prefix) {
            throw MediaError.mediaValidation("图片候选返回了 HTML 或 JSON 错误页。")
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let actualUTI = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0,
              height > 0
        else {
            throw MediaError.mediaValidation("系统无法识别该图片数据。")
        }
        return ImageValidationResult(actualUTI: actualUTI, width: width, height: height)
    }

    public func validateVideoFile(_ fileURL: URL, contentType: String?) throws {
        let values = try fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else {
            throw MediaError.mediaValidation("视频文件为空或不是普通文件。")
        }
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: 64 * 1024) ?? Data()
        guard !Self.looksLikeErrorDocument(prefix) else {
            throw MediaError.mediaValidation("视频候选返回了 HTML 或 JSON 错误页。")
        }
        let lowerType = contentType?.lowercased()
        let typeLooksValid = lowerType == nil
            || lowerType?.hasPrefix("video/") == true
            || lowerType == "application/octet-stream"
            || lowerType == "application/vnd.apple.mpegurl"
            || lowerType == "application/x-mpegurl"
        guard typeLooksValid else { throw MediaError.invalidContentType(contentType) }
        guard Self.looksLikeVideoContainer(prefix) else {
            throw MediaError.mediaValidation("无法识别视频容器或 HLS 清单。")
        }
    }

    private static func looksLikeErrorDocument(_ data: Data) -> Bool {
        let text = String(decoding: data.prefix(256), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return text.hasPrefix("<!doctype html")
            || text.hasPrefix("<html")
            || text.hasPrefix("{")
            || text.hasPrefix("[")
    }

    private static func looksLikeVideoContainer(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        if String(decoding: data.prefix(7), as: UTF8.self).hasPrefix("#EXTM3U") { return true }
        if String(decoding: data[4..<8], as: UTF8.self) == "ftyp" { return true }
        let firstFour = [UInt8](data.prefix(4))
        if firstFour == [0x1A, 0x45, 0xDF, 0xA3] { return true }
        if firstFour == [0x47, 0x40, 0x00, 0x10] || data.first == 0x47 { return true }
        return false
    }
}
