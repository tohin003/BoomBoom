import BoomDesign
import Foundation
import Metal
import QuartzCore
import Synchronization

/// Everything one picture of the light needs.
struct LightScene: Sendable {
    /// What the shader reads as its `Scene`: the same fields in the same order. Lengths are points, counted from the
    /// window's top left corner down.
    struct Numbers: Sendable {
        var size: SIMD2<Float>
        /// The notch's middle, half its width, and its height (0 without one) and corners.
        var middle: Float
        var half: Float
        var height: Float
        var cornerRadius: Float
        /// Which side is louder: -1 left ... 1 right.
        var tilt: Float
        /// How far the colours have drifted (`LightStrip.drift`).
        var drift: Float
        /// How much brighter than white the screen can go now; 1 where it cannot.
        var headroom: Float
        var titleLight: Float
    }
    var numbers: Numbers
    /// `LightProfile`: halo, depth, rim, seen.
    var profile: [SIMD4<Float>]
    /// The colours (`LightStrip`).
    var strip: [SIMD4<Float>]
}

/// Draws the light into a Metal layer. It works on a queue of its own: waiting for the screen to hand over the next
/// picture must never hold up the app. A picture that comes while one waits replaces it.
final class LightPainter: @unchecked Sendable {
    let layer = CAMetalLayer()
    private let queue = DispatchQueue(label: "notch light", qos: .userInteractive)
    private let next = Mutex<LightScene?>(nil)
    /// For the demo's log: told of each picture's moment on the screen (host clock).
    static let onShown = Mutex<(@Sendable (Double) -> Void)?>(nil)

    /// The light goes at most this much brighter than white.
    static let brightest: CGFloat = 3
    /// The most light (relative luminance) that ever lies over the menu bar's titles and icons: under it, white text on
    /// a dark desktop and black text on a light one both keep a contrast of 4.5:1.
    static let titleLight = 0.105

    init(size: CGSize, scale: CGFloat) {
        layer.device = LightShader.shared?.device
        layer.pixelFormat = .rgba16Float
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedSRGB)
        layer.preferredDynamicRange = .high
        layer.contentsHeadroom = Self.brightest
        layer.isOpaque = false
        layer.framebufferOnly = true
        layer.contentsScale = scale
        layer.drawableSize = CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// Builds the shader (about a tenth of a second) away from the main thread, before the first light needs it.
    static func prepare() {
        DispatchQueue.global(qos: .utility).async { _ = LightShader.shared }
    }

    func paint(_ scene: LightScene) {
        let isWaiting = next.withLock { next in
            defer { next = scene }
            return next != nil
        }
        if !isWaiting { queue.async { autoreleasepool { self.paintNext() } } }
    }

    private func paintNext() {
        let scene = next.withLock { next in
            defer { next = nil }
            return next
        }
        guard var scene, let shader = LightShader.shared, let drawable = layer.nextDrawable(),
              let commands = shader.commands.makeCommandBuffer()
        else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(shader.pipeline)
        encoder.setFragmentBytes(&scene.numbers, length: MemoryLayout<LightScene.Numbers>.stride, index: 0)
        for (index, row) in [scene.profile, scene.strip].enumerated() {
            encoder.setFragmentBytes(row, length: row.count * MemoryLayout<SIMD4<Float>>.stride, index: index + 1)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if let onShown = Self.onShown.withLock({ $0 }) {
            drawable.addPresentedHandler { if $0.presentedTime > 0 { onShown($0.presentedTime) } }
        }
        commands.present(drawable)
        commands.commit()
    }
}

/// The light's shader, built once per run from its source: the Mac this app is built on has no Metal compiler of its
/// own, only the system's. Nil where there is no graphics device: the notch then keeps its island and has no light.
struct LightShader: Sendable {
    let device: any MTLDevice
    let commands: any MTLCommandQueue
    let pipeline: any MTLRenderPipelineState

    static let shared: LightShader? = {
        do {
            return try LightShader()
        } catch {
            NotchLog.logger.error("the light's shader does not build: \(error)")
            return nil
        }
    }()

    init?() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue() else { return nil }
        let library = try device.makeLibrary(source: Self.source, options: nil)
        let description = MTLRenderPipelineDescriptor()
        description.vertexFunction = library.makeFunction(name: "cover")
        description.fragmentFunction = library.makeFunction(name: "light")
        description.colorAttachments[0].pixelFormat = .rgba16Float
        self.device = device
        self.commands = commands
        pipeline = try device.makeRenderPipelineState(descriptor: description)
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Scene {
        float2 size;
        float middle, half_, height, cornerRadius, tilt, drift, headroom, titleLight;
    };
    struct Point { float4 position [[position]]; float2 at; };
    constant int samples = \(LightProfile.count), colors = \(LightStrip.count);
    constant float drapeWidth = \(LightProfile.drapeWidth), drapePower = \(LightProfile.drapePower);

