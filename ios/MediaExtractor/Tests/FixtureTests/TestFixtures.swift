import Foundation
import Testing

enum TestFixtures {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    static func text(_ name: String) throws -> String {
        let bytes = try data(name)
        return try #require(String(data: bytes, encoding: .utf8))
    }

    static func jsonObject(_ name: String) throws -> [String: Any] {
        let value = try JSONSerialization.jsonObject(with: data(name))
        return try #require(value as? [String: Any])
    }
}
