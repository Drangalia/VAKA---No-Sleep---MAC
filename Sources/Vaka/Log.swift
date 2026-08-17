import Foundation

/// `NSLog` treats its first argument as a printf format string, so passing an
/// interpolated Swift string directly lets any `%` in the data be read as a
/// format specifier — which mangles battery percentages ("30%" printed as "300r")
/// and, worse, walks off the end of the argument list. Everything goes through
/// here so the message is always an argument, never the format.
///
/// Lines are also appended to a file, because a `LSUIElement` app launched from
/// the Finder has nowhere to put stderr where anyone would find it.
enum Log {

    static let fileURL: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Vaka/vaka.log")

    private static let queue = DispatchQueue(label: "com.birkirlauf.vaka.log")
    private static let maxBytes = 256 * 1024

    static func write(_ message: String) {
        let line = "Vaka: " + message
        NSLog("%@", line)

        let stamped = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        queue.async { append(stamped) }
    }

    private static func append(_ text: String) {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        if let size = try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int,
           size > maxBytes {
            try? FileManager.default.removeItem(at: fileURL)
        }

        guard let data = text.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL)
        }
    }
}
