import MetalKit
import Observation
import simd
import SwiftUI

/// The welcome step's sky: stars drawn by `OnboardingSpace.metal`, which stay put and fade while the
/// step's planet and text slide off. The gradient shows until the first frame is ready, and instead of
/// it if Metal or the textures aren't available.
struct OnboardingSpaceBackdrop: View {
    /// Nil without Metal. Passed in so going back to the welcome step keeps the textures and the spin.
    let renderer: OnboardingSpaceRenderer?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // The website's fallback gradient, turned to run down from the planet.
            LinearGradient(
                stops: [
                    .init(color: Color(.sRGB, red: 11 / 255, green: 29 / 255, blue: 82 / 255), location: 0),
                    .init(color: Color(.sRGB, red: 6 / 255, green: 16 / 255, blue: 46 / 255), location: 0.25),
                    .init(color: Color(.sRGB, red: 2 / 255, green: 3 / 255, blue: 10 / 255), location: 0.6),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            if let renderer {
                OnboardingSpaceMetalView(renderer: renderer, layer: .stars, reduceMotion: reduceMotion)
                    .opacity(renderer.hasDrawn ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeIn(duration: 1.4), value: renderer.hasDrawn)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// The welcome step's rotating Earth and its atmosphere, transparent over the backdrop's stars.
struct OnboardingPlanetView: View {
    /// How far the layer overhangs the sheet on each side, for the planet to slide off whole: past the
    /// widest the disc gets inside the sheet (about 40pt) and its bright glow, with room to fade out
    /// what's left of the glow.
    private static let overhang: CGFloat = 200

    /// Nil without Metal, when there's no planet to draw.
    let renderer: OnboardingSpaceRenderer?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let renderer {
            OnboardingSpaceMetalView(renderer: renderer, layer: .planet, reduceMotion: reduceMotion)
                .opacity(renderer.hasDrawn ? 1 : 0)
                .animation(reduceMotion ? nil : .easeIn(duration: 1.4), value: renderer.hasDrawn)
                .frame(width: OnboardingView.width + 2 * Self.overhang)
                // Lays out at the sheet's width, with the overhang centered on it.
                .frame(width: OnboardingView.width)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
    }
}

private struct OnboardingSpaceMetalView: NSViewRepresentable {
    let renderer: OnboardingSpaceRenderer
    let layer: SpaceMetalView.Layer
    let reduceMotion: Bool

    func makeNSView(context: Context) -> SpaceMetalView {
        let view = SpaceMetalView(frame: .zero, device: renderer.device)
        view.spaceLayer = layer
        view.colorPixelFormat = OnboardingSpaceRenderer.pixelFormat
        // The shader writes display values directly, as the website's canvas does.
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        // The planet turns and the aurora shimmers slowly, so a higher rate would only cost energy.
        view.preferredFramesPerSecond = 30
        view.delegate = renderer
        if layer == .planet {
            view.wantsLayer = true
            view.layer?.isOpaque = false
            view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            renderer.view = view
        }
        return view
    }

    func updateNSView(_ nsView: SpaceMetalView, context: Context) {
        renderer.isTimeFrozen = reduceMotion
        nsView.isAnimated = !reduceMotion
    }

    static func dismantleNSView(_ nsView: SpaceMetalView, coordinator: ()) {
        nsView.isAnimated = false
        nsView.delegate = nil
    }
}

/// Draws continuously only while animated and its window is visible. Otherwise it draws on demand,
/// which is enough for the single frozen frame shown with reduced motion.
private final class SpaceMetalView: MTKView {
    enum Layer {
        case stars
        case planet
    }

    var spaceLayer = Layer.stars

    var isAnimated = true {
        didSet { updateDrawing() }
    }

    private var occlusionObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
        }
        occlusionObserver = window.map { window in
            NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateDrawing()
                }
            }
        }
        updateDrawing()
    }

    private func updateDrawing() {
        let isVisible = window?.occlusionState.contains(.visible) ?? false
        let isDrawing = isAnimated && isVisible
        enableSetNeedsDisplay = !isDrawing
        isPaused = !isDrawing
        if !isDrawing {
            needsDisplay = true
        }
    }
}

