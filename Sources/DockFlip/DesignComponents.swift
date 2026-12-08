import AppKit
import DockFlipCore
import SwiftUI

/// 原生 DockFlip 应用图标视图（优先加载打包后的多分辨率 AppIcon.icns，缺失时降级矢量绘制）
struct AppBrandIconView: View {
    let size: CGFloat

    private var bundleIcon: NSImage? {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path)
        }
        return nil
    }

    var body: some View {
        if let nsImage = bundleIcon {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            fallbackVectorIcon
        }
    }

    private var fallbackVectorIcon: some View {
        let cornerRadius = size * 0.225
        return ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: Color(red: 0.35, green: 0.82, blue: 1.00), location: 0.0),
                            .init(color: Color(red: 0.16, green: 0.58, blue: 1.00), location: 0.52),
                            .init(color: Color(red: 0.09, green: 0.35, blue: 1.00), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            VStack(spacing: size * 0.07) {
                RoundedRectangle(cornerRadius: size * 0.07, style: .continuous)
                    .fill(Color.white.opacity(0.68))
                    .frame(width: size * 0.52, height: size * 0.32)

                Image(systemName: "arrow.down")
                    .font(.system(size: size * 0.22, weight: .bold))
                    .foregroundStyle(.white)

                RoundedRectangle(cornerRadius: size * 0.06, style: .continuous)
                    .fill(Color.white.opacity(0.42))
                    .frame(width: size * 0.72, height: size * 0.14)
            }

            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.30), lineWidth: 0.6)
        }
        .frame(width: size, height: size)
        .shadow(color: Color.black.opacity(0.14), radius: size * 0.07, y: size * 0.035)
    }
}

/// 仿 macOS「系统设置」行首彩色圆角语义图标徽章
struct SettingsCategoryBadge: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 24

    var body: some View {
        let radius = size * 0.26
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(0.88), tint],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Image(systemName: symbol)
                .font(.system(size: size * 0.50, weight: .semibold))
                .foregroundStyle(.white)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
        }
        .frame(width: size, height: size)
    }
}

/// 圆角胶囊运行状态指示器
struct StatusCapsuleBadge: View {
    let isTrusted: Bool
    let isEnabled: Bool
    let isRunning: Bool

    private var descriptor: (text: String, color: Color) {
        if !isTrusted {
            return (L10n.string("status.permission_needed"), .orange)
        }
        if !isEnabled {
            return (L10n.string("status.paused"), .secondary)
        }
        if isRunning {
            return (L10n.string("status.active"), .green)
        }
        return (L10n.string("status.stopped"), .orange)
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(descriptor.color)
                .frame(width: 6.5, height: 6.5)
            Text(descriptor.text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(descriptor.color == .secondary ? .secondary : descriptor.color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(descriptor.color.opacity(0.12))
        )
    }
}

/// 仿 macOS 键盘设置立体键帽组合
struct KeycapComboBadge: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(keys, id: \.self) { key in
                Text(key)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 18, minHeight: 18)
                    .padding(.horizontal, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(Color.primary.opacity(0.055))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6)
                            )
                    )
            }
        }
    }
}
