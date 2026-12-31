import AppKit
import Metal
import MetalKit
import SwiftUI

/// GPU-side particle seed matching the MSL `ThanosParticle` struct layout (48 bytes, 16-byte aligned).
struct ThanosGPUParticle {
    var origin: SIMD2<Float>
    var drift: SIMD2<Float>
    var delay: Float
    var curlFreq: Float
    var curlAmp: Float
    var phase: Float
    var size: Float
    var kind: UInt32
    var pad0: Float = 0
    var pad1: Float = 0
}

/// Per-frame GPU uniforms passed to the Metal Thanos Snap vertex & fragment shaders.
struct ThanosGPUUniforms {
    var t: Float
    var scaleFactor: Float
    var cardOrigin: SIMD2<Float>
    var cardSize: SIMD2<Float>
    var viewSize: SIMD2<Float>
    var tintColor: SIMD4<Float>
    var ashColor: SIMD4<Float>
    var pearlColor: SIMD4<Float>
}

/// Shared Apple Silicon Metal pipeline compiled once at runtime via Apple's built-in Metal compiler
/// (zero Xcode/xcrun dependency; renders 16,000+ anti-aliased glowing dust particles in a single GPU draw call).
final class ThanosMetalPipeline: @unchecked Sendable {
    static let shared = ThanosMetalPipeline()

    let device: (any MTLDevice)?
    let commandQueue: (any MTLCommandQueue)?
    let pipelineState: (any MTLRenderPipelineState)?

    private var cachedBuffers: [Int: any MTLBuffer] = [:]
    private let bufferLock = NSLock()

