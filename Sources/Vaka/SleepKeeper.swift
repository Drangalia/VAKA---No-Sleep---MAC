import Foundation
import Combine

/// There are two separate sleep behaviours and they need two different mechanisms:
///
/// - **Idle sleep** (no input for N minutes) is blocked by `ProcessInfo.beginActivity`.
///   Unprivileged, instant, no password. This is what `caffeinate` wraps.
/// - **Lid-close / clamshell sleep** is not affected by the above at all. Only
///   `pmset -a disablesleep 1` stops it, and that is root-only.
///
/// `Mode.idleOnly` engages the first. `Mode.clamshell` engages both.
@MainActor
final class SleepKeeper: ObservableObject {

    static let shared = SleepKeeper()

    enum Mode: String {
        case off          // normal power management
        case idleOnly     // display + idle sleep blocked, lid close still sleeps
        case clamshell    // idle blocked AND lid close blocked

        var title: String {
            switch self {
            case .off: return "Off"
            case .idleOnly: return "Keep awake (lid open)"
            case .clamshell: return "Keep awake (lid closed)"
            }
        }
    }

    /// Controls how loudly a state change reports itself. Auto-mode retries every
    /// poll, so its failures stay quiet rather than posting a notification each time.
    private enum Source {
        case manual
        case auto
    }

    @Published private(set) var mode: Mode = .off
    @Published private(set) var lastEvent: String?
    @Published private(set) var battery = BatteryMonitor.Snapshot(percent: nil, onBattery: false)
    @Published private(set) var watchStatus = "not polling"
    /// The kernel's actual SleepDisabled value, so the menu can show truth rather
    /// than what we believe we set. `nil` while unknown.
    @Published private(set) var kernelSleepDisabled: Bool?

    @Published var autoEnabled: Bool {
        didSet {
            guard oldValue != autoEnabled else { return }
            AppConfig.autoEnabled = autoEnabled
            consecutiveMisses = 0
            manuallySuppressed = false
            if !autoEnabled, armedByAuto {
                armedByAuto = false
                apply(.off, source: .auto)
            }
            watchStatus = autoEnabled ? "polling…" : "not polling"
        }
    }

    private var activityToken: NSObjectProtocol?
    private var pollTimer: Timer?
    private var consecutiveMisses = 0
    private var ticks = 0

    /// Only auto-mode disarms what auto-mode armed; a manual arm is never stomped.
    private var armedByAuto = false
    /// Set when the user picks "Off" while the watched process is still running,
    /// so auto-mode does not re-arm two seconds later. Expires when the process does.
    private var manuallySuppressed = false
    private var onBatteryWarned = false

    var icon: String {
        switch mode {
        case .off: return "moon.zzz"
        case .idleOnly: return "cup.and.saucer"
        case .clamshell: return "cup.and.saucer.fill"
        }
    }

    /// True when the kernel disagrees with what Vaka thinks it did.
    var stateMismatch: Bool {
        guard let kernelSleepDisabled else { return false }
        return kernelSleepDisabled != (mode == .clamshell)
    }

    private init() {
        AppConfig.registerDefaults()
        autoEnabled = AppConfig.autoEnabled
    }

    // MARK: - Lifecycle

    func start() {
        Notifier.prepare()
        recoverFromUncleanShutdown()
        battery = BatteryMonitor.snapshot()
        refreshKernelState()
        watchStatus = autoEnabled ? "polling…" : "not polling"

        let timer = Timer.scheduledTimer(withTimeInterval: AppConfig.pollSeconds, repeats: true) { _ in
            MainActor.assumeIsolated { self.tick() }
        }
        timer.tolerance = 1.0
        pollTimer = timer

        applyInitialModeOverride()
    }

    /// Test hook, so the verification checklist can be run without driving the
    /// menu by hand:
    ///   VAKA_INITIAL_MODE=idle dist/Vaka.app/Contents/MacOS/Vaka
    private func applyInitialModeOverride() {
        guard let requested = ProcessInfo.processInfo.environment["VAKA_INITIAL_MODE"] else { return }
        switch requested.lowercased() {
        case "off": break
        case "idle", "idleonly": set(.idleOnly)
        case "clamshell": set(.clamshell)
        default: Log.write("ignoring unknown VAKA_INITIAL_MODE=\(requested)")
        }
    }

