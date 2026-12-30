import Foundation
import Testing
@testable import PaperangKit

// Expected values match Python's `zlib.crc32(payload, seed) & 0xFFFFFFFF` output.
// The same bytes written via LightBlue to a real P1 have been confirmed to trigger a self-test print.
@Suite struct CRC32Tests {
    @Test func handshakePayload_withInitialSeed() {
        let crc = CRC32.compute(Frame.handshakePayload, seed: Frame.initialSeed)
        #expect(crc == 0xF080892C)
    }

    @Test func testPagePayload_withNegotiatedSeed() {
        let crc = CRC32.compute(Data([0x00]), seed: Frame.negotiatedSeed)
        #expect(crc == 0xC0B3BE32)
    }

    @Test func batteryPayload_withNegotiatedSeed() {
        let crc = CRC32.compute(Data([0x01]), seed: Frame.negotiatedSeed)
        #expect(crc == 0xB7B48EA4)
    }

    @Test func emptyPayload_returnsSeedXorFFFFFFFF() {
        // On empty input the init/final XORs cancel, so the result equals the seed itself.
        let crc = CRC32.compute(Data(), seed: Frame.initialSeed)
        #expect(crc == Frame.initialSeed)
    }

    @Test func crcTable_firstEntries_matchIEEEStandard() {
        #expect(CRC32.table[0] == 0x00000000)
        #expect(CRC32.table[1] == 0x77073096)
        #expect(CRC32.table[2] == 0xEE0E612C)
        #expect(CRC32.table[255] == 0x2D02EF8D)
    }
}
