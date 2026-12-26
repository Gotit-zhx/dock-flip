import DockFlipCore
import SwiftUI

enum AboutLink: CaseIterable {
    case developer, project, question, feature, bug

    static let owner = "Gotit-zhx"

    private static let profile = githubURL(path: "/\(owner)")
    private static let repository = githubURL(path: "/\(owner)/dock-flip")

    var url: URL {
        switch self {
        case .developer: return Self.profile
        case .project: return Self.repository
        case .question: return Self.issue("question.yml")
        case .feature: return Self.issue("feature_request.yml")
        case .bug: return Self.issue("bug_report.yml")
        }
    }

    private static func issue(_ template: String) -> URL {
        githubURL(
            path: "/\(owner)/dock-flip/issues/new",
            queryItems: [URLQueryItem(name: "template", value: template)]
        )
    }

    private static func githubURL(path: String, queryItems: [URLQueryItem] = []) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "github.com"
        components.path = path
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        return components.url ?? URL(fileURLWithPath: "/")
    }
}

/// Links open in the user's browser. Nothing is sent when this pane appears.
struct AboutView: View {
    let version: String?

    init(version: String?) {
        self.version = version
    }

    var body: some View {
        Section {
            HStack(spacing: DesignTokens.Spacing.xl) {
                AppBrandIconView(size: 72)
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.md) {
                        Text(L10n.string("app.name")).font(.title3.weight(.semibold))
                        if let version {
                            Text(version).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Text(L10n.string("about.summary"))
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(L10n.string("about.developer")).foregroundStyle(.secondary)
                        Link("@\(AboutLink.owner)", destination: AboutLink.developer.url)
                            .accessibilityIdentifier("settings.about.developer")
                    }
                    .font(.callout)
                }
                Spacer()
                Link(destination: AboutLink.project.url) {
                    Label(L10n.string("about.project"), systemImage: "arrow.up.right.square")
                }
                .fixedSize()
                .accessibilityIdentifier("settings.about.project")
            }
            .padding(.vertical, DesignTokens.Spacing.xs)
        }
        Section {
            HStack(spacing: DesignTokens.Spacing.xl) {
                Text(L10n.string("about.public"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DesignTokens.Spacing.md)
                Menu(L10n.string("about.feedback")) { feedbackLinks }
                    .fixedSize()
                    .accessibilityHint(L10n.string("about.public"))
                    .accessibilityIdentifier("settings.about.feedback")
            }
            .padding(.vertical, DesignTokens.Spacing.xs)
        }
    }

    @ViewBuilder
    var feedbackLinks: some View {
        Link(L10n.string("about.question"), destination: AboutLink.question.url)
        Link(L10n.string("about.feature"), destination: AboutLink.feature.url)
        Link(L10n.string("about.bug"), destination: AboutLink.bug.url)
    }
}
