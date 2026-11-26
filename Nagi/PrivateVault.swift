import Foundation
import LocalAuthentication
import Observation
import Security

@MainActor
@Observable
final class PrivateVault {
    private var credential: PINCredential?
    private let service = (Bundle.main.bundleIdentifier ?? "com.fortunecookie.nagi") + ".private-pin"
    private let defaults = UserDefaults.standard
    private var context: LAContext?
    private(set) var generation = 0
    private(set) var enabled = false
    private(set) var isUnlocked = false
    private(set) var isAuthenticating = false
    private(set) var storageAvailable = true
    var entryVisible = false
    var errorMessage: String?
    var hasPIN: Bool { credential != nil }
    var faceEnabled = true {
        didSet { defaults.set(faceEnabled, forKey: "vault.faceID") }
    }

    init() {
        faceEnabled = defaults.object(forKey: "vault.faceID") as? Bool ?? true
        do {
            credential = try readCredential()
            enabled = credential != nil && (defaults.object(forKey: "vault.enabled") as? Bool ?? true)
        } catch {
            storageAvailable = false
            errorMessage = "无法读取私密密码，请解锁手机后重新打开 App。"
        }
    }

    func configure(pin: String, enablePrivate: Bool = true) throws {
        guard storageAvailable else { throw VaultError.storage }
        let newCredential = try PINCredential(pin: pin)
        try writeCredential(newCredential)
        credential = newCredential
        if enablePrivate { setEnabled(true); entryVisible = true }
        else { defaults.set(enabled, forKey: "vault.enabled") }
        isUnlocked = true
    }

    func unlock(pin: String) -> Bool {
        guard var stored = credential else { errorMessage = "请先设置私密密码。"; return false }
        do {
            let matches = try stored.verify(pin)
            try writeCredential(stored)
            credential = stored
            if matches { isUnlocked = true; errorMessage = nil }
            else { errorMessage = "密码不正确，请重试。" }
            return matches
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "无法验证私密密码，请重试。"
            return false
        }
    }

    func unlockWithBiometrics(reason: String = "解锁 Nagi 的私密空间") async -> Bool {
        guard hasPIN, !isAuthenticating else { return false }
        let request = LAContext()
        request.localizedFallbackTitle = ""
        var error: NSError?
        guard request.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            errorMessage = "Face ID 暂不可用。请检查系统中的 Face ID 设置，或使用私密密码。"
            return false
        }
        let requestGeneration = generation
        context = request
        isAuthenticating = true
        defer { context = nil; isAuthenticating = false }
        do {
            let success = try await request.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
            guard success, generation == requestGeneration else { return false }
            isUnlocked = true
            errorMessage = nil
            return true
        } catch {
            if generation == requestGeneration { errorMessage = "未完成 Face ID 验证，可以重试或使用私密密码。" }
            return false
        }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: "vault.enabled")
        if !value { entryVisible = false; lock() }
    }

    func lock() {
        generation += 1
        context?.invalidate()
        isUnlocked = false
    }

    enum VaultError: LocalizedError {
        case storage
        var errorDescription: String? { "无法安全访问密码，请稍后重试。" }
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: "vault"]
    }

    private func readCredential() throws -> PINCredential? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw VaultError.storage }
        return try JSONDecoder().decode(PINCredential.self, from: data)
    }

    private func writeCredential(_ value: PINCredential) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(value),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(attributes) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw VaultError.storage }
        } else if status != errSecSuccess { throw VaultError.storage }
    }
}
