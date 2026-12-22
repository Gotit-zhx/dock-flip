import CoreGraphics
import SwiftUI

/// Single source of truth for DockFlip visual design tokens (spacing, rows, radii, animation, opacity, windows).
enum DesignTokens {
    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let standard: CGFloat = 10
        static let lg: CGFloat = 12
        static let xl: CGFloat = 14
        static let xxl: CGFloat = 16
        static let section: CGFloat = 20
    }

    enum Row {
        static let iconSize: CGFloat = 22
        static let iconSpacing: CGFloat = 10
        static let indent: CGFloat = 32
        static let verticalPadding: CGFloat = 2
        static let minHeight: CGFloat = 34
    }

    enum Radius {
        static let control: CGFloat = 8
        static let card: CGFloat = 10
        static let sheet: CGFloat = 12
        static let panel: CGFloat = 16

        static func shape(_ radius: CGFloat) -> RoundedRectangle {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
        }
    }

    enum Animation {
        static let fast: Double = 0.12
        static let quick: Double = 0.14
        static let standard: Double = 0.16
        static let smooth: Double = 0.18
    }

    enum Opacity {
        static let subtleBorder: Double = 0.12
        static let highContrastBorder: Double = 0.5
        static let dragDim: Double = 0.38
        static let highlight: Double = 0.13
    }

    enum Window {
        static let settingsDefaultWidth: CGFloat = 620
        static let settingsMinWidth: CGFloat = 580
        static let settingsMinHeight: CGFloat = 160
        static let settingsMaxAutoHeight: CGFloat = 580
        static let onboardingWidth: CGFloat = 424
        static let onboardingHeight: CGFloat = 386
    }
}
