import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// Size of the big current-temperature readout, and its letter spacing.
    static let temperatureSize: CGFloat = 58
    static let temperatureTracking: CGFloat = -2
    /// Size of the condition and high/low text.
    static let detailSize: CGFloat = 14
    /// The sky art in the top-right corner (design box 120×92).
    static let artWidth: CGFloat = 120, artHeight: CGFloat = 92
    /// The hourly curve's design box, and where its points may sit (top and bottom of the curve).
    static let curveWidth: CGFloat = 290, curveHeight: CGFloat = 92
    static let curveTop: CGFloat = 22, curveBottom: CGFloat = 60
    static let curveLeft: CGFloat = 20, curveRight: CGFloat = 270
    /// How long the curve takes to draw itself in.
    static let drawSeconds = 1.2
    static let pulseSeconds = 2.4
    static let labelSize: CGFloat = 12
}

/// The weather: the temperature, a small sky scene for the condition, and the next hours as a drawn curve.
struct WeatherCardView: View {
    let card: WeatherCard
    @State private var appeared = false
    @Environment(\.cardSettled) private var settled
    private var drawn: Bool { appeared || settled }

    var body: some View {
        CardContainer(kind: "Weather · \(card.location)") {
            Text("\(card.temperature)°")
                .font(.system(size: Tunables.temperatureSize, weight: .light))
                .tracking(Tunables.temperatureTracking)
                .monospacedDigit()
                .foregroundStyle(.white)
            Text("\(card.condition) · H \(card.high)° L \(card.low)°")
                .font(.system(size: Tunables.detailSize)).monospacedDigit()
                .foregroundStyle(CardTunables.dimColor)
                .lineLimit(1)
            Spacer(minLength: 0)
            if card.hourly.count > 1 { curve }
        }
        .overlay(alignment: .topTrailing) {
            LoopClock { t in WeatherSky(scene: card.scene, isDaylight: card.isDaylight, t: t) }
                .frame(width: Tunables.artWidth, height: Tunables.artHeight)
                .padding(.top, 12).padding(.trailing, 14)
        }
        .onAppear { withAnimation(.easeOut(duration: Tunables.drawSeconds)) { appeared = true } }
    }

