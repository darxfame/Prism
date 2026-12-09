import CryptoKit
import Foundation

enum TextUtilityError: LocalizedError {
    case invalidBase64, invalidHex, notText

    var errorDescription: String? {
        switch self {
        case .invalidBase64: return "Проверьте алфавит Base64 и символы заполнения в конце."
        case .invalidHex: return "Hex должен содержать пары цифр 0–9 или букв A–F."
        case .notText: return "Результат не является текстом UTF-8. Исходник не изменён."
        }
    }
}

enum TextConversion: String, CaseIterable {
    case base64Encode, base64Decode, urlSafeEncode, urlSafeDecode, hexEncode, hexDecode

    var title: String {
        switch self {
        case .base64Encode: return "Текст → Base64"
        case .base64Decode: return "Base64 → текст"
        case .urlSafeEncode: return "Текст → Base64 URL-safe"
        case .urlSafeDecode: return "Base64 URL-safe → текст"
        case .hexEncode: return "Текст → Hex"
        case .hexDecode: return "Hex → текст"
        }
    }

    func apply(to source: String) throws -> String {
        switch self {
        case .base64Encode:
            return Data(source.utf8).base64EncodedString()
        case .urlSafeEncode:
            return Data(source.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        case .base64Decode, .urlSafeDecode:
            var encoded = String(source.filter { !$0.isWhitespace })
            if self == .urlSafeDecode {
                guard !encoded.contains("+"), !encoded.contains("/") else { throw TextUtilityError.invalidBase64 }
                encoded = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            }
            if !encoded.contains("=") {
                guard encoded.utf8.count % 4 != 1 else { throw TextUtilityError.invalidBase64 }
                encoded += String(repeating: "=", count: (4 - encoded.utf8.count % 4) % 4)
            }
            guard let decoded = Data(base64Encoded: encoded), decoded.base64EncodedString() == encoded else {
                throw TextUtilityError.invalidBase64
            }
            return try Self.text(decoded)
        case .hexEncode:
            return Self.hex(source.utf8)
        case .hexDecode:
            return try Self.text(Self.hexBytes(source))
        }
    }

    static func hexBytes(_ source: String, limit: Int = .max) throws -> Data {
        var bytes = Data()
        var high: UInt8?
        for character in source where !character.isWhitespace {
            guard character.isASCII, let value = character.hexDigitValue else { throw TextUtilityError.invalidHex }
            if let first = high {
                guard bytes.count < limit else { throw TextUtilityError.invalidHex }
                bytes.append(first * 16 + UInt8(value))
                high = nil
            } else {
                high = UInt8(value)
            }
        }
        guard high == nil else { throw TextUtilityError.invalidHex }
        return bytes
    }

    private static func text(_ data: Data) throws -> String {
        guard let decoded = String(data: data, encoding: .utf8),
              !decoded.unicodeScalars.contains(where: {
                  ($0.value < 32 && !(9...13).contains($0.value)) || (127...159).contains($0.value)
              }) else { throw TextUtilityError.notText }
        return decoded
    }

    static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        let map = Array("0123456789abcdef".utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.underestimatedCount * 2)
        for byte in bytes { output.append(map[Int(byte >> 4)]); output.append(map[Int(byte & 15)]) }
        return String(decoding: output, as: UTF8.self)
    }
}

enum EditorDigest: String, CaseIterable {
    case md5 = "MD5", sha1 = "SHA-1", sha256 = "SHA-256", sha512 = "SHA-512"

    func text(_ text: String) -> String {
        let data = Data(text.utf8)
        switch self {
        case .md5: return TextConversion.hex(Insecure.MD5.hash(data: data))
        case .sha1: return TextConversion.hex(Insecure.SHA1.hash(data: data))
        case .sha256: return TextConversion.hex(SHA256.hash(data: data))
        case .sha512: return TextConversion.hex(SHA512.hash(data: data))
        }
    }

    func file(_ url: URL) throws -> String {
        switch self {
        case .md5: return try digest(url, using: Insecure.MD5())
        case .sha1: return try digest(url, using: Insecure.SHA1())
        case .sha256: return try digest(url, using: SHA256())
        case .sha512: return try digest(url, using: SHA512())
        }
    }

    private func digest<H: HashFunction>(_ url: URL, using initial: H) throws -> String {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var state = initial
        while let block = try reader.read(upToCount: 1024 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            state.update(data: block)
        }
        return TextConversion.hex(state.finalize())
    }
}
