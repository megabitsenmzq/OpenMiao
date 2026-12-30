import Foundation

// Printer model identification.
public enum PrinterModel: String, Sendable, Equatable {
    case unknown
    case p1
    case p2

    public init(modelString: String) {
        let lower = modelString.lowercased()
        // Official MMDeviceProperty.plist and Android s/b.java define P2L as
        // 200 dpi / 384 px / 48 B/row — same print geometry as P1, not 576 px P2.
        if lower.contains("p2l") {
            self = .p1
        } else if lower.contains("p2") || lower.contains("p2s") {
            self = .p2
        } else if lower.contains("miaomiaoji") || lower.contains("p1") {
            self = .p1
        } else {
            self = .unknown
        }
    }

    // Resolution differs per model.
    public var lineWidth: Int {
        switch self {
        case .p1, .unknown: return 384
        case .p2: return 576
        }
    }

    // Sequence byte used in printData frames.
    public var printDataSequence: UInt8 {
        return 0
    }

    // Image rows packed into one printData frame.
    // P1: 21 rows × 48 B/row = 1008 B payload
    // P2: 14 rows × 72 B/row = 1008 B payload
    public var rowsPerChunk: Int {
        switch self {
        case .p1, .unknown: return 21
        case .p2: return 14
        }
    }

    // Fallback in-flight chunk window when FF03 is subscribed without an initial credit grant.
    // P1: 4 / P2: 6
    public var fallbackMaxInFlight: Int {
        switch self {
        case .p1, .unknown: return 4
        case .p2: return 6
        }
    }

    // Conservative fallback per-write MTU when the firmware hasn't announced one over FF03.
    // P2 requires <= 100 bytes per write and silently drops larger iOS-negotiated writes.
    public var fallbackWriteMtu: Int? {
        switch self {
        case .p2: return 100
        case .p1, .unknown: return nil
        }
    }

    // Default feed distance after a print.
    public var defaultFeedDistanceMm: Int { 15 }

    // Print head dot density (dots per mm).
    public var dotsPerMm: Int { lineWidth / 48 }

    // Feed motor step size (steps per mm).
    public var feedDotsPerMm: Int { 24 }

    // Default feed length in motor steps.
    public var defaultFeedLines: Int { defaultFeedDistanceMm * feedDotsPerMm }

    // Display-only model name.
    public var displayName: String {
        switch self {
        case .unknown: return "Unknown"
        case .p1: return "P1"
        case .p2: return "P2"
        }
    }

    // Physical print length in millimeters for a given pixel height.
    public func printLengthMillimeters(heightPx: Int) -> Double {
        Double(heightPx) / Double(dotsPerMm)
    }

    // Physical print length as a unit-typed Measurement for localized display formatting.
    public func printLength(heightPx: Int) -> Measurement<UnitLength> {
        Measurement(value: printLengthMillimeters(heightPx: heightPx), unit: .millimeters)
    }

    // Format printed length for display.
    public func formatPrintLength(heightPx: Int) -> String {
        let mm = printLengthMillimeters(heightPx: heightPx)
        if mm < 10 {
            return String(format: "≈ %.0f mm", mm)
        }
        return String(format: "≈ %.1f cm", mm / 10)
    }

    // MARK: feedLine cmd helpers

    // Convert a feed distance in mm to motor steps using the model's feedDotsPerMm.
    public func feedSteps(distanceMm: Int) -> UInt16 {
        UInt16(clamping: distanceMm * feedDotsPerMm)
    }

    // feedLine cmd payload bytes: 2 bytes LE 16-bit step count.
    public func feedLinePayload(distanceMm: Int) -> Data {
        var data = Data()
        data.reserveCapacity(2)
        data.appendLE(feedSteps(distanceMm: distanceMm))
        return data
    }
}
