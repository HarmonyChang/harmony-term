import AppKit
import HarmonyTermCore
import SwiftUI

/// 支持按语法语言定制缩进行为（YAML 中按 Tab 插入 2 个空格而非 `\t`）的代码文本视图（D26）。
final class HarmonyCodeTextView: NSTextView {
    var currentLanguage: SyntaxLanguage = .plainText

    override func insertTab(_ sender: Any?) {
        if currentLanguage == .yaml {
            insertText("  ", replacementRange: selectedRange())
            return
        }
        super.insertTab(sender)
    }
}

/// 原生 AppKit 代码编辑器容器：TextKit 1 NSTextView + 左侧行号标尺 + NSTextFinder + 主题感知高亮。
struct CodeEditorNSView: NSViewRepresentable {
    @Bindable var tab: EditorTabModel
    let text: String
    let language: SyntaxLanguage
    let loadGeneration: Int
    let themeSignature: String
    let themeManager: ThemeManager

    func makeCoordinator() -> Coordinator {
        Coordinator(tab: tab)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.borderType = .noBorder

        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let textContainer = NSTextContainer(size: NSSize(width: 784, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)

        let textView = HarmonyCodeTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 500), textContainer: textContainer)
        scrollView.documentView = textView

        textView.delegate = context.coordinator
        textView.currentLanguage = language
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true

        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false

        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 784, height: CGFloat.greatestFiniteMagnitude)

        let rulerView = LineNumberRulerView(textView: textView)
        scrollView.verticalRulerView = rulerView
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        context.coordinator.scrollView = scrollView
        context.coordinator.textView = textView
        context.coordinator.rulerView = rulerView
        context.coordinator.observeBoundsAndText(scrollView: scrollView)

        tab.attachedTextView = textView
        context.coordinator.syncFromModel(
            tab: tab,
            text: text,
            language: language,
            loadGeneration: loadGeneration,
            themeSignature: themeSignature,
            themeManager: themeManager,
            forceTextSync: true
        )

        DispatchQueue.main.async { [weak coordinator = context.coordinator] in
            coordinator?.syncLayoutWidthIfNeeded()
        }

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.tab = tab
        context.coordinator.scrollView = nsView
        tab.attachedTextView = context.coordinator.textView
        context.coordinator.syncLayoutWidthIfNeeded()
        context.coordinator.syncFromModel(
            tab: tab,
            text: text,
            language: language,
            loadGeneration: loadGeneration,
            themeSignature: themeSignature,
            themeManager: themeManager,
            forceTextSync: false
        )
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var tab: EditorTabModel
        weak var scrollView: NSScrollView?
        weak var textView: NSTextView?
        weak var rulerView: LineNumberRulerView?

        private var isProgrammaticUpdate = false
        private var highlightTask: Task<Void, Never>?
        private var lastAppearanceSignature: String = ""
        private var lastLanguage: SyntaxLanguage?
        private var lastLoadGeneration: Int = -1
        private var storedPalette: ThemePalette?
        private var lineStartOffsets: [Int] = [0]
        nonisolated(unsafe) private var boundsObserver: NSObjectProtocol?
        nonisolated(unsafe) private var frameObserver: NSObjectProtocol?

        init(tab: EditorTabModel) {
            self.tab = tab
        }

        func tearDown() {
            highlightTask?.cancel()
            highlightTask = nil
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
                self.boundsObserver = nil
            }
            if let frameObserver {
                NotificationCenter.default.removeObserver(frameObserver)
                self.frameObserver = nil
            }
        }

        deinit {
            highlightTask?.cancel()
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            if let frameObserver {
                NotificationCenter.default.removeObserver(frameObserver)
            }
        }

        func observeBoundsAndText(scrollView: NSScrollView) {
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.contentView.postsFrameChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.rulerView?.needsDisplay = true
                }
            }
            frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncLayoutWidthIfNeeded()
                }
            }
        }

        func syncLayoutWidthIfNeeded() {
            guard let scrollView, let textView else { return }
            let targetWidth = max(scrollView.contentSize.width, 240)
            if abs(textView.frame.width - targetWidth) > 0.5 {
                var frame = textView.frame
                frame.size.width = targetWidth
                frame.size.height = max(frame.height, scrollView.contentSize.height)
                textView.frame = frame
            }
            if let container = textView.textContainer {
                let insetWidth = textView.textContainerInset.width * 2
                let containerWidth = max(120, targetWidth - insetWidth)
                if abs(container.containerSize.width - containerWidth) > 0.5 {
                    container.containerSize = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
                    textView.layoutManager?.ensureLayout(for: container)
                }
            }
            rulerView?.needsDisplay = true
        }

        func syncFromModel(
            tab: EditorTabModel,
            text: String,
            language: SyntaxLanguage,
            loadGeneration: Int,
            themeSignature: String,
            themeManager: ThemeManager,
            forceTextSync: Bool
        ) {
            guard let textView else { return }
            (textView as? HarmonyCodeTextView)?.currentLanguage = language

            // D25: 中文/日文等 IME 组合态输入期间严禁覆盖文本或重写 textStorage 属性，避免破坏候选拼音。
            if textView.hasMarkedText() {
                return
            }

            let palette = themeManager.palette
            let font = themeManager.terminalNSFont()
            let lineHeight = themeManager.settings.fonts.terminalLineHeight
            let signature = "\(themeSignature)|\(font.fontName)|\(font.pointSize)|\(lineHeight)"

            let styleChanged = signature != lastAppearanceSignature
            let languageChanged = language != lastLanguage
            let didReloadFromRemote = loadGeneration != lastLoadGeneration
            let textChangedExternally = forceTextSync || didReloadFromRemote || (!isProgrammaticUpdate && textView.string != text)

            if textChangedExternally {
                isProgrammaticUpdate = true
                let previousSelection = textView.selectedRange()
                textView.string = text
                if forceTextSync || didReloadFromRemote {
                    lastLoadGeneration = loadGeneration
                    textView.undoManager?.removeAllActions()
                }
                let nsText = textView.string as NSString
                lineStartOffsets = LineNumberRulerView.computeLineStartOffsets(in: nsText)
                rulerView?.updateLineOffsets(lineStartOffsets)
                let maxLoc = nsText.length
                let safeLocation = min(previousSelection.location, maxLoc)
                textView.setSelectedRange(NSRange(location: safeLocation, length: 0))
                updateCursorPosition()
                isProgrammaticUpdate = false
            }

            if styleChanged {
                lastAppearanceSignature = signature
                applyThemeColors(palette: palette, font: font, lineHeight: lineHeight)
                rulerView?.applyTheme(palette: palette, font: font)
            }

            if languageChanged || styleChanged || textChangedExternally {
                lastLanguage = language
                applySyntaxHighlightingNow(palette: palette, font: font, lineHeight: lineHeight, language: language)
                if let container = textView.textContainer {
                    textView.layoutManager?.ensureLayout(for: container)
                }
                rulerView?.refreshThicknessIfNeeded()
                syncLayoutWidthIfNeeded()
                rulerView?.needsDisplay = true
                textView.needsDisplay = true
            }
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate, let textView else { return }
            if textView.hasMarkedText() {
                return
            }
            tab.text = textView.string
            lineStartOffsets = LineNumberRulerView.computeLineStartOffsets(in: textView.string as NSString)
            rulerView?.updateLineOffsets(lineStartOffsets)
            updateCursorPosition()
            rulerView?.refreshThicknessIfNeeded()
            rulerView?.needsDisplay = true
            scheduleDebouncedHighlight()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            updateCursorPosition()
            rulerView?.needsDisplay = true
        }

        private func updateCursorPosition() {
            guard let textView else { return }
            let length = (textView.string as NSString).length
            let selectionLoc = min(textView.selectedRange().location, length)
            let lineIdx = LineNumberRulerView.lineIndex(forUTF16Location: selectionLoc, in: lineStartOffsets)
            tab.cursorLine = lineIdx + 1
            tab.cursorColumn = (selectionLoc - lineStartOffsets[lineIdx]) + 1
        }

        private func applyThemeColors(palette p: ThemePalette, font: NSFont, lineHeight: Double) {
            guard let textView else { return }
            textView.backgroundColor = p.termbg.nsColor
            textView.textColor = p.termfg.nsColor
            textView.insertionPointColor = p.accent.nsColor
            textView.selectedTextAttributes = [.backgroundColor: p.sel.nsColor]
            textView.enclosingScrollView?.backgroundColor = p.termbg.nsColor

            let para = makeParagraphStyle(font: font, lineHeightMultiple: lineHeight)
            textView.defaultParagraphStyle = para
            textView.typingAttributes = [
                .font: font,
                .foregroundColor: p.termfg.nsColor,
                .paragraphStyle: para,
            ]
        }

        private func scheduleDebouncedHighlight() {
            highlightTask?.cancel()
            highlightTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(90))
                guard let self, !Task.isCancelled else { return }
                self.rehighlightPreservingStoredTheme()
            }
        }

        private func rehighlightPreservingStoredTheme() {
            guard let textView,
                  let font = textView.typingAttributes[.font] as? NSFont else { return }
            let palette = storedPalette ?? ThemeCatalog.palette(for: .aurora, isDark: true)
            let para = (textView.typingAttributes[.paragraphStyle] as? NSParagraphStyle) ?? NSParagraphStyle.default
            applySyntaxHighlightingWith(palette: palette, font: font, paragraphStyle: para, language: tab.language)
        }

        private func applySyntaxHighlightingNow(palette p: ThemePalette, font: NSFont, lineHeight: Double, language: SyntaxLanguage) {
            storedPalette = p
            let para = makeParagraphStyle(font: font, lineHeightMultiple: lineHeight)
            applySyntaxHighlightingWith(palette: p, font: font, paragraphStyle: para, language: language)
        }

        private func applySyntaxHighlightingWith(
            palette p: ThemePalette,
            font: NSFont,
            paragraphStyle: NSParagraphStyle,
            language: SyntaxLanguage
        ) {
            guard let textView, !textView.hasMarkedText(), let storage = textView.textStorage else { return }
            let fullLength = storage.length
            let fullRange = NSRange(location: 0, length: fullLength)
            guard fullLength > 0 else { return }

            let spans = SyntaxHighlighter.highlight(text: textView.string, language: language)

            storage.beginEditing()
            storage.addAttributes([
                .font: font,
                .foregroundColor: p.termfg.nsColor,
                .paragraphStyle: paragraphStyle,
            ], range: fullRange)

            for span in spans {
                guard span.range.location >= 0,
                      span.range.location + span.range.length <= fullLength else {
                    continue
                }
                storage.addAttribute(.foregroundColor, value: color(for: span.kind, palette: p), range: span.range)
            }
            storage.endEditing()
        }

        private func color(for kind: SyntaxTokenKind, palette p: ThemePalette) -> NSColor {
            switch kind {
            case .comment: return p.muted.nsColor
            case .keyword: return p.ansi16[5].nsColor
            case .string: return p.ansi16[2].nsColor
            case .number: return p.ansi16[3].nsColor
            case .key: return p.ansi16[6].nsColor
            case .variable: return p.ansi16[4].nsColor
            case .tag: return p.ansi16[1].nsColor
            case .punctuation: return p.text2.nsColor
            }
        }

        private func makeParagraphStyle(font: NSFont, lineHeightMultiple: Double) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.lineHeightMultiple = max(1.0, CGFloat(lineHeightMultiple))
            return style
        }
    }
}

