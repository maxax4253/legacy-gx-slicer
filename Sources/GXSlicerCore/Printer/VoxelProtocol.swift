import Foundation

/// The Voxel's TCP protocol on port 8899, as used by reference/voxel_app.py
/// (status, upload and start confirmed on a real printer; pause, resume and cancel not yet).
///
/// - Every command is sent as `~CMD\r\n`; the reply ends with a line that is just `ok`.
/// - A conversation starts with `M601 S1` (take control) and ends with `M602` (release).
/// - Upload: `M28 <size> 0:/user/<name>`, then 4096-byte blocks, each preceded by a 16-byte
///   header (5A 5A A5 A5, block number, block length, CRC-32 of the block, all big-endian)
///   and zero-padded to 4096. The printer answers each block. Then `M29`.
/// - Start a stored file: `M23 0:/user/<name>`. Pause `M25`, resume `M24`, cancel `M26`.
/// - Status: `M119` (state), `M105` (temperatures), `M27` (progress).
public enum VoxelProtocol {
    public static let port: UInt16 = 8899
    public static let blockSize = 4096
    public static let blockMagic: [UInt8] = [0x5A, 0x5A, 0xA5, 0xA5]

    public static func command(_ text: String) -> Data { Data("~\(text)\r\n".utf8) }

    /// True once `reply` contains a line that is exactly "ok" (what voxel_app.py waits for).
    public static func isComplete(_ reply: String) -> Bool {
        lf(reply).firstMatch(of: /(^|\n)ok\n/) != nil
    }

    /// Swift treats "\r\n" as one Character, which regexes for "\n" don't see. Use plain "\n".
    static func lf(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// The printer said ok and nothing that looks like a refusal.
    public static func isSuccess(_ reply: String) -> Bool {
        let t = lf(reply).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.firstMatch(of: /(^|\n)ok$/) != nil && t.range(of: "error|failed", options: [.regularExpression, .caseInsensitive]) == nil
    }

    /// One upload block: header plus the data padded to 4096 bytes.
    public static func block(_ index: Int, _ chunk: Data) -> Data {
        precondition(chunk.count <= blockSize)
        var d = Data(blockMagic)
        for v in [UInt32(index), UInt32(chunk.count), CRC32.checksum(chunk)] {
            withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) }
        }
        d.append(chunk)
        if chunk.count < blockSize { d.append(Data(count: blockSize - chunk.count)) }
        return d
    }

    /// Only letters, digits, dot, dash and underscore, like voxel_app.py.
    /// A stored file's name can go in an M23 command as it is: no line breaks, no "~" (which
    /// starts a command), no folders, and a print file's ending.
    public static func isSendableStoredName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return !name.isEmpty && name.count <= 120
            && !name.contains(where: { $0.isNewline || $0 == "~" || $0 == "/" || $0 == "\\" || ($0.asciiValue.map { $0 < 0x20 } ?? false) })
            && (lower.hasSuffix(".gx") || lower.hasSuffix(".g") || lower.hasSuffix(".gcode"))
    }

    public static func safeFileName(_ name: String) -> String {
        var s = String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) ? $0 : "_" })
        if !s.lowercased().hasSuffix(".gx") { s += ".gx" }
        return String(s.suffix(60))
    }
}

// MARK: - Machine info

/// What the printer says about itself in reply to M115 (read-only): its type and the name set
/// on the printer, e.g. "Machine Type: …" / "Machine Name: …".
public struct MachineInfo: Equatable, Sendable {
    public var type: String?
    public var name: String?
    public var firmware: String?
    public var raw: String

    /// nil if the reply doesn't look like a printer's.
    public static func parse(_ reply: String) -> MachineInfo? {
        func field(_ key: String) -> String? {
            for line in reply.split(whereSeparator: \.isNewline) {
                let l = line.trimmingCharacters(in: .whitespaces)
                if l.lowercased().hasPrefix(key.lowercased() + ":") {
                    let v = l.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
                    return v.isEmpty ? nil : v
                }
            }
            return nil
        }
        let info = MachineInfo(type: field("Machine Type"), name: field("Machine Name"),
                               firmware: field("Firmware"), raw: reply)
        return info.type == nil && info.name == nil ? nil : info
    }

    /// The printer's own name if it has one, else its type.
    public var displayName: String { name ?? type ?? "Printer" }
}

// MARK: - Status