    /// `disablesleep 1` survives reboots, so a SIGKILL while armed would leave the
    /// machine permanently unable to sleep. The sentinel is how we notice.
    private func recoverFromUncleanShutdown() {
        guard SentinelFile.exists else { return }
        let detail = SentinelFile.read() ?? "no detail"
        Log.write("sentinel present (\(detail)) — previous run did not disarm cleanly")

        switch PowerControl.setSleepDisabled(false) {
        case .success:
            SentinelFile.clear()
            report("Recovered from an unclean shutdown — system sleep re-enabled.",
                   title: "Recovered from unclean shutdown", notify: true)
        case .failure(let error):
            // Deliberately keep the sentinel so the next launch tries again.
            report("Recovery FAILED (\(error)). Run: sudo pmset -a disablesleep 0",
                   title: "Recovery FAILED", notify: true, critical: true)
        }
        mode = .off
    }

    // MARK: - Public control

    func set(_ newMode: Mode) {
        armedByAuto = false
        if newMode == .off {
            // Only meaningful while auto-mode is watching a live process.
            manuallySuppressed = autoEnabled
        } else {
            manuallySuppressed = false
        }
        apply(newMode, source: .manual)
    }

    /// Synchronous teardown for `applicationWillTerminate` and signal handlers.
    /// Async work would not complete during termination.
    func emergencyDisarm(reason: String) {
        Log.write("emergency disarm (\(reason)), mode=\(mode.rawValue)")
        pollTimer?.invalidate()
        pollTimer = nil
        applyIdleBlock(false)

        guard mode == .clamshell || SentinelFile.exists else { return }
        switch PowerControl.setSleepDisabled(false) {
        case .success:
            SentinelFile.clear()
        case .failure(let error):
            // Nothing else we can do from here; the sentinel survives so the next
            // launch cleans up.
            Log.write("emergency disarm FAILED — \(error). Run: sudo pmset -a disablesleep 0")
        }
        mode = .off
    }

    /// End-to-end check of the sudoers rule. Uses the real command the rule
    /// authorises — `disablesleep 0` — which is why it only runs while disarmed.
    func testSudoAccess() {
        guard mode != .clamshell else {
            report("Disarm first — the test writes disablesleep 0.", title: nil, notify: false)
            return
        }
        switch PowerControl.setSleepDisabled(false) {
        case .success:
            report("sudo rule works — clamshell mode is available.", title: nil, notify: false)
        case .failure(let error):
            report("\(error). See README for the visudo step.", title: nil, notify: false)
        }
        refreshKernelState()
    }

    func refreshKernelState() {
        Task.detached(priority: .utility) {
            let value = PowerControl.isSleepDisabled()
            await MainActor.run { self.kernelSleepDisabled = value }
        }
    }

    // MARK: - Mode application

    @discardableResult
    private func apply(_ newMode: Mode, source: Source) -> Bool {
        guard newMode != mode else { return true }

        if newMode == .clamshell, let refusal = BatteryMonitor.armingRefusal() {
            report(refusal, title: "Clamshell refused", notify: source == .manual)
            return false
        }

        if newMode == .clamshell, mode != .clamshell {
            guard armClamshell(source: source) else { return false }
        } else if newMode != .clamshell, mode == .clamshell {
            guard disarmClamshell() else { return false }
        }

        applyIdleBlock(newMode != .off)
        mode = newMode
        if newMode != .clamshell { onBatteryWarned = false }
        refreshKernelState()
        return true
    }

