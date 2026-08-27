import Foundation

enum XSyndicationToken {
    private static let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz")

    static func make(for postID: String) throws -> String {
        guard !postID.isEmpty,
              postID.count <= 20,
              postID.allSatisfy(\.isNumber),
              UInt64(postID) != nil,
              let number = Double(postID),
              number.isFinite
        else { throw MediaError.invalidURL("X/Twitter 帖子 ID 无效。") }
        let value = (number / 1e15) * Double.pi
        return base36(value)
            .replacingOccurrences(of: "0", with: "")
            .replacingOccurrences(of: ".", with: "")
    }

    private static func base36(_ value: Double) -> String {
        var integer = floor(abs(value))
        var fraction = abs(value) - integer
        var delta = max(Double.leastNonzeroMagnitude, value.ulp / 2)
        var fractionalDigits: [Character] = []
        while fraction >= delta {
            delta *= 36
            let multiplied = fraction * 36
            let digit = Int(floor(multiplied))
            fraction = multiplied - floor(multiplied)
            fractionalDigits.append(alphabet[digit])
            let needsRounding = fraction > 0.5 || (fraction == 0.5 && digit % 2 == 1)
            if needsRounding, fraction + delta > 1 {
                var carried = true
                for index in fractionalDigits.indices.reversed() {
                    let next = alphabet.firstIndex(of: fractionalDigits[index])! + 1
                    if next < 36 {
                        fractionalDigits[index] = alphabet[next]
                        carried = false
                        break
                    }
                    fractionalDigits.remove(at: index)
                }
                if carried { integer += 1 }
                break
            }
        }
        var integerValue = UInt64(integer)
        var integerDigits: [Character] = []
        repeat {
            integerDigits.append(alphabet[Int(integerValue % 36)])
            integerValue /= 36
        } while integerValue > 0
        var output = String(integerDigits.reversed())
        if !fractionalDigits.isEmpty { output += "." + String(fractionalDigits) }
        return output
    }
}
