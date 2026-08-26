import Foundation

public struct DownloadProgress: Equatable, Sendable {
    public var candidateIndex: Int
    public var candidateCount: Int
    public var bytesWritten: Int64
    public var totalBytesExpected: Int64?

    public init(
        candidateIndex: Int,
        candidateCount: Int,
        bytesWritten: Int64,
        totalBytesExpected: Int64?
    ) {
        self.candidateIndex = candidateIndex
        self.candidateCount = candidateCount
        self.bytesWritten = bytesWritten
        self.totalBytesExpected = totalBytesExpected
    }

    public var fractionCompleted: Double? {
        guard let totalBytesExpected, totalBytesExpected > 0 else { return nil }
        return min(1, max(0, Double(bytesWritten) / Double(totalBytesExpected)))
    }
}
