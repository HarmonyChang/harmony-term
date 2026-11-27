import Darwin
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
        let result = runControlCommand(socketPath: socketPath, command: "check", timeoutSeconds: 1.5)
        return result == 0
    }

    /// 检查并返回当前仍然存活的 ControlMaster socket 路径（顺带清理已失效的残留 socket 文件）。
    public func liveSocketPaths(includeOnDiskControlDirectory: Bool = true) -> [String] {
        let candidates = discoverControlSocketPaths(includeOnDiskControlDirectory: includeOnDiskControlDirectory)
        var alive: [String] = []
        let fm = FileManager.default
        for path in candidates {
            guard fm.fileExists(atPath: path) else {
                unregister(socketPath: path)
                continue
            }
            if checkMasterAlive(socketPath: path) {
                alive.append(path)
            } else {
                unregister(socketPath: path)
                try? fm.removeItem(atPath: path)
            }
        }
        return alive
    }

    /// 关闭指定 ControlMaster 并清理可能残留的 socket 文件。
    @discardableResult
    public func closeMaster(socketPath: String) -> Bool {
        let status = runControlCommand(socketPath: socketPath, command: "exit", timeoutSeconds: 2.0)
        unregister(socketPath: socketPath)
        if FileManager.default.fileExists(atPath: socketPath) {
            try? FileManager.default.removeItem(atPath: socketPath)
        }
        return status == 0
    }

    /// 关闭所有已登记（及控制目录中存在的）ControlMaster（App 退出时调用）。
    public func closeAllMasters(includeOnDiskControlDirectory: Bool = true) {
        let paths = discoverControlSocketPaths(includeOnDiskControlDirectory: includeOnDiskControlDirectory)
        for path in paths {
            _ = closeMaster(socketPath: path)
        }
    }

    private func discoverControlSocketPaths(includeOnDiskControlDirectory: Bool) -> [String] {
        var combined = Set(lock.withLock { registeredPaths })
        if includeOnDiskControlDirectory {
            let dirs = [
                ControlPathManager.defaultControlDirectory(),
                URL(fileURLWithPath: "/tmp/ht-\(getuid())", isDirectory: true),
            ]
            let fm = FileManager.default
            for dir in dirs where fm.fileExists(atPath: dir.path) {
                if let entries = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: nil,
                    options: [.skipsSubdirectoryDescendants]
                ) {
                    for url in entries {
                        let name = url.lastPathComponent
                        if name.hasPrefix("ht-") && name.hasSuffix(".sock") {
                            combined.insert(url.path)
                        }
                    }
                }
            }
        }
        return Array(combined).sorted()
    }

    private func runControlCommand(
        socketPath: String,
        command: String,
        timeoutSeconds: TimeInterval = 2.0
    ) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sshExecutable)
        process.arguments = ["-S", socketPath, "-O", command, "harmonyterm-ctl"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let sem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            sem.signal()
        }
        do {
            try process.run()
        } catch {
            return -1
        }
        if sem.wait(timeout: .now() + max(0.1, timeoutSeconds)) == .timedOut {
            process.terminate()
            _ = sem.wait(timeout: .now() + 0.2)
            return -1
        }
        return process.terminationStatus
    }
}
