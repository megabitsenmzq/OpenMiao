import CoreGraphics
import Foundation

// Image processing.
public enum ImagePipeline {
    // Default line width for P1 (kept as a default; caller can override per model; P2 = 576).
    public static let lineWidth = 384

    // Three available dithering algorithms.
    public enum Dithering: Sendable, Equatable {
        case threshold(UInt8)
        case atkinson        // diffuses 1/8 each to 6 neighbors; highlights are brighter, edges sharper
        case floydSteinberg  // diffuses 7/3/5/1 /16 to 4 neighbors; smoother grayscale, closer to the official app

        public static let defaultThreshold: Dithering = .threshold(127)
    }

    // 384-wide, 1 byte/pixel (0 / 1) binary bitmap.
    public struct Bitmap: Sendable, Equatable {
        public let width: Int
        public let height: Int
        public let pixels: Data

        public init(width: Int, height: Int, pixels: Data) {
            precondition(pixels.count == width * height, "pixels length does not match width*height")
            self.width = width
            self.height = height
            self.pixels = pixels
        }
    }

    public enum PipelineError: Error, Sendable {
        case contextCreationFailed
        case invalidImage
    }

    // MARK: Public entry points

    public static func makeBitmap(
        from image: CGImage,
        dithering: Dithering = .atkinson,
        contrast: Double = 1.0,
        lineWidth: Int = ImagePipeline.lineWidth
    ) throws -> Bitmap {
        guard image.width > 0 && image.height > 0 else { throw PipelineError.invalidImage }

        let width = lineWidth
        let height = max(1, Int((Double(image.height) * Double(lineWidth) / Double(image.width)).rounded()))

        var gray = try renderGrayscale(image, width: width, height: height)
        if contrast != 1.0 {
            gray = applyContrast(gray, factor: contrast)
        }

        let bits: Data
        switch dithering {
        case .threshold(let t):
            bits = simpleThreshold(gray: gray, value: t)
        case .atkinson:
            bits = atkinson(gray: gray, width: width, height: height)
        case .floydSteinberg:
            bits = floydSteinberg(gray: gray, width: width, height: height)
        }
        return Bitmap(width: width, height: height, pixels: bits)
    }

    // Render a preview image.
    public static func renderPreviewImage(from bitmap: Bitmap) -> CGImage? {
        var expanded = Data(count: bitmap.pixels.count)
        expanded.withUnsafeMutableBytes { dstRaw in
            bitmap.pixels.withUnsafeBytes { srcRaw in
                guard let s = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let d = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return }
                for i in 0..<bitmap.pixels.count {
                    d[i] = s[i] != 0 ? 0 : 255
                }
            }
        }
        guard let provider = CGDataProvider(data: expanded as CFData) else { return nil }
        return CGImage(
            width: bitmap.width,
            height: bitmap.height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: bitmap.width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    // Pack into the wire byte stream.
    public static func encode(_ bitmap: Bitmap) -> Data {
        precondition(bitmap.width % 8 == 0, "width must be a multiple of 8")
        let bytesPerRow = bitmap.width / 8
        var output = Data(count: bytesPerRow * bitmap.height)
        output.withUnsafeMutableBytes { outRaw in
            bitmap.pixels.withUnsafeBytes { pxRaw in
                guard let outBase = outRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let pxBase = pxRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return }
                for y in 0..<bitmap.height {
                    for x in 0..<bitmap.width {
                        if pxBase[y * bitmap.width + x] != 0 {
                            let bitIndex = 7 - (x & 7)
                            outBase[y * bytesPerRow + x / 8] |= UInt8(1) << bitIndex
                        }
                    }
                }
            }
        }
        return output
    }

    // MARK: Private implementation

