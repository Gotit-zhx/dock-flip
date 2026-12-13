import AppKit
import QuartzCore
import SwiftUI

/// 纯原生 CoreAnimation 两幕 Hero 图标动效（零第三方依赖，关闭即销毁，静置零 GPU 开销）
/// Act 1: 蓝色圆角底座展开 → 窗口轮廓描边与玻璃流光扫过 → 白色向下箭头弹簧落位 + 底部程序坞栏位微弹
/// Act 2: 丝滑落入顶部槽位，通知下方标题与 3 条核心价值卡片交错淡入
final class DockFlipWelcomeArtworkNSView: NSView, NSDraggingSource {
    static let stageSize = NSSize(width: 164, height: 112)
    static let iconSize: CGFloat = 92

    private let pulseRingLayer = CAShapeLayer()
    private let shadowLayer = CALayer()
    private let iconHostLayer = CALayer()
    private let tileLayer = CAGradientLayer()
    private let topGlowLayer = CAGradientLayer()
    private let tileRimLayer = CAShapeLayer()
    private let windowCardLayer = CAShapeLayer()
    private let windowDotsLayer = CAShapeLayer()
    private let dockBarLayer = CAShapeLayer()
    private let arrowLayer = CAShapeLayer()
    private let sheenContainerLayer = CALayer()
    private let sheenLayer = CAGradientLayer()

    private var reduceMotion: Bool
    private var slowMotion: Bool
    private var hasPlayedEntrance = false
    private var stopped = false
    private var dragStart: NSPoint?
    private let appURL: URL
    private let dragIcon: NSImage

    var onEntranceSettled: (() -> Void)?

