import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct StorageCleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    @StateObject private var docker = DockerModel()

    var body: some Scene {
        WindowGroup("Storage Cleaner") {
            ContentView()
                .environmentObject(model)
                .environmentObject(docker)
                .frame(minWidth: 760, minHeight: 600)
        }
        .windowResizability(.contentMinSize)
    }
}
