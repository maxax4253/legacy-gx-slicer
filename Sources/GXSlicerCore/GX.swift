import Foundation

/// The numbers in a .gx file's 58-byte header. Field meanings were worked out from
/// FlashPrint's rod_cover.gx by matching each value to the settings in its G-code comments.
public struct GXHeader: Equatable, Sendable {
    public var printSeconds: UInt32          // 0x1C
    public var filamentMM: UInt32            // 0x20 (net extrusion, checked: 5897 mm)
    public var filamentLeftMM: UInt32 = 0    // 0x24 (second extruder; always 0 on the Voxel)
    /// 0x28. Equals fill_density (15) in rod_cover.gx. Only one sample, so not fully confirmed.
    public var infillPercent: UInt16
    public var layerHeightMicrons: UInt16    // 0x2A (180 = 0.18 mm)
    public var unknown2C: UInt16 = 0         // 0x2C, 0 in rod_cover.gx
    public var shells: UInt16                // 0x2E
    public var printSpeed: UInt16            // 0x30, mm/s
    public var bedTemp: UInt16               // 0x32
    public var nozzleTemp: UInt16            // 0x34 (right extruder)
    public var nozzleTempLeft: UInt16        // 0x36, FlashPrint repeats the right value
    public var unknown38: UInt8 = 0x01       // 0x38, copied from rod_cover.gx
    public var unknown39: UInt8 = 0xFF       // 0x39, copied from rod_cover.gx

    public init(printSeconds: UInt32, filamentMM: UInt32, infillPercent: UInt16, layerHeightMicrons: UInt16,
                shells: UInt16, printSpeed: UInt16, bedTemp: UInt16, nozzleTemp: UInt16) {
        self.printSeconds = printSeconds
        self.filamentMM = filamentMM
        self.infillPercent = infillPercent
        self.layerHeightMicrons = layerHeightMicrons
        self.shells = shells
        self.printSpeed = printSpeed
        self.bedTemp = bedTemp
        self.nozzleTemp = nozzleTemp
        self.nozzleTempLeft = nozzleTemp
    }
}

public enum GXError: Error, LocalizedError {
    case notGX, truncated, badOffsets, badPreview
    public var errorDescription: String? {
        switch self {
        case .notGX: "This isn't a .gx file (it doesn't start with “xgcode 1.0”)."
        case .truncated: "The .gx file is cut short."
        case .badOffsets: "The .gx file's header points outside the file."
        case .badPreview: "The preview image isn't an 80 × 60 24-bit bitmap."
        }
    }
}

public enum GX {
    public static let magic = Data("xgcode 1.0\n".utf8) + Data(count: 5)   // 16 bytes
    public static let headerSize = 58
    public static let previewWidth = 80
    public static let previewHeight = 60

    public struct File {
        public var header: GXHeader
        public var preview: Data   // the whole BMP
        public var gcode: Data
    }

    public static func write(header h: GXHeader, preview: Data, gcode: Data) -> Data {
        var d = magic
        let bmpOffset = UInt32(headerSize)
        let gcodeOffset = bmpOffset + UInt32(preview.count)
        for v in [bmpOffset, gcodeOffset, gcodeOffset, h.printSeconds, h.filamentMM, h.filamentLeftMM] {
            d.appendLE(v)
        }
        for v in [h.infillPercent, h.layerHeightMicrons, h.unknown2C, h.shells, h.printSpeed,
                  h.bedTemp, h.nozzleTemp, h.nozzleTempLeft] {
            d.appendLE(v)
        }
        d.append(h.unknown38)
        d.append(h.unknown39)
        assert(d.count == headerSize)
        d.append(preview)
        d.append(gcode)
        return d
    }

    public static func read(_ d: Data) throws -> File {
        guard d.count >= headerSize else { throw GXError.truncated }
        guard d.prefix(11) == Data("xgcode 1.0\n".utf8) else { throw GXError.notGX }
        let bmp = Int(d.u32(0x10)), g1 = Int(d.u32(0x14)), g2 = Int(d.u32(0x18))
        guard bmp == headerSize, g1 == g2, g1 > bmp, g1 <= d.count else { throw GXError.badOffsets }
        var h = GXHeader(printSeconds: d.u32(0x1C), filamentMM: d.u32(0x20), infillPercent: d.u16(0x28),
                         layerHeightMicrons: d.u16(0x2A), shells: d.u16(0x2E), printSpeed: d.u16(0x30),
                         bedTemp: d.u16(0x32), nozzleTemp: d.u16(0x34))
        h.filamentLeftMM = d.u32(0x24)
        h.unknown2C = d.u16(0x2C)
        h.nozzleTempLeft = d.u16(0x36)
        h.unknown38 = d[d.startIndex + 0x38]
        h.unknown39 = d[d.startIndex + 0x39]
        let start = d.startIndex
        return File(header: h, preview: d[start + bmp ..< start + g1], gcode: d[(start + g1)...])
    }

    /// An 80 × 60, 24-bit, bottom-up BMP, laid out exactly like FlashPrint's.
    /// `rgb` is top-down, 3 bytes per pixel.
    public static func bmp(rgb: [UInt8]) -> Data {
        let w = previewWidth, h = previewHeight
        precondition(rgb.count == w * h * 3)
        let row = w * 3                      // 240, already a multiple of 4
        var d = Data("BM".utf8)
        d.appendLE(UInt32(54 + row * h))     // file size 14454
        d.appendLE(UInt32(0))                // reserved
        d.appendLE(UInt32(54))               // pixel data offset
        d.appendLE(UInt32(40))               // BITMAPINFOHEADER
        d.appendLE(Int32(w))
        d.appendLE(Int32(h))                 // positive = bottom-up rows
        d.appendLE(UInt16(1))                // planes
        d.appendLE(UInt16(24))               // bits per pixel
        d.appendLE(UInt32(0))                // no compression
        d.appendLE(UInt32(row * h))          // 14400
        d.appendLE(Int32(2835))              // 72 dpi, as FlashPrint writes
        d.appendLE(Int32(2835))
        d.appendLE(UInt32(0))
        d.appendLE(UInt32(0))
        for y in stride(from: h - 1, through: 0, by: -1) {
            for x in 0..<w {
                let i = (y * w + x) * 3
                d.append(contentsOf: [rgb[i + 2], rgb[i + 1], rgb[i]])   // BGR
            }
        }
        return d
    }
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ v: T) {
        Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
    }
    func u32(_ o: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt32.self)) }
    }
    func u16(_ o: Int) -> UInt16 {
        withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt16.self)) }
    }
}