    init(reduceMotion: Bool, slowMotion: Bool = false) {
        self.reduceMotion = reduceMotion
        self.slowMotion = slowMotion
        let bundle = Bundle.main
        self.appURL = bundle.bundleURL.pathExtension == "app"
            ? bundle.bundleURL
            : (bundle.executableURL ?? bundle.bundleURL)
        self.dragIcon = AppIconLoader.loadSmallIcon(pointSize: Self.iconSize)
            ?? NSWorkspace.shared.icon(forFile: bundle.bundleURL.path)
        super.init(frame: NSRect(origin: .zero, size: Self.stageSize))
        wantsLayer = true
        layer?.masksToBounds = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        buildLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit { stop() }

    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(iconHostLayer.frame, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 3,
              let dragImage = dragIcon.copy() as? NSImage else { return }
        dragStart = nil
        let draggingItem = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        let frame = iconHostLayer.frame
        dragImage.size = frame.size
        draggingItem.setDraggingFrame(frame, contents: dragImage)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if iconHostLayer.frame.contains(point) {
            replayEntrance(slowMotion: event.modifierFlags.contains(.shift))
            return
        }
        super.rightMouseDown(with: event)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContentsScale()
    }

    override func layout() {
        super.layout()
        layoutVectorArtwork()
    }

    func update(reduceMotion: Bool) {
        guard self.reduceMotion != reduceMotion else { return }
        self.reduceMotion = reduceMotion
        if reduceMotion { snapToSettled() }
    }

    func playEntranceIfNeeded() {
        guard !stopped, !hasPlayedEntrance else { return }
        hasPlayedEntrance = true
        if reduceMotion || window?.isVisible == false {
            snapToSettled()
            onEntranceSettled?()
            return
        }
        runTwoActEntrance(speed: slowMotion ? 0.32 : 1.0)
    }

    func replayEntrance(slowMotion: Bool) {
        guard !stopped else { return }
        self.slowMotion = slowMotion
        hasPlayedEntrance = true
        if reduceMotion {
            snapToSettled()
            return
        }
        runTwoActEntrance(speed: slowMotion ? 0.32 : 1.0)
    }

    func triggerSuccessPulse() {
        guard !stopped else { return }
        layoutVectorArtwork()
        guard !reduceMotion else {
            pulseRingLayer.opacity = 0
            return
        }
        pulseRingLayer.removeAllAnimations()
        let ringColor = NSColor.systemGreen.cgColor
        pulseRingLayer.strokeColor = ringColor

        let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
        scaleAnim.fromValue = 0.96
        scaleAnim.toValue = 1.28
        scaleAnim.duration = 0.72
        scaleAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let fadeAnim = CAKeyframeAnimation(keyPath: "opacity")
        fadeAnim.values = [0.0, 0.85, 0.0]
        fadeAnim.keyTimes = [0.0, 0.22, 1.0]
        fadeAnim.duration = 0.72

        let group = CAAnimationGroup()
        group.animations = [scaleAnim, fadeAnim]
        group.duration = 0.72
        group.isRemovedOnCompletion = true
        pulseRingLayer.add(group, forKey: "successPulse")

        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 1.08
        pop.toValue = 1.0
        pop.mass = 0.75
        pop.stiffness = 280
        pop.damping = 17
        pop.duration = pop.settlingDuration
        iconHostLayer.add(pop, forKey: "successPop")

        triggerSheenSweep(beginTime: CACurrentMediaTime(), speed: 1.0)
    }

    func stop() {
        stopped = true
        pulseRingLayer.removeAllAnimations()
        iconHostLayer.removeAllAnimations()
        windowCardLayer.removeAllAnimations()
        windowDotsLayer.removeAllAnimations()
        arrowLayer.removeAllAnimations()
        dockBarLayer.removeAllAnimations()
        sheenContainerLayer.removeAllAnimations()
        sheenLayer.removeAllAnimations()
        sheenContainerLayer.opacity = 0
        pulseRingLayer.opacity = 0
    }

    // MARK: - Layer Construction

    private func buildLayers() {
        guard let root = layer else { return }

        pulseRingLayer.fillColor = nil
        pulseRingLayer.lineWidth = 2.6
        pulseRingLayer.opacity = 0
        root.addSublayer(pulseRingLayer)

        shadowLayer.shadowColor = NSColor(srgbRed: 0.03, green: 0.20, blue: 0.62, alpha: 0.34).cgColor
        shadowLayer.shadowOpacity = 1.0
        shadowLayer.shadowRadius = 14
        shadowLayer.shadowOffset = CGSize(width: 0, height: -6)
        root.addSublayer(shadowLayer)

        iconHostLayer.masksToBounds = false
        root.addSublayer(iconHostLayer)

        tileLayer.colors = [
            CGColor(srgbRed: 0.145, green: 0.757, blue: 1.0, alpha: 1.0),
            CGColor(srgbRed: 0.031, green: 0.482, blue: 1.0, alpha: 1.0),
            CGColor(srgbRed: 0.090, green: 0.290, blue: 0.937, alpha: 1.0)
        ]
        tileLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        tileLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
        tileLayer.cornerCurve = .continuous
        tileLayer.masksToBounds = true
        iconHostLayer.addSublayer(tileLayer)

        topGlowLayer.type = .radial
        topGlowLayer.colors = [
            CGColor(srgbRed: 0.75, green: 0.97, blue: 1.0, alpha: 0.38),
            CGColor(srgbRed: 0.75, green: 0.97, blue: 1.0, alpha: 0.0)
        ]
        topGlowLayer.startPoint = CGPoint(x: 0.28, y: 0.92)
        topGlowLayer.endPoint = CGPoint(x: 0.95, y: 0.15)
        tileLayer.addSublayer(topGlowLayer)

        tileRimLayer.fillColor = nil
        tileRimLayer.strokeColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.28)
        tileRimLayer.lineWidth = 1.25
        tileLayer.addSublayer(tileRimLayer)

        // Frosted floating window card
        windowCardLayer.fillColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.28)
        windowCardLayer.strokeColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.55)
        windowCardLayer.lineWidth = 1.2
        tileLayer.addSublayer(windowCardLayer)

        windowDotsLayer.fillColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85)
        tileLayer.addSublayer(windowDotsLayer)

        // Dock pill at bottom
        dockBarLayer.fillColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.36)
        dockBarLayer.strokeColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.45)
        dockBarLayer.lineWidth = 0.8
        tileLayer.addSublayer(dockBarLayer)

        // Crisp downward minimize/hide arrow
        arrowLayer.fillColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.98)
        arrowLayer.shadowColor = CGColor(srgbRed: 0.03, green: 0.18, blue: 0.56, alpha: 0.34)
        arrowLayer.shadowOpacity = 1.0
        arrowLayer.shadowRadius = 4.5
        arrowLayer.shadowOffset = CGSize(width: 0, height: -2)
        tileLayer.addSublayer(arrowLayer)

        // Sculptural glass sheen (opacity 0 at rest -> Metal skips idle mask)
        sheenContainerLayer.opacity = 0
        sheenLayer.colors = [
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.32),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0)
        ]
        sheenLayer.locations = [0.0, 0.5, 1.0]
        sheenLayer.startPoint = CGPoint(x: 0.0, y: 0.85)
        sheenLayer.endPoint = CGPoint(x: 1.0, y: 0.15)
        sheenContainerLayer.addSublayer(sheenLayer)
        tileLayer.addSublayer(sheenContainerLayer)

        updateContentsScale()
    }

    private func updateContentsScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        for sub in [pulseRingLayer, shadowLayer, iconHostLayer, tileLayer, topGlowLayer, tileRimLayer,
                    windowCardLayer, windowDotsLayer, dockBarLayer, arrowLayer, sheenContainerLayer, sheenLayer] {
            sub.contentsScale = scale
        }
    }

    private func layoutVectorArtwork() {
        let iconRect = CGRect(
            x: round((bounds.width - Self.iconSize) * 0.5),
            y: round((bounds.height - Self.iconSize) * 0.5),
            width: Self.iconSize,
            height: Self.iconSize
        )
        let r = Self.iconSize * 0.225

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        iconHostLayer.frame = iconRect
        tileLayer.frame = iconHostLayer.bounds
        tileLayer.cornerRadius = r
        topGlowLayer.frame = tileLayer.bounds

        let localBounds = tileLayer.bounds
        tileRimLayer.frame = localBounds
        tileRimLayer.path = CGPath(roundedRect: localBounds.insetBy(dx: 0.75, dy: 0.75),
                                   cornerWidth: r - 0.75, cornerHeight: r - 0.75, transform: nil)

        shadowLayer.frame = bounds
        shadowLayer.shadowPath = CGPath(roundedRect: iconRect, cornerWidth: r, cornerHeight: r, transform: nil)

        let ringRect = iconRect.insetBy(dx: -4, dy: -4)
        pulseRingLayer.frame = bounds
        pulseRingLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        pulseRingLayer.path = CGPath(roundedRect: ringRect, cornerWidth: r + 4, cornerHeight: r + 4, transform: nil)

        let w = localBounds.width
        let h = localBounds.height

        // Window card (upper center in non-flipped Cocoa coords where +Y is up)
        let cardRect = CGRect(x: w * 0.17, y: h * 0.34, width: w * 0.66, height: h * 0.46)
        windowCardLayer.frame = localBounds
        windowCardLayer.path = CGPath(roundedRect: cardRect, cornerWidth: w * 0.085, cornerHeight: w * 0.085, transform: nil)

        let dots = CGMutablePath()
        let dotR = w * 0.022
        let dotY = cardRect.maxY - h * 0.075
        for idx in 0..<3 {
            let dotX = cardRect.minX + w * 0.085 + CGFloat(idx) * (dotR * 3.1)
            dots.addEllipse(in: CGRect(x: dotX - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
        }
        windowDotsLayer.frame = localBounds
        windowDotsLayer.path = dots

        // Dock bar (bottom)
        let dockRect = CGRect(x: w * 0.16, y: h * 0.125, width: w * 0.68, height: h * 0.115)
        dockBarLayer.frame = localBounds
        dockBarLayer.path = CGPath(roundedRect: dockRect, cornerWidth: dockRect.height * 0.5, cornerHeight: dockRect.height * 0.5, transform: nil)

        // Downward arrow centered over window -> dock
        let arrow = CGMutablePath()
        let cx = w * 0.5
        let shaftW = w * 0.115
        let topY = h * 0.65
        let midY = h * 0.41
        let tipY = h * 0.255
        let headHalfW = w * 0.175
        arrow.move(to: CGPoint(x: cx - shaftW * 0.5, y: topY))
        arrow.addLine(to: CGPoint(x: cx + shaftW * 0.5, y: topY))
        arrow.addLine(to: CGPoint(x: cx + shaftW * 0.5, y: midY))
        arrow.addLine(to: CGPoint(x: cx + headHalfW, y: midY))
        arrow.addLine(to: CGPoint(x: cx, y: tipY))
        arrow.addLine(to: CGPoint(x: cx - headHalfW, y: midY))
        arrow.addLine(to: CGPoint(x: cx - shaftW * 0.5, y: midY))
        arrow.closeSubpath()
        arrowLayer.frame = localBounds
        arrowLayer.path = arrow

        sheenContainerLayer.frame = localBounds
        sheenLayer.frame = CGRect(x: -w * 0.9, y: -h * 0.2, width: w * 0.85, height: h * 1.4)

        CATransaction.commit()
    }

    private func snapToSettled() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconHostLayer.removeAllAnimations()
        windowCardLayer.removeAllAnimations()
        windowDotsLayer.removeAllAnimations()
        arrowLayer.removeAllAnimations()
        dockBarLayer.removeAllAnimations()
        sheenContainerLayer.removeAllAnimations()
        sheenLayer.removeAllAnimations()
        iconHostLayer.opacity = 1
        iconHostLayer.transform = CATransform3DIdentity
        windowCardLayer.opacity = 1
        windowCardLayer.strokeEnd = 1
        windowDotsLayer.opacity = 1
        arrowLayer.opacity = 1
        arrowLayer.transform = CATransform3DIdentity
        dockBarLayer.opacity = 1
        dockBarLayer.transform = CATransform3DIdentity
        sheenContainerLayer.opacity = 0
        CATransaction.commit()
    }

    private func runTwoActEntrance(speed: Float) {
        layoutVectorArtwork()
        snapToSettled()
        let t0 = CACurrentMediaTime()

        // Act 1: Squircle pops in slightly elevated & scaled, then Act 2 glides into resting slot
        let hostScale = CAKeyframeAnimation(keyPath: "transform.scale")
        hostScale.values = [0.74, 1.07, 1.0]
        hostScale.keyTimes = [0.0, 0.48, 1.0]
        hostScale.timingFunctions = [
            CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0),
            CAMediaTimingFunction(controlPoints: 0.33, 0.0, 0.20, 1.0)
        ]
        hostScale.duration = 0.88

        let hostY = CAKeyframeAnimation(keyPath: "transform.translation.y")
        hostY.values = [-12.0, -3.0, 0.0]
        hostY.keyTimes = [0.0, 0.48, 1.0]
        hostY.duration = 0.88

        let hostFade = CABasicAnimation(keyPath: "opacity")
        hostFade.fromValue = 0.0
        hostFade.toValue = 1.0
        hostFade.duration = 0.26

        let hostGroup = CAAnimationGroup()
        hostGroup.animations = [hostScale, hostY, hostFade]
        hostGroup.duration = 0.88
        hostGroup.beginTime = t0
        hostGroup.speed = speed
        hostGroup.fillMode = .backwards
        iconHostLayer.add(hostGroup, forKey: "heroEntrance")

        // Window card draws in
        let cardStroke = CABasicAnimation(keyPath: "strokeEnd")
        cardStroke.fromValue = 0.0
        cardStroke.toValue = 1.0
        cardStroke.duration = 0.42
        cardStroke.beginTime = t0 + 0.10 / Double(speed)
        cardStroke.fillMode = .backwards
        cardStroke.speed = speed
        windowCardLayer.add(cardStroke, forKey: "cardDraw")

        let dotsFade = CABasicAnimation(keyPath: "opacity")
        dotsFade.fromValue = 0.0
        dotsFade.toValue = 1.0
        dotsFade.duration = 0.24
        dotsFade.beginTime = t0 + 0.24 / Double(speed)
        dotsFade.fillMode = .backwards
        dotsFade.speed = speed
        windowDotsLayer.add(dotsFade, forKey: "dotsFade")

        // Downward arrow drops in on a damped physics spring
        let arrowDrop = CASpringAnimation(keyPath: "transform.translation.y")
        arrowDrop.fromValue = 18.0
        arrowDrop.toValue = 0.0
        arrowDrop.mass = 0.82
        arrowDrop.stiffness = 260
        arrowDrop.damping = 19
        arrowDrop.duration = arrowDrop.settlingDuration
        arrowDrop.beginTime = t0 + 0.24 / Double(speed)
        arrowDrop.fillMode = .backwards
        arrowDrop.speed = speed
        arrowLayer.add(arrowDrop, forKey: "arrowDrop")

        let arrowFade = CABasicAnimation(keyPath: "opacity")
        arrowFade.fromValue = 0.0
        arrowFade.toValue = 1.0
        arrowFade.duration = 0.20
        arrowFade.beginTime = t0 + 0.24 / Double(speed)
        arrowFade.fillMode = .backwards
        arrowFade.speed = speed
        arrowLayer.add(arrowFade, forKey: "arrowFade")

        // Dock bar reacts with a tactile compress-and-rebound as the arrow lands
        let dockBounce = CAKeyframeAnimation(keyPath: "transform.translation.y")
        dockBounce.values = [0.0, -2.5, 0.6, 0.0]
        dockBounce.keyTimes = [0.0, 0.35, 0.72, 1.0]
        dockBounce.duration = 0.34
        dockBounce.beginTime = t0 + 0.42 / Double(speed)
        dockBounce.fillMode = .backwards
        dockBounce.speed = speed
        dockBarLayer.add(dockBounce, forKey: "dockBounce")

        triggerSheenSweep(beginTime: t0 + 0.48 / Double(speed), speed: speed)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30 / Double(speed)) { [weak self] in
            guard let self, !self.stopped else { return }
            self.onEntranceSettled?()
        }
    }

    private func triggerSheenSweep(beginTime: CFTimeInterval, speed: Float) {
        sheenContainerLayer.removeAllAnimations()
        sheenLayer.removeAllAnimations()

        let containerOpacity = CAKeyframeAnimation(keyPath: "opacity")
        containerOpacity.values = [0.0, 1.0, 1.0, 0.0]
        containerOpacity.keyTimes = [0.0, 0.15, 0.85, 1.0]
        containerOpacity.duration = 0.56
        containerOpacity.beginTime = beginTime
        containerOpacity.speed = speed
        sheenContainerLayer.add(containerOpacity, forKey: "sheenVisible")

        let sweep = CABasicAnimation(keyPath: "transform.translation.x")
        sweep.fromValue = 0.0
        sweep.toValue = Self.iconSize * 2.1
        sweep.duration = 0.56
        sweep.beginTime = beginTime
        sweep.speed = speed
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        sheenLayer.add(sweep, forKey: "sheenSweep")
    }
}