public struct PrinterStatus: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case ready, heating, printing, paused, completed, busy, unknown(String)

        public var title: String {
            switch self {
            case .ready: "Ready"
            case .heating: "Heating"
            case .printing: "Printing"
            case .paused: "Paused"
            case .completed: "Finished"
            case .busy: "Busy"
            case .unknown(let s): s.isEmpty ? "Unknown" : s.capitalized
            }
        }
    }

    public var state: State = .unknown("")
    public var nozzle: Double?
    public var nozzleTarget: Double?
    public var bed: Double?
    public var bedTarget: Double?
    public var bytesDone: Int?
    public var bytesTotal: Int?
    public var layer: Int?
    public var layerTotal: Int?
    public var currentFile: String?
    public var raw = ""

    public init() {}

    public var progress: Double? {
        guard let d = bytesDone, let t = bytesTotal, t > 0 else { return nil }
        return min(max(Double(d) / Double(t), 0), 1)
    }

    /// Parses the three status replies. The patterns accept the formats reported for
    /// Flashforge Adventurer 3 firmware and ignore anything they don't recognise, so an
    /// unexpected reply shows as "Unknown" instead of breaking anything.
    /// (Exact Voxel reply text is on the real-printer checklist.)
    public static func parse(m119: String, m105: String, m27: String) -> PrinterStatus {
        var s = PrinterStatus()
        let m119 = VoxelProtocol.lf(m119), m105 = VoxelProtocol.lf(m105), m27 = VoxelProtocol.lf(m27)
        s.raw = [m119, m105, m27].joined(separator: "\n\n")

        let machine = m119.firstMatch(of: /MachineStatus:\s*([A-Z_]+)/).map { String($0.1) } ?? ""
        let move = m119.firstMatch(of: /MoveMode:\s*([A-Z_]+)/).map { String($0.1) } ?? ""
        if let f = m119.firstMatch(of: /CurrentFile:[ \t]*([^\n]*)/) {
            let name = f.1.trimmingCharacters(in: .whitespaces)
            s.currentFile = name.isEmpty ? nil : name
        }

        if let t = m105.firstMatch(of: /T0?:\s*(-?[\d.]+)\s*\/\s*(-?[\d.]+)/) {
            s.nozzle = Double(t.1); s.nozzleTarget = Double(t.2)
        }
        if let b = m105.firstMatch(of: /B:\s*(-?[\d.]+)\s*\/\s*(-?[\d.]+)/) {
            s.bed = Double(b.1); s.bedTarget = Double(b.2)
        }
        if let p = m27.firstMatch(of: /byte\s+(\d+)\s*\/\s*(\d+)/) {
            s.bytesDone = Int(p.1); s.bytesTotal = Int(p.2)
        }
        if let l = m27.firstMatch(of: /Layer:\s*(\d+)\s*\/\s*(\d+)/) {
            s.layer = Int(l.1); s.layerTotal = Int(l.2)
        }

        switch machine {
        case "READY": s.state = .ready
        case "BUILDING_FROM_SD", "BUILDING":
            if move == "PAUSED" || move == "PAUSING" {
                s.state = .paused
            } else if (s.bytesDone ?? 0) == 0, let n = s.nozzle, let nt = s.nozzleTarget, nt > 0, n < nt - 3 {
                s.state = .heating
            } else {
                s.state = .printing
            }
        case "PAUSED": s.state = .paused
        case "BUILDING_COMPLETED": s.state = .completed
        case "BUSY": s.state = .busy
        default: s.state = .unknown(machine)
        }
        return s
    }
}

// MARK: - CRC-32 (same as zlib.crc32, which voxel_app.py uses)

public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { raw in
            for b in raw { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }
}

// MARK: - Stored files

extension VoxelProtocol {
    /// The file names in an M661 reply (the printer's stored files). Flashforge printers send
    /// "D", two 0xA3 bytes and a 4-byte count, then for each file "::", two 0xA3 bytes, a 4-byte
    /// length and the path (such as /data/cube.gx). Anything that doesn't fit that layout is
    /// searched for names ending in .gx, .g or .gcode instead.
    public static func parseFileList(_ data: Data) -> [String] {
        let b = [UInt8](data)
        var names = [String]()
        var i = 0
        func be(_ at: Int) -> Int? {
            guard at + 4 <= b.count else { return nil }
            return b[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
        }
        while i + 8 <= b.count {
            if b[i] == 0x3A, b[i + 1] == 0x3A, b[i + 2] == 0xA3, b[i + 3] == 0xA3, let n = be(i + 4),
               n > 0, n < 1024, i + 8 + n <= b.count {
                let path = String(decoding: b[(i + 8)..<(i + 8 + n)], as: UTF8.self)
                names.append(path)
                i += 8 + n
            } else {
                i += 1
            }
        }
        if names.isEmpty {
            let text = String(decoding: b.map { $0 < 0x20 || $0 >= 0x7F ? 0x0A : $0 }, as: UTF8.self)
            names = text.matches(of: /[^\n:]+?\.(?:gx|gcode|g)(?![A-Za-z0-9])/.ignoresCase()).map { String($0.output) }
        }
        var seen = Set<String>()
        return names.compactMap { path -> String? in
            let name = path.split(separator: "/").last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !name.isEmpty, !name.hasPrefix("CMD "), seen.insert(name).inserted else { return nil }
            return name
        }
    }
}