/// Owns the Metal state for `OnboardingSpaceBackdrop` and `OnboardingPlanetView`, drawing each in its
/// own view, for as long as the sheet is open: the two textures
/// come to about 90 MB of GPU memory with their mipmaps.
///
/// The textures are NASA imagery, in the public domain: Blue Marble Next Generation for the day map
/// and Black Marble 2016 for the night map (see Acknowledgements). Without them the view never draws
/// and the gradient stays.
@Observable
final class OnboardingSpaceRenderer: NSObject, MTKViewDelegate {
    /// Not sRGB, so Metal neither decodes the textures nor encodes the output: the shader works on
    /// display values, as the website's WebGL does.
    fileprivate static let pixelFormat = MTLPixelFormat.bgra8Unorm

    // Camera and planet, in planet radii and sheet heights. The camera sits `distance` from the centre
    // on +z, looking down -z through a lens shifted so the planet's disc is centred above the sheet.
    private static let distance: Float = 1.9
    /// The disc's on-screen radius. It's small enough for the limb to curve away from the sheet's
    /// sides rather than run off them.
    private static let discRadius: Float = 0.63
    /// The limb's lowest point, from the sheet's centre (positive is above).
    private static let horizon: Float = 0.047
    /// Seconds per turn.
    private static let spinPeriod = 720.0
    /// Degrees east facing the camera at the start.
    private static let startLongitude: Float = 30
    /// Degrees the north pole leans toward the camera, which brings northern land down into the
    /// part of the disc on show.
    private static let tilt: Float = 65
    /// Degrees the axis leans sideways.
    private static let roll: Float = -9
    /// Behind the planet, down and to the right, so the sunrise is on the limb in view.
    private static let sun = simd_normalize(SIMD3<Float>(0.74, -0.52, -0.42))
    /// Points over which the planet layer fades out at its left and right edges.
    private static let edgeFadeWidth: CGFloat = 100

    /// Matches `SpaceUniforms` in the shader.
    private struct Uniforms {
        var resolution: SIMD2<Float>
        var pixelRatio: Float
        var time: Float
        var focal: Float
        var centerY: Float
        var horizon: Float
        var distance: Float
        var planet: simd_float3x3
        var sun: SIMD3<Float>
        var edgeFade: SIMD2<Float>
    }

    @ObservationIgnored fileprivate let device: MTLDevice
    @ObservationIgnored private let queue: MTLCommandQueue
    @ObservationIgnored private let starsPipeline: MTLRenderPipelineState
    @ObservationIgnored private let planetPipeline: MTLRenderPipelineState
    @ObservationIgnored private let sampler: MTLSamplerState
    @ObservationIgnored private var dayMap: MTLTexture?
    @ObservationIgnored private var nightMap: MTLTexture?
    @ObservationIgnored private let startTime = CACurrentMediaTime()
    /// Holds the planet and stars still, for reduced motion.
    @ObservationIgnored fileprivate var isTimeFrozen = false
    /// The planet's view, asked to draw once the textures load, since with reduced motion it won't draw
    /// again by itself.
    @ObservationIgnored fileprivate weak var view: MTKView?

    /// Whether a frame has been drawn, to fade the view in over the gradient.
    private(set) var hasDrawn = false

    /// Nil if the device has no Metal or the app's shaders don't load.
    init?(bundle: Bundle = .main) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeDefaultLibrary(bundle: bundle),
              let vertex = library.makeFunction(name: "spaceVertex"),
              let starsFragment = library.makeFunction(name: "spaceStarsFragment"),
              let planetFragment = library.makeFunction(name: "spacePlanetFragment") else {
            return nil
        }

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = vertex
        pipelineDescriptor.colorAttachments[0].pixelFormat = Self.pixelFormat
        pipelineDescriptor.fragmentFunction = starsFragment
        guard let starsPipeline = try? device.makeRenderPipelineState(descriptor: pipelineDescriptor) else {
            return nil
        }
        pipelineDescriptor.fragmentFunction = planetFragment
        guard let planetPipeline = try? device.makeRenderPipelineState(descriptor: pipelineDescriptor) else {
            return nil
        }

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.mipFilter = .linear
        samplerDescriptor.sAddressMode = .repeat
        samplerDescriptor.tAddressMode = .clampToEdge
        // The cap is seen at grazing angles toward the limb, where anisotropic filtering keeps it sharp.
        samplerDescriptor.maxAnisotropy = 8
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else {
            return nil
        }

