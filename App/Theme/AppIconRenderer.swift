import AppKit
import CoreGraphics
import HarmonyTermCore

/// F1 扁平科技风矢量图标渲染器（支持 8 套主题，供运行时切换 Dock 图标及生成静态资源）。
enum AppIconRenderer {
    static func iconImage(for theme: ThemeID, size: CGFloat = 512) -> NSImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size),
            pixelsHigh: Int(size),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = NSSize(width: size, height: size)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        if let ctx = NSGraphicsContext.current?.cgContext {
            draw(in: ctx, size: size, theme: theme)
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: NSSize(width: size, height: size))
        image.addRepresentation(rep)
        return image
    }

    static func draw(in ctx: CGContext, size: CGFloat, theme: ThemeID) {
        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let colors = themeColors(for: theme)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // macOS 标准圆角矩形画布内缩（约 9.5% 留白）
        let inset = size * 0.095
        let box = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
        let radius = box.width * 0.225
        let squirclePath = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // 背景渐变填充
        ctx.saveGState()
        ctx.addPath(squirclePath)
        ctx.clip()
        let bgGradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [colors.bgTop.cgColor, colors.bgBottom.cgColor] as CFArray,
            locations: [0.0, 1.0]
        )!
        ctx.drawLinearGradient(
            bgGradient,
            start: CGPoint(x: box.midX, y: box.maxY),
            end: CGPoint(x: box.midX, y: box.minY),
            options: []
        )
        ctx.restoreGState()

        // 1px 细描边
        ctx.saveGState()
        let borderWidth = max(1.0, size * 0.008)
        ctx.addPath(squirclePath)
        ctx.setStrokeColor(colors.rim.cgColor)
        ctx.setLineWidth(borderWidth)
        ctx.strokePath()
        ctx.restoreGState()

        // 居中图形：占图标主体约 60% 宽度
        let markLeft = box.minX + box.width * 0.19
        let markRight = box.maxX - box.width * 0.19
        let markWidth = markRight - markLeft
        let midY = box.midY
        let strokeWidth = box.width * 0.082

        // 1) ">" 提示符
        let chevronPath = CGMutablePath()
        let chevLeft = markLeft
        let chevTip = markLeft + markWidth * 0.21
        let chevHalfH = box.height * 0.135
        chevronPath.move(to: CGPoint(x: chevLeft, y: midY + chevHalfH))
        chevronPath.addLine(to: CGPoint(x: chevTip, y: midY))
        chevronPath.addLine(to: CGPoint(x: chevLeft, y: midY - chevHalfH))

        let strokedChevron = chevronPath.copy(
            strokingWithWidth: strokeWidth,
            lineCap: .round,
            lineJoin: .round,
            miterLimit: 4
        )

        // 2) "_" 延伸为一个平滑正弦波（C¹ 平滑衔接，波峰 -> 波谷 -> 回升至中线）
        let wavePath = CGMutablePath()
        let underStart = markLeft + markWidth * 0.27
        let waveStart = markLeft + markWidth * 0.36
        let waveEnd = markRight
        let baseY = midY - chevHalfH
        let topY = midY + chevHalfH * 1.15
        let heightSpan = topY - baseY

        wavePath.move(to: CGPoint(x: underStart, y: baseY))
        wavePath.addLine(to: CGPoint(x: waveStart, y: baseY))

        let steps = 96
        let waveSpan = waveEnd - waveStart
        let maxTheta = Double.pi * 2.5
        for i in 1 ... steps {
            let t = Double(i) / Double(steps)
            let theta = t * maxTheta
            let normalized = (1.0 - cos(theta)) * 0.5 // 0 (bottom) -> 1 (top) -> 0 (bottom) -> 0.5 (mid)
            let x = waveStart + waveSpan * CGFloat(t)
            let y = baseY + CGFloat(normalized) * heightSpan
            wavePath.addLine(to: CGPoint(x: x, y: y))
        }

        let strokedWave = wavePath.copy(
            strokingWithWidth: strokeWidth,
            lineCap: .round,
            lineJoin: .round,
            miterLimit: 4
        )

        // 合并轮廓并填充主题双色渐变
        let combined = CGMutablePath()
        combined.addPath(strokedChevron)
        combined.addPath(strokedWave)

        ctx.saveGState()
        ctx.addPath(combined)
        ctx.clip()
        let markGradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [colors.accentStart.cgColor, colors.accentEnd.cgColor] as CFArray,
            locations: [0.0, 1.0]
        )!
        ctx.drawLinearGradient(
            markGradient,
            start: CGPoint(x: markLeft, y: midY),
            end: CGPoint(x: markRight, y: midY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        ctx.restoreGState()

        // 石墨主题终点青柠绿圆点
        if let dotColor = colors.endDot {
            let normalized = (1.0 - cos(maxTheta)) * 0.5
            let endPt = CGPoint(
                x: waveEnd,
                y: baseY + CGFloat(normalized) * heightSpan
            )
            let dotRadius = strokeWidth * 0.72
            let dotRect = CGRect(
                x: endPt.x - dotRadius,
                y: endPt.y - dotRadius,
                width: dotRadius * 2,
                height: dotRadius * 2
            )
            ctx.setFillColor(dotColor.cgColor)
            ctx.fillEllipse(in: dotRect)
        }

        ctx.restoreGState()
    }

    private struct IconColors {
        let bgTop: NSColor
        let bgBottom: NSColor
        let rim: NSColor
        let accentStart: NSColor
        let accentEnd: NSColor
        let endDot: NSColor?
    }

    private static func themeColors(for theme: ThemeID) -> IconColors {
        switch theme {
        case .oneDark:
            return IconColors(
                bgTop: nsColor(hex: 0x282C34),
                bgBottom: nsColor(hex: 0x1D2026),
                rim: nsColor(hex: 0x528BFF, alpha: 0.28),
                accentStart: nsColor(hex: 0x528BFF),
                accentEnd: nsColor(hex: 0x56B6C2),
                endDot: nil
            )
        case .nord:
            return IconColors(
                bgTop: nsColor(hex: 0x2E3440),
                bgBottom: nsColor(hex: 0x242933),
                rim: nsColor(hex: 0x88C0D0, alpha: 0.28),
                accentStart: nsColor(hex: 0x88C0D0),
                accentEnd: nsColor(hex: 0x81A1C1),
                endDot: nil
            )
        case .catppuccin:
            return IconColors(
                bgTop: nsColor(hex: 0x24273A),
                bgBottom: nsColor(hex: 0x181825),
                rim: nsColor(hex: 0x89B4FA, alpha: 0.28),
                accentStart: nsColor(hex: 0x89B4FA),
                accentEnd: nsColor(hex: 0xB4BEFE),
                endDot: nil
            )
        case .warmPaper:
            return IconColors(
                bgTop: nsColor(hex: 0x32302F),
                bgBottom: nsColor(hex: 0x242424),
                rim: nsColor(hex: 0x83A598, alpha: 0.28),
                accentStart: nsColor(hex: 0x83A598),
                accentEnd: nsColor(hex: 0xB8BB26),
                endDot: nil
            )
        case .aurora:
            return IconColors(
                bgTop: nsColor(hex: 0x131B22),
                bgBottom: nsColor(hex: 0x0B1015),
                rim: nsColor(hex: 0x38BDF8, alpha: 0.25),
                accentStart: nsColor(hex: 0x2DD4BF),
                accentEnd: nsColor(hex: 0x38BDF8),
                endDot: nil
            )
        case .nebula:
            return IconColors(
                bgTop: nsColor(hex: 0x1A1826),
                bgBottom: nsColor(hex: 0x0E0D14),
                rim: nsColor(hex: 0xA78BFA, alpha: 0.28),
                accentStart: nsColor(hex: 0xA78BFA),
                accentEnd: nsColor(hex: 0x6366F1),
                endDot: nil
            )
        case .ember:
            return IconColors(
                bgTop: nsColor(hex: 0x1C1A17),
                bgBottom: nsColor(hex: 0x121110),
                rim: nsColor(hex: 0xF59E0B, alpha: 0.25),
                accentStart: nsColor(hex: 0xF59E0B),
                accentEnd: nsColor(hex: 0xF97316),
                endDot: nil
            )
        case .graphite:
            return IconColors(
                bgTop: nsColor(hex: 0x171717),
                bgBottom: nsColor(hex: 0x0A0A0A),
                rim: nsColor(hex: 0xFFFFFF, alpha: 0.18),
                accentStart: nsColor(hex: 0xFAFAFA),
                accentEnd: nsColor(hex: 0xA1A1AA),
                endDot: nsColor(hex: 0xA3E635)
            )
        }
    }

    private static func nsColor(hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}
