import Foundation

/// ⌥⌘A (ART2): the open session's Artifacts panel, the sheet the header's "…" menu opens
/// (`SessionMoreButton`). Pressed again, or with the panel open, it closes.
extension AppModel {
    @discardableResult
    public func toggleArtifactsPanel() -> Bool {
        guard artifacts.panelSessionId == nil else {
            artifacts.panelSessionId = nil
            return true
        }
        guard isShowingSession, let session = selectedSession, !hasOpenSheet else { return false }
        closePalette()
        artifacts.panelSessionId = session.id
        return true
    }
}
