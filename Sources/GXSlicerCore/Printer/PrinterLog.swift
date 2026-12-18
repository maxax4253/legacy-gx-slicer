import Foundation

/// A plain record of every conversation with the printer (connect, control taken or refused,
/// control given back, hang-up) and of the app opening and quitting. When the printer says
/// another program has control, this shows what happened before.
public enum PrinterLog {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var url: URL?

    /// Where to write; nil (the default, and in tests) writes nothing.
    public static func use(_ file: URL?) {
        lock.withLock { url = file }
    }

    public static var file: URL? { lock.withLock { url } }

    public static func write(_ line: String) {
        lock.withLock {
            guard let url else { return }
            let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                                    formatOptions: [.withFullDate, .withFullTime, .withFractionalSeconds])
            let text = "\(stamp)  \(line)\n"
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000_000 {
                // Keep the newer half.
                if let data = try? Data(contentsOf: url) {
                    try? data.suffix(500_000).write(to: url)
                }
            }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data(text.utf8))
                try? h.close()
            } else {
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data(text.utf8).write(to: url)
            }
        }
    }
}
