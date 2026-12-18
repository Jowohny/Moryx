import CoreGraphics
import Foundation

// MARK: - Tunables
/// Everything that shapes the sphere's look and motion. Colours live in `Palette`.
enum SphereTunables {
    // Shape
    /// Number of dots on the sphere.
    static let dotCount = 300
    /// Vertical position of the sphere's centre, as a fraction of screen height.
    static let sphereCenterYFraction: CGFloat = 0.43
    /// Sphere radius as a fraction of screen width.
    static let sphereRadiusWidthFraction: CGFloat = 0.30
    /// When cards are showing, the sphere moves up to this height fraction…
    static let compactCenterYFraction: CGFloat = 0.17
    /// …and shrinks to this scale.
    static let compactScale: CGFloat = 0.6
    /// While typing (keyboard up, no cards), the sphere lifts to this height fraction…
    static let typingCenterYFraction: CGFloat = 0.30
    /// …and shrinks to this scale, so your words and the reply stay above the keyboard.
    static let typingScale: CGFloat = 0.8

    /// Sphere centre and radius for a layout blend: `compact` 0 = normal, 1 = cards showing; `typing` 0…1 =
    /// keyboard up. Cards win: the compact sphere is already clear of the keyboard, so typing doesn't move it.
    static func layout(in size: CGSize, compact: CGFloat, typing: CGFloat) -> (center: CGPoint, radius: CGFloat) {
        let restY = sphereCenterYFraction + (typingCenterYFraction - sphereCenterYFraction) * typing
        let restScale = 1 + (typingScale - 1) * typing
        // Weighted form, so full compact lands exactly on the cards layout whatever `typing` is.
        let y = restY * (1 - compact) + compactCenterYFraction * compact
        let scale = restScale * (1 - compact) + compactScale * compact
        return (CGPoint(x: size.width / 2, y: size.height * y), size.width * sphereRadiusWidthFraction * scale)
    }
    /// How far below its centre the sphere reaches at full voice, in radii (swell, jitter and perspective
    /// included). Things under the sphere start past this, so the voice reaction never covers them.
    static let voiceReach: CGFloat = {
        let scale = (1 + globalSwell) * (1 + listenSwell)
        let ct = cos(tiltRadians), st = sin(tiltRadians)
        var reach = 0.0
        for i in 0...180 {
            let lat = -Double.pi / 2 + Double.pi * Double(i) / 180
            for j in 0..<72 {
                let lon = 2 * Double.pi * Double(j) / 72
                let y = sin(lat) * scale, z = cos(lat) * sin(lon) * scale
                let ry = y * ct - z * st, rz = y * st + z * ct
                reach = max(reach, -ry * cameraDistance / (cameraDistance - rz))
            }
        }
        return CGFloat(reach)
    }()
    /// Perspective camera distance (in sphere radii). Smaller = stronger perspective.
    static let cameraDistance: Double = 3
    /// Fixed forward tilt of the sphere (radians).
    static let tiltRadians: Double = 0.32

    // Rotation (radians per second)
    static let restRotationSpeed: Double = 0.35
    /// Extra rotation speed added while thinking.
    static let thinkRotationBoost: Double = 0.45
    static let reducedMotionRotationSpeed: Double = 0.08

    // State blending
    /// How quickly the sphere blends between states (higher = snappier).
    static let stateBlendRate: Double = 5

    // Thinking: Orbits
    /// How fast the latitude bands shear past each other.
    static let orbitSpeed: Double = 1.7
    /// How far the bands push in and out.
    static let orbitBandDepth: Double = 0.1
    /// Number of in/out ripples from pole to pole.
    static let orbitBandFrequency: Double = 9
    /// Number of speed reversals from pole to pole.
    static let orbitLatitudeFrequency: Double = 3
    /// After thinking, how quickly each dot eases back to its home spot (higher = snappier).
    static let orbitHomeRate: Double = 4

    // Thinking: pulse
    /// Pulse speed (radians per second).
    static let thinkPulseRate: Double = 3.1
    /// How much the sphere grows/shrinks with the pulse.
    static let thinkPulseScale: Double = 0.035
    /// How much the dots dim at the bottom of the pulse.
    static let thinkPulseAlphaDip: Double = 0.3