        self.device = device
        self.queue = queue
        self.starsPipeline = starsPipeline
        self.planetPipeline = planetPipeline
        self.sampler = sampler
        super.init()
        loadTextures(from: bundle)
    }

    private func loadTextures(from bundle: Bundle) {
        guard let dayURL = bundle.url(forResource: "earth-day", withExtension: "webp"),
              let nightURL = bundle.url(forResource: "earth-night", withExtension: "webp") else {
            return
        }
        let loader = MTKTextureLoader(device: device)
        let options: [MTKTextureLoader.Option: Any] = [
            .SRGB: false,
            .generateMipmaps: true,
            .textureStorageMode: MTLStorageMode.private.rawValue,
        ]
        // The loader decodes off the main thread and calls back when it's done, with an error if
        // either texture failed. Without them the view never draws and the gradient stays.
        loader.newTextures(URLs: [dayURL, nightURL], options: options) { [weak self] textures, error in
            guard error == nil, textures.count == 2 else { return }
            // Loaded textures aren't touched again off the main thread, so handing them over is safe.
            nonisolated(unsafe) let day = textures[0]
            nonisolated(unsafe) let night = textures[1]
            DispatchQueue.main.async {
                guard let self else { return }
                self.dayMap = day
                self.nightMap = night
                self.view?.needsDisplay = true
            }
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let isPlanet = (view as? SpaceMetalView)?.spaceLayer == .planet
        // Only the planet needs the textures; the stars wait for it to fade in together.
        if isPlanet, dayMap == nil || nightMap == nil {
            return
        }
        guard let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }

        var uniforms = uniforms(drawableSize: view.drawableSize, pointSize: view.bounds.size)
        encoder.setRenderPipelineState(isPlanet ? planetPipeline : starsPipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        if isPlanet {
            encoder.setFragmentTexture(dayMap, index: 0)
            encoder.setFragmentTexture(nightMap, index: 1)
            encoder.setFragmentSamplerState(sampler, index: 0)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()

        if isPlanet, !hasDrawn {
            hasDrawn = true
        }
    }

    private func uniforms(drawableSize: CGSize, pointSize: CGSize) -> Uniforms {
        let seconds = isTimeFrozen ? 0 : CACurrentMediaTime() - startTime
        let halfWidth = pointSize.width / 2
        let height = max(pointSize.height, 1)
        let spin = -Self.radians(Self.startLongitude) + Float(seconds / Self.spinPeriod) * 2 * .pi
        // World → planet: undo the roll, then the tilt, then the spin.
        let planet = Self.rotateY(-spin) * Self.rotateX(-Self.radians(Self.tilt)) * Self.rotateZ(-Self.radians(Self.roll))
        let angularRadius = asin(1 / Self.distance)
        return Uniforms(
            resolution: SIMD2(Float(drawableSize.width), Float(drawableSize.height)),
            pixelRatio: Float(drawableSize.width / max(pointSize.width, 1)),
            time: Float(seconds),
            focal: Self.discRadius / tan(angularRadius),
            centerY: Self.horizon + Self.discRadius,
            horizon: Self.horizon,
            distance: Self.distance,
            planet: planet,
            sun: Self.sun,
            edgeFade: SIMD2(Float((halfWidth - Self.edgeFadeWidth) / height), Float(halfWidth / height))
        )
    }

    private static func radians(_ degrees: Float) -> Float {
        degrees * .pi / 180
    }

    private static func rotateX(_ angle: Float) -> simd_float3x3 {
        let c = cos(angle), s = sin(angle)
        return simd_float3x3(rows: [SIMD3(1, 0, 0), SIMD3(0, c, -s), SIMD3(0, s, c)])
    }

    private static func rotateY(_ angle: Float) -> simd_float3x3 {
        let c = cos(angle), s = sin(angle)
        return simd_float3x3(rows: [SIMD3(c, 0, s), SIMD3(0, 1, 0), SIMD3(-s, 0, c)])
    }

    private static func rotateZ(_ angle: Float) -> simd_float3x3 {
        let c = cos(angle), s = sin(angle)
        return simd_float3x3(rows: [SIMD3(c, -s, 0), SIMD3(s, c, 0), SIMD3(0, 0, 1)])
    }
}
