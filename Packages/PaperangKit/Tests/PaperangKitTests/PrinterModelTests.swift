import Foundation
import Testing
@testable import PaperangKit

@Suite struct PrinterModelTests {
    // Current feedDotsPerMm is a cross-model constant = 24 (measured on P2; P1 assumed to share
    // the same hardware family and not separately calibrated). Per-model divergence can branch
    // out from here later.
    private let feedDotsPerMm = 24

    // MARK: init(modelString:) — BLE device name → model

    @Test func init_p2InName_detectsP2() {
        #expect(PrinterModel(modelString: "Paperang P2") == .p2)
    }

    @Test func init_p2lVariant_mapsToP1Geometry() {
        // Official MMDeviceProperty.plist and Android s/b.java define P2L as 200 dpi / 384 px.
        let model = PrinterModel(modelString: "Paperang_P2L")
        #expect(model == .p1)
        #expect(model.lineWidth == 384)
        #expect(model.rowsPerChunk == 21)
        #expect(model.fallbackWriteMtu == nil)
        #expect(PrinterModel(modelString: "paperang_p2l_001") == .p1)
    }

    @Test func init_p2sVariant_detectsP2() {
        // The "P2S" variant also maps to .p2 — P2S is in the same 300 dpi / 576 px family.
        #expect(PrinterModel(modelString: "Paperang_P2S_1234") == .p2)
    }

    @Test func init_p1InName_detectsP1() {
        #expect(PrinterModel(modelString: "Paperang P1") == .p1)
    }

    @Test func init_miaomiaojiLegacyName_detectsP1() {
        // Older P1 firmware broadcasts the name "MiaoMiaoJi", which doesn't contain "P1".
        #expect(PrinterModel(modelString: "MiaoMiaoJi") == .p1)
    }

    @Test func init_caseInsensitive() {
        #expect(PrinterModel(modelString: "paperang_p2_aaaa") == .p2)
        #expect(PrinterModel(modelString: "MIAOMIAOJI") == .p1)
    }

    @Test func init_p2HasPriorityOverP1() {
        // When both P1 and P2 markers are present, the P2 branch matches first. Regression
        // guard: swapping the check order in the future would break this.
        #expect(PrinterModel(modelString: "P1 P2 mixed") == .p2)
    }

    @Test func init_unknownString_returnsUnknown() {
        #expect(PrinterModel(modelString: "RandomBleDevice") == .unknown)
    }

    @Test func init_emptyString_returnsUnknown() {
        #expect(PrinterModel(modelString: "") == .unknown)
    }

    // MARK: feedSteps math

    @Test func p1_feedSteps_basicMath() {
        #expect(PrinterModel.p1.feedSteps(distanceMm: 35) == UInt16(35 * feedDotsPerMm))
    }

    @Test func p2_feedSteps_basicMath() {
        #expect(PrinterModel.p2.feedSteps(distanceMm: 35) == UInt16(35 * feedDotsPerMm))
    }

    @Test func unknownModel_feedSteps_fallsBackToSameValue() {
        // .unknown falls back to the same feedDotsPerMm as P1 (24).
        #expect(PrinterModel.unknown.feedSteps(distanceMm: 35) == UInt16(35 * feedDotsPerMm))
    }

    @Test func feedSteps_zeroDistance() {
        #expect(PrinterModel.p1.feedSteps(distanceMm: 0) == 0)
    }

    @Test func feedSteps_negativeDistance_clampsToZero() {
        // Negative values are not meaningful; UInt16(clamping:) clamps them to 0.
        #expect(PrinterModel.p1.feedSteps(distanceMm: -10) == 0)
    }

    @Test func feedSteps_overflow_clampsToUInt16Max() {
        // 65535 / 24 ≈ 2730 mm; distanceMm = 3000 gives 3000*24 = 72000 → clamps to 65535.
        #expect(PrinterModel.p1.feedSteps(distanceMm: 3000) == UInt16.max)
    }

