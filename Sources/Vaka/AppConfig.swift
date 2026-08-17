import Foundation

/// Tunables, all overridable with `defaults write com.birkirlauf.vaka <key> <value>`
/// so the thresholds and the process pattern can change without a rebuild.
enum AppConfig {
    enum Key {
        static let watchPattern = "VakaWatchPattern"
        static let watchExactName = "VakaWatchExactName"
        static let pollSeconds = "VakaPollSeconds"
        static let missesBeforeDisarm = "VakaMissesBeforeDisarm"
        static let armMinBattery = "VakaArmMinBatteryPercent"
        static let disarmBattery = "VakaDisarmBatteryPercent"
        static let autoEnabled = "VakaAutoEnabled"
        static let autoTargetClamshell = "VakaAutoTargetClamshell"
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            // `claude` is the Claude Code CLI's process name on this machine.
            // Matched with `pgrep -x` (exact process name), NOT `pgrep -f`:
            // -f also matches every Claude Desktop helper process and any shell
            // whose argv happens to contain a `.claude` path. Measured: 13 hits
            // for -f, 1 for -x.
            Key.watchPattern: "claude",
            Key.watchExactName: true,
            Key.pollSeconds: 10.0,
            Key.missesBeforeDisarm: 3,
            Key.armMinBattery: 30,
            Key.disarmBattery: 15,
            Key.autoEnabled: false,
            Key.autoTargetClamshell: true
        ])
    }

    private static var d: UserDefaults { .standard }

    static var watchPattern: String { d.string(forKey: Key.watchPattern) ?? "claude" }
    static var watchExactName: Bool { d.bool(forKey: Key.watchExactName) }
    static var pollSeconds: TimeInterval { max(2, d.double(forKey: Key.pollSeconds)) }
    static var missesBeforeDisarm: Int { max(1, d.integer(forKey: Key.missesBeforeDisarm)) }
    static var armMinBattery: Int { d.integer(forKey: Key.armMinBattery) }
    static var disarmBattery: Int { d.integer(forKey: Key.disarmBattery) }

    static var autoEnabled: Bool {
        get { d.bool(forKey: Key.autoEnabled) }
        set { d.set(newValue, forKey: Key.autoEnabled) }
    }

    static var autoTargetClamshell: Bool { d.bool(forKey: Key.autoTargetClamshell) }
}
