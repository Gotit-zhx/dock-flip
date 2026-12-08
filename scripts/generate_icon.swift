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

    // 1. 图标主体底部标准 macOS 投影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -canvas * 0.012),
        blur: canvas * 0.028,
        color: CGColor(red: 0.0, green: 0.08, blue: 0.26, alpha: 0.26)
    )
    ctx.setFillColor(CGColor(red: 0.09, green: 0.39, blue: 1.0, alpha: 1.0))
    ctx.addPath(squirclePath)
    ctx.fillPath()
    ctx.restoreGState()

    // 2. 裁切至 Squircle 内部并绘制高饱和通透天蓝 -> 蔚蓝 -> 钴蓝垂直渐变
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.34, green: 0.84, blue: 1.00, alpha: 1.0), // 顶部通透天蓝 #57D6FF
        CGColor(red: 0.16, green: 0.59, blue: 1.00, alpha: 1.0), // 中段鲜明蔚蓝 #2996FF
        CGColor(red: 0.06, green: 0.34, blue: 1.00, alpha: 1.0)  // 底部深邃钴蓝 #0F57FF
    ] as CFArray
    if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.50, 1.0]) {
        ctx.drawLinearGradient(
            bgGradient,
            start: CGPoint(x: cardRect.midX, y: cardRect.maxY),
            end: CGPoint(x: cardRect.midX, y: cardRect.minY),
            options: []
        )
    }

    // 3. 后层透视托盘背板（透过窗口若隐若现的淡雾背沿，与右侧斜壁自然衔接）
    let backTrayPath = CGMutablePath()
    backTrayPath.move(to: pt(cardRect, 0.260, 0.455))
    backTrayPath.addLine(to: pt(cardRect, 0.360, 0.678))
    backTrayPath.addCurve(
        to: pt(cardRect, 0.405, 0.700),
        control1: pt(cardRect, 0.369, 0.695),
        control2: pt(cardRect, 0.386, 0.700)
    )
    backTrayPath.addLine(to: pt(cardRect, 0.768, 0.700))
    backTrayPath.addCurve(
        to: pt(cardRect, 0.808, 0.668),
        control1: pt(cardRect, 0.796, 0.700),
        control2: pt(cardRect, 0.814, 0.688)
    )
    backTrayPath.addLine(to: pt(cardRect, 0.728, 0.478))
    backTrayPath.addCurve(
        to: pt(cardRect, 0.678, 0.452),
        control1: pt(cardRect, 0.718, 0.458),
        control2: pt(cardRect, 0.700, 0.452)
    )
    backTrayPath.closeSubpath()

    ctx.saveGState()
    ctx.addPath(backTrayPath)
    ctx.clip()
    let backTrayColors = [
        CGColor(red: 0.76, green: 0.91, blue: 1.00, alpha: 0.34),
        CGColor(red: 0.54, green: 0.79, blue: 1.00, alpha: 0.16),
        CGColor(red: 0.36, green: 0.66, blue: 1.00, alpha: 0.28)
    ] as CFArray
    if let backTrayGrad = CGGradient(colorsSpace: colorSpace, colors: backTrayColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            backTrayGrad,
            start: pt(cardRect, 0.55, 0.70),
            end: pt(cardRect, 0.55, 0.45),
            options: []
        )
    }
    ctx.restoreGState()

    // 4. 后层竖直毛玻璃 macOS 窗口（居中偏上，白色标题栏 + 三枚圆点 + 柔透雾面主体）
    let winWidth = cardSize * 0.492
    let winHeight = cardSize * 0.370
    let winRect = CGRect(
        x: cardRect.minX + cardSize * 0.244,
        y: cardRect.minY + cardSize * 0.486,
        width: winWidth,
        height: winHeight
    )
    let winRadius = cardSize * 0.042
    let winPath = CGPath(roundedRect: winRect, cornerWidth: winRadius, cornerHeight: winRadius, transform: nil)

    // 窗口柔和底层阴影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -cardSize * 0.012),
        blur: cardSize * 0.028,
        color: CGColor(red: 0.02, green: 0.18, blue: 0.56, alpha: 0.20)
    )
    ctx.setFillColor(CGColor(red: 0.74, green: 0.90, blue: 1.00, alpha: 0.42))
    ctx.addPath(winPath)
    ctx.fillPath()
    ctx.restoreGState()

    // 窗口内部磨砂渐变与标题栏
    ctx.saveGState()
    ctx.addPath(winPath)
    ctx.clip()

    let winBodyColors = [
        CGColor(red: 0.89, green: 0.96, blue: 1.00, alpha: 0.72),
        CGColor(red: 0.75, green: 0.90, blue: 1.00, alpha: 0.58),
        CGColor(red: 0.65, green: 0.85, blue: 1.00, alpha: 0.50)
    ] as CFArray
    if let winBodyGrad = CGGradient(colorsSpace: colorSpace, colors: winBodyColors, locations: [0.0, 0.52, 1.0]) {
        ctx.drawLinearGradient(
            winBodyGrad,
            start: CGPoint(x: winRect.midX, y: winRect.maxY),
            end: CGPoint(x: winRect.midX, y: winRect.minY),
            options: []
        )
    }

    // 顶部白色标题栏
    let titleBarHeight = winRect.height * 0.205
    let titleBarRect = CGRect(
        x: winRect.minX,
        y: winRect.maxY - titleBarHeight,
        width: winRect.width,
        height: titleBarHeight
    )
    let titleBarPath = makeTopRoundedRectPath(in: titleBarRect, topRadius: winRadius)
    let titleBarColors = [
        CGColor(red: 0.98, green: 0.99, blue: 1.00, alpha: 0.94),
        CGColor(red: 0.92, green: 0.97, blue: 1.00, alpha: 0.88)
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
    ctx.setStrokeColor(CGColor(red: 0.52, green: 0.74, blue: 0.95, alpha: 0.34))
    ctx.setLineWidth(max(0.5, cardSize * 0.0025))
    ctx.beginPath()
    ctx.move(to: CGPoint(x: titleBarRect.minX, y: titleBarRect.minY))
    ctx.addLine(to: CGPoint(x: titleBarRect.maxX, y: titleBarRect.minY))
    ctx.strokePath()

    // 标题栏左上三枚灰蓝圆点
    if pixels >= 32 {
        let dotR = max(0.8, cardSize * 0.013)
        let dotY = titleBarRect.midY
        let dotStartX = winRect.minX + cardSize * 0.044
        let dotStep = cardSize * 0.039
        ctx.setFillColor(CGColor(red: 0.56, green: 0.70, blue: 0.85, alpha: 0.92))
        for i in 0..<3 {
            let cx = dotStartX + CGFloat(i) * dotStep
            ctx.fillEllipse(in: CGRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
        }
    }
    ctx.restoreGState()

    // 窗口极细柔白描边
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.45))
    ctx.setLineWidth(max(0.5, cardSize * 0.0028))
    ctx.addPath(winPath)
    ctx.strokePath()

    // 5. 前层 3D 透视毛玻璃折页（左斜直线收窄 + 平直底边 + 右侧优雅 S 形折谷 + 向右上斜展的玻璃侧壁）
    let frontFlapFillPath = CGMutablePath()
    // 从左上角平直前沿开始
    frontFlapFillPath.move(to: pt(cardRect, 0.214, 0.620))
    frontFlapFillPath.addLine(to: pt(cardRect, 0.578, 0.620))
    // 顶部向右圆滑折下形成前侧斜折面
    frontFlapFillPath.addCurve(
        to: pt(cardRect, 0.628, 0.594),
        control1: pt(cardRect, 0.602, 0.620),
        control2: pt(cardRect, 0.618, 0.612)
    )
    // 右前斜坡直下至底谷
    frontFlapFillPath.addLine(to: pt(cardRect, 0.684, 0.474))
    // 底部圆滑 U 形拐角衔接右侧斜升玻璃墙
    frontFlapFillPath.addCurve(
        to: pt(cardRect, 0.716, 0.474),
        control1: pt(cardRect, 0.692, 0.456),
        control2: pt(cardRect, 0.708, 0.456)
    )
    // 右侧外斜壁向右上倾斜延伸（与左侧斜角对称呼应的透视感）
    frontFlapFillPath.addLine(to: pt(cardRect, 0.806, 0.666))
    frontFlapFillPath.addCurve(
        to: pt(cardRect, 0.766, 0.700),
        control1: pt(cardRect, 0.814, 0.684),
        control2: pt(cardRect, 0.794, 0.700)
    )
    // 背缘收回窗口右侧内部后沿底边闭合
    frontFlapFillPath.addLine(to: pt(cardRect, 0.736, 0.700))
    frontFlapFillPath.addLine(to: pt(cardRect, 0.736, 0.510))
    frontFlapFillPath.addCurve(
        to: pt(cardRect, 0.698, 0.452),
        control1: pt(cardRect, 0.736, 0.468),
        control2: pt(cardRect, 0.722, 0.452)
    )
    // 平直底边向左延伸
    frontFlapFillPath.addLine(to: pt(cardRect, 0.278, 0.452))
    frontFlapFillPath.addCurve(
        to: pt(cardRect, 0.236, 0.478),
        control1: pt(cardRect, 0.256, 0.452),
        control2: pt(cardRect, 0.244, 0.462)
    )
    // 左侧斜直线向左上展开至前沿左角
    frontFlapFillPath.addLine(to: pt(cardRect, 0.186, 0.588))
    frontFlapFillPath.addCurve(
        to: pt(cardRect, 0.214, 0.620),
        control1: pt(cardRect, 0.178, 0.606),
        control2: pt(cardRect, 0.192, 0.620)
    )
    frontFlapFillPath.closeSubpath()

    // 折页下方弥散深蓝投影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -cardSize * 0.022),
        blur: cardSize * 0.042,
        color: CGColor(red: 0.02, green: 0.15, blue: 0.50, alpha: 0.34)
    )
    ctx.setFillColor(CGColor(red: 0.68, green: 0.86, blue: 1.00, alpha: 0.30))
    ctx.addPath(frontFlapFillPath)
    ctx.fillPath()
    ctx.restoreGState()

    // 前折页主体半透明玻璃渐变（顶沿通透亮白，中部轻透出窗口，底部微凝冰蓝）
    let frontPanelOnly = CGMutablePath()
    frontPanelOnly.move(to: pt(cardRect, 0.214, 0.620))
    frontPanelOnly.addLine(to: pt(cardRect, 0.578, 0.620))
    frontPanelOnly.addCurve(
        to: pt(cardRect, 0.628, 0.594),
        control1: pt(cardRect, 0.602, 0.620),
        control2: pt(cardRect, 0.618, 0.612)
    )
    frontPanelOnly.addLine(to: pt(cardRect, 0.684, 0.474))
    frontPanelOnly.addCurve(
        to: pt(cardRect, 0.658, 0.452),
        control1: pt(cardRect, 0.692, 0.458),
        control2: pt(cardRect, 0.678, 0.452)
    )
    frontPanelOnly.addLine(to: pt(cardRect, 0.278, 0.452))
    frontPanelOnly.addCurve(
        to: pt(cardRect, 0.236, 0.478),
        control1: pt(cardRect, 0.256, 0.452),
        control2: pt(cardRect, 0.244, 0.462)
    )
    frontPanelOnly.addLine(to: pt(cardRect, 0.186, 0.588))
    frontPanelOnly.addCurve(
        to: pt(cardRect, 0.214, 0.620),
        control1: pt(cardRect, 0.178, 0.606),
        control2: pt(cardRect, 0.192, 0.620)
    )
    frontPanelOnly.closeSubpath()

    ctx.saveGState()
    ctx.addPath(frontPanelOnly)
    ctx.clip()
    let frontGlassColors = [
        CGColor(red: 0.96, green: 0.99, blue: 1.00, alpha: 0.62),
        CGColor(red: 0.78, green: 0.91, blue: 1.00, alpha: 0.36),
        CGColor(red: 0.88, green: 0.96, blue: 1.00, alpha: 0.56)
    ] as CFArray
    if let frontGrad = CGGradient(colorsSpace: colorSpace, colors: frontGlassColors, locations: [0.0, 0.56, 1.0]) {
        ctx.drawLinearGradient(
            frontGrad,
            start: pt(cardRect, 0.45, 0.62),
            end: pt(cardRect, 0.45, 0.45),
            options: []
        )
    }
    // 顶部玻璃折边内高光柔带
    let topRimGlowColors = [
        CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 0.75),
        CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 0.00)
    ] as CFArray
    if let rimGrad = CGGradient(colorsSpace: colorSpace, colors: topRimGlowColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            rimGrad,
            start: pt(cardRect, 0.45, 0.622),
            end: pt(cardRect, 0.45, 0.582),
            options: []
        )
    }
    ctx.restoreGState()

    // 折页四周细腻玻璃外框（左下底边）
    ctx.setStrokeColor(CGColor(red: 0.88, green: 0.96, blue: 1.00, alpha: 0.58))
    ctx.setLineWidth(max(0.6, cardSize * 0.0045))
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.addPath(frontPanelOnly)
    ctx.strokePath()

    // 标志性的发光白玻璃连续 S 形折边高光丝带（前沿亮白 -> 右下折谷晶透 -> 右上斜壁平滑渐隐融入背板，绝无生硬线头）
    let sRibbonPath = CGMutablePath()
    sRibbonPath.move(to: pt(cardRect, 0.194, 0.606))
    sRibbonPath.addCurve(
        to: pt(cardRect, 0.218, 0.619),
        control1: pt(cardRect, 0.198, 0.615),
        control2: pt(cardRect, 0.207, 0.619)
    )
    sRibbonPath.addLine(to: pt(cardRect, 0.578, 0.619))
    sRibbonPath.addCurve(
        to: pt(cardRect, 0.627, 0.594),
        control1: pt(cardRect, 0.602, 0.619),
        control2: pt(cardRect, 0.618, 0.611)
    )
    sRibbonPath.addLine(to: pt(cardRect, 0.684, 0.474))
    sRibbonPath.addCurve(
        to: pt(cardRect, 0.720, 0.474),
        control1: pt(cardRect, 0.692, 0.454),
        control2: pt(cardRect, 0.712, 0.454)
    )
    sRibbonPath.addLine(to: pt(cardRect, 0.805, 0.665))
    sRibbonPath.addCurve(
        to: pt(cardRect, 0.766, 0.699),
        control1: pt(cardRect, 0.813, 0.684),
        control2: pt(cardRect, 0.793, 0.699)
    )
    sRibbonPath.addLine(to: pt(cardRect, 0.718, 0.699))

    // 将路径转换为描边实体区域后填充对角渐隐渐变，还原参考图中右上斜边自然隐入玻璃的质感
    let outerRibbonStroke = sRibbonPath.copy(
        strokingWithWidth: max(1.0, cardSize * 0.0155),
        lineCap: .round,
        lineJoin: .round,
        miterLimit: 4.0
    )
    let innerRibbonStroke = sRibbonPath.copy(
        strokingWithWidth: max(0.7, cardSize * 0.0082),
        lineCap: .round,
        lineJoin: .round,
        miterLimit: 4.0
    )

    // 外层柔光玻璃厚边（带柔和空间投影）
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -cardSize * 0.005),
        blur: cardSize * 0.014,
        color: CGColor(red: 0.04, green: 0.24, blue: 0.72, alpha: 0.24)
    )
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.saveGState()
    ctx.addPath(outerRibbonStroke)
    ctx.clip()
    let outerRibbonColors = [
        CGColor(red: 0.90, green: 0.97, blue: 1.00, alpha: 0.80), // 左侧与前沿明亮
        CGColor(red: 0.88, green: 0.96, blue: 1.00, alpha: 0.76), // 底部 U 谷清晰
        CGColor(red: 0.82, green: 0.94, blue: 1.00, alpha: 0.42), // 右上斜壁轻透
        CGColor(red: 0.78, green: 0.92, blue: 1.00, alpha: 0.14)  // 远端背角自然渐隐
    ] as CFArray
    if let outerGrad = CGGradient(colorsSpace: colorSpace, colors: outerRibbonColors, locations: [0.0, 0.58, 0.84, 1.0]) {
        ctx.drawLinearGradient(
            outerGrad,
            start: pt(cardRect, 0.30, 0.46),
            end: pt(cardRect, 0.80, 0.71),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    ctx.restoreGState()
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    // 内层高光白丝（左下至前沿晶亮，右上斜角优雅衰减）
    ctx.saveGState()
    ctx.addPath(innerRibbonStroke)
    ctx.clip()
    let innerRibbonColors = [
        CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 0.96),
        CGColor(red: 0.98, green: 0.99, blue: 1.00, alpha: 0.88),
        CGColor(red: 0.90, green: 0.96, blue: 1.00, alpha: 0.36),
        CGColor(red: 0.84, green: 0.94, blue: 1.00, alpha: 0.06)
    ] as CFArray
    if let innerGrad = CGGradient(colorsSpace: colorSpace, colors: innerRibbonColors, locations: [0.0, 0.56, 0.82, 1.0]) {
        ctx.drawLinearGradient(
            innerGrad,
            start: pt(cardRect, 0.30, 0.46),
            end: pt(cardRect, 0.80, 0.71),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    ctx.restoreGState()

    // 箭头拱顶右侧在折边上投下的轻微立体阴影，增强箭带从窗口前缘翻出的真实感
    ctx.saveGState()
    let archShadowRect = CGRect(
        x: cardRect.minX + cardSize * 0.558,
        y: cardRect.minY + cardSize * 0.614,
        width: cardSize * 0.056,
        height: cardSize * 0.024
    )
    let archShadowPath = CGPath(ellipseIn: archShadowRect, transform: nil)
    ctx.setFillColor(CGColor(red: 0.06, green: 0.28, blue: 0.72, alpha: 0.24))
    ctx.addPath(archShadowPath)
    ctx.fillPath()
    ctx.restoreGState()

    // 6. 底部毛玻璃 Dock 栏 + 5 枚带立体投影的圆角应用磁贴 + 左侧活动圆点
    let dockWidth = cardSize * 0.775
    let dockHeight = cardSize * 0.180
    let dockRect = CGRect(
        x: cardRect.midX - dockWidth / 2.0,
        y: cardRect.minY + cardSize * 0.088,
        width: dockWidth,
        height: dockHeight
    )
    let dockCorner = dockHeight * 0.30
    let dockPath = CGPath(roundedRect: dockRect, cornerWidth: dockCorner, cornerHeight: dockCorner, transform: nil)

    // Dock 栏深邃底影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -cardSize * 0.016),
        blur: cardSize * 0.030,
        color: CGColor(red: 0.01, green: 0.09, blue: 0.36, alpha: 0.38)
    )
    ctx.setFillColor(CGColor(red: 0.36, green: 0.62, blue: 1.00, alpha: 0.62))
    ctx.addPath(dockPath)
    ctx.fillPath()
    ctx.restoreGState()

    // Dock 栏玻璃材质渐变
    ctx.saveGState()
    ctx.addPath(dockPath)
    ctx.clip()
    let dockColors = [
        CGColor(red: 0.56, green: 0.77, blue: 1.00, alpha: 0.64),
        CGColor(red: 0.41, green: 0.66, blue: 1.00, alpha: 0.58)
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

    // Dock 栏顶高光与精致轮廓线
    ctx.setStrokeColor(CGColor(red: 0.78, green: 0.90, blue: 1.00, alpha: 0.55))
    ctx.setLineWidth(max(0.6, cardSize * 0.0038))
    ctx.addPath(dockPath)
    ctx.strokePath()

    // Dock 内 5 枚圆角应用图标磁贴（带自然微投影，无生硬粗白框）
    let tileCount = 5
    let tileSide = dockHeight * 0.645
    let tilePadX = dockWidth * 0.044
    let totalTilesSpan = dockWidth - tilePadX * 2.0
    let tileGap = (totalTilesSpan - tileSide * CGFloat(tileCount)) / CGFloat(tileCount - 1)
    let tileY = dockRect.midY - tileSide / 2.0 + dockHeight * 0.045
    let tileCorner = tileSide * 0.24

    for i in 0..<tileCount {
        let tx = dockRect.minX + tilePadX + CGFloat(i) * (tileSide + tileGap)
        let tileRect = CGRect(x: tx, y: tileY, width: tileSide, height: tileSide)
        let tilePath = CGPath(roundedRect: tileRect, cornerWidth: tileCorner, cornerHeight: tileCorner, transform: nil)

        // 磁贴立体投影
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -cardSize * 0.007),
            blur: cardSize * 0.014,
            color: CGColor(red: 0.04, green: 0.20, blue: 0.58, alpha: 0.28)
        )
        ctx.setFillColor(
            i == 0
                ? CGColor(red: 0.93, green: 0.96, blue: 1.00, alpha: 0.96)
                : CGColor(red: 0.66, green: 0.80, blue: 0.99, alpha: 0.85)
        )
        ctx.addPath(tilePath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(tilePath)
        ctx.clip()
        if i == 0 {
            let activeColors = [
                CGColor(red: 0.97, green: 0.99, blue: 1.00, alpha: 1.0),
                CGColor(red: 0.86, green: 0.92, blue: 0.99, alpha: 0.96)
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
            let inactiveColors = [
                CGColor(red: 0.71, green: 0.84, blue: 1.00, alpha: 0.92),
                CGColor(red: 0.60, green: 0.77, blue: 0.99, alpha: 0.84)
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

        // 极柔和顶部微亮边
        ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: i == 0 ? 0.82 : 0.34))
        ctx.setLineWidth(max(0.45, cardSize * 0.0024))
        ctx.addPath(tilePath)
        ctx.strokePath()

        // 第一枚磁贴正下方蓝色运行指示小点
        if i == 0 && pixels >= 32 {
            let dotR = max(0.7, cardSize * 0.0085)
            let dotX = tileRect.midX
            let dotY = dockRect.minY + (tileY - dockRect.minY) * 0.46
            ctx.setFillColor(CGColor(red: 0.14, green: 0.34, blue: 0.74, alpha: 0.85))
            ctx.fillEllipse(in: CGRect(x: dotX - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
        }
    }

    // 7. 中央立体弧形白色向下丝带箭头（从折页前沿优雅拱出，精准指向中央磁贴）
    let arrowPath = CGMutablePath()
    // 顶部起笔贴合水平折边
    arrowPath.move(to: pt(cardRect, 0.525, 0.638))
    arrowPath.addLine(to: pt(cardRect, 0.592, 0.638))
    // 右侧弧形流畅下坠至箭头右肩
    arrowPath.addCurve(
        to: pt(cardRect, 0.526, 0.415),
        control1: pt(cardRect, 0.548, 0.618),
        control2: pt(cardRect, 0.526, 0.520)
    )
    // 箭头右翼
    arrowPath.addLine(to: pt(cardRect, 0.566, 0.415))
    arrowPath.addCurve(
        to: pt(cardRect, 0.571, 0.398),
        control1: pt(cardRect, 0.576, 0.415),
        control2: pt(cardRect, 0.578, 0.406)
    )
    // 箭头底尖（略尖挺，视觉指向更有力）
    arrowPath.addLine(to: pt(cardRect, 0.502, 0.324))
    arrowPath.addCurve(
        to: pt(cardRect, 0.482, 0.324),
        control1: pt(cardRect, 0.496, 0.316),
        control2: pt(cardRect, 0.488, 0.316)
    )
    // 箭头左翼
    arrowPath.addLine(to: pt(cardRect, 0.413, 0.398))
    arrowPath.addCurve(
        to: pt(cardRect, 0.418, 0.415),
        control1: pt(cardRect, 0.406, 0.406),
        control2: pt(cardRect, 0.408, 0.415)
    )
    arrowPath.addLine(to: pt(cardRect, 0.454, 0.415))
    // 左侧弧形回到顶部折缘
    arrowPath.addCurve(
        to: pt(cardRect, 0.525, 0.638),
        control1: pt(cardRect, 0.454, 0.535),
        control2: pt(cardRect, 0.478, 0.634)
    )
    arrowPath.closeSubpath()

    // 箭头立体柔影
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -cardSize * 0.012),
        blur: cardSize * 0.024,
        color: CGColor(red: 0.02, green: 0.14, blue: 0.48, alpha: 0.30)
    )
    ctx.setFillColor(CGColor(red: 0.96, green: 0.99, blue: 1.00, alpha: 1.0))
    ctx.addPath(arrowPath)
    ctx.fillPath()
    ctx.restoreGState()

    // 箭头自上而下纯白 -> 淡冰蓝渐变（还原参考图顶白底凉的通透光感）
    ctx.saveGState()
    ctx.addPath(arrowPath)
    ctx.clip()
    let arrowColors = [
        CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1.0),
        CGColor(red: 0.95, green: 0.98, blue: 1.00, alpha: 1.0),
        CGColor(red: 0.80, green: 0.91, blue: 1.00, alpha: 1.0)
    ] as CFArray
    if let arrowGrad = CGGradient(colorsSpace: colorSpace, colors: arrowColors, locations: [0.0, 0.58, 1.0]) {
        ctx.drawLinearGradient(
            arrowGrad,
            start: pt(cardRect, 0.50, 0.64),
            end: pt(cardRect, 0.50, 0.30),
            options: []
        )
    }
    ctx.restoreGState()

    // 箭头极细浅蓝柔边
    ctx.setStrokeColor(CGColor(red: 0.45, green: 0.72, blue: 0.99, alpha: 0.45))
    ctx.setLineWidth(max(0.5, cardSize * 0.0038))
    ctx.setLineJoin(.round)
    ctx.addPath(arrowPath)
    ctx.strokePath()

    // 8. 箭头正下方双层向下动感尖角（上层淡冰蓝半透残影 + 下层高亮纯白尖角落于中央磁贴）
    let chevronHalfW = cardSize * 0.068
    let chevronDepth = cardSize * 0.066
    let chevronWidth = max(1.1, cardSize * 0.0235)
    let chevronCenterX: CGFloat = 0.492

    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // 上层尖角：淡冰蓝半透明残影（位于 Dock 上沿附近）
    let upperTip = pt(cardRect, chevronCenterX, 0.246)
    let upperLeft = CGPoint(x: upperTip.x - chevronHalfW, y: upperTip.y + chevronDepth)
    let upperRight = CGPoint(x: upperTip.x + chevronHalfW, y: upperTip.y + chevronDepth)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -cardSize * 0.007),
        blur: cardSize * 0.016,
        color: CGColor(red: 0.02, green: 0.14, blue: 0.48, alpha: 0.28)
    )
    ctx.setStrokeColor(CGColor(red: 0.77, green: 0.89, blue: 1.00, alpha: 0.88))
    ctx.setLineWidth(chevronWidth)
    ctx.beginPath()
    ctx.move(to: upperLeft)
    ctx.addLine(to: upperTip)
    ctx.addLine(to: upperRight)
    ctx.strokePath()
    ctx.restoreGState()

    // 下层尖角：明亮纯白主尖角（精准落于中央磁贴）
    let lowerTip = pt(cardRect, chevronCenterX, 0.172)
    let lowerLeft = CGPoint(x: lowerTip.x - chevronHalfW, y: lowerTip.y + chevronDepth)
    let lowerRight = CGPoint(x: lowerTip.x + chevronHalfW, y: lowerTip.y + chevronDepth)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -cardSize * 0.009),
        blur: cardSize * 0.018,
        color: CGColor(red: 0.02, green: 0.16, blue: 0.52, alpha: 0.36)
    )
    ctx.setStrokeColor(CGColor(red: 0.99, green: 1.00, blue: 1.00, alpha: 0.99))
    ctx.setLineWidth(chevronWidth)
    ctx.beginPath()
    ctx.move(to: lowerLeft)
    ctx.addLine(to: lowerTip)
    ctx.addLine(to: lowerRight)
    ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState()

    ctx.restoreGState() // 结束 Squircle 裁切

    // 9. 图标外缘顶部微高光描边（Apple 原生应用图标质感）
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.30))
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
