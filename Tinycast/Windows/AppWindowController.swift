import AppKit
import SwiftUI
#if DEBUG
import OSLog
#endif

private final class AppWindow: NSWindow {
    var closesOnEscape = false

    override func cancelOperation(_ sender: Any?) {
        if closesOnEscape { close() } else { super.cancelOperation(sender) }
    }
}

/// Built on first show, torn down on close so its SwiftUI tree deallocates. Never quits the app.
@MainActor
final class AppWindowController: NSObject, NSWindowDelegate {
    private let title: String
    private let contentSize: CGSize
    private let minimumSize: CGSize
    private let isResizable: Bool
    private let autosaveName: String?
    private let activation: ActivationPolicy?
    private let closesOnEscape: Bool
    private let ordersFrontWhenInactive: Bool
    private let onClose: (() -> Void)?
    private var window: NSWindow?
    /// Rebuilt with the window, so a chrome's state never outlives the window it decorated.
    private var chrome: WindowChrome?

    /// The opening size is also the resize floor unless a smaller `minimumSize` is named.
    init(
        title: String, contentSize: CGSize, minimumSize: CGSize? = nil, resizable: Bool = false,
        autosaveName: String? = nil, activation: ActivationPolicy?, closesOnEscape: Bool = false,
        ordersFrontWhenInactive: Bool = false, onClose: (() -> Void)? = nil
    ) {
        self.title = title
        self.contentSize = contentSize
        self.minimumSize = minimumSize ?? contentSize
        self.isResizable = resizable
        self.autosaveName = autosaveName
        self.activation = activation
        self.closesOnEscape = closesOnEscape
        self.ordersFrontWhenInactive = ordersFrontWhenInactive
        self.onClose = onClose
    }

    /// Returns `true` when a window was built, `false` when an already-open one was re-raised.
    @discardableResult
    func show<Content: View>(
        chrome: WindowChrome? = nil, orderFront: Bool = true, @ViewBuilder content: () -> Content
    ) -> Bool {
        let root = content()
        return show(chrome: chrome, orderFront: orderFront) {
            let hosting = NSHostingController(rootView: root.motionScope())
            // Keep the window's size authoritative: an unconstrained fill would drive the frame.
            hosting.sizingOptions = []
            return hosting
        }
    }

    /// A prebuilt controller; Settings needs one to bridge its SwiftUI toolbar into the window.
    @discardableResult
    func show(
        chrome: WindowChrome? = nil, orderFront: Bool = true, contentViewController: () -> NSViewController
    ) -> Bool {
        if let window {
            if orderFront { raise(window) }
            return false
        }
        activation?.windowWillOpen()
        let window = makeWindow(content: contentViewController(), chrome: chrome)
        self.chrome = chrome
        self.window = window
        activation?.windowDidOpen(window)
        if orderFront { raise(window) }
        return true
    }

    /// Re-raise an open window without rebuilding it; `false` when none is open.
    @discardableResult
    func focus() -> Bool {
        guard let window else { return false }
        raise(window)
        return true
    }

    func close() {
        window?.close()
    }

    /// The title bar sits inside the frame but outside the layout area, so it is added back.
    func fitContent(width: CGFloat, height: CGFloat) {
        guard let window else { return }
        let titlebar = window.frame.height - window.contentLayoutRect.height
        let size = CGSize(width: width, height: height + titlebar)
        guard window.contentMinSize != size else { return }
        let top = window.frame.maxY
        window.contentMinSize = size
        window.setContentSize(size)
        var frame = window.frame
        frame.origin.y = top - frame.height
        window.setFrame(frame, display: true, animate: false)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard let window else { return }
        self.window = nil
        self.chrome = nil
        activation?.windowDidClose(window)
        onClose?()
    }

    // MARK: - Private

    private func makeWindow(content: NSViewController, chrome: WindowChrome?) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if isResizable { style.insert(.resizable) }
        let window = AppWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.closesOnEscape = closesOnEscape
        // Edge-to-edge under a transparent titlebar, so it reads as one surface.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        // AppKit would otherwise resurrect the window at launch, before anything is wired up.
        window.isRestorable = false
        window.contentMinSize = minimumSize
        window.delegate = self
        // Before the content: a bridged SwiftUI toolbar restores the title flags it mounted over.
        chrome?.install(in: window)

        window.contentViewController = content
        // `contentViewController` resets the frame to the controller's fitting size.
        window.setContentSize(contentSize)

        if let autosaveName {
            window.setFrameAutosaveName(autosaveName)
            if !window.setFrameUsingName(autosaveName) { window.center() }
        } else {
            window.center()
        }
        return window
    }

    private func raise(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        #if DEBUG
        let traceID = ordersFrontWhenInactive ? window.identifier : nil
        if let traceID { WindowFocusTrace.record("before activate", windowID: traceID) }
        #endif
        NSApp.activate()
        #if DEBUG
        if let traceID { WindowFocusTrace.record("after activate", windowID: traceID) }
        #endif
        window.makeKeyAndOrderFront(nil)
        #if DEBUG
        if let traceID { WindowFocusTrace.record("after first raise", windowID: traceID) }
        #endif
        // `NSApp.activate` is async, so re-assert next turn — never onto a window closed since.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window, !window.isMiniaturized else {
                return
            }
            window.makeKeyAndOrderFront(nil)
            #if DEBUG
            if let traceID { WindowFocusTrace.record("after deferred raise", windowID: traceID) }
            #endif
            if self.ordersFrontWhenInactive, !NSApp.isActive {
                window.orderFrontRegardless()
                #if DEBUG
                if let traceID { WindowFocusTrace.record("after orderFrontRegardless", windowID: traceID) }
                #endif
            }
        }
    }
}

#if DEBUG
@MainActor
enum WindowFocusTrace {
    private static let logger = Logger(subsystem: "com.tinycast", category: "WindowFocus")

    static func begin(windowID: NSUserInterfaceItemIdentifier) {
        let center = NotificationCenter.default
        let names = [
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
        ]
        let observations = names.map { name in
            let token = center.addObserver(forName: name, object: nil, queue: .main) { event in
                let eventWindow = event.object as? NSWindow
                MainActor.assumeIsolated {
                    if let eventWindow, eventWindow.identifier != windowID { return }
                    record(name.rawValue, windowID: windowID)
                }
            }
            return NotificationToken(token, center: center)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(1)) {
            withExtendedLifetime(observations) { record("one second after launch", windowID: windowID) }
        }
    }

    static func record(_ event: String, windowID: NSUserInterfaceItemIdentifier) {
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
        let window = NSApp.windows.first { $0.identifier == windowID }
        let responder = window?.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
        let keyWindow = NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none"
        let key = window?.isKeyWindow ?? false
        let visible = window?.isVisible ?? false
        let onActiveSpace = window?.isOnActiveSpace ?? false
        let policy = NSApp.activationPolicy().rawValue
        logger.notice(
            """
            \(event, privacy: .public) frontmost=\(frontmost, privacy: .public) active=\(NSApp.isActive) \
            policy=\(policy) window=\(window != nil) key=\(key) visible=\(visible) activeSpace=\(onActiveSpace) \
            keyWindow=\(keyWindow, privacy: .public) responder=\(responder, privacy: .public)
            """)
    }
}
#endif