    vertex Point cover(uint id [[vertex_id]]) {
        float2 corner = float2(float((id << 1) & 2), float(id & 2));
        return { float4(corner.x * 2 - 1, 1 - corner.y * 2, 0, 1), corner };
    }

    static float hash(float2 p) {
        float3 q = fract(float3(p.xyx) * 0.1031);
        q += dot(q, q.yzx + 33.33);
        return fract((q.x + q.y) * q.z);
    }
    static float3 encoded(float3 c) {
        return select(1.055 * pow(max(c, 0), 1 / 2.4) - 0.055, 12.92 * c, c <= 0.0031308);
    }
    // The smaller of two distances, with the corner between them rounded off over `k` points.
    static float rounded(float a, float b, float k) {
        float h = max(k - abs(a - b), 0.0) / k;
        return min(a, b) - h * h * k / 4;
    }
    // A smooth curve through a row of values (a cubic B-spline), `place` counted in values.
    static float4 curve(constant float4 *row, int count, float place) {
        int i = int(floor(place));
        float t = place - floor(place), u = 1 - t;
        float4 w = float4(u * u * u, 3 * t * t * t - 6 * t * t + 4, 3 * u * u * u - 6 * u * u + 4, t * t * t) / 6;
        float4 sum = 0;
        for (int k = 0; k < 4; k++) { sum += w[k] * row[clamp(i + k - 1, 0, count - 1)]; }
        return sum;
    }

    fragment float4 light(Point in [[stage_in]], constant Scene &u [[buffer(0)]],
                          constant float4 *profile [[buffer(1)]], constant float4 *strip [[buffer(2)]]) {
        float2 p = in.at * u.size;
        float x = p.x - u.middle, out = abs(x), whole = max(u.middle, u.size.x - u.middle);

        // How far from the edge: the screen's top, and round the notch, the corner between them turned as tightly as
        // the black shape turns it.
        float edge = p.y, d = p.y, under = 0;
        if (u.height > 0) {
            float2 q = float2(out - (u.half_ - u.cornerRadius), p.y - (u.height - u.cornerRadius));
            float box = length(max(q, 0)) + min(max(q.x, q.y), 0.0) - u.cornerRadius;
            edge = max(rounded(p.y, box, 6), 0.0);
            // The halo hangs from the notch's lower edge and, beside it, from a curve that runs up to the screen's
            // edge: one light, with no step where the notch ends.
            float beside = max(out - u.half_, 0.0), drape = exp(-pow(beside / drapeWidth, drapePower));
            float over = p.y - u.height * drape;
            d = 0.5 * (over + sqrt(over * over + 16));
            // Below the menu bar there are no titles to spare.
            under = smoothstep(-6.0, 3.0 + 0.3 * beside, p.y - u.height) * drape;
        }

        float4 here = curve(profile, samples, pow(saturate(out / whole), 1 / 1.5) * float(samples - 1));
        float seen = saturate(here.w + (x < 0 ? -1 : 1) * u.drift * sin(M_PI_F * saturate(here.w)));
        float3 color = curve(strip, colors, seen * float(colors) - 0.5).rgb;

        // The halo. Over the menu bar's titles and icons it comes near `titleLight` and never past it; all its
        // strength is in the few points above them.
        float bright = max(dot(color, float3(0.2126, 0.7152, 0.0722)), 0.1);
        float spared = here.x / (1 + here.x * bright / u.titleLight), depth = max(here.y, 0.5);
        float shape = 0.6 * exp(-d / depth) + 0.4 * exp(-pow(d / (2 * depth), 2));
        float e = mix(spared, here.x, under) * shape + 0.5 * here.x * exp(-edge / 1.6);
        // Nothing is left where the window ends.
        float left = saturate(1 - pow(p.y / u.size.y, 3));
        e = (e * left * left + here.z * exp(-edge * edge)) * (1 + 0.35 * u.tilt * x / sqrt(x * x + 120 * 120));

        // Where it is strongest it turns white-hot, and brighter than white where the screen can.
        float3 lit = mix(color, float3(1), 0.6 * smoothstep(1.0, 4.0, e)) * u.headroom * (1 - exp(-e / u.headroom));
        float3 shown = encoded(lit);
        float peak = max(max(shown.r, shown.g), shown.b);
        // A little grain, less than one step of the screen's, so the long falloff shows no bands.
        float grain = (hash(in.position.xy) + hash(in.position.yx + 71) - 1) / 255;
        shown = max(shown + grain * smoothstep(0.0, 0.03, peak), 0);
        // An alpha smaller than the colour adds light to what is underneath instead of covering it; over the titles
        // it is smaller still, or white ones would go dim.
        float cover = min(0.8 * peak, mix(0.1, 0.8, max(under, exp(-edge * edge / 9))));
        return float4(shown, cover);
    }
    """
}