/// 零第三方依赖的原生 CAEmitterLayer 双角彩纸庆祝层（严格遵守 Reduce Motion，播完即彻底销毁）
@MainActor
final class WelcomeCelebrationOverlay {
    private var windows: [NSWindow] = []
    private var finishWork: DispatchWorkItem?
    private var motionObserver: NSObjectProtocol?

    func celebrate() {
        stop()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        let targetScreens = NSScreen.screens.isEmpty ? [] : [NSScreen.main ?? NSScreen.screens[0]]
        for screen in targetScreens {
            let panel = NonActivatingCelebrationPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            panel.isReleasedWhenClosed = false

            let host = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor.clear.cgColor
            if let rootLayer = host.layer {
                rootLayer.addSublayer(makeCannon(in: rootLayer.bounds, isLeft: true))
                rootLayer.addSublayer(makeCannon(in: rootLayer.bounds, isLeft: false))
            }
            panel.contentView = host
            panel.orderFrontRegardless()
            windows.append(panel)
        }

        motionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { self?.stop() }
            }
        }

        // 停止发射后自然淡出并释放全部窗口和图层
        let stopBirth = DispatchWorkItem { [weak self] in
            for window in self?.windows ?? [] {
                for sub in window.contentView?.layer?.sublayers ?? [] {
                    (sub as? CAEmitterLayer)?.birthRate = 0
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: stopBirth)

        let cleanup = DispatchWorkItem { [weak self] in self?.stop() }
        finishWork = cleanup
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.35, execute: cleanup)
    }

    func stop() {
        finishWork?.cancel()
        finishWork = nil
        if let observer = motionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            motionObserver = nil
        }
        for window in windows {
            window.contentView?.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        windows.removeAll()
    }

    private func makeCannon(in bounds: CGRect, isLeft: Bool) -> CAEmitterLayer {
        let emitter = CAEmitterLayer()
        emitter.emitterPosition = CGPoint(x: isLeft ? 24 : bounds.width - 24, y: 24)
        emitter.emitterSize = CGSize(width: 24, height: 24)
        emitter.emitterShape = .rectangle
        emitter.renderMode = .unordered

        let palette: [NSColor] = [
            NSColor(srgbRed: 0.14, green: 0.68, blue: 1.00, alpha: 1),
            NSColor(srgbRed: 0.16, green: 0.85, blue: 0.55, alpha: 1),
            NSColor(srgbRed: 1.00, green: 0.78, blue: 0.18, alpha: 1),
            NSColor(srgbRed: 1.00, green: 0.36, blue: 0.44, alpha: 1),
            NSColor(srgbRed: 0.68, green: 0.40, blue: 1.00, alpha: 1)
        ]
        let particleImage = Self.confettiParticleCGImage()

        emitter.emitterCells = palette.map { color in
            let cell = CAEmitterCell()
            cell.contents = particleImage
            cell.color = color.cgColor
            cell.birthRate = 28
            cell.lifetime = 1.9
            cell.lifetimeRange = 0.45
            cell.velocity = 760
            cell.velocityRange = 220
            cell.emissionLongitude = isLeft ? (.pi * 0.34) : (.pi * 0.66)
            cell.emissionRange = .pi * 0.22
            cell.yAcceleration = -520
            cell.spin = 3.2
            cell.spinRange = 5.0
            cell.scale = 0.65
            cell.scaleRange = 0.30
            cell.alphaSpeed = -0.45
            return cell
        }
        return emitter
    }

    private static func confettiParticleCGImage() -> CGImage? {
        let size = NSSize(width: 16, height: 8)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 2.5, yRadius: 2.5).fill()
        image.unlockFocus()
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

private final class NonActivatingCelebrationPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct DockFlipWelcomeArtworkRepresentable: NSViewRepresentable {
    let reduceMotion: Bool
    let isAuthorized: Bool
    let slowMotion: Bool
    let onEntranceSettled: () -> Void

    final class Coordinator {
        var wasAuthorized = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DockFlipWelcomeArtworkNSView {
        let view = DockFlipWelcomeArtworkNSView(reduceMotion: reduceMotion, slowMotion: slowMotion)
        view.onEntranceSettled = onEntranceSettled
        context.coordinator.wasAuthorized = isAuthorized
        DispatchQueue.main.async { view.playEntranceIfNeeded() }
        return view
    }

    func updateNSView(_ nsView: DockFlipWelcomeArtworkNSView, context: Context) {
        nsView.update(reduceMotion: reduceMotion)
        if isAuthorized && !context.coordinator.wasAuthorized {
            nsView.triggerSuccessPulse()
        }
        context.coordinator.wasAuthorized = isAuthorized
    }

    static func dismantleNSView(_ nsView: DockFlipWelcomeArtworkNSView, coordinator: Coordinator) {
        nsView.stop()
    }
}
