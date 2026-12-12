import Foundation
import LocalAuthentication

enum BiometricUnlockError: Error, LocalizedError {
    case unavailable(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let detail):
            return detail
        case .failed(let detail):
            return detail
        }
    }
}

@MainActor
enum BiometricUnlockService {
    static func isAvailable() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    static func canAuthenticateDeviceOwner() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    static func authenticate(reason: String) async throws -> Bool {
        try await evaluate(
            policy: .deviceOwnerAuthenticationWithBiometrics,
            unavailablePrefix: "Touch ID 当前不可用：",
            unavailableFallback: "未检测到可用生物识别",
            failedPrefix: "Touch ID 验证未通过：",
            reason: reason
        )
    }

    static func authenticateDeviceOwner(reason: String) async throws -> Bool {
        try await evaluate(
            policy: .deviceOwnerAuthentication,
            unavailablePrefix: "macOS 系统身份验证当前不可用：",
            unavailableFallback: "无法验证当前系统用户身份",
            failedPrefix: "macOS 系统身份验证未通过：",
            reason: reason
        )
    }

    private static func evaluate(
        policy: LAPolicy,
        unavailablePrefix: String,
        unavailableFallback: String,
        failedPrefix: String,
        reason: String
    ) async throws -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(policy, error: &error) else {
            throw BiometricUnlockError.unavailable(unavailablePrefix + (error?.localizedDescription ?? unavailableFallback))
        }
        do {
            return try await context.evaluatePolicy(policy, localizedReason: reason)
        } catch {
            throw BiometricUnlockError.failed(failedPrefix + error.localizedDescription)
        }
    }
}
