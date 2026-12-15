import AppKit
import SwiftTerm
import SwiftUI

/// 宿主 NSView：在不销毁底层 LocalProcessTerminalView 的前提下切换显示当前激活标签。
final class TerminalHostNSView: NSView {
    private static var nextInstanceID: UInt64 = 0

    let instanceID: UInt64
    var isDismantled = false
    var isScreenLocked = false
    private weak var mountedTerminalView: LocalProcessTerminalView?
    private var mountedTabID: UUID?
    private var lastAppliedFocusNonce: Int = -1
    private var lastAppliedThemeSignature: String?
    private var lastAppliedThemeTabID: UUID?
    private var pendingFocusOnAttach = false
    var onInteract: (() -> Void)?

    override init(frame frameRect: NSRect) {
        Self.nextInstanceID &+= 1
        self.instanceID = Self.nextInstanceID
        super.init(frame: frameRect)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit != nil, NSApp.currentEvent?.type == .leftMouseDown {
            onInteract?()
        }
        return hit
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !isDismantled else { return }
        if let tv = mountedTerminalView, let tabID = mountedTabID {
            let takenByNewerHost = (tv.superview as? TerminalHostNSView).map {
                $0 !== self && !$0.isDismantled && $0.instanceID > self.instanceID
            } ?? false
            if !takenByNewerHost && tv.superview !== self {
                mount(tv, tabID: tabID, focusOnMount: pendingFocusOnAttach, focusNonce: lastAppliedFocusNonce)
            }
            tv.needsDisplay = true
        }
        needsLayout = true
        if pendingFocusOnAttach {
            pendingFocusOnAttach = false
            scheduleFocusOnMountedTerminal()
        }
    }

    func applyThemeIfNeeded(
        themeManager: ThemeManager,
        to terminalView: LocalProcessTerminalView,
        tabID: UUID
    ) {
        let signature = themeManager.terminalAppearanceSignature
        if lastAppliedThemeTabID != tabID || lastAppliedThemeSignature != signature {
            lastAppliedThemeTabID = tabID
            lastAppliedThemeSignature = signature
            themeManager.applyToTerminalView(terminalView)
        }
    }

    func mount(_ terminalView: LocalProcessTerminalView, tabID: UUID, focusOnMount: Bool, focusNonce: Int) {
        guard !isDismantled else { return }

        // 布局重构过渡期旧宿主不得把终端从更新且存活的宿主中抢回。
        if mountedTabID == tabID,
           let currentHost = terminalView.superview as? TerminalHostNSView,
           currentHost !== self,
           !currentHost.isDismantled,
           currentHost.instanceID > self.instanceID {
            return
        }

        let needsMount = mountedTabID != tabID || terminalView.superview !== self
        let needsRefocus = focusNonce != lastAppliedFocusNonce
        if needsMount {
            for child in subviews where child !== terminalView {
                child.removeFromSuperview()
            }
            if terminalView.superview != nil && terminalView.superview !== self {
                terminalView.removeFromSuperview()
            }

            if terminalView.superview !== self {
                terminalView.translatesAutoresizingMaskIntoConstraints = false
                addSubview(terminalView)
                NSLayoutConstraint.activate([
                    terminalView.leadingAnchor.constraint(equalTo: leadingAnchor),
                    terminalView.trailingAnchor.constraint(equalTo: trailingAnchor),
                    terminalView.topAnchor.constraint(equalTo: topAnchor),
                    terminalView.bottomAnchor.constraint(equalTo: bottomAnchor),
                ])
            }
            mountedTerminalView = terminalView
            mountedTabID = tabID
        }

        if focusOnMount && (needsMount || needsRefocus) {
            lastAppliedFocusNonce = focusNonce
            if window != nil {
                pendingFocusOnAttach = false
                scheduleFocusOnMountedTerminal()
            } else {
                pendingFocusOnAttach = true
            }
        }
    }

    private func scheduleFocusOnMountedTerminal() {
        guard !isScreenLocked, let terminalView = mountedTerminalView else { return }
        DispatchQueue.main.async { [weak self, weak terminalView] in
            guard let self,
                  !self.isDismantled,
                  !self.isScreenLocked,
                  let terminalView,
                  terminalView.superview === self,
                  let window = terminalView.window,
                  window.attachedSheet == nil else {
                return
            }
            if window.firstResponder !== terminalView {
                window.makeFirstResponder(terminalView)
            }
            terminalView.needsDisplay = true
        }
    }
}

/// 将当前激活的 TerminalTabModel 嵌入 SwiftUI 布局。
struct TerminalContainerView: NSViewRepresentable {
    let tab: TerminalTabModel
    let themeManager: ThemeManager
    var focusOnMount: Bool = true
    var focusNonce: Int = 0
    var isScreenLocked: Bool = false
    var onInteract: (() -> Void)?

    func makeNSView(context: Context) -> TerminalHostNSView {
        let host = TerminalHostNSView(frame: .zero)
        host.wantsLayer = true
        host.isScreenLocked = isScreenLocked
        host.onInteract = onInteract
        host.applyThemeIfNeeded(themeManager: themeManager, to: tab.terminalView, tabID: tab.id)
        host.mount(tab.terminalView, tabID: tab.id, focusOnMount: focusOnMount, focusNonce: focusNonce)
        return host
    }

    func updateNSView(_ nsView: TerminalHostNSView, context: Context) {
        nsView.isScreenLocked = isScreenLocked
        nsView.onInteract = onInteract
        nsView.applyThemeIfNeeded(themeManager: themeManager, to: tab.terminalView, tabID: tab.id)
        nsView.mount(tab.terminalView, tabID: tab.id, focusOnMount: focusOnMount, focusNonce: focusNonce)
    }

    static func dismantleNSView(_ nsView: TerminalHostNSView, coordinator: ()) {
        nsView.isDismantled = true
        nsView.onInteract = nil
    }
}