    // Voice reaction
    /// How much individual dots jump out when you speak.
    static let listenSwell: Double = 0.30
    /// How much the whole sphere grows with your voice.
    static let globalSwell: Double = 0.07
    /// Height of the waves while Moryx speaks.
    static let speakWave: Double = 0.1
    /// Number of waves from pole to pole while speaking.
    static let speakWaveLatFrequency: Double = 6
    /// How fast the speaking waves travel.
    static let speakWaveSpeed: Double = 6
    /// How much the whole sphere grows with Moryx's voice (replaces globalSwell while speaking).
    static let speakGlobalSwell: Double = 0.035
    /// How fast the sphere reacts when sound gets louder (higher = more instant).
    static let levelAttackRate: Double = 40
    /// How fast the sphere settles when sound gets quieter.
    static let levelReleaseRate: Double = 7
    /// Voice reaction is scaled by this while thinking or calling a tool.
    static let thinkingLevelDamping: Double = 0.15

    // Dots
    /// Dot radius (pt) at the front of the sphere before perspective.
    static let dotBaseRadius: Double = 1.75
    /// Opacity of the dots at the very back.
    static let minAlpha: Double = 0.16

    // Halo behind the sphere
    static let haloBaseOpacity: Double = 0.10
    static let haloLevelOpacity: Double = 0.16
    static let haloPulseOpacity: Double = 0.08
    /// Halo reach, in sphere radii.
    static let haloRadiusFactor: CGFloat = 1.9

    // Entrance
    /// Share of the entrance used to stagger dots (0 = all leave together).
    static let entranceDelaySpread: Double = 0.35
    /// Overshoot of the springy landing.
    static let entranceBackOvershoot: Double = 1.35

    // Warm-up (Gather): while the models load, only some dots are lit; more join as loading progresses.
    /// Share of dots lit at 0% loaded.
    static let warmupMinFraction: Double = 0.15
    /// How long a dot takes to fade in once it joins (seconds).
    static let dotJoinDuration: Double = 0.35
    /// The dots follow loading progress easing at this rate (higher = snappier)…
    static let warmupEaseRate: Double = 3
    /// …and never faster than this fraction of the sphere per second.
    static let warmupMaxRate: Double = 0.5
}

// MARK: - Geometry

/// Blend weights of the visual states, each 0...1.
struct SphereWeights {
    var listen: Double = 1
    var think: Double = 0
    var speak: Double = 0
}

/// One dot, ready to draw.
struct DotSample {
    var point: CGPoint
    var radius: CGFloat
    var alpha: Double
}

/// Pure maths for the dot sphere. No drawing, no state.
struct SphereGeometry {
    private struct Dot {
        var x, y, z, lat, lon, phase, delay: Double
    }

    private let points: [Dot]
    var count: Int { points.count }
    /// Each dot's place in the warm-up's joining order (a fixed shuffle, so dots join all over the sphere).
    let joinRank: [Int]
    /// Each dot's orbit speed while thinking (bands near the poles and the equator turn opposite ways).
    let orbitFactors: [Double]

    init(count: Int = SphereTunables.dotCount) {
        var rng = SplitMix64(seed: 0x4D6F7279)
        let golden = Double.pi * (3 - 5.0.squareRoot())
        let points = (0..<count).map { i in
            let y = 1 - 2 * (Double(i) + 0.5) / Double(count)
            let r = (1 - y * y).squareRoot()
            let theta = Double(i) * golden
            let x = cos(theta) * r, z = sin(theta) * r
            return Dot(x: x, y: y, z: z, lat: asin(y), lon: atan2(z, x),
                       phase: rng.nextUnit(), delay: rng.nextUnit())
        }
        var rank = [Int](repeating: 0, count: count)
        for (position, index) in points.indices.sorted(by: { points[$0].phase < points[$1].phase }).enumerated() {
            rank[index] = position
        }
        self.points = points
        joinRank = rank
        orbitFactors = points.map { cos(SphereTunables.orbitLatitudeFrequency * $0.lat) }
    }

