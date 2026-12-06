import Foundation

/// The supervisor panel's two-finger swipe (`PanelSwipe`): where it works, and what a
/// committed swipe does.
extension AppModel {
    /// Something covers the window and takes its input: the shortcut overlay, the command
    /// palette or its sheet, the Agents view, New session, Review, a sign-in, "Allow
    /// everything?", a grant sheet, the table view, a Git or MCP sheet. Sheets SwiftUI keeps
    /// in a view's own state are the window's (`PanelSwipeCatcherView.isBlocked`).
    var isModalShown: Bool {
        focusState.showsShortcuts || palette != nil || commandArgument != nil || agentsView.open != nil
            || isComposingSession || review != nil || agents.login != nil || pendingBypassConfirmation != nil
            || grants.sheet != nil || isTableViewOpen || git.sheet != nil || git.preview != nil || mcp.sheet != nil
    }

    /// A swipe may bring the panel out or put it away: it is the ⌘J panel here (no page
    /// embeds a Supervisor conversation: not Home's docked panel, not the Supervisor page's
    /// thread, not a project page's Thread), and nothing modal is open.
    public var canSwipeSupervisorPanel: Bool {
        !isSupervisorEmbedded && !isModalShown
    }

    /// A committed swipe: fingers left (`PanelSwipe.opens`) open the panel as its edge tab
    /// does, with the keyboard in its composer; fingers right close it as its x does.
    func swipeSupervisorPanel(_ action: SwipeAction) {
        guard canSwipeSupervisorPanel else { return }
        if PanelSwipe.opens(action) {
            guard !supervisorPanel.isOpen else { return }
            toggleSupervisorPanel()
        } else {
            closeSupervisorPanel()
        }
    }
}
