import AppKit
import SwiftUI

/// 禁用系统“密码”AutoFill 悬浮气泡的 AppKit 安全输入框。
/// 说明：通过私有 AppKit Selector 并以 `responds(to:)` 做运行时保护，仅适用于开源直接分发构建（非 Mac App Store 沙盒审核路径）。
final class DisabledAutoFillSecureTextField: NSSecureTextField {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureAutoFillDisabled()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureAutoFillDisabled()
    }

    @objc func _isPasswordAutofillEnabled() -> Bool {
        false
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            disableFieldEditorAssistants()
        }
        return accepted
    }

    func disableFieldEditorAssistants() {
        guard let editor = currentEditor() as? NSTextView else { return }
        editor.isAutomaticTextCompletionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
    }

    private func configureAutoFillDisabled() {
        contentType = nil
        let setterSelector = NSSelectorFromString("_setPasswordAutofillEnabled:")
        if responds(to: setterSelector) {
            typealias SetterIMP = @convention(c) (AnyObject, Selector, Bool) -> Void
            let imp = method(for: setterSelector)
            let setter = unsafeBitCast(imp, to: SetterIMP.self)
            setter(self, setterSelector, false)
        }
    }
}

/// 不弹出系统“密码”AutoFill 悬浮窗的 SwiftUI 安全输入框包装器。
@MainActor
struct NoAutoFillSecureField: NSViewRepresentable {
    enum Style {
        case roundedBorder
        case plain
        case groupedForm
    }

    let placeholder: String
    @Binding var text: String
    var style: Style = .roundedBorder
    var font: NSFont?
    var textColor: NSColor?
    var autoFocus: Bool = false
    var onSubmit: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit)
    }

    func makeNSView(context: Context) -> DisabledAutoFillSecureTextField {
        let field = DisabledAutoFillSecureTextField(frame: .zero)
        field.delegate = context.coordinator
        field.placeholderString = placeholder
        field.stringValue = text
        field.lineBreakMode = .byClipping
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        applyAppearance(to: field)

        if autoFocus && !context.coordinator.hasAppliedAutoFocus {
            context.coordinator.hasAppliedAutoFocus = true
            DispatchQueue.main.async { [weak field] in
                guard let field, let window = field.window else { return }
                if window.firstResponder !== field && window.firstResponder !== field.currentEditor() {
                    window.makeFirstResponder(field)
                }
            }
        }
        return field
    }

    func updateNSView(_ nsView: DisabledAutoFillSecureTextField, context: Context) {
        context.coordinator.onSubmit = onSubmit
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        applyAppearance(to: nsView)

        if autoFocus && !context.coordinator.hasAppliedAutoFocus {
            context.coordinator.hasAppliedAutoFocus = true
            DispatchQueue.main.async { [weak nsView] in
                guard let nsView, let window = nsView.window else { return }
                if window.firstResponder !== nsView && window.firstResponder !== nsView.currentEditor() {
                    window.makeFirstResponder(nsView)
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DisabledAutoFillSecureTextField, context: Context) -> CGSize? {
        let fitting = nsView.fittingSize
        let height = style == .roundedBorder ? max(24, fitting.height) : max(18, fitting.height)
        return CGSize(width: proposal.width ?? max(180, fitting.width), height: height)
    }

    private func applyAppearance(to field: DisabledAutoFillSecureTextField) {
        switch style {
        case .roundedBorder:
            field.isBezeled = true
            field.isBordered = true
            field.bezelStyle = .roundedBezel
            field.drawsBackground = true
            field.focusRingType = .default
            field.alignment = .natural
        case .plain:
            field.isBezeled = false
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.alignment = .natural
        case .groupedForm:
            field.isBezeled = false
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.alignment = .right
        }

        field.font = font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        field.textColor = textColor ?? .labelColor
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        @Binding var text: String
        var onSubmit: (() -> Void)?
        var hasAppliedAutoFocus = false

        init(text: Binding<String>, onSubmit: (() -> Void)?) {
            self._text = text
            self.onSubmit = onSubmit
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            (obj.object as? DisabledAutoFillSecureTextField)?.disableFieldEditorAssistants()
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSecureTextField else { return }
            if text != field.stringValue {
                text = field.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)), let onSubmit {
                onSubmit()
                return true
            }
            return false
        }
    }
}
