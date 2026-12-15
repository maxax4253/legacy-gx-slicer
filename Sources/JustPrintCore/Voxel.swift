import Foundation

/// Fixed facts about the Monoprice Voxel. Origin is the bed centre, as in FlashPrint's .gx files.
public enum Voxel {
    public static let bedSize: Float = 150          // mm, X and Y
    public static let maxHeight: Float = 150        // mm
    public static let halfBed: Float = bedSize / 2  // so X and Y run from -75 to +75
    public static let nozzleDiameter: Float = 0.4
    public static let maxNozzleTemp = 240           // °C
    public static let maxBedTemp = 100              // °C
    public static let port: UInt16 = 8899
}
