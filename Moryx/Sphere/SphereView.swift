import SwiftUI

/// Per-frame state of the sphere. Deliberately not observable: it changes 120 times a second
/// and must never cause SwiftUI to re-evaluate view bodies.
@MainActor
final class SphereAnimator {
    private(set) var weights = SphereWeights()
    private(set) var level: Double = 0
    private(set) var rotation: Double = 0
    private(set) var t: Double = 0
    private(set) var pulse: Double = 0.5
    /// Current blended colour as RGB 0...1.
    private(set) var rgb = rgbComponents(Palette.glacierHex)

    /// Measured frames per second (updated every half second).
    private(set) var fps: Int = 0

    private var rotationSpeed = SphereTunables.restRotationSpeed
    private var lastFrame: Date?
    private var fpsFrames = 0
    private var fpsWindow: Double = 0

    /// 0 = normal layout, 1 = compact (moved up and shrunk for cards). Eased per frame.
    private(set) var compact: Double = 0

    /// Warm-up: each dot's brightness 0...1. A dot fades in over `dotJoinDuration` once it joins.
    private(set) var lit = [Double](repeating: 1, count: SphereTunables.dotCount)

    private var lastDt: Double = 0
    private var wasWarming = false

    /// `progress` 0...1 while the models load. Dots join in `joinRank` order and never fade back out during a
    /// warm-up; when it ends the rest fade in. A new warm-up starts by dimming the dots that haven't joined.
    func stepWarmup(warming: Bool, progress: Double, joinRank: [Int], reduceMotion: Bool) {
        typealias T = SphereTunables
        let starting = warming && !wasWarming
        wasWarming = warming
        let gathered = warming ? progress : 1
        let dt = lastDt
        let joined = reduceMotion ? lit.count
            : Int((T.warmupMinFraction + (1 - T.warmupMinFraction) * min(max(gathered, 0), 1)) * Double(lit.count))
        let rate = dt / T.dotJoinDuration
        for i in lit.indices {
            if joinRank[i] < joined { lit[i] = min(lit[i] + rate, 1) } else if starting { lit[i] = 0 }
        }
    }

    func step(now: Date, target: HarnessState, rawLevel: Double, reduceMotion: Bool, compactTarget: Bool) {
        typealias T = SphereTunables
        let dt = min(lastFrame.map { now.timeIntervalSince($0) } ?? 0, 0.05)
        lastFrame = now
        lastDt = dt
        t += dt

        fpsFrames += 1
        fpsWindow += dt
        if fpsWindow >= 0.5 {
            fps = Int((Double(fpsFrames) / fpsWindow).rounded())
            fpsFrames = 0
            fpsWindow = 0
        }

        let blend = 1 - exp(-dt * T.stateBlendRate)
        let thinking = target == .thinking || target == .tool
        weights.listen += ((target == .listening ? 1 : 0) - weights.listen) * blend
        weights.think += ((thinking ? 1 : 0) - weights.think) * blend
        weights.speak += ((target == .speaking ? 1 : 0) - weights.speak) * blend
        compact += ((compactTarget ? 1 : 0) - compact) * blend

        // Fast attack, slow release, so the sphere jumps with your voice and settles gently.
        let input = thinking ? rawLevel * T.thinkingLevelDamping : rawLevel
        let rate = input > level ? T.levelAttackRate : T.levelReleaseRate
        level += (input - level) * (1 - exp(-dt * rate))

        let targetSpeed = reduceMotion
            ? T.reducedMotionRotationSpeed
            : T.restRotationSpeed + weights.think * T.thinkRotationBoost
        rotationSpeed += (targetSpeed - rotationSpeed) * blend
        rotation += dt * rotationSpeed

        pulse = reduceMotion ? 0.5 : 0.5 + 0.5 * sin(t * T.thinkPulseRate)
        let rest = rgbComponents(Palette.glacierHex)
        let think = rgbComponents(Palette.amberHex), speak = rgbComponents(Palette.sageHex)
        rgb = rest + (think - rest) * weights.think + (speak - rest) * weights.speak
    }
}

/// The dot sphere, drawn on every display refresh (120 Hz on ProMotion).
struct SphereView: View {
    let model: HarnessModel
    /// Where the dots pour from (centre of the Dynamic Island), in this view's coordinates.
    var islandPoint: CGPoint = .zero
    /// Returns the latest raw voice level 0...1. Called once per frame.
    let levelSource: () -> Double

    @State private var animator = SphereAnimator()
    @State private var clock = FrameClock()
    @State private var geometry = SphereGeometry()
    @State private var brain = BrainEngine.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let now = clock.now // read here so every display-link tick redraws the canvas
        Canvas { context, size in
            draw(in: &context, size: size, now: now)
        }
        .onAppear { clock.start() }
        .onDisappear { clock.stop() }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, now: Date) {
        typealias T = SphereTunables
        animator.step(now: now, target: model.state, rawLevel: levelSource(), reduceMotion: reduceMotion,
                      compactTarget: !model.cards.isEmpty)
        animator.stepWarmup(warming: brain.phase == .loading, progress: brain.progress,
                            joinRank: geometry.joinRank, reduceMotion: reduceMotion)

        let (center, radius) = T.layout(in: size, compact: animator.compact)
        let rgb = animator.rgb
        let color = Color(.sRGB, red: rgb.x, green: rgb.y, blue: rgb.z)
        let progress = model.entranceProgress(at: now)
        // Reduce Motion: no pouring, the whole sphere just fades.
        let clampedEntrance = reduceMotion ? 1 : progress
        if reduceMotion { context.opacity = progress }
        guard progress > 0 else { return }

        // Halo
        let haloAlpha = (T.haloBaseOpacity
                         + animator.level * T.haloLevelOpacity
                         + animator.weights.think * animator.pulse * T.haloPulseOpacity) * clampedEntrance
        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .radialGradient(
                Gradient(colors: [color.opacity(haloAlpha), .clear]),
                center: center, startRadius: radius * 0.2, endRadius: radius * T.haloRadiusFactor
            )
        )

        // Dots
        let dots = geometry.dots(
            t: reduceMotion ? 0 : animator.t,
            rotation: animator.rotation,
            weights: animator.weights,
            level: animator.level,
            pulse: animator.pulse,
            entrance: clampedEntrance,
            center: center,
            radius: radius,
            islandPoint: islandPoint,
            lit: animator.lit
        )
        var dotLayer = context
        dotLayer.blendMode = .plusLighter
        for dot in dots where dot.alpha > 0.005 {
            let r = dot.radius
            dotLayer.fill(
                Path(ellipseIn: CGRect(x: dot.point.x - r, y: dot.point.y - r, width: r * 2, height: r * 2)),
                with: .color(color.opacity(dot.alpha))
            )
        }

        if model.showFPS {
            context.draw(
                Text("\(animator.fps) fps").font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7)),
                at: CGPoint(x: size.width / 2, y: size.height - 60)
            )
        }
    }
}
