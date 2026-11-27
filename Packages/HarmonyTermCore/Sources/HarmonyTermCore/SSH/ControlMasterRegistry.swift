import Foundation

/// 管理全部活动 OpenSSH ControlMaster socket，确保复用检测与 App 退出彻底清理。
public final class ControlMasterRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var registeredPaths: Set<String> = []
    private let sshExecutable: String

    public init(sshExecutable: String = SSHCommandBuilder.sshExecutable) {
        self.sshExecutable = sshExecutable
    }

    public func register(socketPath: String) {
        lock.withLock {
            _ = registeredPaths.insert(socketPath)
        }
    }

    public func unregister(socketPath: String) {
        lock.withLock {
            _ = registeredPaths.remove(socketPath)
        }
    }

    public func allRegisteredPaths() -> [String] {
        lock.withLock {
            Array(registeredPaths).sorted()
        }
    }

    /// 检查控制主连接是否存活。
    public func checkMasterAlive(socketPath: String) -> Bool {
        let result = runControlCommand(socketPath: socketPath, command: "check")
        return result == 0
    }

    /// 关闭指定 ControlMaster 并清理可能残留的 socket 文件。
    @discardableResult
    public func closeMaster(socketPath: String) -> Bool {
        let status = runControlCommand(socketPath: socketPath, command: "exit")
        unregister(socketPath: socketPath)
        if FileManager.default.fileExists(atPath: socketPath) {
            try? FileManager.default.removeItem(atPath: socketPath)
        }
        return status == 0
    }

    /// 关闭所有已登记的 ControlMaster（App 退出时调用）。
    public func closeAllMasters() {
        let paths = lock.withLock { Array(registeredPaths) }
        for path in paths {
            _ = closeMaster(socketPath: path)
        }
    }

    private func runControlCommand(socketPath: String, command: String) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sshExecutable)
        process.arguments = ["-S", socketPath, "-O", command, "harmonyterm-ctl"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}
