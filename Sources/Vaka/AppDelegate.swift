import AppKit

/// Owns the process-lifetime safety rails: crash recovery on the way in,
/// synchronous disarm on every exit path we can actually intercept.
final class AppDelegate: NSObject, NSApplicationDelegate {

    /// Retained for the lifetime of the process; cancelling them would defeat the point.
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Redundant when LSUIElement is set in Info.plist, but makes the raw
        // binary behave the same as the bundle if someone runs it directly.
        NSApp.setActivationPolicy(.accessory)

        AppConfig.registerDefaults()
        // start() runs crash recovery before it arms anything or starts polling.
        SleepKeeper.shared.start()

        installSignalHandlers()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Must be synchronous — async work will not complete during termination.
        MainActor.assumeIsolated {
            SleepKeeper.shared.emergencyDisarm(reason: "app terminating")
        }
    }

    /// `applicationWillTerminate` does not fire for a bare `kill`, so catch the
    /// signals we can. SIGKILL is uncatchable by design — that is what the
    /// sentinel file in `recoverFromUncleanShutdown()` exists to cover.
    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            // Suppress the default disposition, which would kill us before the
            // dispatch source ever ran.
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    SleepKeeper.shared.emergencyDisarm(reason: "signal \(sig)")
                }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }
}
