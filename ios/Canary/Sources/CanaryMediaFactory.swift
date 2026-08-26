import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum CanaryMediaFactory {
    static func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaExtractorCanary", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
    }

    static func makeTestImage() throws -> URL {
        let width = 256
        let height = 256
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw CanaryError.validation("无法创建图片 CGContext")
        }
        context.setFillColor(CGColor(red: 0.06, green: 0.44, blue: 0.94, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 0.82, blue: 0.1, alpha: 1))
        context.fillEllipse(in: CGRect(x: 52, y: 52, width: 152, height: 152))
        guard let image = context.makeImage() else {
            throw CanaryError.validation("无法从 CGContext 创建 CGImage")
        }

        let url = try temporaryDirectory().appendingPathComponent("canary-photo.png")
        try? FileManager.default.removeItem(at: url)
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw CanaryError.validation("无法创建 ImageIO destination")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination),
              CGImageSourceCreateWithURL(url as CFURL, nil) != nil else {
            throw CanaryError.validation("ImageIO 写入或读回测试图片失败")
        }
        return url
    }

    static func makeTestVideo() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try makeTestVideoSynchronously())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func makeTestVideoSynchronously() throws -> URL {
        let width = 320
        let height = 240
        let url = try temporaryDirectory().appendingPathComponent("canary-video.mov")
        try? FileManager.default.removeItem(at: url)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
            ]
        )
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        guard writer.canAdd(input) else {
            throw CanaryError.validation("AVAssetWriter 无法添加视频 input")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? CanaryError.validation("AVAssetWriter 无法开始写入")
        }
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<30 {
            let readyDeadline = Date().addingTimeInterval(2)
            while !input.isReadyForMoreMediaData && Date() < readyDeadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            guard input.isReadyForMoreMediaData else {
                throw CanaryError.validation("视频 input 未准备好接收 frame")
            }
            guard let buffer = makePixelBuffer(
                pool: adaptor.pixelBufferPool,
                width: width,
                height: height,
                frame: frame
            ) else {
                throw CanaryError.validation("无法创建测试视频 pixel buffer")
            }
            let time = CMTime(value: CMTimeValue(frame), timescale: 30)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw writer.error ?? CanaryError.validation("测试视频 frame 写入失败")
            }
        }

        writer.endSession(atSourceTime: CMTime(value: 30, timescale: 30))
        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        guard semaphore.wait(timeout: .now() + 10) == .success else {
            throw CanaryError.validation("测试视频写入超时")
        }
        guard writer.status == .completed else {
            throw writer.error ?? CanaryError.validation("测试视频未完成写入")
        }
        return url
    }

    private static func makePixelBuffer(
        pool: CVPixelBufferPool?,
        width: Int,
        height: Int,
        frame: Int
    ) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let result: CVReturn
        if let pool {
            result = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
        } else {
            result = CVPixelBufferCreate(
                nil,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                nil,
                &pixelBuffer
            )
        }
        guard result == kCVReturnSuccess, let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                bytes[offset] = UInt8((x + frame * 4) % 255)
                bytes[offset + 1] = UInt8((y + frame * 7) % 255)
                bytes[offset + 2] = UInt8((frame * 8) % 255)
                bytes[offset + 3] = 255
            }
        }
        return pixelBuffer
    }
}
