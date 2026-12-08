import AppKit
import CoreGraphics
import Foundation
import ImageIO

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift generate_icon.swift <output_icns_path> [--png <output_png_path>]\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
var pngOutputURL: URL? = nil
if CommandLine.arguments.count >= 4, CommandLine.arguments[2] == "--png" {
    pngOutputURL = URL(fileURLWithPath: CommandLine.arguments[3])
}

let parentDir = outputURL.deletingLastPathComponent()
try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

let sizes = [16, 32, 128, 256, 512, 1024]

/// 构造接近 Apple macOS 标准连续曲率（Squircle）的圆角矩形路径
func makeContinuousSquirclePath(in rect: CGRect, cornerRadius r: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
}

/// 仅顶角圆润的窗口标题栏路径（CoreGraphics 坐标系 Y 向上）
func makeTopRoundedRectPath(in rect: CGRect, topRadius r: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let clampedR = min(r, min(rect.width / 2.0, rect.height))
    path.move(to: CGPoint(x: rect.minX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - clampedR))
    path.addArc(
        tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
        tangent2End: CGPoint(x: rect.maxX - clampedR, y: rect.maxY),
        radius: clampedR
    )
    path.addLine(to: CGPoint(x: rect.minX + clampedR, y: rect.maxY))
    path.addArc(
        tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
        tangent2End: CGPoint(x: rect.minX, y: rect.maxY - clampedR),
        radius: clampedR
    )
    path.closeSubpath()
    return path
}

/// 将相对 cardRect 的归一化坐标 (nx, ny) 转换为像素坐标（nx: 0 左 -> 1 右，ny: 0 下 -> 1 上）
func pt(_ cardRect: CGRect, _ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
    CGPoint(x: cardRect.minX + nx * cardRect.width, y: cardRect.minY + ny * cardRect.height)
}

