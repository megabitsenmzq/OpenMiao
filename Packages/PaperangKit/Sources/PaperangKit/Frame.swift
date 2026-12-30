import Foundation

// Paperang legacy protocol frame layout:
//
//   +------+-----+-----+-------------+---------+---------------+------+
//   | 0x02 | cmd | seq | len (2B LE) | payload | crc32 (4B LE) | 0x03 |
//   +------+-----+-----+-------------+---------+---------------+------+
//                                    ↑ CRC covers only the payload
//
// Both BLE (FF00 service / FF02 write / FF01 notify) and RFCOMM use this frame.
// Right after connecting, send one `.setCrcKey` carrying `handshakePayload`; the
// CRC seed then switches from `initialSeed` to `negotiatedSeed`.
public enum Frame {
    public static let initialSeed: UInt32 = 0x35769521
    public static let negotiatedSeed: UInt32 = 0x06B8EF59

    public static let overheadBytes = 10
    private static let startByte: UInt8 = 0x02
    private static let endByte: UInt8 = 0x03

    // Handshake payload.
    // Equals (negotiatedSeed XOR initialSeed) in little-endian.
    public static let handshakePayload = Data([0x78, 0x7A, 0xCE, 0x33])

    public static func pack(
        command: CommandByte,
        payload: Data,
        seed: UInt32,
        sequence: UInt8 = 0
    ) -> Data {
        var frame = Data()
        frame.reserveCapacity(payload.count + overheadBytes)
        frame.append(startByte)
        frame.append(command.rawValue)
        frame.append(sequence)
        frame.appendLE(UInt16(payload.count))
        frame.append(payload)
        frame.appendLE(CRC32.compute(payload, seed: seed))
        frame.append(endByte)
        return frame
    }

    public struct Parsed: Sendable, Equatable {
        public let command: UInt8
        public let sequence: UInt8
        public let payload: Data
        public let crc: UInt32
    }

    public struct ParseResult: Sendable, Equatable {
        public let frames: [Parsed]
        public let bytesConsumed: Int
    }

    // Parse a sequential byte stream from BLE notify into one or more frames.
    // CRC is not verified. Stops immediately if the cursor is not at 0x02.
    public static func parse(_ data: Data) -> [Parsed] {
        var result: [Parsed] = []
        var cursor = data.startIndex
        while data.distance(from: cursor, to: data.endIndex) >= overheadBytes {
            guard data[cursor] == startByte else { break }
            let header = Data(data[cursor..<data.endIndex])
            guard let lenU16 = header.readUInt16LE(at: 3) else { break }
            let len = Int(lenU16)
            let cmd = data[data.index(cursor, offsetBy: 1)]
            let seq = data[data.index(cursor, offsetBy: 2)]
            let payloadStart = data.index(cursor, offsetBy: 5)
            // When multi-frame data is still partial, computing offsets could go
            // out of bounds; bounds-check first.
            guard data.distance(from: payloadStart, to: data.endIndex) >= len + 5 else { break }
            let payloadEnd = data.index(payloadStart, offsetBy: len)
            let payload = Data(data[payloadStart..<payloadEnd])
            guard let crc = Data(data[payloadEnd..<data.endIndex]).readUInt32LE() else { break }
            result.append(Parsed(command: cmd, sequence: seq, payload: payload, crc: crc))
            cursor = data.index(payloadEnd, offsetBy: 5)
        }
        return result
    }

    // Parse a sequential byte stream from BLE notify, skipping leading noise bytes
    // and resyncing on bad EOF markers. Returns both parsed frames and exact bytes consumed.
    public static func parseStream(_ data: Data) -> ParseResult {
        var result: [Parsed] = []
        var cursor = data.startIndex
        while cursor < data.endIndex {
            // Skip any leading non-SOF noise bytes.
            while cursor < data.endIndex, data[cursor] != startByte {
                cursor = data.index(after: cursor)
            }
            guard data.distance(from: cursor, to: data.endIndex) >= overheadBytes else { break }
            let slice = data[cursor..<data.endIndex]
            guard let lenU16 = slice.readUInt16LE(at: 3) else { break }
            let len = Int(lenU16)
            let cmd = data[data.index(cursor, offsetBy: 1)]
            let seq = data[data.index(cursor, offsetBy: 2)]
            let payloadStart = data.index(cursor, offsetBy: 5)
            guard data.distance(from: payloadStart, to: data.endIndex) >= len + 5 else { break }
            let payloadEnd = data.index(payloadStart, offsetBy: len)
            let eofIndex = data.index(payloadEnd, offsetBy: 4)
            guard data[eofIndex] == endByte else {
                // Bad EOF marker — advance past this false SOF and resync.
                cursor = data.index(after: cursor)
                continue
            }
            let payload = Data(data[payloadStart..<payloadEnd])
            guard let crc = data[payloadEnd..<data.endIndex].readUInt32LE() else { break }
            result.append(Parsed(command: cmd, sequence: seq, payload: payload, crc: crc))
            cursor = data.index(after: eofIndex)
        }
        return ParseResult(
            frames: result,
            bytesConsumed: data.distance(from: data.startIndex, to: cursor)
        )
    }
}
