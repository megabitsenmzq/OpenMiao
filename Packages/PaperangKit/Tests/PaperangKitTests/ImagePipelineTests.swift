import CoreGraphics
import Foundation
import Testing
@testable import PaperangKit

@Suite struct ImagePipelineTests {

    // MARK: encode

    @Test func encode_allBlackBitmap_producesAllOnes() {
        let bitmap = ImagePipeline.Bitmap(
            width: 384,
            height: 4,
            pixels: Data(repeating: 1, count: 384 * 4)
        )
        let data = ImagePipeline.encode(bitmap)
        #expect(data.count == 48 * 4)
        #expect(data.allSatisfy { $0 == 0xFF })
    }

    @Test func encode_allWhiteBitmap_producesAllZeros() {
        let bitmap = ImagePipeline.Bitmap(
            width: 384,
            height: 2,
            pixels: Data(repeating: 0, count: 384 * 2)
        )
        let data = ImagePipeline.encode(bitmap)
        #expect(data.count == 48 * 2)
        #expect(data.allSatisfy { $0 == 0x00 })
    }

    @Test func encode_singlePixelLeftmost_setsHighestBit() {
        // Top-left pixel = 1, the rest are 0. First byte should be 0x80 (bit 7).
        var pixels = Data(repeating: 0, count: 384)
        pixels[0] = 1
        let bitmap = ImagePipeline.Bitmap(width: 384, height: 1, pixels: pixels)
        let data = ImagePipeline.encode(bitmap)
        #expect(data[0] == 0x80)
        #expect(data[1] == 0x00)
    }

    @Test func encode_singlePixelRightmostOfFirstByte_setsLowestBit() {
        // 8th pixel (index 7) = 1, the rest are 0. First byte should be 0x01 (bit 0).
        var pixels = Data(repeating: 0, count: 384)
        pixels[7] = 1
        let bitmap = ImagePipeline.Bitmap(width: 384, height: 1, pixels: pixels)
        let data = ImagePipeline.encode(bitmap)
        #expect(data[0] == 0x01)
    }

    @Test func encode_alternatingPattern_packsCorrectly() {
        // 10101010... pattern should pack into 0xAA.
        var pixels = Data(repeating: 0, count: 384)
        for i in stride(from: 0, to: 384, by: 2) { pixels[i] = 1 }
        let bitmap = ImagePipeline.Bitmap(width: 384, height: 1, pixels: pixels)
        let data = ImagePipeline.encode(bitmap)
        #expect(data.allSatisfy { $0 == 0xAA })
    }

    // MARK: makeBitmap

    @Test func makeBitmap_solidBlackImage_isAllPrinting() throws {
        let cg = try makeSolidColorImage(width: 100, height: 50, grayLevel: 0)
        let bitmap = try ImagePipeline.makeBitmap(from: cg, dithering: .threshold(127))
        #expect(bitmap.width == 384)
        #expect(bitmap.height > 0)
        #expect(bitmap.pixels.allSatisfy { $0 == 1 })
    }

    @Test func makeBitmap_solidWhiteImage_isAllBlank() throws {
        let cg = try makeSolidColorImage(width: 100, height: 50, grayLevel: 255)
        let bitmap = try ImagePipeline.makeBitmap(from: cg, dithering: .threshold(127))
        #expect(bitmap.pixels.allSatisfy { $0 == 0 })
    }

    @Test func makeBitmap_preservesAspectRatio() throws {
        let cg = try makeSolidColorImage(width: 192, height: 100, grayLevel: 0)
        let bitmap = try ImagePipeline.makeBitmap(from: cg, dithering: .threshold(127))
        // 192→384 is a 2x scale, so height should be 100*2 = 200.
        #expect(bitmap.height == 200)
    }

    // Orientation (top-down vs bottom-up) is verified by printing a known-orientation image on
    // a real device. The combinations of CGContext + flip matrices can cancel each other out,
    // which makes unit tests easy to fool, so we leave this to UI-level real-device verification.

    // MARK: Helpers

    private func makeSolidColorImage(width: Int, height: Int, grayLevel: UInt8) throws -> CGImage {
        var pixels = [UInt8](repeating: grayLevel, count: width * height)
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = pixels.withUnsafeMutableBytes { ptr in
            CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        }
        guard let image = ctx?.makeImage() else { throw ImagePipeline.PipelineError.contextCreationFailed }
        return image
    }

}
