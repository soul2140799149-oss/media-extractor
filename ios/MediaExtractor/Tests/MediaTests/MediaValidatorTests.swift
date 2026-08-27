import Foundation
import Testing
@testable import MediaExtractorKit

@Test func validatesDecodablePNGAndRejectsHTMLImage() throws {
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    let result = try MediaValidator().validateImage(data: png, contentType: "image/png")
    #expect(result.width == 1)
    #expect(result.height == 1)
    #expect(result.actualUTI == "public.png")
    try MediaValidator().validateImage(data: png, contentType: "application/octet-stream")
    #expect(throws: MediaError.self) {
        try MediaValidator().validateImage(data: Data("<html>captcha</html>".utf8), contentType: "image/jpeg")
    }
}

@Test func validatesBasicMP4ContainerAndRejectsJSON() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let mp4 = directory.appendingPathComponent("sample.mp4")
    let json = directory.appendingPathComponent("error.mp4")
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data([0, 0, 0, 24] + Array("ftypisom".utf8) + [0, 0, 0, 0]).write(to: mp4)
    try Data("{\"error\":true}".utf8).write(to: json)
    try MediaValidator().validateVideoFile(mp4, contentType: "video/mp4")
    #expect(throws: MediaError.self) {
        try MediaValidator().validateVideoFile(json, contentType: "video/mp4")
    }
}

@Test func acceptsExtensionlessOctetStreamFTYPAndRejectsHTMLVideo() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let extensionless = directory.appendingPathComponent("signed-candidate")
    let html = directory.appendingPathComponent("html-candidate")
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data([0, 0, 0, 24] + Array("ftypisom".utf8) + [0, 0, 0, 0]).write(to: extensionless)
    try Data("<html>access denied</html>".utf8).write(to: html)
    try MediaValidator().validateVideoFile(extensionless, contentType: "application/octet-stream")
    #expect(throws: MediaError.self) {
        try MediaValidator().validateVideoFile(html, contentType: "video/mp4")
    }
}
