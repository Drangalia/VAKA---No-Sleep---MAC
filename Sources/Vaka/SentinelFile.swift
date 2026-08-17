import Foundation

/// Crash-recovery marker. `disablesleep 1` persists across reboots, so a SIGKILL
/// while armed would otherwise leave the Mac permanently unable to sleep.
///
/// Ordering matters: the sentinel is written *before* arming and cleared *after*
/// a confirmed disarm. Writing it after a successful arm would leave a window in
/// which the machine is armed with no record of it — the exact state this is
/// meant to prevent. A stale sentinel costs one harmless `disablesleep 0` at the
/// next launch; a missing one costs a flat battery.
enum SentinelFile {
    static let url: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Vaka/armed")

    static func write() {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date())
        let body = "pid=\(ProcessInfo.processInfo.processIdentifier) armed=\(stamp)\n"
        try? Data(body.utf8).write(to: url)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: url)
    }

    static var exists: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    static func read() -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data, as: UTF8.self).trimmed
    }
}
