import SwiftUI
import AppKit

/// This target ships as a bare Mach-O executable (via `swift build`/`swift run`),
/// not a signed `.app` bundle with an `Info.plist`. Without one, LaunchServices
/// has no `LSUIElement`/bundle info to infer a UI role from, so the process can
/// come up with an activation policy that never becomes the key window no
/// matter what a run loop does later — `applicationDidFinishLaunching` is the
/// earliest point `NSApp` is guaranteed fully set up to force the correct policy.
/// Names of jobs currently running, kept by RootView so quitting can warn first.
@MainActor
enum ActiveJobs {
    static var names: [String] = []
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var activationObserver: NSObjectProtocol?

    /// Quitting (including the red window button) while a package build runs
    /// would silently kill it, so ask first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = MainActor.assumeIsolated { ActiveJobs.names }
        guard !running.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "A packaging job is still running"
        alert.informativeText = "Quitting now will stop: \(running.joined(separator: ", ")). The partially built package will be incomplete."
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Quit and Stop")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        var problems: [String] = []
        if let bootstrapError = AppEnvironment.bootstrap() { problems.append(bootstrapError) }
        problems += AppEnvironment.validateBundle().map(\.message)
        AppEnvironment.logOptionalTools()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        showMainWindow()
        CursorAssist.install()

        // A bare executable run with `swift run` does not always receive the
        // Dock's "reopen" event for a minimized window. Becoming active is the
        // one signal that always arrives when the Dock icon is clicked, so
        // restore a minimized window then as well.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.restoreMinimizedWindow()
        }

        if !problems.isEmpty {
            DispatchQueue.main.async { AppEnvironment.presentStartupProblems(problems) }
        }
    }

    // Window-control semantics (standard macOS):
    //   red    → close the window and quit (single-window tool; no orphaned windowless process)
    //   yellow → minimize to the Dock; restored by clicking the Dock icon, the
    //            Dock thumbnail, or Window ▸ Show Main Window (⌘0)
    //   green  → full screen / zoom
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Dock-icon click. Returning false tells AppKit/SwiftUI we've handled it,
    /// so it doesn't try to spawn a second WindowGroup window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    /// The app's user-facing windows — excludes panels, menus, popovers and
    /// SwiftUI's internal helper windows that also live in `NSApp.windows`.
    /// A minimized window is included even when `canBecomeMain` reports false
    /// for it, which would otherwise hide exactly the window we need to restore.
    private static var mainWindows: [NSWindow] {
        NSApp.windows.filter { window in
            !(window is NSPanel)
                && window.styleMask.contains(.titled)
                && window.contentView != nil
                && (window.canBecomeMain || window.isMiniaturized)
        }
    }

    /// Restores a minimized main window without re-activating the app, so it
    /// is safe to call from the activation notification.
    func restoreMinimizedWindow() {
        guard let window = Self.mainWindows.first(where: { $0.isMiniaturized }) else { return }
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
    }

    /// Bring the main window back, deminiaturizing it if it was minimized.
    /// (`makeKeyAndOrderFront` alone does NOT restore a minimized window and
    /// was leaving it stranded off-screen.)
    @objc func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        guard let window = Self.mainWindows.first(where: { $0.isMiniaturized }) ?? Self.mainWindows.first else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}

@main
struct AppPackageBuilderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings = SettingsStore()
    @AppStorage("appTheme") private var themeRaw = ThemeChoice.aurora.rawValue

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .frame(minWidth: 1080, minHeight: 700)
                .tint(AppTheme.accent)
                // Aurora, Ocean and Sunset are light designs; Midnight is dark.
                // The scheme is forced so the app does not follow the system.
                .preferredColorScheme((ThemeChoice(rawValue: themeRaw) ?? .aurora).colorScheme)
        }
        .windowResizability(.contentSize)

        Window("\(AppInfo.name) Help", id: "help") {
            HelpView()
                .environmentObject(settings)
                .tint(AppTheme.accent)
        }
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandGroup(replacing: .appInfo) {
                Button("About App Package Builder") {
                    NSApp.orderFrontStandardAboutPanel(options: [
                        .credits: NSAttributedString(string: "Developed by \(AppInfo.developer)\n\(AppInfo.developerEmail)"),
                    ])
                }
            }
            CommandGroup(replacing: .help) { HelpMenuButton() }
            CommandGroup(before: .windowList) {
                Button("Show Main Window") { appDelegate.showMainWindow() }
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
            }
        }
    }
}

private struct HelpMenuButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("\(AppInfo.name) Help & User Guide") { openWindow(id: "help") }
            .keyboardShortcut("?", modifiers: .command)
    }
}