    @Test func feedSteps_atBoundary() {
        // 65535 / 24 = 2730 exactly; distanceMm = 2730 gives 2730*24 = 65520 < 65535 → no clamp.
        #expect(PrinterModel.p1.feedSteps(distanceMm: 2730) == 65520)
        // distanceMm = 2731 gives 2731*24 = 65544 > 65535 → clamps to max.
        #expect(PrinterModel.p1.feedSteps(distanceMm: 2731) == UInt16.max)
    }

    // MARK: feedLinePayload LE byte order

    @Test func feedLinePayload_correctByteLayout() {
        // 35mm × 24 = 840 steps = 0x0348 → LE bytes = [0x48, 0x03].
        let payload = PrinterModel.p1.feedLinePayload(distanceMm: 35)
        #expect(payload == Data([0x48, 0x03]))
    }

    @Test func feedLinePayload_smallStepLowByteOnly() {
        // 1mm × 24 = 24 steps = 0x0018 → LE bytes = [0x18, 0x00].
        let payload = PrinterModel.p1.feedLinePayload(distanceMm: 1)
        #expect(payload == Data([0x18, 0x00]))
    }

    @Test func feedLinePayload_maxValue() {
        // distanceMm large enough to clamp to UInt16.max = 0xFFFF → LE bytes = [0xFF, 0xFF].
        let payload = PrinterModel.p1.feedLinePayload(distanceMm: 10_000)
        #expect(payload == Data([0xFF, 0xFF]))
    }

    @Test func feedLinePayload_alwaysTwoBytes() {
        // For any input, the payload is 2 bytes — that's what feedLine cmd expects.
        for mm in [0, 1, 10, 35, 100, 1000] {
            let payload = PrinterModel.p1.feedLinePayload(distanceMm: mm)
            #expect(payload.count == 2)
        }
    }

    // MARK: Measured invariant

    @Test func feedSteps_belowFirmwareFloor_stillReturnsExactValue() {
        // The firmware's 17.5mm floor is firmware behavior, unrelated to this function.
        // Invariant: this function still faithfully returns mm × dotsPerMm for distanceMm < 17;
        // it does not preempt firmware. OpenMiao's default 15mm setting depends on this:
        // pass 15, this returns 360 steps, firmware receives 360 and decides on its own floor of 17.5mm.
        #expect(PrinterModel.p1.feedSteps(distanceMm: 15) == 15 * UInt16(feedDotsPerMm))  // 360
        #expect(PrinterModel.p1.feedSteps(distanceMm: 15) == 360)
    }

    // MARK: Print length calculation

    @Test func p1_printLengthMillimeters_andMeasurement() {
        // P1: 384 dots / 48 mm = 8 dots/mm → 160 px = 20 mm.
        #expect(PrinterModel.p1.printLengthMillimeters(heightPx: 160) == 20)
        #expect(PrinterModel.p1.printLength(heightPx: 160) == Measurement(value: 20, unit: UnitLength.millimeters))
    }

    @Test func p2_printLengthMillimeters_andMeasurement() {
        // P2: 576 dots / 48 mm = 12 dots/mm → 240 px = 20 mm.
        #expect(PrinterModel.p2.printLengthMillimeters(heightPx: 240) == 20)
        #expect(PrinterModel.p2.printLength(heightPx: 240) == Measurement(value: 20, unit: UnitLength.millimeters))
    }

    @Test func fallbackWriteMtu_capsP2Only() {
        #expect(PrinterModel.p2.fallbackWriteMtu == 100)
        #expect(PrinterModel.p1.fallbackWriteMtu == nil)
        #expect(PrinterModel.unknown.fallbackWriteMtu == nil)
    }

    @Test func fallbackMaxInFlight_matchesExpectedDefaults() {
        #expect(PrinterModel.p1.fallbackMaxInFlight == 4)
        #expect(PrinterModel.p2.fallbackMaxInFlight == 6)
        #expect(PrinterModel.unknown.fallbackMaxInFlight == 4)
    }
}
