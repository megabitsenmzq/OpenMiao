import Foundation

// Print frame pipeline: turn an MSB-encoded bitmap into wire frames.
public enum PrintPipeline {
    /// Slice the encoded bitmap byte stream into a sequence of printData frames.
    /// - Parameters:
    ///   - encodedBitmap: bit stream laid out as `model.lineWidth/8` bytes/row.
    ///   **Byte count must be an integer multiple of bytes-per-row** — otherwise the
    ///   last frame is short and firmware behavior is undefined.
    ///   - model: determines `lineWidth` / `rowsPerChunk` / `printDataSequence`.
    ///   - crcSeed: seed used for each frame's CRC32.
    /// - Returns: a list of complete printData frames. Each frame is
    ///   `[0x02][cmd][seq][len LE][payload][CRC LE][0x03]`, length =
    ///   `payload.count + 10`. Empty input returns an empty array.
    public static func makeFrameStream(
        encodedBitmap: Data,
        model: PrinterModel,
        crcSeed: UInt32
    ) -> [Data] {
        let bytesPerRow = model.lineWidth / 8
        let chunkBytes = bytesPerRow * model.rowsPerChunk
        guard !encodedBitmap.isEmpty, chunkBytes > 0 else { return [] }

        let totalFrames = (encodedBitmap.count + chunkBytes - 1) / chunkBytes
        var frames: [Data] = []
        frames.reserveCapacity(totalFrames)

        var offset = encodedBitmap.startIndex
        let endIndex = encodedBitmap.endIndex
        while offset < endIndex {
            let chunkEnd = encodedBitmap.index(offset, offsetBy: chunkBytes, limitedBy: endIndex) ?? endIndex
            let chunk = encodedBitmap[offset..<chunkEnd]
            let packed = Frame.pack(
                command: .printData,
                payload: Data(chunk),
                seed: crcSeed,
                sequence: model.printDataSequence
            )
            frames.append(packed)
            offset = chunkEnd
        }
        return frames
    }
}
