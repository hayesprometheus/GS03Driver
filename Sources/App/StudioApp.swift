import SwiftUI

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
    func applicationDidFinishLaunching(_ notification: Notification) { Manager.shared.open() }
    func applicationWillTerminate(_ n: Notification) { MainActor.assumeIsolated { Manager.shared.terminate() } }
}

@main struct StudioApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        Window("GM550 Audio Studio", id: "main") { MainView(model: .shared) }.defaultSize(width: 900, height: 780)
        Window("GM550 迷你模式", id: "mini") {
            MiniView(model: .shared)
        }.windowResizability(.contentSize)
        MenuBarExtra("GM550 Audio Studio", systemImage: "waveform") {
            MiniView(model: .shared, menuBar: true)
        }.menuBarExtraStyle(.window)
    }
}
