import Foundation
import IOKit.ps

/// Clamshell mode on battery is how you get a dead machine, so arming is gated
/// on charge level and power source.
enum BatteryMonitor {

    struct Snapshot {
        /// `nil` on a Mac with no internal battery.
        var percent: Int?
        var onBattery: Bool

        var summary: String {
            guard let percent else { return onBattery ? "on battery" : "on AC power" }
            return "\(percent)% \(onBattery ? "on battery" : "on AC power")"
        }
    }

    static func snapshot() -> Snapshot {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return Snapshot(percent: nil, onBattery: false)
        }

        let providing = IOPSGetProvidingPowerSourceType(blob)?.takeRetainedValue() as String?
        let onBattery = (providing == kIOPSBatteryPowerValue)

        guard let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
              let description = sources.first.flatMap({
                  IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any]
              }),
              let current = description[kIOPSCurrentCapacityKey] as? Int,
              let maximum = description[kIOPSMaxCapacityKey] as? Int,
              maximum > 0
        else {
            // Desktop Mac, or the power source list is unreadable. Treat as AC.
            return Snapshot(percent: nil, onBattery: onBattery)
        }

        return Snapshot(percent: current * 100 / maximum, onBattery: onBattery)
    }

    /// Refuses only when we are genuinely on battery and low. A machine on AC,
    /// or with no battery at all, is never blocked.
    static func armingRefusal() -> String? {
        let snapshot = snapshot()
        guard snapshot.onBattery, let percent = snapshot.percent else { return nil }
        let threshold = AppConfig.armMinBattery
        guard percent < threshold else { return nil }
        return "Battery is \(percent)% (on battery). Clamshell needs \(threshold)% or AC power."
    }

    /// The hard floor that disarms an already-armed session.
    static func shouldForceDisarm() -> String? {
        let snapshot = snapshot()
        guard snapshot.onBattery, let percent = snapshot.percent else { return nil }
        let threshold = AppConfig.disarmBattery
        guard percent < threshold else { return nil }
        return "Battery fell to \(percent)% — sleep prevention disarmed."
    }
}
