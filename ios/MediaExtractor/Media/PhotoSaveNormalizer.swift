import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct NormalizedPhotoResource: Sendable {
    public var fileURL: URL
    public var actualUTI: String
    public var width: Int
    public var height: Int
    public var transcodedToJPEG: Bool
    public var temporaryDirectory: URL

    public init(
        fileURL: URL,
        actualUTI: String,
        width: Int,
        height: Int,
        transcodedToJPEG: Bool,
        temporaryDirectory: URL
    ) {
        self.fileURL = fileURL
        self.actualUTI = actualUTI
        self.width = width
        self.height = height
        self.transcodedToJPEG = transcodedToJPEG
        self.temporaryDirectory = temporaryDirectory
    }
}

public struct PhotoSaveNormalizer: Sendable {
    public init() {}

    public func normalize(
        _ image: DownloadedImage,
        index: Int,
        forceJPEG: Bool = false
    ) throws -> NormalizedPhotoResource {
        let validation = try MediaValidator().validateImage(data: image.data, contentType: image.contentType)
        let sourceUTI = UTType(validation.actualUTI)
        let shouldTranscode = forceJPEG
            || sourceUTI?.conforms(to: .webP) == true
            || validation.actualUTI.lowercased().contains("avif")
            || Self.directExtension(for: validation.actualUTI) == nil
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaExtractor", isDirectory: true)
            .appendingPathComponent("photos", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            if shouldTranscode {
                let url = directory.appendingPathComponent("MediaExtractor-\(index + 1).jpg")
                try Self.transcodeJPEG(image.data, destination: url)
                return NormalizedPhotoResource(
                    fileURL: url,
                    actualUTI: UTType.jpeg.identifier,
                    width: validation.width,
                    height: validation.height,
                    transcodedToJPEG: true,
                    temporaryDirectory: directory
                )
            }
            let extensionName = Self.directExtension(for: validation.actualUTI)!
            let url = directory.appendingPathComponent("MediaExtractor-\(index + 1).\(extensionName)")
            try image.data.write(to: url, options: .atomic)
            return NormalizedPhotoResource(
                fileURL: url,
                actualUTI: validation.actualUTI,
                width: validation.width,
                height: validation.height,
                transcodedToJPEG: false,
                temporaryDirectory: directory
            )
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    public func cleanup(_ resource: NormalizedPhotoResource) {
        try? FileManager.default.removeItem(at: resource.temporaryDirectory)
    }

    public static func directExtension(for actualUTI: String) -> String? {
        let lower = actualUTI.lowercased()
        if lower == UTType.jpeg.identifier.lowercased() { return "jpg" }
        if lower == UTType.png.identifier.lowercased() { return "png" }
        if lower == UTType.heic.identifier.lowercased() { return "heic" }
        if lower == UTType.heif.identifier.lowercased() { return "heif" }
        return nil
    }

    private static func transcodeJPEG(_ data: Data, destination: URL) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let output = CGImageDestinationCreateWithURL(
                destination as CFURL,
                UTType.jpeg.identifier as CFString,
                1,
                nil
              )
        else { throw MediaError.photoSaveFailed("ImageIO 无法创建全分辨率 JPEG 保存副本。") }
        let options = [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary
        CGImageDestinationAddImageFromSource(output, source, 0, options)
        guard CGImageDestinationFinalize(output) else {
            throw MediaError.photoSaveFailed("ImageIO 无法写入全分辨率 JPEG 保存副本。")
        }
    }
}
