import SwiftUI

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) { MainActor.assumeIsolated { Manager.shared.terminate() } }
}

@main struct StudioApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        Window("GM550 Audio Studio", id: "main") { MainView(model: .shared) }.defaultSize(width: 900, height: 780)
    }
}
