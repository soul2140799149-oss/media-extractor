import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct LivePhotoImageMetadataWriter: Sendable {
    public init() {}

    public func write(source: URL, identifier: String, directory: URL) throws -> URL {
        guard let image = CGImageSourceCreateWithURL(source as CFURL, nil),
              let type = CGImageSourceGetType(image) as String?,
              var properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [String: Any]
        else { throw LivePhotoError.missingStillImage }
        let direct = [UTType.jpeg.identifier, UTType.heic.identifier, UTType.heif.identifier].contains(type)
        let outputType = direct ? type : UTType.jpeg.identifier
        let ext = outputType == UTType.jpeg.identifier ? "jpg" : "heic"
        let destination = directory.appendingPathComponent("paired.\(ext)")
        guard let writer = CGImageDestinationCreateWithURL(destination as CFURL, outputType as CFString, 1, nil)
        else { throw LivePhotoError.imageMetadataWriteFailed }
        var maker = properties[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any] ?? [:]
        maker["17"] = identifier
        properties[kCGImagePropertyMakerAppleDictionary as String] = maker
        // Add from source retains source metadata/orientation/profile and avoids a UIImage round trip.
        // ImageIO may recompress; highest quality is requested instead of claiming lossless output.
        properties[kCGImageDestinationLossyCompressionQuality as String] = 1.0
        CGImageDestinationAddImageFromSource(writer, image, 0, properties as CFDictionary)
        guard CGImageDestinationFinalize(writer), Self.identifier(at: destination) == identifier else {
            throw LivePhotoError.imageMetadataWriteFailed
        }
        guard let check = CGImageSourceCreateWithURL(destination as CFURL, nil),
              let output = CGImageSourceCopyPropertiesAtIndex(check, 0, nil) as? [String: Any],
              (output[kCGImagePropertyPixelWidth as String] as? Int) == (properties[kCGImagePropertyPixelWidth as String] as? Int),
              (output[kCGImagePropertyPixelHeight as String] as? Int) == (properties[kCGImagePropertyPixelHeight as String] as? Int)
        else { throw LivePhotoError.pairedPhotoValidationFailed }
        return destination
    }

    public static func identifier(at url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let maker = properties[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any] else { return nil }
        return maker["17"] as? String
    }
}
