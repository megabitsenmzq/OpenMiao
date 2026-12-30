import Foundation
import Testing
@testable import PaperangKit

@Suite struct ControlChannelTests {
    @Test func emptyInput_returnsNil() {
        #expect(ControlChannel.parse(Data()) == nil)
    }

    // MARK: - 0x01 credit grant family

    @Test func creditGrant_typicalSingleChunk() {
        // During normal printing, firmware grants `01 01` as each chunk is consumed.
        #expect(ControlChannel.parse(Data([0x01, 0x01])) == .creditGrant(1))
    }

    @Test func creditGrant_initialFourSlotBurst() {
        // On initial connection, P1 firmware pushes `01 04` to grant its full 4-slot RX window.
        #expect(ControlChannel.parse(Data([0x01, 0x04])) == .creditGrant(4))
    }

    @Test func creditGrant_maxByte() {
        // Boundary: NN = 255.
        #expect(ControlChannel.parse(Data([0x01, 0xFF])) == .creditGrant(255))
    }

    @Test func creditGrant_zeroCount() {
        // Boundary: NN = 0 (never seen in practice, but the parser must handle it without crashing).
        #expect(ControlChannel.parse(Data([0x01, 0x00])) == .creditGrant(0))
    }

    @Test func creditGrant_truncated_returnsNil() {
        // Only the 0x01 byte arrived, NN not yet — length insufficient, return nil to mark incomplete input.
        #expect(ControlChannel.parse(Data([0x01])) == nil)
    }

    @Test func creditGrant_extraBytes_ignored() {
        // Trailing bytes are ignored (firmware never sends them, but the parser should be lenient).
        #expect(ControlChannel.parse(Data([0x01, 0x02, 0xDE, 0xAD])) == .creditGrant(2))
    }

    // MARK: - 0x02 MTU announcement

    @Test func mtu_p2DefaultValue() {
        // P2 observed in practice: MTU=100, bytes = `02 64 00`.
        #expect(ControlChannel.parse(Data([0x02, 0x64, 0x00])) == .firmwareMtu(100))
    }

    @Test func mtu_littleEndianDecoded() {
        // Verify LE 16-bit decoding: lo=0x34 hi=0x12 → 0x1234 = 4660.
        #expect(ControlChannel.parse(Data([0x02, 0x34, 0x12])) == .firmwareMtu(0x1234))
    }

    @Test func mtu_max16Bit() {
        // Boundary: lo=hi=0xFF → 65535.
        #expect(ControlChannel.parse(Data([0x02, 0xFF, 0xFF])) == .firmwareMtu(65535))
    }

    @Test func mtu_zero() {
        // Boundary: MTU=0 (never seen in practice; the parser should still emit it).
        #expect(ControlChannel.parse(Data([0x02, 0x00, 0x00])) == .firmwareMtu(0))
    }

    @Test func mtu_truncatedTwoBytes_returnsNil() {
        // Only 0x02 + lo, hi not yet — length insufficient, return nil.
        #expect(ControlChannel.parse(Data([0x02, 0x64])) == nil)
    }

    @Test func mtu_truncatedOneByte_returnsNil() {
        // Only the 0x02 byte.
        #expect(ControlChannel.parse(Data([0x02])) == nil)
    }

    @Test func mtu_extraBytes_ignored() {
        // Trailing bytes are ignored.
        #expect(ControlChannel.parse(Data([0x02, 0x64, 0x00, 0xDE, 0xAD])) == .firmwareMtu(100))
    }

    // MARK: - Unknown type byte

    @Test func unknown_typeByte() {
        #expect(ControlChannel.parse(Data([0x99])) == .unknown(typeByte: 0x99))
    }

    @Test func unknown_zeroByte() {
        // Boundary: 0x00 also counts as a valid "type seen but not recognized".
        #expect(ControlChannel.parse(Data([0x00])) == .unknown(typeByte: 0x00))
    }

    @Test func unknown_extraBytes_dontAffect() {
        // Trailing bytes don't matter; still .unknown.
        #expect(ControlChannel.parse(Data([0xAB, 0xCD, 0xEF])) == .unknown(typeByte: 0xAB))
    }

    // MARK: - Distinguish nil (incomplete) vs .unknown (recognized but unknown type)

    @Test func nil_means_truncated_NOT_unknown() {
        // Important invariant: callers may want to distinguish "wait for more chunks to coalesce"
        // vs "drop this packet". Insufficient length → nil; unknown type → .unknown(...).
        // The two semantics must not be mixed.
        let truncatedAck = ControlChannel.parse(Data([0x01]))
        let unknownType = ControlChannel.parse(Data([0x99]))
        #expect(truncatedAck == nil)
        #expect(unknownType != nil)
        #expect(unknownType == .unknown(typeByte: 0x99))
    }
}
