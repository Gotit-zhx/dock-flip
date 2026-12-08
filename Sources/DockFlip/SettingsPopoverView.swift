import DockFlipCore
import SwiftUI

/// 极简菜单栏控制中心卡片（启停总控 + 一键切换「隐藏 / 最小化」 + 设置/退出入口）
struct SettingsPopoverView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: DockFlipSettings
    @ObservedObject var launchAtLogin: LaunchAtLoginManager

    private var statusDescriptor: (text: String, color: Color) {
        if !appState.isAccessibilityTrusted {
            return (L10n.string("status.permission_needed"), .orange)
        }
        if !settings.isEnabled {
            return (L10n.string("status.paused"), .secondary)
        }
        if appState.isEventTapRunning {
            return (L10n.string("status.active"), .green)
        }
        return (L10n.string("status.stopped"), .orange)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            actionModeCard

            Divider()
                .opacity(0.5)

            VStack(spacing: 2) {
                actionRow(
                    symbol: "gearshape",
                    title: L10n.string("menu.settings"),
                    shortcut: "⌘,"
                ) {
                    appState.openSettingsWindow()
                }

                actionRow(
                    symbol: "power",
                    title: L10n.string("action.quit_app"),
                    shortcut: "⌘Q",
                    isSecondary: true
                ) {
                    appState.quitApp()
                }
            }
        }
        .padding(12)
        .frame(width: 268)
        .id(settings.appLanguage)
    }

    private var headerRow: some View {
        HStack(spacing: 9) {
            AppBrandIconView(size: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.string("app.name"))
                    .font(.system(size: 13, weight: .semibold))
                HStack(spacing: 4) {
                    Circle()
                        .fill(statusDescriptor.color)
                        .frame(width: 6, height: 6)
                    Text(statusDescriptor.text)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if !appState.isAccessibilityTrusted {
                Button(L10n.string("action.authorize")) {
                    appState.openPermissionOnboarding()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Toggle("", isOn: $settings.isEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
                    .help(settings.isEnabled ? L10n.string("popover.toggle.pause_help") : L10n.string("popover.toggle.resume_help"))
            }
        }
        .padding(.horizontal, 2)
    }

    /// 快捷动作切换卡片：直接在菜单栏弹窗中一键切换「隐藏」或「最小化」
    private var actionModeCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L10n.string("popover.mode.label"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                modePill(for: .hide)
                modePill(for: .minimize)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                )
        )
        .opacity(appState.isAccessibilityTrusted && settings.isEnabled ? 1.0 : 0.6)
    }

    private func modePill(for action: FlipAction) -> some View {
        let isSelected = settings.flipAction == action
        return Button {
            settings.flipAction = action
        } label: {
            HStack(spacing: 5) {
                Image(systemName: action.symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(action.shortTitle)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.055))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func actionRow(
        symbol: String,
        title: String,
        shortcut: String,
        isSecondary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(isSecondary ? .secondary : .primary)
                Spacer()
                Text(shortcut)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
