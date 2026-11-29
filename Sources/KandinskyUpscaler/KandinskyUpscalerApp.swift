import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// One copy of the app at a time: a second copy brings the first to the front and quits.
    /// This also makes it safe to clear leftover engine processes at launch.
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        if let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first(where: { $0.processIdentifier != me && !$0.isTerminated }) {
            other.activate()
            exit(0)
        }
    }

    /// Closing the window quits the app, which then stops the engine.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Images opened with the app from Finder (Open With, or dropped on the Dock icon). They are
    /// held until the window's model is connected, since this can arrive before it exists.
    var model: AppModel? {
        didSet {
            if let model, !pendingURLs.isEmpty {
                model.addImages(pendingURLs)
                pendingURLs = []
            }
        }
    }
    private var pendingURLs: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if let model {
            model.addImages(files)
        } else {
            pendingURLs += files
        }
    }
}

@main
struct KandinskyUpscalerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    init() {
        // Always dark, whatever the system setting.
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    }

    var body: some Scene {
        // A single window: no File ▸ New Window.
        Window("Kandinsky Upscaler", id: "main") {
            ContentView(model: model)
                .preferredColorScheme(.dark)
                .onAppear { appDelegate.model = model }
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Images…") { model.chooseImages() }
                    .keyboardShortcut("o")
            }
        }
    }
}
