import AppKit
import Network

/// 监听网络可用性恢复与系统睡眠唤醒事件，驱动 SSH 断线自动重连。
@MainActor
final class NetworkReachabilityMonitor {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.harmonychang.harmonyterm.network-monitor")
    private var lastSatisfied: Bool?
    private var wakeObserver: NSObjectProtocol?

    var onRestored: (() -> Void)?

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let isSatisfied = (path.status == .satisfied)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let previous = self.lastSatisfied
                self.lastSatisfied = isSatisfied
                if isSatisfied, previous == false {
                    self.onRestored?()
                }
            }
        }
        monitor.start(queue: queue)

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onRestored?()
            }
        }
    }

    func stop() {
        monitor.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }
}
