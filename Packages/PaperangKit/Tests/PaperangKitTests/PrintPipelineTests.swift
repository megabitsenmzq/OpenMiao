import Foundation
import Testing
@testable import PaperangKit

// PrintPipeline is a pure protocol-layer function — this suite cross-checks via Frame.parse
// (parse the pipeline's output frames and verify payload / cmd byte / seq line up). CRC
// correctness is covered by the golden-hex tests in FrameTests; we don't duplicate it here.
@Suite struct PrintPipelineTests {
    @Test func emptyInput_returnsEmptyStream() {
        let frames = PrintPipeline.makeFrameStream(
            encodedBitmap: Data(),
            model: .p1,
            crcSeed: Frame.negotiatedSeed
        )
        #expect(frames.isEmpty)
    }

    @Test func p1_singleFullChunk_oneFrame() {
        // P1: rowsPerChunk=21, lineWidth=384 → bytesPerRow=48 → chunk = 21×48 = 1008 B.
        let bitmap = Data(repeating: 0x55, count: 1008)
        let frames = PrintPipeline.makeFrameStream(
            encodedBitmap: bitmap,
            model: .p1,
            crcSeed: Frame.negotiatedSeed
        )
        #expect(frames.count == 1)
        let parsed = Frame.parse(frames[0])
        #expect(parsed.count == 1)
        #expect(parsed[0].command == CommandByte.printData.rawValue)
        #expect(parsed[0].sequence == 0)            // P1 printData seq=0.
        #expect(parsed[0].payload == bitmap)
    }

    @Test func p1_multipleFullChunks_correctCount() {
        // P1: two full chunks = 2 × 1008 = 2016 B.
        let bitmap = Data(repeating: 0x33, count: 1008 * 2)
        let frames = PrintPipeline.makeFrameStream(
            encodedBitmap: bitmap,
            model: .p1,
            crcSeed: Frame.negotiatedSeed
        )
        #expect(frames.count == 2)
        for frame in frames {
            let parsed = Frame.parse(frame)
            #expect(parsed.count == 1)
            #expect(parsed[0].payload.count == 1008)
        }
    }

    @Test func p1_partialLastFrame_notPadded() {
        // P1: one full chunk + one partial (1008 + 48 = 1056 B = 22 rows × 48 B/row).
        let bitmap = Data(repeating: 0xFF, count: 1008 + 48)
        let frames = PrintPipeline.makeFrameStream(
            encodedBitmap: bitmap,
            model: .p1,
            crcSeed: Frame.negotiatedSeed
        )
        #expect(frames.count == 2)
        let first = Frame.parse(frames[0])
        let last = Frame.parse(frames[1])
        #expect(first[0].payload.count == 1008)
        #expect(last[0].payload.count == 48)        // Partial frames are not padded.
    }

    @Test func crcSeed_affectsCRCButNotPayload() {
        // Same bitmap, different seed → different frame bytes (CRC differs) but identical payload.
        let bitmap = Data(repeating: 0x77, count: 100)
        let frames1 = PrintPipeline.makeFrameStream(
            encodedBitmap: bitmap,
            model: .p1,
            crcSeed: Frame.initialSeed
        )
        let frames2 = PrintPipeline.makeFrameStream(
            encodedBitmap: bitmap,
            model: .p1,
            crcSeed: Frame.negotiatedSeed
        )
        #expect(frames1.count == frames2.count)
        #expect(frames1 != frames2)                 // Different seed → different CRC → different bytes.
        // But the decoded payloads should be identical.
        let payload1 = Frame.parse(frames1[0])[0].payload
        let payload2 = Frame.parse(frames2[0])[0].payload
        #expect(payload1 == payload2)
    }

    @Test func unknownModel_fallsBackToP1Behavior() {
        // .unknown falls back to P1 parameters (lineWidth=384, rowsPerChunk=21, seq=0) —
        // matches the fallthrough switch in PrinterModel.
        let bitmap = Data(repeating: 0x42, count: 1008)
        let unknownFrames = PrintPipeline.makeFrameStream(
            encodedBitmap: bitmap,
            model: .unknown,
            crcSeed: Frame.negotiatedSeed
        )
        let p1Frames = PrintPipeline.makeFrameStream(
            encodedBitmap: bitmap,
            model: .p1,
            crcSeed: Frame.negotiatedSeed
        )
        #expect(unknownFrames == p1Frames)
    }

    @Test func concatenatedPayloads_reconstructInputExactly() {
        // Concatenating multi-frame payloads must equal the original bitmap (no dropped, duplicated, or reordered bytes).
        let bitmap = Data((0..<3000).map { UInt8($0 & 0xff) })
        let frames = PrintPipeline.makeFrameStream(
            encodedBitmap: bitmap,
            model: .p1,
            crcSeed: Frame.negotiatedSeed
        )
        var recovered = Data()
        for frame in frames {
            let parsed = Frame.parse(frame)
            #expect(parsed.count == 1)
            recovered.append(parsed[0].payload)
        }
        #expect(recovered == bitmap)
    }

    @Test func p2_singleFullChunk_oneFrame() {
        // P2: rowsPerChunk=14, lineWidth=576 → bytesPerRow=72 → chunk = 14×72 = 1008 B.
        let bitmap = Data(repeating: 0x55, count: 14 * 72)
        let frames = PrintPipeline.makeFrameStream(
            encodedBitmap: bitmap,
            model: .p2,
            crcSeed: Frame.negotiatedSeed
        )
        #expect(frames.count == 1)
        let parsed = Frame.parse(frames[0])
        #expect(parsed.count == 1)
        #expect(parsed[0].command == CommandByte.printData.rawValue)
        #expect(parsed[0].sequence == 0)
        #expect(parsed[0].payload == bitmap)
    }

    @Test func p2_concatenatedPayloads_alsoReconstruct() {
        // Same check on P2 (chunk size matches P1 numerically, but the code path uses model.rowsPerChunk=14).
        let bitmap = Data((0..<5000).map { UInt8($0 & 0xff) })
        let frames = PrintPipeline.makeFrameStream(
            encodedBitmap: bitmap,
            model: .p2,
            crcSeed: Frame.negotiatedSeed
        )
        var recovered = Data()
        for frame in frames {
            let parsed = Frame.parse(frame)
            recovered.append(parsed[0].payload)
        }
        #expect(recovered == bitmap)
    }

    @Test func frameStructure_correctEnvelope() {
        // Standalone check of frame envelope: SOF=0x02 / cmd=printData(0) / seq=expected per model /
        // len=payload.count LE / CRC=4B / EOF=0x03 / total = payload.count + 10.
        let payloadSize = 1008
        let bitmap = Data(repeating: 0x11, count: payloadSize)
        let frames = PrintPipeline.makeFrameStream(
            encodedBitmap: bitmap,
            model: .p2,
            crcSeed: Frame.negotiatedSeed
        )
        let frame = frames[0]
        #expect(frame.count == payloadSize + 10)
        #expect(frame.first == 0x02)
        #expect(frame.last == 0x03)
        #expect(frame[1] == CommandByte.printData.rawValue)
        #expect(frame[2] == 0)                      // P2 seq.
        #expect(frame[3] == UInt8(payloadSize & 0xff))
        #expect(frame[4] == UInt8(payloadSize >> 8))
    }
}
