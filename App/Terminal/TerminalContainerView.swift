import AppKit
import SwiftTerm
import SwiftUI

/// 宿主 NSView：在不销毁底层 LocalProcessTerminalView 的前提下切换显示当前激活标签。
final class TerminalHostNSView: NSView {
    private var mountedTabID: UUID?
    private var lastAppliedFocusNonce: Int = -1
    private var lastAppliedThemeSignature: String?
    private var lastAppliedThemeTabID: UUID?
    var onInteract: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit != nil, NSApp.currentEvent?.type == .leftMouseDown {
            onInteract?()
        }
        return hit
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
        let needsMount = mountedTabID != tabID || terminalView.superview !== self
        let needsRefocus = focusNonce != lastAppliedFocusNonce
        if needsMount {
            subviews.forEach { $0.removeFromSuperview() }

            terminalView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(terminalView)
            NSLayoutConstraint.activate([
                terminalView.leadingAnchor.constraint(equalTo: leadingAnchor),
                terminalView.trailingAnchor.constraint(equalTo: trailingAnchor),
                terminalView.topAnchor.constraint(equalTo: topAnchor),
                terminalView.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            mountedTabID = tabID
        }

        if focusOnMount && (needsMount || needsRefocus) {
            lastAppliedFocusNonce = focusNonce
            DispatchQueue.main.async { [weak terminalView] in
                guard let terminalView,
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
}

/// 将当前激活的 TerminalTabModel 嵌入 SwiftUI 布局。
struct TerminalContainerView: NSViewRepresentable {
    let tab: TerminalTabModel
    let themeManager: ThemeManager
    var focusOnMount: Bool = true
    var focusNonce: Int = 0
    var onInteract: (() -> Void)?

    func makeNSView(context: Context) -> TerminalHostNSView {
        let host = TerminalHostNSView(frame: .zero)
        host.wantsLayer = true
        host.onInteract = onInteract
        host.applyThemeIfNeeded(themeManager: themeManager, to: tab.terminalView, tabID: tab.id)
        host.mount(tab.terminalView, tabID: tab.id, focusOnMount: focusOnMount, focusNonce: focusNonce)
        return host
    }

    func updateNSView(_ nsView: TerminalHostNSView, context: Context) {
        nsView.onInteract = onInteract
        nsView.applyThemeIfNeeded(themeManager: themeManager, to: tab.terminalView, tabID: tab.id)
        nsView.mount(tab.terminalView, tabID: tab.id, focusOnMount: focusOnMount, focusNonce: focusNonce)
    }
}
