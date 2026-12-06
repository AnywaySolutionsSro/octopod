import MCProtocol
import SwiftUI

/// OPEN1: one slim chip per page the session's agent asked to open, above its approvals.
/// **Open** opens it in this Mac's browser; nothing opens without the click.
struct OpenPageChips: View {
    let model: OpenPagesModel
    let sessionId: String

    var body: some View {
        VStack(spacing: Metrics.xs) {
            ForEach(model.requests(for: sessionId)) { request in
                chip(for: request)
            }
        }
    }

    func chip(for request: OpenPageRequest) -> OpenPageChip {
        OpenPageChip(request: request, onOpen: { model.open(request) }, onDismiss: { model.dismiss(request) })
    }
}

/// The words on an open-page chip.
enum OpenPageText {
    static func title(_ request: OpenPageRequest) -> String {
        "The agent wants to open " + request.shown
    }

    static let dismiss = "Dismiss"
}

struct OpenPageChip: View {
    let request: OpenPageRequest
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: Metrics.sm) {
            Image(systemName: "safari")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.accent)
            Text(verbatim: OpenPageText.title(request))
                .font(Typography.secondary)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(request.url)
            Spacer(minLength: Metrics.sm)
            Button(action: onOpen) {
                PillLabel(title: "Open", symbol: nil, key: nil)
            }
            .buttonStyle(PillStyle(kind: .primary))
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(OpenPageText.dismiss)
            .accessibilityLabel(Text(verbatim: OpenPageText.dismiss))
        }
        .padding(.horizontal, Metrics.md)
        .padding(.vertical, Metrics.xs)
        .flatLayer(RoundedRectangle(cornerRadius: Metrics.layerRadius, style: .continuous), fill: Layers.rail)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: OpenPageText.title(request)))
    }
}
