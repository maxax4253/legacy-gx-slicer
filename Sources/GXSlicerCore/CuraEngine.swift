import Foundation

/// Runs the CuraEngine program as a separate process (which also keeps its AGPL licence
/// separate from Legacy GX Slicer's own code).
public struct CuraEngineRunner: Sendable {
    public let executable: URL
    public let definitionsFolder: URL

    /// A folder with the CuraEngine program, its libraries and `definitions/` (the vendor layout).
    public init(folder: URL) {
        executable = folder.appendingPathComponent("CuraEngine")
        definitionsFolder = folder.appendingPathComponent("definitions")
    }

    /// Separate places, as inside the app bundle (program in Helpers, definitions in Resources).
    public init(executable: URL, definitionsFolder: URL) {
        self.executable = executable
        self.definitionsFolder = definitionsFolder
    }

    public struct Result: Sendable {
        public var gcode: String
        public var log: String
    }

    public enum RunError: Error, LocalizedError {
        case missing(String), failed(Int32, String), cancelled
        public var errorDescription: String? {
            switch self {
            case .missing(let p): "The slicing engine is missing (\(p))."
            case .failed(let code, let log): "The slicing engine stopped with an error (\(code)). \(log)"
            case .cancelled: "Slicing was cancelled."
            }
        }
    }

    /// Slices `stl` with fully resolved settings. `progress` gets 0…1.
    public func slice(stl: URL, settings: [String: PyValue], workFolder: URL,
                      progress: (@Sendable (Double) -> Void)? = nil) async throws -> Result {
        try await slice(meshes: [(stl, [:])], settings: settings, workFolder: workFolder, progress: progress)
    }

    /// Slices several model files into one print. Each file can have settings of its own
    /// (only ones CuraEngine allows per model, such as `support_enable`), given after it.
    public func slice(meshes: [(url: URL, settings: [String: String])], settings: [String: PyValue], workFolder: URL,
                      progress: (@Sendable (Double) -> Void)? = nil) async throws -> Result {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw RunError.missing(executable.path)
        }
        let out = workFolder.appendingPathComponent("engine-output.gcode")
        try? FileManager.default.removeItem(at: out)

        var args = ["slice", "-p", "-j", definitionsFolder.appendingPathComponent("fdmprinter.def.json").path]
        let sorted = settings.sorted { $0.key < $1.key }
        for (k, v) in sorted { args += ["-s", "\(k)=\(SettingsResolver.engineString(v))"] }
        args += ["-e0", "-j", definitionsFolder.appendingPathComponent("fdmextruder.def.json").path]
        for (k, v) in sorted { args += ["-s", "\(k)=\(SettingsResolver.engineString(v))"] }
        for m in meshes {
            args += ["-l", m.url.path]
            for (k, v) in m.settings.sorted(by: { $0.key < $1.key }) { args += ["-s", "\(k)=\(v)"] }
        }
        args += ["-o", out.path]

        let process = Process()
        process.executableURL = executable
        process.arguments = args
        process.currentDirectoryURL = workFolder
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = FileHandle.nullDevice

        let log = LogCollector(progress: progress)
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { log.append(d) }
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in c.resume() }
                do { try process.run() } catch { c.resume(throwing: error) }
            }
        } onCancel: {
            process.terminate()
        }
        errPipe.fileHandleForReading.readabilityHandler = nil
        log.append(errPipe.fileHandleForReading.readDataToEndOfFile())
        if Task.isCancelled { throw RunError.cancelled }
        let text = log.text
        guard process.terminationStatus == 0, let g = try? String(contentsOf: out, encoding: .utf8) else {
            let lastError = text.split(separator: "\n").last(where: { $0.contains("[error]") }).map(String.init) ?? ""
            throw RunError.failed(process.terminationStatus, lastError)
        }
        return Result(gcode: g, log: text)
    }
}

/// Collects the engine's log and turns its progress lines into a 0…1 fraction.
private final class LogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let progress: (@Sendable (Double) -> Void)?

    init(progress: (@Sendable (Double) -> Void)?) { self.progress = progress }

    func append(_ d: Data) {
        lock.lock()
        data.append(d)
        lock.unlock()
        guard let progress else { return }
        // With -p the engine prints lines like "Progress: inset+skin accomplished 12/30".
        let s = String(decoding: d, as: UTF8.self)
        for line in s.split(separator: "\n") where line.contains("Progress:") {
            if let m = line.firstMatch(of: /(\d+)\/(\d+)/), let a = Double(m.1), let b = Double(m.2), b > 0 {
                progress(min(a / b, 1))
            }
        }
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

extension STL {
    /// Writes a binary STL (for handing the placed model to the engine).
    public static func binary(_ mesh: Mesh) -> Data {
        var d = Data("Legacy GX Slicer".utf8)
        d.append(Data(count: 80 - d.count))
        d.appendLE(UInt32(mesh.triangleCount))
        let normals = mesh.faceNormals()
        for t in 0..<mesh.triangleCount {
            for v in [normals[t], mesh.vertices[3 * t], mesh.vertices[3 * t + 1], mesh.vertices[3 * t + 2]] {
                d.appendLE(v.x.bitPattern)
                d.appendLE(v.y.bitPattern)
                d.appendLE(v.z.bitPattern)
            }
            d.appendLE(UInt16(0))
        }
        return d
    }
}
