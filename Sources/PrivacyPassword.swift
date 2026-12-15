import CommonCrypto
import Foundation
import Security

enum PrivacyPasswordIssue: Error, Equatable {
    case required, invalidLength, incorrect, mismatch, unavailable

    var message: String {
        switch self {
        case .required: return "请先设置隐私密码。"
        case .invalidLength: return "密码须为 4 至 64 个字符，且不能全是空白。"
        case .incorrect: return "密码不正确，请重试。"
        case .mismatch: return "两次输入的新密码不一致。"
        case .unavailable: return "暂时无法保存密码，请重试。"
        }
    }
}

struct PrivacyPassword: Codable {
    private static let saltLength = 16
    private static let digestLength = 32
    private static let rounds: UInt32 = 600_000

    private let salt: Data
    private let digest: Data

    static func accepts(_ password: String) -> Bool {
        password.utf8.count <= 1_024 && (4...64).contains(password.count)
            && !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init?(_ password: String) {
        var salt = [UInt8](repeating: 0, count: Self.saltLength)
        guard SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt) == errSecSuccess,
              let digest = Self.derive(password, salt: salt) else { return nil }
        self.salt = Data(salt)
        self.digest = Data(digest)
    }

    var isValid: Bool { salt.count == Self.saltLength && digest.count == Self.digestLength }

    func matches(_ password: String) -> Bool {
        guard isValid, Self.accepts(password), let candidate = Self.derive(password, salt: Array(salt)) else { return false }
        return zip(digest, candidate).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func derive(_ password: String, salt: [UInt8]) -> [UInt8]? {
        var digest = [UInt8](repeating: 0, count: digestLength)
        let status = password.withCString { bytes in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), bytes, password.utf8.count,
                                  salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                  rounds, &digest, digestLength)
        }
        return status == kCCSuccess ? digest : nil
    }
}