func renderIconImage(pixels: Int) -> CGImage? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        return nil
    }

    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        return nil
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    let canvas = CGFloat(pixels)

    // 遵循 Apple macOS HIG 应用图标网格规范：1024 画布内主体占 824×824
    let margin = canvas * (100.0 / 1024.0)
    let cardSize = canvas - margin * 2.0
    let cardRect = CGRect(x: margin, y: margin, width: cardSize, height: cardSize)
    let cornerRadius = cardSize * 0.225
    let squirclePath = makeContinuousSquirclePath(in: cardRect, cornerRadius: cornerRadius)
    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // 1. 图标主体底部柔和标准 macOS 投影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -canvas * 0.012),
        blur: canvas * 0.028,
        color: CGColor(red: 0.0, green: 0.08, blue: 0.24, alpha: 0.24)
    )
    ctx.setFillColor(CGColor(red: 0.14, green: 0.45, blue: 1.0, alpha: 1.0))
    ctx.addPath(squirclePath)
    ctx.fillPath()
    ctx.restoreGState()

    // 2. 裁切至 Squircle 内部并绘制天蓝 -> 蔚蓝 -> 钴蓝三段垂直渐变（与 TopSwitch 同系列配色）
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.35, green: 0.82, blue: 1.00, alpha: 1.0), // 顶部通透天蓝 #59D1FF
        CGColor(red: 0.16, green: 0.58, blue: 1.00, alpha: 1.0), // 中段蔚蓝 #2994FF
        CGColor(red: 0.09, green: 0.35, blue: 1.00, alpha: 1.0)  // 底部钴蓝 #1759FF
    ] as CFArray
    if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.50, 1.0]) {
        ctx.drawLinearGradient(
            bgGradient,
            start: CGPoint(x: cardRect.midX, y: cardRect.maxY),
            end: CGPoint(x: cardRect.midX, y: cardRect.minY),
            options: []
        )
    }

    // 3. 后层毛玻璃 macOS 窗口主体（圆角卡片 + 白色标题栏 + 左上三枚圆点）
    let winWidth = cardSize * 0.50
    let winHeight = cardSize * 0.395
    let winRect = CGRect(
        x: cardRect.midX - winWidth / 2.0,
        y: cardRect.minY + cardSize * 0.465,
        width: winWidth,
        height: winHeight
    )
    let winRadius = cardSize * 0.044
    let winPath = CGPath(roundedRect: winRect, cornerWidth: winRadius, cornerHeight: winRadius, transform: nil)

    // 窗口投影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -cardSize * 0.014),
        blur: cardSize * 0.032,
        color: CGColor(red: 0.02, green: 0.14, blue: 0.44, alpha: 0.22)
    )
    ctx.setFillColor(CGColor(red: 0.72, green: 0.88, blue: 1.0, alpha: 0.48))
    ctx.addPath(winPath)
    ctx.fillPath()
    ctx.restoreGState()

    // 窗口磨砂主体渐变
    ctx.saveGState()
    ctx.addPath(winPath)
    ctx.clip()

    let winBodyColors = [
        CGColor(red: 0.87, green: 0.95, blue: 1.00, alpha: 0.72),
        CGColor(red: 0.68, green: 0.86, blue: 1.00, alpha: 0.50),
        CGColor(red: 0.56, green: 0.79, blue: 1.00, alpha: 0.38)
    ] as CFArray
    if let winBodyGrad = CGGradient(colorsSpace: colorSpace, colors: winBodyColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            winBodyGrad,
            start: CGPoint(x: winRect.midX, y: winRect.maxY),
            end: CGPoint(x: winRect.midX, y: winRect.minY),
            options: []
        )
    }

    // 顶部白色标题栏
    let titleBarHeight = winRect.height * 0.21
    let titleBarRect = CGRect(
        x: winRect.minX,
        y: winRect.maxY - titleBarHeight,
        width: winRect.width,
        height: titleBarHeight
    )
    let titleBarPath = makeTopRoundedRectPath(in: titleBarRect, topRadius: winRadius)
    let titleBarColors = [
        CGColor(red: 0.98, green: 0.99, blue: 1.00, alpha: 0.92),
        CGColor(red: 0.91, green: 0.96, blue: 1.00, alpha: 0.84)
    ] as CFArray
    ctx.saveGState()
    ctx.addPath(titleBarPath)
    ctx.clip()
    if let tbGrad = CGGradient(colorsSpace: colorSpace, colors: titleBarColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            tbGrad,
            start: CGPoint(x: titleBarRect.midX, y: titleBarRect.maxY),
            end: CGPoint(x: titleBarRect.midX, y: titleBarRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // 标题栏底部分隔线
    ctx.setStrokeColor(CGColor(red: 0.55, green: 0.74, blue: 0.94, alpha: 0.35))
    ctx.setLineWidth(max(0.5, cardSize * 0.0025))
    ctx.beginPath()
    ctx.move(to: CGPoint(x: titleBarRect.minX, y: titleBarRect.minY))
    ctx.addLine(to: CGPoint(x: titleBarRect.maxX, y: titleBarRect.minY))
    ctx.strokePath()

    // 左上角三枚交通灯圆点（极小尺寸时仍清晰可见）
    if pixels >= 32 {
        let dotR = max(0.8, cardSize * 0.0135)
        let dotY = titleBarRect.midY
        let dotStartX = winRect.minX + cardSize * 0.044
        let dotStep = cardSize * 0.038
        ctx.setFillColor(CGColor(red: 0.53, green: 0.67, blue: 0.83, alpha: 0.90))
        for i in 0..<3 {
            let cx = dotStartX + CGFloat(i) * dotStep
            ctx.fillEllipse(in: CGRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
        }
    }
    ctx.restoreGState()

    // 窗口高光描边
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.60))
    ctx.setLineWidth(max(0.6, cardSize * 0.004))
    ctx.addPath(winPath)
    ctx.strokePath()

    // 4. 前层向下翻折的立体透视毛玻璃折页（象征窗口向 Dock 折叠/收起）
    let flapPath = CGMutablePath()
    flapPath.move(to: pt(cardRect, 0.212, 0.628))
    flapPath.addCurve(
        to: pt(cardRect, 0.242, 0.492),
        control1: pt(cardRect, 0.192, 0.616),
        control2: pt(cardRect, 0.214, 0.526)
    )
    flapPath.addCurve(
        to: pt(cardRect, 0.305, 0.458),
        control1: pt(cardRect, 0.256, 0.468),
        control2: pt(cardRect, 0.278, 0.458)
    )
    flapPath.addLine(to: pt(cardRect, 0.706, 0.458))
    flapPath.addCurve(
        to: pt(cardRect, 0.774, 0.524),
        control1: pt(cardRect, 0.748, 0.458),
        control2: pt(cardRect, 0.768, 0.484)
    )
    flapPath.addCurve(
        to: pt(cardRect, 0.816, 0.680),
        control1: pt(cardRect, 0.790, 0.584),
        control2: pt(cardRect, 0.808, 0.648)
    )
    flapPath.addCurve(
        to: pt(cardRect, 0.752, 0.688),
        control1: pt(cardRect, 0.818, 0.696),
        control2: pt(cardRect, 0.782, 0.696)
    )
    // 折页内部右侧流畅凹入，平滑衔接至前沿
    flapPath.addCurve(
        to: pt(cardRect, 0.706, 0.500),
        control1: pt(cardRect, 0.742, 0.606),
        control2: pt(cardRect, 0.736, 0.506)
    )
    flapPath.addCurve(
        to: pt(cardRect, 0.636, 0.618),
        control1: pt(cardRect, 0.680, 0.500),
        control2: pt(cardRect, 0.666, 0.602)
    )
    flapPath.addCurve(
        to: pt(cardRect, 0.558, 0.638),
        control1: pt(cardRect, 0.616, 0.634),
        control2: pt(cardRect, 0.588, 0.638)
    )
    flapPath.addLine(to: pt(cardRect, 0.252, 0.638))
    flapPath.addCurve(
        to: pt(cardRect, 0.212, 0.628),
        control1: pt(cardRect, 0.232, 0.638),
        control2: pt(cardRect, 0.220, 0.634)
    )
    flapPath.closeSubpath()

    // 折页下方柔和投影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -cardSize * 0.018),
        blur: cardSize * 0.034,
        color: CGColor(red: 0.02, green: 0.14, blue: 0.45, alpha: 0.28)
    )
    ctx.setFillColor(CGColor(red: 0.74, green: 0.89, blue: 1.00, alpha: 0.45))
    ctx.addPath(flapPath)
    ctx.fillPath()
    ctx.restoreGState()

    // 折页毛玻璃内部高光渐变
    ctx.saveGState()
    ctx.addPath(flapPath)
    ctx.clip()
    let flapColors = [
        CGColor(red: 0.94, green: 0.98, blue: 1.00, alpha: 0.70),
        CGColor(red: 0.76, green: 0.90, blue: 1.00, alpha: 0.42),
        CGColor(red: 0.86, green: 0.95, blue: 1.00, alpha: 0.62)
    ] as CFArray
    if let flapGrad = CGGradient(colorsSpace: colorSpace, colors: flapColors, locations: [0.0, 0.58, 1.0]) {
        ctx.drawLinearGradient(
            flapGrad,
            start: pt(cardRect, 0.5, 0.68),
            end: pt(cardRect, 0.5, 0.45),
            options: []
        )
    }
    ctx.restoreGState()

    // 折页晶莹玻璃边缘高光
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.72))
    ctx.setLineWidth(max(0.7, cardSize * 0.0055))
    ctx.setLineJoin(.round)
    ctx.addPath(flapPath)
    ctx.strokePath()

    // 5. 底部毛玻璃 Dock 栏 + 5 枚圆角应用磁贴 + 左侧活动圆点
    let dockWidth = cardSize * 0.785
    let dockHeight = cardSize * 0.178
    let dockRect = CGRect(
        x: cardRect.midX - dockWidth / 2.0,
        y: cardRect.minY + cardSize * 0.090,
        width: dockWidth,
        height: dockHeight
    )
    let dockCorner = dockHeight * 0.30
    let dockPath = CGPath(roundedRect: dockRect, cornerWidth: dockCorner, cornerHeight: dockCorner, transform: nil)

    // Dock 栏投影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -cardSize * 0.014),
        blur: cardSize * 0.028,
        color: CGColor(red: 0.01, green: 0.10, blue: 0.36, alpha: 0.30)
    )
    ctx.setFillColor(CGColor(red: 0.42, green: 0.67, blue: 1.00, alpha: 0.52))
    ctx.addPath(dockPath)
    ctx.fillPath()
    ctx.restoreGState()

    // Dock 栏渐变玻璃材质
    ctx.saveGState()
    ctx.addPath(dockPath)
    ctx.clip()
    let dockColors = [
        CGColor(red: 0.65, green: 0.83, blue: 1.00, alpha: 0.52),
        CGColor(red: 0.44, green: 0.68, blue: 1.00, alpha: 0.44)
    ] as CFArray
    if let dockGrad = CGGradient(colorsSpace: colorSpace, colors: dockColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            dockGrad,
            start: CGPoint(x: dockRect.midX, y: dockRect.maxY),
            end: CGPoint(x: dockRect.midX, y: dockRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // Dock 栏高光边
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.56))
    ctx.setLineWidth(max(0.6, cardSize * 0.004))
    ctx.addPath(dockPath)
    ctx.strokePath()

    // Dock 内部 5 枚圆角应用图标磁贴
    let tileCount = 5
    let tileSide = dockHeight * 0.66
    let tilePadX = dockWidth * 0.048
    let totalTilesSpan = dockWidth - tilePadX * 2.0
    let tileGap = (totalTilesSpan - tileSide * CGFloat(tileCount)) / CGFloat(tileCount - 1)
    let tileY = dockRect.midY - tileSide / 2.0 + dockHeight * 0.04
    let tileCorner = tileSide * 0.25

    for i in 0..<tileCount {
        let tx = dockRect.minX + tilePadX + CGFloat(i) * (tileSide + tileGap)
        let tileRect = CGRect(x: tx, y: tileY, width: tileSide, height: tileSide)
        let tilePath = CGPath(roundedRect: tileRect, cornerWidth: tileCorner, cornerHeight: tileCorner, transform: nil)

        ctx.saveGState()
        ctx.addPath(tilePath)
        ctx.clip()
        if i == 0 {
            // 第一枚磁贴：高亮激活白瓷质感
            let activeColors = [
                CGColor(red: 0.96, green: 0.98, blue: 1.00, alpha: 0.96),
                CGColor(red: 0.84, green: 0.91, blue: 0.99, alpha: 0.90)
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: activeColors, locations: [0.0, 1.0]) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
                    end: CGPoint(x: tileRect.midX, y: tileRect.minY),
                    options: []
                )
            }
        } else {
            // 其余磁贴：通透柔蓝玻璃质感
            let inactiveColors = [
                CGColor(red: 0.72, green: 0.85, blue: 1.00, alpha: 0.76),
                CGColor(red: 0.58, green: 0.76, blue: 1.00, alpha: 0.62)
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: inactiveColors, locations: [0.0, 1.0]) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
                    end: CGPoint(x: tileRect.midX, y: tileRect.minY),
                    options: []
                )
            }
        }
        ctx.restoreGState()

        ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: i == 0 ? 0.80 : 0.45))
        ctx.setLineWidth(max(0.5, cardSize * 0.003))
        ctx.addPath(tilePath)
        ctx.strokePath()

        // 第一枚磁贴正下方运行指示小圆点
        if i == 0 && pixels >= 32 {
            let dotR = max(0.7, cardSize * 0.009)
            let dotX = tileRect.midX
            let dotY = dockRect.minY + (tileY - dockRect.minY) * 0.48
            ctx.setFillColor(CGColor(red: 0.14, green: 0.36, blue: 0.76, alpha: 0.82))
            ctx.fillEllipse(in: CGRect(x: dotX - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
        }
    }

    // 6. 中央立体弧形白色向下丝带箭头（从窗口优雅翻出指向 Dock 中央）
    let arrowPath = CGMutablePath()
    // 顶部弧形起笔（位于翻折前沿偏右处）
    arrowPath.move(to: pt(cardRect, 0.562, 0.638))
    arrowPath.addCurve(
        to: pt(cardRect, 0.624, 0.630),
        control1: pt(cardRect, 0.588, 0.638),
        control2: pt(cardRect, 0.610, 0.636)
    )
    // 右侧弧形流畅下坠至箭头右肩
    arrowPath.addCurve(
        to: pt(cardRect, 0.538, 0.422),
        control1: pt(cardRect, 0.568, 0.606),
        control2: pt(cardRect, 0.538, 0.520)
    )
    // 箭头右翼
    arrowPath.addLine(to: pt(cardRect, 0.578, 0.422))
    arrowPath.addCurve(
        to: pt(cardRect, 0.585, 0.402),
        control1: pt(cardRect, 0.590, 0.422),
        control2: pt(cardRect, 0.593, 0.411)
    )
    // 箭头底尖
    arrowPath.addLine(to: pt(cardRect, 0.512, 0.324))
    arrowPath.addCurve(
        to: pt(cardRect, 0.488, 0.324),
        control1: pt(cardRect, 0.504, 0.315),
        control2: pt(cardRect, 0.496, 0.315)
    )
    // 箭头左翼
    arrowPath.addLine(to: pt(cardRect, 0.415, 0.402))
    arrowPath.addCurve(
        to: pt(cardRect, 0.422, 0.422),
        control1: pt(cardRect, 0.407, 0.411),
        control2: pt(cardRect, 0.410, 0.422)
    )
    arrowPath.addLine(to: pt(cardRect, 0.462, 0.422))
    // 左侧弧形流畅回到顶部折缘
    arrowPath.addCurve(
        to: pt(cardRect, 0.562, 0.638),
        control1: pt(cardRect, 0.462, 0.545),
        control2: pt(cardRect, 0.498, 0.638)
    )
    arrowPath.closeSubpath()

    // 箭头立体投影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -cardSize * 0.012),
        blur: cardSize * 0.024,
        color: CGColor(red: 0.02, green: 0.14, blue: 0.46, alpha: 0.30)
    )
    ctx.setFillColor(CGColor(red: 0.96, green: 0.99, blue: 1.00, alpha: 1.0))
    ctx.addPath(arrowPath)
    ctx.fillPath()
    ctx.restoreGState()

    // 箭头纯白至淡冰蓝质感渐变
    ctx.saveGState()
    ctx.addPath(arrowPath)
    ctx.clip()
    let arrowColors = [
        CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1.0),
        CGColor(red: 0.93, green: 0.97, blue: 1.00, alpha: 1.0),
        CGColor(red: 0.84, green: 0.93, blue: 1.00, alpha: 1.0)
    ] as CFArray
    if let arrowGrad = CGGradient(colorsSpace: colorSpace, colors: arrowColors, locations: [0.0, 0.62, 1.0]) {
        ctx.drawLinearGradient(
            arrowGrad,
            start: pt(cardRect, 0.5, 0.64),
            end: pt(cardRect, 0.5, 0.32),
            options: []
        )
    }
    ctx.restoreGState()

    // 箭头精致蓝色柔边
    ctx.setStrokeColor(CGColor(red: 0.14, green: 0.44, blue: 0.94, alpha: 0.42))
    ctx.setLineWidth(max(0.6, cardSize * 0.0055))
    ctx.setLineJoin(.round)
    ctx.addPath(arrowPath)
    ctx.strokePath()

    // 7. 箭头正下方双层白色向下引导尖角（v  v），落点直指 Dock 中央磁贴
    let chevronHalfW = cardSize * 0.068
    let chevronDepth = cardSize * 0.060
    let chevronWidth = max(1.1, cardSize * 0.024)
    let chevronTipsY: [CGFloat] = [0.246, 0.172]

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -cardSize * 0.006),
        blur: cardSize * 0.014,
        color: CGColor(red: 0.02, green: 0.14, blue: 0.45, alpha: 0.28)
    )
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    for (idx, tipNormY) in chevronTipsY.enumerated() {
        let tip = pt(cardRect, 0.50, tipNormY)
        let leftEnd = CGPoint(x: tip.x - chevronHalfW, y: tip.y + chevronDepth)
        let rightEnd = CGPoint(x: tip.x + chevronHalfW, y: tip.y + chevronDepth)

        // 先绘制细微深蓝底衬再绘制纯白尖角，在浅色 Dock 磁贴上依然锐利可读
        ctx.setStrokeColor(CGColor(red: 0.10, green: 0.38, blue: 0.88, alpha: idx == 1 ? 0.42 : 0.25))
        ctx.setLineWidth(chevronWidth + max(0.8, cardSize * 0.010))
        ctx.beginPath()
        ctx.move(to: leftEnd)
        ctx.addLine(to: tip)
        ctx.addLine(to: rightEnd)
        ctx.strokePath()

        ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: idx == 0 ? 0.94 : 0.99))
        ctx.setLineWidth(chevronWidth)
        ctx.beginPath()
        ctx.move(to: leftEnd)
        ctx.addLine(to: tip)
        ctx.addLine(to: rightEnd)
        ctx.strokePath()
    }
    ctx.restoreGState()

    ctx.restoreGState() // 结束 Squircle 裁切

    // 8. 图标外缘精致高光描边（Apple 原生应用图标质感）
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.28))
    ctx.setLineWidth(max(0.75, cardSize * 0.003))
    ctx.addPath(squirclePath)
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage
}

guard let dest = CGImageDestinationCreateWithURL(
    outputURL as CFURL,
    "com.apple.icns" as CFString,
    sizes.count,
    nil
) else {
    fputs("Failed to create ICNS destination at \(outputURL.path)\n", stderr)
    exit(1)
}

var largestImage: CGImage?
for px in sizes {
    guard let image = renderIconImage(pixels: px) else {
        fputs("Failed to render \(px)x\(px) icon\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    if px == 512 {
        largestImage = image
    }
}

guard CGImageDestinationFinalize(dest) else {
    fputs("Failed to finalize ICNS file at \(outputURL.path)\n", stderr)
    exit(1)
}

if let pngURL = pngOutputURL, let img = largestImage {
    try FileManager.default.createDirectory(at: pngURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let pngDest = CGImageDestinationCreateWithURL(pngURL as CFURL, "public.png" as CFString, 1, nil) else {
        fputs("Failed to create PNG destination at \(pngURL.path)\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(pngDest, img, nil)
    guard CGImageDestinationFinalize(pngDest) else {
        fputs("Failed to finalize PNG file at \(pngURL.path)\n", stderr)
        exit(1)
    }
}
