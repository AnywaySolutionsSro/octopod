import SwiftUI

/// Which project a session belongs to, then the session: the project's badge, its name, a dot
/// and the session's name, on one line. Where room runs short the session's name gives way
/// first, so the project is never cut before it (HOME1). Home's session lines and the
/// decision and question cards use it, so the project sits in the same place on each.
struct SessionProjectLabel: View {
    enum Size {
        /// Cards and Home's session lines.
        case regular
        /// A card's quiet header line (a question's source).
        case compact

        var badge: CGFloat {
            self == .regular ? 16 : 14
        }

        var projectFont: Font {
            self == .regular ? Typography.bodyEmphasis : Typography.small.weight(.semibold)
        }
    }

    let logos: ProjectLogos
    let projectPath: String
    /// Already sanitized.
    let projectName: String
    /// Already sanitized.
    let sessionName: String
    let sessionFont: Font
    var sessionTruncation: Text.TruncationMode = .tail
    var size: Size = .regular

    var body: some View {
        HStack(spacing: Metrics.sm) {
            ProjectBadge(logos: logos, projectPath: projectPath, name: projectName, size: size.badge)
            Text(verbatim: projectName)
                .font(size.projectFont)
                .foregroundStyle(Palette.textPrimary)
                .layoutPriority(1)
            Text(verbatim: "·")
                .foregroundStyle(Palette.textTertiary)
                .layoutPriority(1)
            Text(verbatim: sessionName)
                .font(sessionFont)
                .foregroundStyle(Palette.textSecondary)
                .truncationMode(sessionTruncation)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}
