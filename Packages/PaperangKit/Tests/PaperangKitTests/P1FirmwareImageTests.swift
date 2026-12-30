import Foundation
import Testing
@testable import PaperangKit

@Suite struct P1FirmwareImageTests {
    private static func makeSyntheticImage(
        size: Int = 1024,
        magic: UInt32 = P1FirmwareImage.expectedMagic,
        declaredLength: UInt32? = nil,
        corruptCRC: Bool = false
    ) -> Data {
        var bytes = Data((0..<size).map { UInt8($0 & 0xFF) })
        let headerOffset = P1FirmwareImage.headerOffset
        let headerLength = P1FirmwareImage.headerLength
        let len = declaredLength ?? UInt32(size)

        func writeLE(_ value: UInt32, at offset: Int) {
            bytes[offset] = UInt8(truncatingIfNeeded: value)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
            bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
            bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
        }

        writeLE(magic, at: headerOffset)
        writeLE(len, at: headerOffset + 4)

        var crcInput = Data()
        crcInput.append(bytes[0..<headerOffset])
        crcInput.append(bytes[(headerOffset + headerLength)..<bytes.count])
        let crc = CRC32.compute(crcInput, seed: 0)
        writeLE(corruptCRC ? crc ^ 0x1 : crc, at: headerOffset + 8)
        return bytes
    }

    @Test func validImage_roundTripsThroughFrames() throws {
        let raw = Self.makeSyntheticImage(size: 1300)
        let image = try P1FirmwareImage(validating: raw)
        #expect(image.data == raw)
        #expect(image.embeddedVersion == nil)

        let frames = image.makeFrames(crcSeed: Frame.negotiatedSeed)
        #expect(frames.count == 3)

        var reassembled = Data()
        for (idx, frameBytes) in frames.enumerated() {
            let parsed = Frame.parse(frameBytes)
            #expect(parsed.count == 1)
            #expect(parsed[0].command == CommandByte.firmwareData.rawValue)
            #expect(parsed[0].sequence == 0)
            if idx == 0 {
                #expect(parsed[0].payload.count >= 0xC8)
            }
            reassembled.append(parsed[0].payload)
        }
        #expect(reassembled == raw)
    }

    @Test func tooSmall_throws() {
        #expect(throws: P1FirmwareImage.ValidationError.tooSmall(100)) {
            try P1FirmwareImage(validating: Data(repeating: 0, count: 100))
        }
    }

    @Test func tooLarge_throws() {
        let oversize = P1FirmwareImage.maxLength + 1
        #expect(throws: P1FirmwareImage.ValidationError.tooLarge(oversize)) {
            try P1FirmwareImage(validating: Data(repeating: 0, count: oversize))
        }
    }

    @Test func invalidMagic_throws() {
        let raw = Self.makeSyntheticImage(magic: 0xDEADBEEF)
        #expect(throws: P1FirmwareImage.ValidationError.invalidMagic(0xDEADBEEF)) {
            try P1FirmwareImage(validating: raw)
        }
    }

    @Test func lengthMismatch_throws() {
        let raw = Self.makeSyntheticImage(size: 1024, declaredLength: 512)
        #expect(throws: P1FirmwareImage.ValidationError.lengthMismatch(declared: 512, actual: 1024)) {
            try P1FirmwareImage(validating: raw)
        }
    }

    @Test func crcMismatch_throws() {
        let raw = Self.makeSyntheticImage(size: 1024, corruptCRC: true)
        #expect {
            try P1FirmwareImage(validating: raw)
        } throws: { error in
            if case .crcMismatch = error as? P1FirmwareImage.ValidationError {
                return true
            }
            return false
        }
    }

    @Test func embeddedVersion_decodedWhenPatternMatches() throws {
        var bytes = Data((0..<0x4000).map { UInt8($0 & 0xFF) })
        // Thumb movs r0, #8; strb; movs r0, #2; strb; ... movs r0, #5
        bytes[0x3BD6] = 0x08
        bytes[0x3BD7] = 0x20
        bytes[0x3BDA] = 0x02
        bytes[0x3BDB] = 0x20
        bytes[0x3BE4] = 0x05
        bytes[0x3BE5] = 0x20

        let headerOffset = P1FirmwareImage.headerOffset
        let headerLength = P1FirmwareImage.headerLength
        func writeLE(_ value: UInt32, at offset: Int) {
            bytes[offset] = UInt8(truncatingIfNeeded: value)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
            bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
            bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
        }
        writeLE(P1FirmwareImage.expectedMagic, at: headerOffset)
        writeLE(UInt32(bytes.count), at: headerOffset + 4)
        var crcInput = Data()
        crcInput.append(bytes[0..<headerOffset])
        crcInput.append(bytes[(headerOffset + headerLength)..<bytes.count])
        writeLE(CRC32.compute(crcInput, seed: 0), at: headerOffset + 8)

        let image = try P1FirmwareImage(validating: bytes)
        #expect(image.embeddedVersion == "1.2.8")
    }
}