/// 左侧行号标尺视图，仅使用主题色标配色，支持大文件动态位数扩展。
@MainActor
final class LineNumberRulerView: NSRulerView {
    private weak var textView: NSTextView?
    private var gutterBackground: NSColor = .clear
    private var gutterBorderColor: NSColor = .clear
    private var numberColor: NSColor = .secondaryLabelColor
    private var activeNumberColor: NSColor = .labelColor
    private var numberFont: NSFont = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private var lineStartOffsets: [Int] = [0]

    static func computeLineStartOffsets(in nsString: NSString) -> [Int] {
        var offsets: [Int] = [0]
        let length = nsString.length
        var idx = 0
        while idx < length {
            let range = nsString.lineRange(for: NSRange(location: idx, length: 0))
            let nextStart = NSMaxRange(range)
            guard nextStart > idx else { break }
            if nextStart < length {
                offsets.append(nextStart)
            }
            idx = nextStart
        }
        if length > 0 {
            let lastUnit = nsString.character(at: length - 1)
            if lastUnit == 0x0A || lastUnit == 0x0D || lastUnit == 0x2028 || lastUnit == 0x2029 {
                offsets.append(length)
            }
        }
        return offsets
    }

    static func lineIndex(forUTF16Location location: Int, in offsets: [Int]) -> Int {
        guard !offsets.isEmpty else { return 0 }
        var low = 0
        var high = offsets.count - 1
        while low <= high {
            let mid = (low + high) >> 1
            if offsets[mid] <= location {
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return max(0, high)
    }

    func updateLineOffsets(_ offsets: [Int]) {
        lineStartOffsets = offsets.isEmpty ? [0] : offsets
    }

    init(textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        self.clientView = textView
        self.ruleThickness = 44
        self.clipsToBounds = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(palette p: ThemePalette, font: NSFont) {
        gutterBackground = p.surface.nsColor
        gutterBorderColor = p.border.nsColor
        numberColor = p.muted.nsColor
        activeNumberColor = p.accent.nsColor
        numberFont = NSFont.monospacedDigitSystemFont(ofSize: max(10, font.pointSize - 1.5), weight: .regular)
        refreshThicknessIfNeeded()
        needsDisplay = true
    }

    func refreshThicknessIfNeeded() {
        let lineCount = max(1, lineStartOffsets.count)
        let digits = max(3, String(lineCount).count)
        let newThickness = max(40, CGFloat(digits) * 8.5 + 18)
        if abs(ruleThickness - newThickness) > 1 {
            ruleThickness = newThickness
            scrollView?.tile()
        }
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        // macOS 14+ NSView 默认 clipsToBounds = false 且 scrollView 可能传入整屏脏区域，必须裁剪到标尺 bounds
        let drawRect = bounds.intersection(rect)
        guard !drawRect.isEmpty else { return }

        gutterBackground.setFill()
        drawRect.fill()

        gutterBorderColor.setStroke()
        let borderPath = NSBezierPath()
        borderPath.move(to: NSPoint(x: bounds.maxX - 0.5, y: drawRect.minY))
        borderPath.line(to: NSPoint(x: bounds.maxX - 0.5, y: drawRect.maxY))
        borderPath.lineWidth = 1
        borderPath.stroke()

        guard let textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return
        }

        let visibleRect = scrollView?.contentView.bounds ?? textView.visibleRect
        let relativeOrigin = convert(NSPoint.zero, from: textView)
        let nsString = textView.string as NSString
        let totalLength = nsString.length

        let glyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: textContainer)
        let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)

        let firstChar = min(charRange.location, totalLength)
        var lineNumber = Self.lineIndex(forUTF16Location: firstChar, in: lineStartOffsets) + 1

        let selectedLocation = textView.selectedRange().location
        let normalAttrs: [NSAttributedString.Key: Any] = [
            .font: numberFont,
            .foregroundColor: numberColor,
        ]
        let activeAttrs: [NSAttributedString.Key: Any] = [
            .font: numberFont,
            .foregroundColor: activeNumberColor,
        ]

        var index = firstChar
        if totalLength == 0 {
            let label = "1" as NSString
            let size = label.size(withAttributes: activeAttrs)
            let yPos = relativeOrigin.y + textView.textContainerInset.height
            label.draw(at: NSPoint(x: bounds.width - size.width - 8, y: yPos), withAttributes: activeAttrs)
            return
        }

        while index < NSMaxRange(charRange) {
            let lineRange = nsString.lineRange(for: NSRange(location: index, length: 0))
            let glyphForLine = layoutManager.glyphIndexForCharacter(at: lineRange.location)
            var effectiveRange = NSRange(location: 0, length: 0)
            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphForLine, effectiveRange: &effectiveRange, withoutAdditionalLayout: true)

            let isLastLineWithoutTrailingNewline = NSMaxRange(lineRange) == totalLength && layoutManager.extraLineFragmentRect.height == 0
            let isActiveLine = (selectedLocation >= lineRange.location && selectedLocation < NSMaxRange(lineRange))
                || (isLastLineWithoutTrailingNewline && selectedLocation == totalLength)
            let attrs = isActiveLine ? activeAttrs : normalAttrs
            let label = "\(lineNumber)" as NSString
            let labelSize = label.size(withAttributes: attrs)
            let yPos = relativeOrigin.y + lineRect.minY + textView.textContainerInset.height + (lineRect.height - labelSize.height) / 2.0

            label.draw(at: NSPoint(x: bounds.width - labelSize.width - 8, y: yPos), withAttributes: attrs)

            lineNumber += 1
            index = max(NSMaxRange(lineRange), index + 1)
        }

        let extraRect = layoutManager.extraLineFragmentRect
        if extraRect.height > 0, NSMaxRange(charRange) >= totalLength {
            let isActiveExtra = selectedLocation >= totalLength
            let attrs = isActiveExtra ? activeAttrs : normalAttrs
            let label = "\(lineNumber)" as NSString
            let labelSize = label.size(withAttributes: attrs)
            let yPos = relativeOrigin.y + extraRect.minY + textView.textContainerInset.height + (extraRect.height - labelSize.height) / 2.0
            label.draw(at: NSPoint(x: bounds.width - labelSize.width - 8, y: yPos), withAttributes: attrs)
        }
    }
}
