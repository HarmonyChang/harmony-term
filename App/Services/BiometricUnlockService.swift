import Foundation
import LocalAuthentication

enum BiometricUnlockError: Error, LocalizedError {
    case unavailable(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let detail):
            return "Touch ID 当前不可用：\(detail)"
        case .failed(let detail):
            return "Touch ID 验证未通过：\(detail)"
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

    static func authenticate(reason: String) async throws -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            throw BiometricUnlockError.unavailable(error?.localizedDescription ?? "未检测到可用生物识别")
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        } catch {
            throw BiometricUnlockError.failed(error.localizedDescription)
        }
    }
}