    var isAvailable: Bool {
        device != nil && commandQueue != nil && pipelineState != nil
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct ThanosParticle {
        float2 origin;
        float2 drift;
        float delay;
        float curlFreq;
        float curlAmp;
        float phase;
        float size;
        uint kind;
        float pad0;
        float pad1;
    };

    struct Uniforms {
        float t;
        float scaleFactor;
        float2 cardOrigin;
        float2 cardSize;
        float2 viewSize;
        float4 tintColor;
        float4 ashColor;
        float4 pearlColor;
    };

    struct VertexOut {
        float4 position [[position]];
        float pointSize [[point_size]];
        float4 color;
        uint kind;
    };

    vertex VertexOut thanos_vertex(
        const device ThanosParticle* particles [[buffer(0)]],
        constant Uniforms& u [[buffer(1)]],
        uint vid [[vertex_id]]
    ) {
        VertexOut out;
        ThanosParticle p = particles[vid];
        float localT = (u.t - p.delay) / max(0.24, 1.0 - p.delay);

        if (localT <= 0.005 || localT >= 0.996) {
            out.position = float4(-2.0, -2.0, 0.0, 1.0);
            out.pointSize = 0.0;
            out.color = float4(0.0);
            out.kind = p.kind;
            return out;
        }

        float easeOut = 1.0 - pow(1.0 - localT, 1.85);
        float fadeIn = min(1.0, localT * 6.5);
        float fadeOut = pow(1.0 - localT, 1.38);
        float alpha = fadeIn * fadeOut;

        if (alpha <= 0.03) {
            out.position = float4(-2.0, -2.0, 0.0, 1.0);
            out.pointSize = 0.0;
            out.color = float4(0.0);
            out.kind = p.kind;
            return out;
        }

        float pi = 3.14159265359;
        float breezeWaveY = sin(localT * p.curlFreq * pi + p.phase) * p.curlAmp * (0.30 + localT * 0.85);
        float breezeDriftX = cos(localT * (p.curlFreq * 1.15) * pi + p.phase) * (p.curlAmp * 0.26) * localT;

        float px = u.cardOrigin.x + p.origin.x * u.cardSize.x + p.drift.x * easeOut + (localT * localT * 36.0) + breezeDriftX;
        float py = u.cardOrigin.y + p.origin.y * u.cardSize.y + p.drift.y * easeOut - (localT * localT * 14.0) + breezeWaveY;

        // Convert top-left view coordinates (pt) to Metal NDC (-1...1, Y-up)
        float ndcX = (px / max(1.0, u.viewSize.x)) * 2.0 - 1.0;
        float ndcY = 1.0 - (py / max(1.0, u.viewSize.y)) * 2.0;

        float s = max(0.55, p.size * (1.0 - localT * 0.45));
        float3 baseRGB = (p.kind == 2u) ? u.tintColor.rgb : ((p.kind == 1u) ? u.pearlColor.rgb : u.ashColor.rgb);
        float intensity = (p.kind == 2u) ? 0.92 : ((p.kind == 1u) ? 0.78 : 0.68);

        out.position = float4(ndcX, ndcY, 0.0, 1.0);
        out.pointSize = s * u.scaleFactor * (p.kind == 2u ? 1.55 : 1.25);
        out.color = float4(baseRGB, alpha * intensity);
        out.kind = p.kind;
        return out;
    }

    fragment float4 thanos_fragment(
        VertexOut in [[stage_in]],
        float2 pointCoord [[point_coord]]
    ) {
        float2 centered = pointCoord - float2(0.5, 0.5);
        // Subtle horizontal breeze elongation for luminous ember motes
        if (in.kind == 2u) {
            centered.y *= 1.38;
        }
        float dist = length(centered) * 2.0;
        if (dist > 1.0) {
            discard_fragment();
        }
        float softEdge = 1.0 - smoothstep(0.45, 1.0, dist);
        float a = in.color.a * softEdge;
        return float4(in.color.rgb * a, a);
    }
    """

    private init() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue(),
              let library = try? dev.makeLibrary(source: Self.shaderSource, options: nil),
              let vFunc = library.makeFunction(name: "thanos_vertex"),
              let fFunc = library.makeFunction(name: "thanos_fragment") else {
            self.device = nil
            self.commandQueue = nil
            self.pipelineState = nil
            return
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vFunc
        desc.fragmentFunction = fFunc
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].rgbBlendOperation = .add
        desc.colorAttachments[0].alphaBlendOperation = .add
        // Premultiplied alpha blending for razor-sharp transparent overlay over macOS windows
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        self.device = dev
        self.commandQueue = queue
        self.pipelineState = try? dev.makeRenderPipelineState(descriptor: desc)
    }

    func particleBuffer(forCount requestedCount: Int) -> (buffer: any MTLBuffer, count: Int)? {
        guard let device else { return nil }
        let bucketCount: Int = if requestedCount >= 2800 {
            16_000
        } else if requestedCount >= 1200 {
            12_000
        } else {
            2_400
        }

        bufferLock.lock()
        defer { bufferLock.unlock() }
        if let existing = cachedBuffers[bucketCount] {
            return (existing, bucketCount)
        }

        var seed: UInt64 = 0x5041535445415243
        func nextUnit() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF)
        }

        var particles: [ThanosGPUParticle] = []
        particles.reserveCapacity(bucketCount)
        for idx in 0..<bucketCount {
            let ox = nextUnit()
            let oy = nextUnit()
            let wave = ox * 0.34 + (1.0 - oy) * 0.10 + nextUnit() * 0.08
            let roll = idx % 10
            let kind: UInt32 = (roll == 0 || roll == 5) ? 2 : (roll % 2 == 0 ? 1 : 0)
            let size: Double = switch kind {
            case 2: 1.10 + nextUnit() * 1.20
            case 1: 0.90 + nextUnit() * 0.95
            default: 0.52 + nextUnit() * 0.68
            }
            let driftX = 68.0 + pow(nextUnit(), 0.80) * 145.0
            let driftY = -(18.0 + pow(nextUnit(), 0.85) * 66.0)
            let curlFreq = 1.2 + nextUnit() * 2.2
            let curlAmp = 3.5 + nextUnit() * 9.0
            let phase = nextUnit() * 2.0 * .pi
            particles.append(ThanosGPUParticle(
                origin: SIMD2<Float>(Float(ox), Float(oy)),
                drift: SIMD2<Float>(Float(driftX), Float(driftY)),
                delay: Float(min(0.48, wave)),
                curlFreq: Float(curlFreq),
                curlAmp: Float(curlAmp),
                phase: Float(phase),
                size: Float(size),
                kind: kind
            ))
        }

        let byteLength = particles.count * MemoryLayout<ThanosGPUParticle>.stride
        guard let buf = device.makeBuffer(bytes: particles, length: byteLength, options: [.storageModeShared]) else {
            return nil
        }
        cachedBuffers[bucketCount] = buf
        return (buf, bucketCount)
    }
}

/// Transparent, 120Hz Apple Silicon GPU Metal view rendering up to 16,000 anti-aliased Thanos Snap particles in 1 draw call.
struct ThanosMetalParticleView: NSViewRepresentable {
    let t: Double
    let particleCount: Int
    let bleedLeading: CGFloat
    let bleedTrailing: CGFloat
    let bleedTop: CGFloat
    let bleedBottom: CGFloat
    let tintNSColor: NSColor
    let isDark: Bool

    func makeCoordinator() -> Renderer {
        Renderer()
    }

    func makeNSView(context: Context) -> MTKView {
        let mtkView = MTKView(frame: .zero, device: ThanosMetalPipeline.shared.device)
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtkView.wantsLayer = true
        mtkView.layer?.isOpaque = false
        mtkView.layer?.backgroundColor = NSColor.clear.cgColor
        if let metalLayer = mtkView.layer as? CAMetalLayer {
            metalLayer.isOpaque = false
            metalLayer.presentsWithTransaction = false
        }
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = true
        mtkView.delegate = context.coordinator
        return mtkView
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        context.coordinator.update(
            t: t,
            particleCount: particleCount,
            bleedLeading: bleedLeading,
            bleedTrailing: bleedTrailing,
            bleedTop: bleedTop,
            bleedBottom: bleedBottom,
            tintNSColor: tintNSColor,
            isDark: isDark
        )
        nsView.setNeedsDisplay(nsView.bounds)
    }

    @MainActor
    final class Renderer: NSObject, MTKViewDelegate {
        private var t: Double = 0
        private var particleCount: Int = 2400
        private var bleedLeading: CGFloat = 100
        private var bleedTrailing: CGFloat = 195
        private var bleedTop: CGFloat = 130
        private var bleedBottom: CGFloat = 100
        private var tintRGBA: SIMD4<Float> = SIMD4<Float>(0.2, 0.5, 1.0, 1.0)
        private var isDark: Bool = true

        func update(
            t: Double,
            particleCount: Int,
            bleedLeading: CGFloat,
            bleedTrailing: CGFloat,
            bleedTop: CGFloat,
            bleedBottom: CGFloat,
            tintNSColor: NSColor,
            isDark: Bool
        ) {
            self.t = t
            self.particleCount = particleCount
            self.bleedLeading = bleedLeading
            self.bleedTrailing = bleedTrailing
            self.bleedTop = bleedTop
            self.bleedBottom = bleedBottom
            self.isDark = isDark
            let srgb = tintNSColor.usingColorSpace(.sRGB) ?? NSColor.controlAccentColor
            self.tintRGBA = SIMD4<Float>(
                Float(srgb.redComponent),
                Float(srgb.greenComponent),
                Float(srgb.blueComponent),
                1.0
            )
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            let pipe = ThanosMetalPipeline.shared
            guard let queue = pipe.commandQueue,
                  let pso = pipe.pipelineState,
                  let renderPass = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable,
                  let (particleBuffer, count) = pipe.particleBuffer(forCount: particleCount),
                  let cmdBuffer = queue.makeCommandBuffer(),
                  let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: renderPass) else {
                return
            }

            let viewW = max(1.0, view.bounds.width)
            let viewH = max(1.0, view.bounds.height)
            let cardW = max(1.0, viewW - bleedLeading - bleedTrailing)
            let cardH = max(1.0, viewH - bleedTop - bleedBottom)
            let scale = Float(view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)

            let ashRGB: SIMD4<Float> = isDark
                ? SIMD4<Float>(0.84, 0.84, 0.84, 1.0)
                : SIMD4<Float>(0.36, 0.36, 0.36, 1.0)
            let pearlRGB: SIMD4<Float> = isDark
                ? SIMD4<Float>(0.96, 0.96, 0.96, 1.0)
                : SIMD4<Float>(0.55, 0.55, 0.55, 1.0)

            var uniforms = ThanosGPUUniforms(
                t: Float(t),
                scaleFactor: scale,
                cardOrigin: SIMD2<Float>(Float(bleedLeading), Float(bleedTop)),
                cardSize: SIMD2<Float>(Float(cardW), Float(cardH)),
                viewSize: SIMD2<Float>(Float(viewW), Float(viewH)),
                tintColor: tintRGBA,
                ashColor: ashRGB,
                pearlColor: pearlRGB
            )

            encoder.setRenderPipelineState(pso)
            encoder.setVertexBuffer(particleBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ThanosGPUUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
            encoder.endEncoding()

            cmdBuffer.present(drawable)
            cmdBuffer.commit()
        }
    }
}