    /// Positions, sizes and opacities of every dot for one frame.
    /// - Parameters:
    ///   - t: animation time (seconds); frozen at 0 by the caller when Reduce Motion is on.
    ///   - rotation: accumulated Y rotation (radians).
    ///   - orbit: each dot's thinking-orbit angle (radians), 0 = home.
    ///   - level: smoothed voice level 0...1.
    ///   - pulse: thinking pulse 0...1.
    ///   - entrance: 0 = all dots inside the island, 1 = fully formed sphere.
    ///   - lit: per-dot brightness 0...1 for the warm-up (nil = all lit).
    func dots(t: Double, rotation: Double, orbit: [Double], weights w: SphereWeights, level: Double, pulse: Double,
              entrance: Double, center: CGPoint, radius: CGFloat, islandPoint: CGPoint,
              lit: [Double]? = nil) -> [DotSample] {
        typealias T = SphereTunables
        let ca = cos(rotation), sa = sin(rotation)
        let ct = cos(T.tiltRadians), st = sin(T.tiltRadians)
        let swell = T.globalSwell * (1 - w.speak) + T.speakGlobalSwell * w.speak
        let globalScale = 1 + level * swell + w.think * T.thinkPulseScale * (pulse * 2 - 1)
        let spread = T.entranceDelaySpread

        var out = [DotSample]()
        out.reserveCapacity(points.count)

        for (index, p) in points.enumerated() {
            var x = p.x, y = p.y, z = p.z

            // Thinking: Orbits — latitude bands shear at different speeds and breathe in/out.
            if w.think > 0.002 || orbit[index] != 0 {
                let angle = orbit[index]
                let c = cos(angle), s = sin(angle)
                let band = 1 + T.orbitBandDepth * w.think * sin(T.orbitBandFrequency * p.lat)
                let nx = x * c - z * s, nz = x * s + z * c
                x = nx * band
                z = nz * band
            }

            // Voice: per-dot jitter while listening, travelling waves while speaking.
            let jitter = sin(t * 11 + p.phase * 2 * .pi) * sin(t * 7.3 + p.phase * 3.1)
            let listen = w.listen * T.listenSwell * (0.4 + 0.6 * jitter)
            let speak = w.speak * T.speakWave * sin(T.speakWaveLatFrequency * p.lat - T.speakWaveSpeed * t)
            let rad = globalScale * (1 + level * (listen + speak))
            x *= rad; y *= rad; z *= rad

            // Rotate around Y, then tilt around X.
            let rx = x * ca + z * sa
            let rz0 = -x * sa + z * ca
            let ry = y * ct - rz0 * st
            let rz = y * st + rz0 * ct

            let perspective = T.cameraDistance / (T.cameraDistance - rz)
            var px = center.x + CGFloat(rx * perspective) * radius
            var py = center.y - CGFloat(ry * perspective) * radius
            let depth = min(max((rz + 1.2) / 2.4, 0), 1)
            var alpha = T.minAlpha + (1 - T.minAlpha) * depth
            alpha *= 1 - w.think * T.thinkPulseAlphaDip * (1 - pulse)
            var size = T.dotBaseRadius * (0.55 + 0.75 * depth) * perspective

            // Entrance: pour out of the island, staggered, with a springy landing.
            if entrance < 1 {
                let e = min(max((entrance - p.delay * spread) / (1 - spread), 0), 1)
                let eased = backOut(e, overshoot: T.entranceBackOvershoot)
                px = islandPoint.x + (px - islandPoint.x) * eased
                py = islandPoint.y + (py - islandPoint.y) * eased
                alpha *= min(e * 1.6, 1)
                size *= 0.4 + 0.6 * e
            }

            if let lit { alpha *= lit[index] }
            out.append(DotSample(point: CGPoint(x: px, y: py), radius: CGFloat(size), alpha: alpha))
        }
        return out
    }
}

private func backOut(_ x: Double, overshoot c: Double) -> Double {
    let u = x - 1
    return 1 + (c + 1) * u * u * u + c * u * u
}

/// Small deterministic RNG so the dot layout is identical every launch.
private struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func nextUnit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
