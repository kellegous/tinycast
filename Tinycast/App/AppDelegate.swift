import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let aiChatReopenTarget = "AIChatWindow"

    private var terminationRequestInFlight = false

    /// Must land before the first scroll view exists, or the scroller switch shows as a flash.
    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppCore.shared.start(launchedByUser: isUserLaunch)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            AppCore.shared.handleOpenURL(url)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // The Hyper Key's HID-level caps remap outlives the process; give the key back.
        AppCore.shared.prepareForTermination()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // The Dock icon only stands for the open windows, so its Quit closes them, not the agent.
        let activation = AppCore.shared.activationPolicy
        if isQuitFromDock, activation.hasOpenWindows {
            activation.closeAll()
            return .terminateCancel
        }
        guard !terminationRequestInFlight else { return .terminateLater }
        terminationRequestInFlight = true
        Task { @MainActor [weak self] in
            await AppCore.shared.stopDictationForTermination()
            // A 300 ms-debounced draft still has to reach disk, but it can no longer veto the quit.
            await AppCore.shared.flushNotesForTermination()
            self?.terminationRequestInFlight = false
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: keyAEPropData)?.stringValue == Self.aiChatReopenTarget
        {
            #if DEBUG
            WindowFocusTrace.record("handling AI Chat reopen", windowID: AIChatWindowChrome.windowIdentifier)
            #endif
            _ = AppCore.shared.aiChatCoordinator.focusExisting()
            return false
        }
        AppCore.shared.handleReopen()
        return true
    }

    @MainActor
    static func reopenAIChat() {
        let event = NSAppleEventDescriptor(
            eventClass: kCoreEventClass, eventID: kAEReopenApplication,
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: ProcessInfo.processInfo.processIdentifier),
            returnID: Int16(kAutoGenerateReturnID), transactionID: Int32(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: aiChatReopenTarget), forKeyword: keyAEPropData)

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.allowsRunningApplicationSubstitution = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        configuration.appleEvent = event
        #if DEBUG
        WindowFocusTrace.record("requesting AI Chat reopen", windowID: AIChatWindowChrome.windowIdentifier)
        #endif
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
    }

    /// The palette and Settings each close on their own; the agent outlives both.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// ⌘Q and the menu-bar item call `terminate` directly; only an Apple Event names a sender.
    private var isQuitFromDock: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
            event.eventClass == kCoreEventClass, event.eventID == kAEQuitApplication,
            let pid = event.attributeDescriptor(forKeyword: keySenderPIDAttr)?.int32Value
        else { return false }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock"
    }

    /// Only a plain open counts; a login item or a URL open launches with nothing to show.
    private var isUserLaunch: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
            event.eventClass == kCoreEventClass, event.eventID == kAEOpenApplication
        else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
            != keyAELaunchedAsLogInItem
    }
}
