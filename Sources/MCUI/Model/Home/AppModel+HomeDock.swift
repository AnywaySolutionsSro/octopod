import Foundation
import MCProtocol

/// Home docks the supervisor panel on its right: the same global thread as the ⌘J panel,
/// about Home. While docked the thread is subscribed even with the ⌘J panel closed, and the
/// ⌘J panel is not drawn on Home (no second copy). In a narrow window Home shows the usual
/// edge tab and panel instead (`dockFits`).
extension AppModel {
    /// The docked panel is on screen: Home shows, and its window is wide enough; or the
    /// Supervisor page shows, whose thread column it is at every width.
    public var isSupervisorDocked: Bool {
        (isShowingHome && supervisorPanel.dockFits) || isShowingSupervisorPage || usesSharedAlfred
    }

    var offersSharedAlfred: Bool {
        projectPage != nil && hostFeatures.contains(.developmentManager)
    }

    var usesSharedAlfred: Bool {
        offersSharedAlfred && projectPage?.showsProjectThread == false
    }

    func chooseProjectThread(_ local: Bool) {
        guard offersSharedAlfred, let page = projectPage, page.showsProjectThread != local else { return }
        page.showsProjectThread = local
        supervisorDockChanged()
    }

    func focusProjectAssistant() {
        if usesSharedAlfred {
            supervisorPanel.isFocused = true
        } else {
            projectPage?.focusComposer()
        }
    }

    /// A page embeds a Supervisor conversation of its own: the docked panel (Home, the
    /// Supervisor page) or a project page, whose Thread is docked on every tab. The ⌘J panel
    /// is not drawn there and its swipe is off (`drawsSupervisorPanel`, `canSwipeSupervisorPanel`);
    /// ⌘J moves the keyboard into the embedded thread's composer instead.
    public var isSupervisorEmbedded: Bool {
        isSupervisorDocked || isShowingProject
    }

    /// The window draws the ⌘J panel (or its edge tab) over the content. Not where a
    /// Supervisor conversation is embedded, nor on Home, which draws it itself when narrow.
    public var drawsSupervisorPanel: Bool {
        !isSupervisorEmbedded && !isShowingHome
    }

    /// The global thread's composer is on screen: docked, or the ⌘J panel open where it is drawn.
    var supervisorPanelShows: Bool {
        isSupervisorDocked || (supervisorPanel.isOpen && !isShowingProject)
    }

    /// The thread is wanted: the ⌘J panel is open, or the docked one shows.
    var wantsSupervisorThread: Bool {
        supervisorPanel.isOpen || isSupervisorDocked
    }

    /// Home reports whether its window fits the docked panel.
    public func setHomeDockFits(_ fits: Bool) {
        guard supervisorPanel.dockFits != fits else { return }
        supervisorPanel.dockFits = fits
        supervisorDockChanged()
    }

    /// Something that docks or undocks the panel changed (the area, a project page, the
    /// window's width): subscribe or unsubscribe, and drop the keyboard of a panel that went
    /// away. A ⌘J panel left open under a project page stays open, hidden, for when the page goes.
    func supervisorDockChanged() {
        if !supervisorPanelShows, supervisorPanel.isFocused {
            supervisorPanel.isFocused = false
            blurToken += 1
        }
        syncSupervisorSubscription()
    }

    /// Asks the host for the thread when it becomes wanted and closes it when it no longer is,
    /// each once; while offline only the wish is noted (`resubscribeSupervisorPanel` sends it).
    func syncSupervisorSubscription() {
        let wanted = wantsSupervisorThread
        guard wanted != supervisorPanel.isSubscribed else { return }
        supervisorPanel.isSubscribed = wanted
        if connection == .connected {
            onSend(wanted ? .openSupervisor : .closeSupervisor)
        }
    }

    /// ⌘J on Home: the docked composer takes the keyboard, or gives it back to the window.
    func toggleDockedSupervisorFocus() {
        if supervisorPanel.isFocused {
            leaveDockedSupervisor()
        } else {
            supervisorPanel.isFocused = true
        }
    }

    /// Escape in the docked composer: the panel stays, the window takes the keyboard back.
    public func leaveDockedSupervisor() {
        supervisorPanel.askedFrom = nil
        guard supervisorPanel.isFocused else { return }
        supervisorPanel.isFocused = false
        blurToken += 1
    }
}
