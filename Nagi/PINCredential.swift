import CommonCrypto
import Foundation
import Security

struct PINCredential: Codable, Sendable {
    enum Failure: LocalizedError {
        case invalidPIN, cryptography, locked(Date)
        var errorDescription: String? {
            switch self {
            case .invalidPIN: return "请输入 4 位数字密码。"
            case .cryptography: return "无法安全保存密码，请稍后重试。"
            case .locked(let date): return "密码尝试过多，请在 \(max(1, Int(date.timeIntervalSinceNow.rounded(.up)))) 秒后重试。"
            }
        }
    }
    private let salt: Data
    private let digest: Data
    private var failures = 0
    private var lockedUntil: Date?

    private enum CodingKeys: String, CodingKey { case salt, digest, failures, lockedUntil }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        salt = try values.decode(Data.self, forKey: .salt)
        digest = try values.decode(Data.self, forKey: .digest)
        failures = try values.decode(Int.self, forKey: .failures)
        lockedUntil = try values.decodeIfPresent(Date.self, forKey: .lockedUntil)
        guard salt.count == 32, digest.count == 32, (0..<1_000_000).contains(failures) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid private credential"))
        }
    }

    init(pin: String) throws {
        guard Self.isValid(pin) else { throw Failure.invalidPIN }
        var salt = Data(count: 32)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw Failure.cryptography }
        self.salt = salt
        self.digest = try Self.derive(pin, salt: salt)
    }

    mutating func verify(_ pin: String, at date: Date = .now) throws -> Bool {
        if let lockedUntil, date < lockedUntil { throw Failure.locked(lockedUntil) }
        guard Self.isValid(pin) else { throw Failure.invalidPIN }
        let candidate = try Self.derive(pin, salt: salt)
        let matches = zip(candidate, digest).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
        if matches {
            failures = 0
            lockedUntil = nil
        } else {
            failures += 1
            if failures >= 5 {
                lockedUntil = date.addingTimeInterval(min(300, 30 * pow(2, Double(min(failures - 5, 4)))))
            }
        }
        return matches
    }

    private static func isValid(_ pin: String) -> Bool {
        pin.utf8.count == 4 && pin.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func derive(_ pin: String, salt: Data) throws -> Data {
        var result = Data(count: 32)
        let status = pin.utf8CString.withUnsafeBufferPointer { password in
            salt.withUnsafeBytes { saltBytes in
                result.withUnsafeMutableBytes { derived in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), password.baseAddress, pin.utf8.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 120_000,
                        derived.bindMemory(to: UInt8.self).baseAddress, 32
                    )
                }
            }
        }
        guard status == kCCSuccess else { throw Failure.cryptography }
        return result
    }
}