    private static func renderGrayscale(_ image: CGImage, width: Int, height: Int) throws -> Data {
        let size = width * height
        // Apple's docs recommend 16-byte-aligned CGContext data. `Data`'s internal
        // storage doesn't guarantee alignment, which can force CG onto a slow path
        // or even mis-render. Allocate aligned memory explicitly.
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        // Initialize to white.
        raw.initializeMemory(as: UInt8.self, repeating: 255, count: size)

        guard let ctx = CGContext(
            data: raw,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            throw PipelineError.contextCreationFailed
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Data(bytes: raw, count: size)
    }

    private static func simpleThreshold(gray: Data, value: UInt8) -> Data {
        var out = Data(count: gray.count)
        gray.withUnsafeBytes { src in
            out.withUnsafeMutableBytes { dst in
                guard let s = src.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let d = dst.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return }
                for i in 0..<gray.count {
                    d[i] = s[i] < value ? 1 : 0
                }
            }
        }
        return out
    }

    // Contrast adjustment. factor = 1.0 leaves it unchanged; >1 increases contrast; <1 decreases.
    // Formula: adjusted = (pixel - 128) * factor + 128, clipped to 0..255.
    private static func applyContrast(_ gray: Data, factor: Double) -> Data {
        var out = Data(count: gray.count)
        out.withUnsafeMutableBytes { dstRaw in
            gray.withUnsafeBytes { srcRaw in
                guard let s = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let d = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return }
                for i in 0..<gray.count {
                    let v = (Double(s[i]) - 128.0) * factor + 128.0
                    d[i] = UInt8(max(0, min(255, Int(v.rounded()))))
                }
            }
        }
        return out
    }

    private static func makeGrayscaleWorkBuffer(_ gray: Data) -> [Int] {
        var work = [Int](repeating: 0, count: gray.count)
        gray.withUnsafeBytes { ptr in
            for i in 0..<gray.count {
                work[i] = Int(ptr[i])
            }
        }
        return work
    }

    // Floyd-Steinberg error-diffusion dithering. Error is spread 7/3/5/1 (/16) to four neighbors:
    //              X 7/16
    //   3/16 5/16 1/16
    // Smoother grayscale gradients than Atkinson; the official app uses this family.
    private static func floydSteinberg(gray: Data, width: Int, height: Int) -> Data {
        var work = makeGrayscaleWorkBuffer(gray)
        var result = Data(count: gray.count)
        let threshold = 127

        result.withUnsafeMutableBytes { rawDst in
            guard let dst = rawDst.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    let old = work[i]
                    let isBlack = old < threshold
                    dst[i] = isBlack ? 1 : 0
                    let quantized = isBlack ? 0 : 255
                    let err = old - quantized

                    if x + 1 < width  { work[i + 1]             += err * 7 / 16 }
                    if y + 1 < height {
                        if x > 0       { work[i + width - 1]      += err * 3 / 16 }
                                         work[i + width]          += err * 5 / 16
                        if x + 1 < width { work[i + width + 1]    += err * 1 / 16 }
                    }
                }
            }
        }
        return result
    }

    // Atkinson error-diffusion dithering. Each pixel's quantization error is spread 1/8 to six neighbors:
    //         . X +1 +2
    //   -1 +1 +1 +1
    //         . +2
    // Contrast is a bit stronger than the official app.
    private static func atkinson(gray: Data, width: Int, height: Int) -> Data {
        var work = makeGrayscaleWorkBuffer(gray)
        var result = Data(count: gray.count)
        let threshold = 127

        result.withUnsafeMutableBytes { rawDst in
            guard let dst = rawDst.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    let old = work[i]
                    let isBlack = old < threshold
                    dst[i] = isBlack ? 1 : 0
                    let quantized = isBlack ? 0 : 255
                    let err = (old - quantized) / 8

                    if x + 1 < width  { work[i + 1]               += err }
                    if x + 2 < width  { work[i + 2]               += err }
                    if y + 1 < height {
                        if x > 0       { work[i + width - 1]        += err }
                                         work[i + width]            += err
                        if x + 1 < width { work[i + width + 1]      += err }
                    }
                    if y + 2 < height { work[i + 2 * width]         += err }
                }
            }
        }
        return result
    }
}
