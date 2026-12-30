import Foundation

// Device category classification.
public enum DeviceCategory: Equatable, Sendable {
    /// FF00 standard service — "legacy protocol" models such as P1 / P2 / F series. Currently the only supported category.
    case classicPaperang
    /// Not in any known combination — could be a non-Paperang BLE device or an unrecognized new model.
    case unknown
}

extension DeviceCategory {
    // Classify by the device's advertised service UUIDs.
    public static func classify(serviceUUIDs: [String]) -> DeviceCategory {
        let upper = serviceUUIDs.map { $0.uppercased() }

        let hasFF00 = upper.contains { matches16BitAssigned($0, code: "FF00") }

        if hasFF00 { return .classicPaperang }
        return .unknown
    }

    private static func matches16BitAssigned(_ uuid: String, code: String) -> Bool {
        uuid == code || uuid.hasPrefix("0000\(code)-")
    }
}
