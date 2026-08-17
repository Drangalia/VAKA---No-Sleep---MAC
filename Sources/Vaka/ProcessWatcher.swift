import Foundation

enum ProcessWatcher {

    enum Result {
        case running
        case notRunning
        /// pgrep itself failed. Distinct from `.notRunning` on purpose: an error
        /// must never be counted as a miss, or a transient failure would disarm
        /// mid-session.
        case unknown(String)
    }

    /// - Parameter exactName: `true` uses `pgrep -x` (exact process name).
    ///   `false` uses `pgrep -f` (full command line), which is measurably unsafe
    ///   for the "claude" pattern on this machine — see AppConfig.
    static func check(pattern: String, exactName: Bool) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = [exactName ? "-x" : "-f", pattern]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return .unknown(error.localizedDescription)
        }
        process.waitUntilExit()

        // pgrep: 0 = matched, 1 = no match, 2 = syntax error, 3 = fatal error.
        switch process.terminationStatus {
        case 0: return .running
        case 1: return .notRunning
        case let status: return .unknown("pgrep exited \(status)")
        }
    }
}
