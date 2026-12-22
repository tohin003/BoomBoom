import BoomDesign
import CoreGraphics
import Foundation
import Metal
import simd
import Testing
@testable import FeatureNotch

/// The light as the real shader draws it, into a texture and not onto the screen: 2 pixels a point, on a 1512 pt screen.
struct LightPicture {
    static let width = 1512.0, half = 92.5, corner = 8.0
    static let white = CoverPalette(colors: [.init(red: 1, green: 1, blue: 1)], shares: [1])
    let notchHeight: Double
    let columns: Int, rows: Int
    /// The brightest the screen can show, 1 for white.
    let headroom: Float
    /// As the window server gets it: encoded, the colour already multiplied by the opacity it needs.
    private(set) var pixels: [SIMD4<Float>]

    init(
        _ flow: LightFlow, cover: CoverPalette = white, intensity: Double = 1, hasNotch: Bool = true, headroom: Float = 1,
        drift: Double = 0
    ) throws {
        let shader = try #require(LightShader.shared)
        (notchHeight, self.headroom) = (hasNotch ? 32 : 0, headroom)
        let size = CGSize(width: Self.width, height: notchHeight + Double(LightPlace.depth))
        (columns, rows) = (Int(size.width) * 2, Int(size.height) * 2)
        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: columns, height: rows, mipmapped: false)
        description.usage = .renderTarget
        description.storageMode = .shared
        let texture = try #require(shader.device.makeTexture(descriptor: description))
        var numbers = LightScene.Numbers(
            size: SIMD2(Float(size.width), Float(size.height)), middle: Float(Self.width / 2), half: Float(Self.half),
            height: Float(notchHeight), cornerRadius: Float(Self.corner), tilt: Float(flow.tilt), drift: Float(drift),
            headroom: headroom, titleLight: Float(LightPainter.titleLight))
        let profile = LightProfile(
            flow, halfWidth: Self.width / 2, middle: Self.half * 2, notchHeight: notchHeight, intensity: intensity
        ).samples.map { SIMD4(Float($0.halo), Float($0.depth), Float($0.rim), Float($0.seen)) }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        let commands = try #require(shader.commands.makeCommandBuffer())
        let encoder = try #require(commands.makeRenderCommandEncoder(descriptor: pass))
        encoder.setRenderPipelineState(shader.pipeline)
        encoder.setFragmentBytes(&numbers, length: MemoryLayout<LightScene.Numbers>.stride, index: 0)
        for (index, row) in [profile, LightStrip.row(cover)].enumerated() {
            encoder.setFragmentBytes(row, length: row.count * MemoryLayout<SIMD4<Float>>.stride, index: index + 1)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        var halves = [Float16](repeating: 0, count: columns * rows * 4)
        texture.getBytes(
            &halves, bytesPerRow: columns * 8, from: MTLRegionMake2D(0, 0, columns, rows), mipmapLevel: 0)
        pixels = (0..<columns * rows).map { at in
            SIMD4(Float(halves[at * 4]), Float(halves[at * 4 + 1]), Float(halves[at * 4 + 2]), Float(halves[at * 4 + 3]))
        }
    }

    /// The value at a place in points: `x` from the notch's middle to the right, `y` from the screen's edge down.
    func callAsFunction(_ x: Double, _ y: Double) -> SIMD4<Float> {
        let place = SIMD2((x + Self.width / 2) * 2 - 0.5, y * 2 - 0.5)
            .clamped(lowerBound: SIMD2(), upperBound: SIMD2(Double(columns - 1), Double(rows - 1)))
        let low = SIMD2(place.x.rounded(.down), place.y.rounded(.down)), part = SIMD2<Float>(place - low)
        let (left, top) = (Int(low.x), Int(low.y)), (right, bottom) = (min(left + 1, columns - 1), min(top + 1, rows - 1))
        func at(_ column: Int, _ row: Int) -> SIMD4<Float> { pixels[row * columns + column] }
        return simd_mix(
            simd_mix(at(left, top), at(right, top), SIMD4(repeating: part.x)),
            simd_mix(at(left, bottom), at(right, bottom), SIMD4(repeating: part.x)), SIMD4(repeating: part.y))
    }

    /// What is seen there over a desktop of one grey.
    func seen(_ x: Double, _ y: Double, over desktop: Float = 0) -> SIMD3<Float> {
        let value = self(x, y)
        return simd_clamp(SIMD3(value.x, value.y, value.z) + (1 - value.w) * desktop, SIMD3(), SIMD3(repeating: Float(Self.encoded(Double(headroom)))))
    }
    /// How bright that looks over a black desktop, 0...1 as the screen's own values go.
    func brightness(_ x: Double, _ y: Double) -> Double { Self.encoded(luminance(x, y)) }
    /// Relative luminance, as contrasts are counted.
    func luminance(_ x: Double, _ y: Double, over desktop: Float = 0) -> Double { Self.luminance(seen(x, y, over: desktop)) }
    func opacity(_ x: Double, _ y: Double) -> Double { Double(self(x, y).w) }

    static func luminance(_ color: SIMD3<Float>) -> Double {
        zip([0.2126, 0.7152, 0.0722], [color.x, color.y, color.z]).map { $0 * linear(Double($1)) }.reduce(0, +)
    }
    static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    static func encoded(_ c: Double) -> Double { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
}
