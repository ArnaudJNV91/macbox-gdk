import SwiftUI
import MacBoxLauncherCore

@main
enum LauncherEntry {
    @MainActor static func main() {
        guard CommandLine.arguments.dropFirst().contains("--headless") else {
            MacBoxLauncherApp.main()
            return
        }
        let app = NSApplication.shared
        guard app.setActivationPolicy(.accessory) else { return }
        let delegate = HeadlessLauncher()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class HeadlessLauncher: NSObject, NSApplicationDelegate {
    private let host = NSHostingController(rootView: MainWindow(model: LiveLauncherModel(), updatesOffscreen: true))
    private let window = NSWindow(
        contentRect: .zero,
        styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
        backing: .buffered, defer: false
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "MacBox Launcher"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        // Keep the surface composited for screencapture, behind normal windows.
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.contentViewController = host
        window.setContentSize(host.view.fittingSize)
        window.center()
        window.orderBack(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard sender.activationPolicy() == .accessory else { return true }
        window.level = .normal
        window.collectionBehavior = []
        window.ignoresMouseEvents = false
        host.rootView.updatesOffscreen = false
        sender.setActivationPolicy(.regular)
        AppIcon.install()
        window.center()
        window.makeKeyAndOrderFront(nil)
        sender.activate()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct MacBoxLauncherApp: App {
    @ViewState private var model = LiveLauncherModel()

    var body: some Scene {
        Window("MacBox Launcher", id: "compact") {
            MainWindow(model: model)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    AppIcon.install()
                    NSApp.activate()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .windowResizability(.contentSize)
    }
}
