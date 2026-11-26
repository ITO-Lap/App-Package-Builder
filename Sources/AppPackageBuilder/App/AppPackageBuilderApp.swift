import SwiftUI
import AppKit

/// This target ships as a bare Mach-O executable (via `swift build`/`swift run`),
/// not a signed `.app` bundle with an `Info.plist`. Without one, LaunchServices
/// has no `LSUIElement`/bundle info to infer a UI role from, so the process can
/// come up with an activation policy that never becomes the key window no
/// matter what a run loop does later — `applicationDidFinishLaunching` is the
/// earliest point `NSApp` is guaranteed fully set up to force the correct policy.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        var problems: [String] = []
        if let bootstrapError = AppEnvironment.bootstrap() { problems.append(bootstrapError) }
        problems += AppEnvironment.validateBundle().map(\.message)
        AppEnvironment.logOptionalTools()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        showMainWindow()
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
    private static var mainWindows: [NSWindow] {
        NSApp.windows.filter { $0.canBecomeMain && !($0 is NSPanel) && $0.styleMask.contains(.titled) }
    }

    /// Bring the main window back, deminiaturizing it if it was minimized.
    /// (`makeKeyAndOrderFront` alone does NOT restore a minimized window and
    /// was leaving it stranded off-screen.)
    @objc func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        guard let window = Self.mainWindows.first else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}

@main
struct AppPackageBuilderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings = SettingsStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .frame(minWidth: 1080, minHeight: 700)
                .tint(AppTheme.accent)
                // The "modern AI" theme is a light design (vibrant accent on
                // a light surface); force light appearance so it doesn't
                // flip to the system dark controlBackgroundColor/etc.
                .preferredColorScheme(.light)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandGroup(before: .windowList) {
                Button("Show Main Window") { appDelegate.showMainWindow() }
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
            }
        }
    }
}