    /// The hourly temperatures as a soft amber curve with labels above and times below.
    private var curve: some View {
        let temps = card.hourly.map(\.temperature)
        let lo = Double(temps.min() ?? 0), hi = Double(temps.max() ?? 0)
        let points: [CGPoint] = temps.enumerated().map { i, temp in
            let x = Tunables.curveLeft + (Tunables.curveRight - Tunables.curveLeft) * CGFloat(i) / CGFloat(max(temps.count - 1, 1))
            let share = hi > lo ? (Double(temp) - lo) / (hi - lo) : 0.5
            return CGPoint(x: x, y: Tunables.curveBottom - (Tunables.curveBottom - Tunables.curveTop) * share)
        }
        let line = Self.smooth(points)
        var fill = line
        fill.addLine(to: .init(x: points.last!.x, y: 66)); fill.addLine(to: .init(x: points[0].x, y: 66)); fill.closeSubpath()
        return LoopClock { t in
            Art(width: Tunables.curveWidth, height: Tunables.curveHeight) {
                fill.fill(LinearGradient(colors: [Palette.amber.opacity(0.35), Palette.amber.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .opacity(drawn ? 1 : 0)
                line.trim(from: 0, to: drawn ? 1 : 0).stroke(Palette.amber, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                let pulse = Loop.phase(t, Tunables.pulseSeconds)
                Circle().stroke(Palette.amber, lineWidth: 1).frame(width: 8, height: 8)
                    .scaleEffect(0.6 + 2 * pulse).opacity(0.8 * (1 - pulse)).position(points[0])
                ForEach(points.indices, id: \.self) { i in
                    Circle().fill(i == 0 ? Palette.amber : .white).frame(width: i == 0 ? 8 : 6, height: i == 0 ? 8 : 6)
                        .position(points[i])
                    Text("\(temps[i])°").font(.system(size: Tunables.labelSize, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white).fixedSize().position(x: points[i].x, y: points[i].y - 12)
                    Text(card.hourly[i].time).font(.system(size: Tunables.labelSize)).foregroundStyle(CardTunables.dimColor)
                        .fixedSize().position(x: points[i].x, y: 84)
                }
            }
        }
    }

    /// A smooth curve through the points (midpoint quadratic segments).
    private static func smooth(_ points: [CGPoint]) -> Path {
        var p = Path()
        guard let first = points.first else { return p }
        p.move(to: first)
        for i in 1..<points.count {
            let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
            p.addQuadCurve(to: mid, control: points[i - 1])
        }
        p.addLine(to: points.last!)
        return p
    }
}

/// The sky for a condition, day or night, in a 120×92 box.
struct WeatherSky: View {
    let scene: WeatherScene
    let isDaylight: Bool
    var t: Double = 0

    var body: some View {
        Art(width: 120, height: 92) {
            switch scene {
            case .clear:
                light.frame(width: 64, height: 64).position(x: 70, y: 40)
            case .partlyCloudy:
                light.frame(width: 64, height: 64).position(x: 72, y: 34)
                cloud(46, 62, 62, drift: 0)
                cloud(97, 80, 30, drift: 1, opacity: 0.55)
            case .cloudy:
                cloud(76, 34, 56, drift: 1, opacity: 0.6)
                cloud(46, 58, 66, drift: 0)
            case .rain, .snow, .storm:
                if scene == .storm { bolt }
                ForEach(0..<6, id: \.self) { i in fallingBit(i) }
                cloud(60, 34, 70, drift: 0, dark: scene == .storm)
            case .fog:
                ForEach(0..<3, id: \.self) { i in
                    Capsule().fill(.white.opacity(0.35 - Double(i) * 0.07))
                        .frame(width: 80 - CGFloat(i) * 12, height: 8)
                        .position(x: 60 + 8 * Loop.wave(t, 6, offset: Double(i) * 2), y: 30 + CGFloat(i) * 18)
                }
            case .wind:
                ForEach(0..<3, id: \.self) { i in
                    let p = Loop.phase(t, 2.2, offset: Double(i) * 0.7)
                    Path { path in
                        path.move(to: .init(x: 10, y: 26 + CGFloat(i) * 20))
                        path.addQuadCurve(to: .init(x: 100, y: 22 + CGFloat(i) * 20), control: .init(x: 60, y: 40 + CGFloat(i) * 20))
                    }
                    .trim(from: max(p - 0.35, 0), to: p)
                    .stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
            }
        }
    }

    /// The sun by day; by night the moon with a few twinkling stars.
    @ViewBuilder private var light: some View {
        if isDaylight {
            SoftSun(t: t)
        } else {
            ZStack {
                SoftMoon().frame(width: 40, height: 40)
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(Palette.cream)
                        .frame(width: 3, height: 3)
                        .opacity(0.4 + 0.6 * (0.5 + 0.5 * Loop.wave(t, 3, offset: Double(i))))
                        .offset(x: [-26, 24, 20][i], y: [-18, -22, 16][i])
                }
            }
        }
    }

    private func cloud(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, drift: Double, opacity: Double = 1, dark: Bool = false) -> some View {
        SoftCloud()
            .frame(width: width, height: width * 34 / 62)
            .colorMultiply(dark ? Color(hex: 0x9AA6C4) : .white)
            .opacity(opacity)
            .position(x: x + 8 * Loop.wave(t, drift == 0 ? 6 : 8, offset: drift * 2), y: y)
    }

    /// A raindrop or snowflake falling from under the cloud.
    private func fallingBit(_ i: Int) -> some View {
        let p = Loop.phase(t, scene == .snow ? 2.4 : 0.9, offset: Double(i) * 0.37)
        let x = 34 + CGFloat(i) * 11 + (scene == .snow ? 4 * Loop.wave(t, 1.6, offset: Double(i)) : 0)
        return Group {
            if scene == .snow {
                Circle().fill(.white).frame(width: 4, height: 4)
            } else {
                Capsule().fill(Palette.glacier).frame(width: 2.5, height: 8).rotationEffect(.degrees(12))
            }
        }
        .opacity(1 - p)
        .position(x: x, y: 52 + 34 * p)
    }

    /// A lightning bolt that flashes now and then.
    private var bolt: some View {
        Path { p in
            p.move(to: .init(x: 64, y: 50)); p.addLine(to: .init(x: 54, y: 70)); p.addLine(to: .init(x: 62, y: 70))
            p.addLine(to: .init(x: 56, y: 88)); p.addLine(to: .init(x: 72, y: 64)); p.addLine(to: .init(x: 64, y: 64))
            p.addLine(to: .init(x: 70, y: 50)); p.closeSubpath()
        }
        .fill(Palette.amber)
        .opacity(Loop.phase(t, 3) < 0.12 ? 1 : 0.25)
    }
}

#Preview {
    LoopPreview { _ in
        WeatherCardView(card: WeatherCard(
            location: "San Jose", temperature: 68, condition: "Partly Cloudy", high: 72, low: 54,
            hourly: [.init(time: "Now", temperature: 70), .init(time: "4 PM", temperature: 69),
                     .init(time: "5 PM", temperature: 67), .init(time: "6 PM", temperature: 64),
                     .init(time: "7 PM", temperature: 61)], scene: .partlyCloudy, isDaylight: true))
            .frame(height: 300)
    }
    .padding()
    .background(.black)
}
