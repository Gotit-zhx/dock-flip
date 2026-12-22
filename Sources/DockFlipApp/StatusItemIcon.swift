import AppKit

/// Menu bar template icon renderer for each monitoring status.
@MainActor
enum StatusItemIcon {
    private static let runningIcon = makeMenuBarIcon(.running)
    private static let pausedIcon = makeMenuBarIcon(.paused)
    private static let stoppedIcon = makeMenuBarIcon(.stopped)

    static func image(for status: MonitoringStatus = .running) -> NSImage {
        switch status {
        case .running: return runningIcon
        case .paused: return pausedIcon
        case .stopped: return stoppedIcon
        }
    }

    /// 各状态保留窗口和程序坞轮廓。只绘制模板蒙版，由 AppKit 处理菜单栏底色和按下状态。
    private static func makeMenuBarIcon(_ status: MonitoringStatus) -> NSImage {
        let image = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.setFillColor(NSColor.black.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(1.5)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.move(to: CGPoint(x: 3.5, y: 4.5))
            context.addArc(tangent1End: CGPoint(x: 2, y: 4.5), tangent2End: CGPoint(x: 2, y: 6), radius: 1.5)
            context.addArc(tangent1End: CGPoint(x: 2, y: 16), tangent2End: CGPoint(x: 5, y: 16), radius: 2.6)
            context.addArc(tangent1End: CGPoint(x: 20, y: 16), tangent2End: CGPoint(x: 20, y: 13), radius: 2.6)
            context.addArc(tangent1End: CGPoint(x: 20, y: 4.5), tangent2End: CGPoint(x: 18.5, y: 4.5), radius: 1.5)
            context.strokePath()

            func capsule(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
                let radius = min(width, height) / 2
                context.addPath(
                    CGPath(
                        roundedRect: CGRect(x: x, y: y, width: width, height: height),
                        cornerWidth: radius,
                        cornerHeight: radius,
                        transform: nil
                    ))
            }
            capsule(5.5, 1.5, 11, 2.25)
            context.fillPath()
            switch status {
            case .running:
                context.setLineWidth(2)
                context.move(to: CGPoint(x: 11, y: 13))
                context.addLine(to: CGPoint(x: 11, y: 7))
                context.move(to: CGPoint(x: 7.75, y: 10.25))
                context.addLine(to: CGPoint(x: 11, y: 7))
                context.addLine(to: CGPoint(x: 14.25, y: 10.25))
                context.strokePath()
            case .paused:
                capsule(8, 5.5, 2, 8.5)
                capsule(12, 5.5, 2, 8.5)
            case .stopped:
                capsule(9.9, 9, 2.2, 5.25)
                capsule(9.9, 5.5, 2.2, 2.2)
            }
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }
}
