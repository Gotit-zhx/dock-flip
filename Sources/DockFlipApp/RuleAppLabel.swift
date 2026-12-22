import AppKit
import DockFlipCore
import SwiftUI
import os

struct RuleAppLabel: View {
    let url: URL
    var showFullPath = false
    var showFolder = false
    @StateObject private var info = AppInfo()

    @MainActor
    final class AppInfo: ObservableObject {
        enum Status {
            case loading
            case installed(NSImage)
            case missing
        }

        private struct OperationBox: @unchecked Sendable {
            var operation: Operation?
        }

        private struct IconResultBox: @unchecked Sendable {
            let status: Status
        }

        @Published private(set) var status = Status.loading
        var isMissing: Bool {
            if case .missing = status { return true }
            return false
        }

        private let activeRequest = OSAllocatedUnfairLock(initialState: OperationBox())

        // 慢卷可能阻塞文件查询。限制并发，避免快速滚动时创建大量工作线程。
        private static let queue: OperationQueue = {
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 4
            queue.qualityOfService = .userInitiated
            return queue
        }()

        deinit {
            let previous = activeRequest.withLock { state -> OperationBox in
                let old = state
                state.operation = nil
                return old
            }
            previous.operation?.cancel()
        }

        func refresh(_ url: URL) {
            cancel()
            if case .missing = status { status = .loading }
            let operation = BlockOperation()
            let boxedOp = OperationBox(operation: operation)
            activeRequest.withLock { $0.operation = boxedOp.operation }

            operation.addExecutionBlock { [weak self, weak operation] in
                guard let operation, !operation.isCancelled else { return }
                let app = URL(fileURLWithPath: url.path, isDirectory: true)
                let installed = (try? app.resourceValues(forKeys: [.isApplicationKey]).isApplication) == true
                guard !operation.isCancelled else { return }
                let result: Status = installed ? .installed(NSWorkspace.shared.icon(forFile: app.path)) : .missing
                let boxedResult = IconResultBox(status: result)
                let opBox = OperationBox(operation: operation)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let matches = self.activeRequest.withLock { state -> Bool in
                        guard state.operation === opBox.operation else { return false }
                        state.operation = nil
                        return true
                    }
                    guard matches else { return }
                    self.status = boxedResult.status
                }
            }
            Self.queue.addOperation(operation)
        }

        func cancel() {
            let previous = activeRequest.withLock { state -> OperationBox in
                let old = state
                state.operation = nil
                return old
            }
            previous.operation?.cancel()
        }
    }

    var body: some View {
        HStack(spacing: DesignTokens.Row.iconSpacing) {
            Group {
                switch info.status {
                case .loading:
                    Image(systemName: "app")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                case .installed(let icon):
                    Image(nsImage: icon).resizable()
                case .missing:
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(Color(nsColor: .systemOrange))
                }
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: DesignTokens.Spacing.xs) {
                    if case .missing = info.status {
                        Text(L10n.string("rules.missing"))
                            .foregroundStyle(Color(nsColor: .systemOrange))
                            .fixedSize()
                    }
                    if showFullPath || showFolder || info.isMissing {
                        let folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                        Text(showFullPath ? url.path : folder)
                            .foregroundStyle(.secondary)
                            .lineLimit(showFullPath ? 2 : 1)
                            .truncationMode(.middle)
                    }
                }
                .font(.callout)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .help(url.path)
        .onAppear { info.refresh(url) }
        .onDisappear { info.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            info.refresh(url)
        }
    }
}
