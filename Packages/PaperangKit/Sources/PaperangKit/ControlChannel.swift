import Foundation

// Parser for the FF03 control channel protocol.
public enum ControlChannel {
    public enum Event: Equatable, Sendable {
        /// True BLE credit-based flow control grant (`[0x01, NN]` grants `NN` write credits).
        /// On connection the firmware grants its full RX window (e.g. `01 04` on P1, `01 06` on P2),
        /// then returns `01 01` as each chunk is consumed.
        case creditGrant(Int)
        /// Per-write BLE byte limit advertised by the firmware.
        case firmwareMtu(Int)
        /// Header byte is valid (≥ 1 byte) but the type code is unknown.
        case unknown(typeByte: UInt8)
    }

    // Parse one chunk of bytes received from FF03.
    public static func parse(_ data: Data) -> Event? {
        guard let first = data.first else { return nil }
        switch first {
        case 0x01:
            // Credit grant: [0x01, NN]. NN is an 8-bit credit delta.
            guard data.count >= 2 else { return nil }
            let delta = Int(data[data.index(after: data.startIndex)])
            return .creditGrant(delta)
        case 0x02:
            // MTU announcement: [0x02, LL, HH] LE 16-bit.
            guard let mtu = data.readUInt16LE(at: 1) else { return nil }
            return .firmwareMtu(Int(mtu))
        default:
            return .unknown(typeByte: first)
        }
    }
}
