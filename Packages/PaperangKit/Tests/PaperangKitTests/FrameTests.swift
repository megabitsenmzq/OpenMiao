import Foundation
import Testing
@testable import PaperangKit

// Golden fixtures verified against a real P1 via LightBlue: known to trigger the self-test print.
@Suite struct FrameTests {
    @Test func pack_handshake_matchesGoldenBytes() {
        let bytes = Frame.pack(
            command: .setCrcKey,
            payload: Frame.handshakePayload,
            seed: Frame.initialSeed
        )
        #expect(bytes.hex == "0218000400787ACE332C8980F003")
    }

    @Test func pack_printTestPage_matchesGoldenBytes() {
        let bytes = Frame.pack(
            command: .printTestPage,
            payload: Data([0x00]),
            seed: Frame.negotiatedSeed
        )
        #expect(bytes.hex == "021B0001000032BEB3C003")
    }

    @Test func pack_getBatStatus_matchesGoldenBytes() {
        let bytes = Frame.pack(
            command: .getBatStatus,
            payload: Data([0x01]),
            seed: Frame.negotiatedSeed
        )
        #expect(bytes.hex == "021000010001A48EB4B703")
    }

    @Test func pack_length_encodedAsLittleEndian() {
        let payload = Data(repeating: 0xAB, count: 0x1234)
        let bytes = Frame.pack(
            command: .printData,
            payload: payload,
            seed: Frame.negotiatedSeed
        )
        // header[3..4] is the little-endian length encoding.
        #expect(bytes[3] == 0x34)
        #expect(bytes[4] == 0x12)
    }

    @Test func parse_singleFrame_roundTripsThroughPack() {
        let original = Data([0x55, 0xAA])
        let packed = Frame.pack(
            command: .sentBatStatus,
            payload: original,
            seed: Frame.negotiatedSeed,
            sequence: 7
        )
        let parsed = Frame.parse(packed)
        #expect(parsed.count == 1)
        #expect(parsed[0].command == CommandByte.sentBatStatus.rawValue)
        #expect(parsed[0].sequence == 7)
        #expect(parsed[0].payload == original)
    }

    @Test func parse_concatenatedFrames_returnsAllInOrder() {
        let a = Frame.pack(command: .sentBatStatus, payload: Data([0x42]), seed: Frame.negotiatedSeed)
        let b = Frame.pack(command: .sentStatus, payload: Data([0x10, 0x00]), seed: Frame.negotiatedSeed)
        let parsed = Frame.parse(a + b)
        #expect(parsed.count == 2)
        #expect(parsed[0].command == CommandByte.sentBatStatus.rawValue)
        #expect(parsed[1].command == CommandByte.sentStatus.rawValue)
    }

    @Test func parse_truncatedTail_isIgnored() {
        let valid = Frame.pack(command: .sentBatStatus, payload: Data([0x42]), seed: Frame.negotiatedSeed)
        let garbage = Data([0x02, 0x99])  // next frame truncated mid-header
        let parsed = Frame.parse(valid + garbage)
        #expect(parsed.count == 1)
    }

    // MARK: Partial-frame / out-of-bounds defenses
    // Historical EXC_BREAKPOINT root cause: Data.index(_:offsetBy:) does not bounds-check,
    // so computing payloadEnd before the full payload arrives crashes. The bounds check
    // must happen before any index calculation.

    @Test func parse_emptyInput_returnsEmpty() {
        #expect(Frame.parse(Data()).isEmpty)
    }

    @Test func parse_partialHeaderUnder10Bytes_returnsEmpty() {
        // Header not yet complete (< 10-byte minimum frame); must not trigger any index math.
        for size in 0...9 {
            let partial = Data(repeating: 0x02, count: size)
            #expect(Frame.parse(partial).isEmpty, "size=\(size) should return empty, not crash")
        }
    }

    @Test func parse_headerClaimsHugePayload_returnsEmpty() {
        // Header complete but the len field claims a payload far larger than remaining bytes.
        // The bounds check should reject this without crashing.
        // Construct: [0x02, cmd, seq, 0xFF, 0xFF, ...] len=65535 with only a few bytes following.
        let header = Data([0x02, CommandByte.sentBatStatus.rawValue, 0x00, 0xFF, 0xFF])
        let bogus = header + Data(repeating: 0x00, count: 20)  // nowhere near 65535+5
        #expect(Frame.parse(bogus).isEmpty)
    }

    @Test func parse_nonStartByte_breaksImmediately() {
        // Cursor doesn't point at 0x02 → break immediately without parsing (avoids treating data as a frame).
        let bogus = Data([0x99, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        #expect(Frame.parse(bogus).isEmpty)
    }

    @Test func parse_validFramePlusPartialNext_returnsOnlyValid() {
        // One complete frame followed by a fake 6-byte header (len=0x1000 claims a 4K payload, nothing follows).
        let valid = Frame.pack(command: .sentBatStatus, payload: Data([0x42]), seed: Frame.negotiatedSeed)
        let partial = Data([0x02, 0x05, 0x00, 0x00, 0x10, 0xAA])
        let parsed = Frame.parse(valid + partial)
        #expect(parsed.count == 1)
        #expect(parsed[0].payload == Data([0x42]))
    }

    // MARK: parseStream

    @Test func parseStream_leadingNoise_skippedAndCounted() {
        let noise = Data([0x99, 0xAA, 0xBB])
        let valid = Frame.pack(command: .sentBatStatus, payload: Data([0x42]), seed: Frame.negotiatedSeed)
        let result = Frame.parseStream(noise + valid)
        #expect(result.frames.count == 1)
        #expect(result.frames[0].payload == Data([0x42]))
        #expect(result.bytesConsumed == noise.count + valid.count)
    }

    @Test func parseStream_allNoise_consumesEntireBuffer() {
        let noise = Data([0x99, 0x00, 0xFF, 0x12, 0x34])
        let result = Frame.parseStream(noise)
        #expect(result.frames.isEmpty)
        #expect(result.bytesConsumed == noise.count)
    }

    @Test func parseStream_validFramePlusPartialTail_consumesOnlyValid() {
        let valid = Frame.pack(command: .sentBatStatus, payload: Data([0x42]), seed: Frame.negotiatedSeed)
        let partial = Data([0x02, 0x05, 0x00, 0x00, 0x10, 0xAA])
        let result = Frame.parseStream(valid + partial)
        #expect(result.frames.count == 1)
        #expect(result.frames[0].payload == Data([0x42]))
        #expect(result.bytesConsumed == valid.count)
    }

    @Test func parseStream_badEOF_resyncsToNextValidFrame() {
        let badFrame = Data([0x02, 0x05, 0x00, 0x01, 0x00, 0xAA, 0x00, 0x00, 0x00, 0x00, 0xFF])
        let valid = Frame.pack(command: .sentBatStatus, payload: Data([0x77]), seed: Frame.negotiatedSeed)
        let result = Frame.parseStream(badFrame + valid)
        #expect(result.frames.count == 1)
        #expect(result.frames[0].command == CommandByte.sentBatStatus.rawValue)
        #expect(result.frames[0].payload == Data([0x77]))
        #expect(result.bytesConsumed == badFrame.count + valid.count)
    }
}

extension Data {
    var hex: String {
        map { String(format: "%02X", $0) }.joined()
    }
}
