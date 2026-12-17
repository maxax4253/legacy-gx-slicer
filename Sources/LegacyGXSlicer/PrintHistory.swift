import Foundation
import GXSlicerCore

/// One print this app started: what, when, how it ended, and (for the latest ones) the exact
/// file, so it can be printed again just as it was.
struct HistoryEntry: Codable, Identifiable, Equatable {
    enum Outcome: String, Codable {
        case printing, finished, cancelled
        /// The app lost track (closed, or the printer was switched off) before it ended.
        case unknown

        var title: String {
            switch self {
            case .printing: "Printing"
            case .finished: "Finished"
            case .cancelled: "Cancelled"
            case .unknown: "Ended (not seen)"
            }
        }
        var symbol: String {
            switch self {
            case .printing: "printer.fill"
            case .finished: "checkmark.circle.fill"
            case .cancelled: "xmark.circle.fill"
            case .unknown: "questionmark.circle"
            }
        }
    }

    var id = UUID()
    var name: String
    var started: Date
    var ended: Date?
    var outcome: Outcome = .printing
    var printer: String
    /// The slicer's estimate, in seconds.
    var estimate: Int?
    var filamentMM: Int?
    var grams: Double?
    /// The settings it was sliced with, when this app sliced it.
    var settings: PrintSettings?
    /// Models that had settings of their own, by name.
    var modelSettings: [ModelSettingsRecord]?
    /// The stored copy of the .gx, in the history folder. nil once cleared to save space, or
    /// for files already on the printer.
    var fileName: String?

    var duration: TimeInterval? { ended.map { $0.timeIntervalSince(started) } }
}

/// One model's own settings in a past print.
struct ModelSettingsRecord: Codable, Equatable {
    var name: String
    var overrides: ModelOverrides
    var supports: Bool?
}

/// Keeps the history in Application Support/Legacy GX Slicer.
enum PrintHistory {
    /// The newest prints keep their .gx; older ones keep only their record.
    static let filesKept = 30
    static let entriesKept = 500

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Legacy GX Slicer/History", isDirectory: true)
    }
    private static var listURL: URL { folder.appendingPathComponent("history.json") }

    static func load() -> [HistoryEntry] {
        guard let d = try? Data(contentsOf: listURL),
              let list = try? JSONDecoder.iso.decode([HistoryEntry].self, from: d) else { return [] }
        return list
    }

    static func save(_ list: [HistoryEntry]) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let d = try? JSONEncoder.iso.encode(list) { try? d.write(to: listURL, options: .atomic) }
    }

    static func url(of e: HistoryEntry) -> URL? {
        guard let f = e.fileName else { return nil }
        let u = folder.appendingPathComponent(f)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// Stores a copy of the file and returns its name in the folder.
    static func store(_ gx: Data, id: UUID) -> String? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(id.uuidString).gx"
        do { try gx.write(to: folder.appendingPathComponent(name), options: .atomic); return name } catch { return nil }
    }

    /// Drops stored files past the newest `filesKept`, and records past `entriesKept`.
    static func trim(_ list: inout [HistoryEntry]) {
        if list.count > entriesKept {
            for e in list[entriesKept...] { remove(fileOf: e) }
            list.removeLast(list.count - entriesKept)
        }
        var kept = 0
        for i in list.indices where list[i].fileName != nil {
            kept += 1
            if kept > filesKept {
                remove(fileOf: list[i])
                list[i].fileName = nil
            }
        }
    }

    static func remove(fileOf e: HistoryEntry) {
        if let u = url(of: e) { try? FileManager.default.removeItem(at: u) }
    }
}

extension JSONEncoder {
    static let iso: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
}
extension JSONDecoder {
    static let iso: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
