import Foundation

// IEEE CRC32 used by the Paperang protocol; the only twist is that the caller
// supplies the initial seed:
//   - first connection uses `Frame.initialSeed` (0x35769521)
//   - after PRT_SET_CRC_KEY handshake, switch to `Frame.negotiatedSeed` (0x06B8EF59)
//
public enum CRC32 {
    public static func compute(_ data: Data, seed: UInt32) -> UInt32 {
        var state = seed ^ 0xFFFFFFFF
        for byte in data {
            let index = Int((state ^ UInt32(byte)) & 0xFF)
            state = table[index] ^ (state >> 8)
        }
        return state ^ 0xFFFFFFFF
    }

    static let table: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1
            }
            t[i] = c
        }
        return t
    }()
}
