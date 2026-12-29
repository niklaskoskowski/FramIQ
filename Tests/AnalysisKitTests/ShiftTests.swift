import CoreGraphics
import Testing
@testable import AnalysisKit

struct ShiftTests {
    /// Random blocks, far wider than one photo.
    static func scenery(width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        var state: UInt64 = 7
        func random() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 40) / Double(1 << 24) }
        for _ in 0..<(width * height / 4000) {
            context.setFillColor(CGColor(gray: random(), alpha: 1))
            context.fill(CGRect(x: random() * Double(width) - 20, y: random() * Double(height) - 20, width: 20 + random() * 80, height: 20 + random() * 80))
        }
        return context.makeImage()!
    }

    @Test func measuresHowFarTheCameraTurned() throws {
        let wide = Self.scenery(width: 1400, height: 700)
        func view(_ x: Int, _ y: Int) throws -> ShiftImage {
            let part = try #require(wide.cropping(to: CGRect(x: x, y: y, width: 600, height: 400)))
            return try #require(ShiftImage(part))
        }
        let right = try #require(try view(100, 100).shift(to: view(340, 100)))
        #expect(abs(right.x - 0.4) < 0.02 && abs(right.y) < 0.02 && right.match > 0.8 && right.matchInPlace < 0.3)
        let left = try #require(try view(340, 100).shift(to: view(100, 100)))
        #expect(abs(left.x + 0.4) < 0.02)
        let down = try #require(try view(100, 50).shift(to: view(100, 250)))
        #expect(abs(down.y - 0.5) < 0.03 && abs(down.x) < 0.02 && down.match > 0.8)
        let elsewhere = try #require(try view(0, 0).shift(to: view(800, 300)))
        #expect(elsewhere.match < 0.6)
        let same = try #require(try view(100, 100).shift(to: view(100, 100)))
        #expect(same.matchInPlace > 0.99)
    }

    @Test func clearSkyProvesNothing() throws {
        let gray = GrayImage(width: 96, height: 64, pixels: [UInt8](repeating: 180, count: 96 * 64))
        let shift = try #require(ShiftImage(gray).shift(to: ShiftImage(gray)))
        #expect(shift.match < 0)
    }
}
