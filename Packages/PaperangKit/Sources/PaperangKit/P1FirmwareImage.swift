import Foundation

// Validated Paperang P1 firmware image (.bin) with 12-byte header at offset 0xC0:
//   [0xC0..0xC3] magic   = 0x55AA33CC (LE)
//   [0xC4..0xC7] length  = total byte count (LE, <= 0xD800)
//   [0xC8..0xCB] crc32   = IEEE CRC32 (seed 0) over [0x00..0xC0) + [0xCC..length) (LE)
public struct P1FirmwareImage: Sendable, Equatable {
    public static let expectedMagic: UInt32 = 0x55AA33CC
    public static let headerOffset = 0xC0
    public static let headerLength = 12
    public static let maxLength = 0xD800
    public static let defaultChunkSize = 512

    public enum ValidationError: Error, Equatable, Sendable, LocalizedError {
        case tooSmall(Int)
        case tooLarge(Int)
        case invalidMagic(UInt32)
        case lengthMismatch(declared: UInt32, actual: Int)
        case crcMismatch(expected: UInt32, actual: UInt32)

        public var errorDescription: String? {
            switch self {
            case .tooSmall(let count):
                "Firmware file is too small (\(count) bytes)."
            case .tooLarge(let count):
                "Firmware file exceeds maximum P1 size (\(count) > \(P1FirmwareImage.maxLength) bytes)."
            case .invalidMagic(let magic):
                "Invalid firmware magic (0x\(String(format: "%08X", magic)), expected 0x\(String(format: "%08X", P1FirmwareImage.expectedMagic)))."
            case .lengthMismatch(let declared, let actual):
                "Firmware length mismatch (header declares \(declared) bytes, file has \(actual) bytes)."
            case .crcMismatch(let expected, let actual):
                "Firmware CRC32 mismatch (expected 0x\(String(format: "%08X", expected)), computed 0x\(String(format: "%08X", actual)))."
            }
        }
    }

    public let data: Data
    public let crc32: UInt32
    public let embeddedVersion: String?

    public init(validating rawData: Data) throws {
        let data = Data(rawData)
        guard data.count >= Self.headerOffset + Self.headerLength else {
            throw ValidationError.tooSmall(data.count)
        }
        guard data.count <= Self.maxLength else {
            throw ValidationError.tooLarge(data.count)
        }
        guard let magic = data.readUInt32LE(at: Self.headerOffset),
              let declaredLength = data.readUInt32LE(at: Self.headerOffset + 4),
              let storedCRC = data.readUInt32LE(at: Self.headerOffset + 8) else {
            throw ValidationError.tooSmall(data.count)
        }
        guard magic == Self.expectedMagic else {
            throw ValidationError.invalidMagic(magic)
        }
        guard Int(declaredLength) == data.count else {
            throw ValidationError.lengthMismatch(declared: declaredLength, actual: data.count)
        }

        var crcInput = Data()
        crcInput.reserveCapacity(data.count - Self.headerLength)
        crcInput.append(data[0..<Self.headerOffset])
        crcInput.append(data[(Self.headerOffset + Self.headerLength)..<data.count])
        let actualCRC = CRC32.compute(crcInput, seed: 0)
        guard actualCRC == storedCRC else {
            throw ValidationError.crcMismatch(expected: storedCRC, actual: actualCRC)
        }

        self.data = data
        self.crc32 = storedCRC
        // P1 v1.2.x encodes its getVersion response bytes in Thumb movs immediates at 0x3BD6/0x3BDA.
        if data.count > 0x3BE5,
           data[0x3BD7] == 0x20,
           data[0x3BDB] == 0x20,
           data[0x3BE4] == 0x05,
           data[0x3BE5] == 0x20 {
            self.embeddedVersion = "1.\(data[0x3BDA]).\(data[0x3BD6])"
        } else {
            self.embeddedVersion = nil
        }
    }

    // Splits the firmware into `cmd = 0x02` (`firmwareData`) frames.
    // Minimum chunk size is 256 bytes so frame 0 always spans past the length field at 0xC4..0xC7.
    public func makeFrames(crcSeed: UInt32, chunkSize: Int = defaultChunkSize) -> [Data] {
        let step = max(0x100, chunkSize)
        var frames: [Data] = []
        frames.reserveCapacity((data.count + step - 1) / step)
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = min(offset + step, data.endIndex)
            let payload = Data(data[offset..<end])
            frames.append(Frame.pack(command: .firmwareData, payload: payload, seed: crcSeed, sequence: 0))
            offset = end
        }
        return frames
    }
}
