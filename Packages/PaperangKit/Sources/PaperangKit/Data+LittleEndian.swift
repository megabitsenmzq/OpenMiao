import Foundation

internal extension Data {
    func readUInt16LE(at offset: Int = 0) -> UInt16? {
        guard offset >= 0, count >= offset + 2 else { return nil }
        let base = index(startIndex, offsetBy: offset)
        let lo = self[base]
        let hi = self[index(after: base)]
        return UInt16(lo) | (UInt16(hi) << 8)
    }

    func readUInt32LE(at offset: Int = 0) -> UInt32? {
        guard offset >= 0, count >= offset + 4 else { return nil }
        let b0 = index(startIndex, offsetBy: offset)
        let b1 = index(after: b0)
        let b2 = index(after: b1)
        let b3 = index(after: b2)
        return UInt32(self[b0])
            | (UInt32(self[b1]) << 8)
            | (UInt32(self[b2]) << 16)
            | (UInt32(self[b3]) << 24)
    }

    mutating func appendLE(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }

    mutating func appendLE(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 24))
    }
}
