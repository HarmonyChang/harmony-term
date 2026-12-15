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

    private enum ControlCommandOutcome: Sendable {
        case exited(Int32)
        case timedOut
        case launchFailed
    }

    /// 检查控制主连接是否存活（超时视为可能繁忙/存活，避免误删仍在使用中的 socket）。
    public func checkMasterAlive(socketPath: String) -> Bool {
        switch runControlCommand(socketPath: socketPath, command: "check", timeoutSeconds: 1.5) {
        case .exited(0), .timedOut:
            return true
        case .exited, .launchFailed:
            return false
        }
    }

    /// 并发检查并返回当前仍然存活的 ControlMaster socket 路径（仅清理明确已失效的残留 socket 文件，超时不删除）。
    public func liveSocketPaths(includeOnDiskControlDirectory: Bool = true) -> [String] {
        let candidates = discoverControlSocketPaths(includeOnDiskControlDirectory: includeOnDiskControlDirectory)
        guard !candidates.isEmpty else { return [] }

        final class LockedPaths: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [String] = []
            func append(_ path: String) { lock.withLock { values.append(path) } }
            func sorted() -> [String] { lock.withLock { values.sorted() } }
        }
        let alive = LockedPaths()
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)

        for path in candidates {
            group.enter()
            queue.async {
                defer { group.leave() }
                let fm = FileManager.default
                guard fm.fileExists(atPath: path) else {
                    self.unregister(socketPath: path)
                    return
                }
                switch self.runControlCommand(socketPath: path, command: "check", timeoutSeconds: 1.5) {
                case .exited(0), .timedOut:
                    alive.append(path)
                case .launchFailed:
                    // 子进程拉起失败（如临时资源受限）不删除潜在活跃 socket。
                    alive.append(path)
                case .exited:
                    self.unregister(socketPath: path)
                    try? fm.removeItem(atPath: path)
                }
            }
        }
        _ = group.wait(timeout: .now() + 2.5)
        return alive.sorted()
    }

    /// 关闭指定 ControlMaster 并清理可能残留的 socket 文件。
    @discardableResult
    public func closeMaster(socketPath: String) -> Bool {
        let outcome = runControlCommand(socketPath: socketPath, command: "exit", timeoutSeconds: 2.0)
        unregister(socketPath: socketPath)
        if FileManager.default.fileExists(atPath: socketPath) {
            try? FileManager.default.removeItem(atPath: socketPath)
        }
        if case .exited(0) = outcome {
            return true
        }
        return false
    }

    /// 并发关闭所有已登记（及控制目录中存在的）ControlMaster（App 退出时调用，受总超时保护防卡死）。
    public func closeAllMasters(includeOnDiskControlDirectory: Bool = true) {
        let paths = discoverControlSocketPaths(includeOnDiskControlDirectory: includeOnDiskControlDirectory)
        guard !paths.isEmpty else { return }

        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        for path in paths {
            group.enter()
            queue.async {
                defer { group.leave() }
                _ = self.closeMaster(socketPath: path)
            }
        }
        _ = group.wait(timeout: .now() + 3.0)
    }

    private func discoverControlSocketPaths(includeOnDiskControlDirectory: Bool) -> [String] {
        var combined = Set(lock.withLock { registeredPaths })
        if includeOnDiskControlDirectory {
            var dirs = [
                ControlPathManager.defaultControlDirectory(),
                URL(fileURLWithPath: "/tmp/ht-\(getuid())", isDirectory: true),
            ]
            if let darwinTmp = ControlPathManager.darwinUserTempDirectory() {
                dirs.append(darwinTmp.appendingPathComponent("ht", isDirectory: true))
            }
            let fm = FileManager.default
            for dir in dirs where Self.isVerifiedOwnedDirectory(dir) {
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

    private static func isVerifiedOwnedDirectory(_ dir: URL) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(dir.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
            && st.st_uid == getuid()
            && (st.st_mode & 0o777) == 0o700
    }

    private func runControlCommand(
        socketPath: String,
        command: String,
        timeoutSeconds: TimeInterval = 2.0
    ) -> ControlCommandOutcome {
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
            return .launchFailed
        }
        if sem.wait(timeout: .now() + max(0.1, timeoutSeconds)) == .timedOut {
            process.terminate()
            _ = sem.wait(timeout: .now() + 0.2)
            return .timedOut
        }
        return .exited(process.terminationStatus)
    }
}