    /// The unprivileged half. `beginActivity` is the supported public API that
    /// `caffeinate` itself wraps — shelling out to `caffeinate` would spawn a
    /// child that outlives a crashed parent, which is its own bug.
    private func applyIdleBlock(_ enabled: Bool) {
        if enabled, activityToken == nil {
            activityToken = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .idleDisplaySleepDisabled],
                reason: "Vaka: long-running task"
            )
        } else if !enabled, let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    /// The root-only half.
    private func armClamshell(source: Source) -> Bool {
        // Written before the call, not after: see SentinelFile for why the
        // ordering is the safe one.
        SentinelFile.write()
        switch PowerControl.setSleepDisabled(true) {
        case .success:
            return true
        case .failure(let error):
            SentinelFile.clear()   // never armed, so there is nothing to recover
            report("Could not block lid-close sleep: \(error).",
                   title: "Clamshell unavailable", notify: source == .manual)
            return false
        }
    }

    private func disarmClamshell() -> Bool {
        switch PowerControl.setSleepDisabled(false) {
        case .success:
            SentinelFile.clear()
            return true
        case .failure(let error):
            // Keep the sentinel — we are still armed and the next launch must retry.
            report("STILL ARMED, disarm failed (\(error)). Run: sudo pmset -a disablesleep 0",
                   title: "Could not disarm", notify: true, critical: true)
            refreshKernelState()
            return false
        }
    }

    // MARK: - Polling

    private func tick() {
        ticks += 1
        battery = BatteryMonitor.snapshot()
        enforceBatteryPolicy()
        if ticks % 6 == 0 { refreshKernelState() }

        guard autoEnabled else { return }
        let pattern = AppConfig.watchPattern
        let exact = AppConfig.watchExactName
        Task.detached(priority: .utility) {
            let result = ProcessWatcher.check(pattern: pattern, exactName: exact)
            await MainActor.run { self.handleWatch(result, pattern: pattern) }
        }
    }

    private func handleWatch(_ result: ProcessWatcher.Result, pattern: String) {
        switch result {
        case .unknown(let message):
            // Never counted as a miss: a transient pgrep failure must not disarm
            // a live session.
            watchStatus = "watcher error — \(message)"

        case .running:
            consecutiveMisses = 0
            watchStatus = "\(pattern) running"
            guard !manuallySuppressed, mode == .off else { return }

            let wantsClamshell = AppConfig.autoTargetClamshell
            if wantsClamshell, BatteryMonitor.armingRefusal() == nil {
                if apply(.clamshell, source: .auto) { armedByAuto = true }
            } else if apply(.idleOnly, source: .auto) {
                armedByAuto = true
                if wantsClamshell {
                    // Idle blocking needs no privileges and no battery headroom,
                    // so it is still worth having when clamshell is unavailable.
                    // Quiet by design: auto-mode retries every poll and a banner
                    // per poll would be unusable.
                    report("Auto-armed lid-open only — "
                           + (BatteryMonitor.armingRefusal() ?? "clamshell unavailable"),
                           title: nil, notify: false)
                }
            }

        case .notRunning:
            watchStatus = "\(pattern) not running"
            manuallySuppressed = false
            guard armedByAuto else {
                consecutiveMisses = 0
                return
            }
            // Hysteresis: Claude Code between turns may briefly not match, and
            // disarming there would sleep the machine mid-session.
            consecutiveMisses += 1
            let needed = AppConfig.missesBeforeDisarm
            watchStatus = "\(pattern) not running (\(consecutiveMisses)/\(needed))"
            if consecutiveMisses >= needed {
                consecutiveMisses = 0
                armedByAuto = false
                apply(.off, source: .auto)
            }
        }
    }

    private func enforceBatteryPolicy() {
        guard mode == .clamshell else {
            onBatteryWarned = false
            return
        }

        if let reason = BatteryMonitor.shouldForceDisarm() {
            armedByAuto = false
            apply(.off, source: .auto)
            // Re-arming is blocked by the higher arm threshold until the machine
            // is back on AC or charged past it, so no extra suppression flag.
            report(reason, title: "Disarmed — battery low", notify: true, critical: true)
            return
        }

        if battery.onBattery, !onBatteryWarned {
            onBatteryWarned = true
            let charge = battery.percent.map { "\($0)%" } ?? "unknown charge"
            report("On battery (\(charge)) while holding the lid-close block. "
                   + "Vaka disarms at \(AppConfig.disarmBattery)%.",
                   title: "Running on battery", notify: true)
        } else if !battery.onBattery {
            onBatteryWarned = false
        }
    }

    // MARK: - Reporting

    /// Every message lands in the menu and the log even when notifications are
    /// unavailable, so nothing is ever silent.
    private func report(_ message: String, title: String?, notify: Bool, critical: Bool = false) {
        lastEvent = message
        if notify, let title {
            Notifier.post(title: title, body: message, critical: critical)
        } else {
            Log.write(message)
        }
    }
}
