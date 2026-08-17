import Foundation

/// Wraps the root-only half of the problem: `pmset -a disablesleep`.
///
/// Reading the value back would ideally be an IOKit call, but
/// `IOPMCopySystemPowerSettings` is not exposed in the public SDK headers, so
/// the readback parses `pmset -g` instead. It is only run on demand, never on
/// the fast poll path.
enum PowerControl {

    enum Failure: Error, CustomStringConvertible {
        /// The `/etc/sudoers.d/vaka` rule is missing or does not cover this command.
        case notAuthorized(String)
        case pmsetFailed(status: Int32, message: String)
        case launchFailed(String)

        var description: String {
            switch self {
            case .notAuthorized:
                return "sudo denied — the /etc/sudoers.d/vaka rule is missing"
            case .pmsetFailed(let status, let message):
                let detail = message.isEmpty ? "" : " — \(message)"
                return "pmset exited \(status)\(detail)"
            case .launchFailed(let message):
                return "could not launch sudo — \(message)"
            }
        }
    }

    /// Root-only. Blocks for the duration of the `pmset` call (tens of ms), which
    /// is what makes it usable from `applicationWillTerminate`.
    @discardableResult
    static func setSleepDisabled(_ disabled: Bool) -> Result<Void, Failure> {
        // -n is non-interactive: without the sudoers rule this fails immediately
        // rather than blocking forever on a password prompt that has no TTY to
        // appear in.
        let run = capture(
            executable: "/usr/bin/sudo",
            arguments: ["-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"]
        )

        switch run {
        case .failure(let error):
            return .failure(.launchFailed(error.message))
        case .success(let result):
            if result.status == 0 { return .success(()) }
            let text = (result.standardError + result.standardOutput).lowercased()
            if text.contains("password is required")
                || text.contains("not allowed")
                || text.contains("may not run")
                || text.contains("sorry") {
                return .failure(.notAuthorized(result.standardError.trimmed))
            }
            return .failure(.pmsetFailed(status: result.status, message: result.standardError.trimmed))
        }
    }

    /// The kernel's actual value, not what we believe we set. `nil` if unreadable.
    static func isSleepDisabled() -> Bool? {
        guard case .success(let result) = capture(executable: "/usr/bin/pmset", arguments: ["-g"]),
              result.status == 0 else { return nil }

        for line in result.standardOutput.split(separator: "\n") {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 2, fields[0] == "SleepDisabled" else { continue }
            return fields[1] == "1"
        }
        return nil
    }

    // MARK: - Subprocess plumbing

    private struct CaptureResult {
        var status: Int32
        var standardOutput: String
        var standardError: String
    }

    private struct LaunchError: Error {
        var message: String
    }

    private static func capture(executable: String, arguments: [String]) -> Result<CaptureResult, LaunchError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return .failure(LaunchError(message: error.localizedDescription))
        }

        // Drain before waiting. Waiting first can deadlock if a child ever fills
        // the 64 KB pipe buffer; readDataToEndOfFile already blocks until EOF.
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return .success(CaptureResult(
            status: process.terminationStatus,
            standardOutput: String(decoding: outData, as: UTF8.self),
            standardError: String(decoding: errData, as: UTF8.self)
        ))
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
