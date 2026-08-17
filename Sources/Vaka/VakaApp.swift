import SwiftUI

@main
struct VakaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var keeper = SleepKeeper.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent(keeper: keeper)
        } label: {
            Image(systemName: keeper.icon)
        }
        .menuBarExtraStyle(.menu)
    }
}
