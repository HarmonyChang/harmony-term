import AppKit
import Network

/// 监听网络可用性恢复、接口切换与系统睡眠唤醒事件，驱动 SSH 断线自动重连。
@MainActor
final class NetworkReachabilityMonitor {
    private let queue = DispatchQueue(label: "com.harmonychang.harmonyterm.network-monitor")
    private var monitor: NWPathMonitor?
    private var isStarted = false
    private var lastSatisfied: Bool?
    private var lastNetworkSignature: String?
    private var wakeObserver: NSObjectProtocol?

    var onRestored: (() -> Void)?

    func start() {
        guard !isStarted else { return }
        isStarted = true

        let newMonitor = NWPathMonitor()
        newMonitor.pathUpdateHandler = { [weak self] path in
            let isSatisfied = (path.status == .satisfied)
            let ifaceDesc = path.availableInterfaces
                .map { "\($0.name):\($0.type)" }
                .sorted()
                .joined(separator: ",")
            let gwDesc = path.gateways
                .map(\.debugDescription)
                .sorted()
                .joined(separator: ",")
            let signature = "\(ifaceDesc)|gw=\(gwDesc)|exp=\(path.isExpensive)|con=\(path.isConstrained)"
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                let previousSatisfied = self.lastSatisfied
                let previousSignature = self.lastNetworkSignature
                self.lastSatisfied = isSatisfied
                self.lastNetworkSignature = signature
                if isSatisfied {
                    let recoveredFromOffline = (previousSatisfied == false)
                    let switchedNetwork = (previousSatisfied == true && previousSignature != nil && previousSignature != signature)
                    if recoveredFromOffline || switchedNetwork {
                        self.onRestored?()
                    }
                }
            }
        }
        newMonitor.start(queue: queue)
        monitor = newMonitor

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.onRestored?()
            }
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        monitor?.pathUpdateHandler = nil
        monitor?.cancel()
        monitor = nil
        lastSatisfied = nil
        lastNetworkSignature = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }
}
