import Foundation
import LocalAuthentication

enum BiometricUnlockError: Error, LocalizedError {
    case unavailable(String)
    case cancelled
    case failed(String)

    var isUserCancelled: Bool {
        if case .cancelled = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .unavailable(let detail):
            return detail
        case .cancelled:
            return "已取消系统身份验证"
        case .failed(let detail):
            return detail
        }
    }
}

@MainActor
enum BiometricUnlockService {
    private static let cacheTTL: TimeInterval = 5.0
    private static var cachedBiometrics: (value: Bool, checkedAt: Date)?
    private static var cachedDeviceOwner: (value: Bool, checkedAt: Date)?

    static func invalidateAvailabilityCache() {
        cachedBiometrics = nil
        cachedDeviceOwner = nil
    }

    static func isAvailable() -> Bool {
        let now = Date()
        if let cached = cachedBiometrics, now.timeIntervalSince(cached.checkedAt) < cacheTTL {
            return cached.value
        }
        let context = LAContext()
        var error: NSError?
        let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        cachedBiometrics = (available, now)
        return available
    }

    static func canAuthenticateDeviceOwner() -> Bool {
        let now = Date()
        if let cached = cachedDeviceOwner, now.timeIntervalSince(cached.checkedAt) < cacheTTL {
            return cached.value
        }
        let context = LAContext()
        var error: NSError?
        let available = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
        cachedDeviceOwner = (available, now)
        return available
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
            invalidateAvailabilityCache()
            throw BiometricUnlockError.unavailable(unavailablePrefix + (error?.localizedDescription ?? unavailableFallback))
        }
        return try await withTaskCancellationHandler {
            do {
                return try await context.evaluatePolicy(policy, localizedReason: reason)
            } catch let laError as LAError {
                switch laError.code {
                case .userCancel, .appCancel, .systemCancel:
                    throw BiometricUnlockError.cancelled
                default:
                    throw BiometricUnlockError.failed(failedPrefix + laError.localizedDescription)
                }
            } catch {
                throw BiometricUnlockError.failed(failedPrefix + error.localizedDescription)
            }
        } onCancel: {
            context.invalidate()
        }
    }
}
