import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// The scene's design box (the mockup's SVG units).
    static let sceneWidth: CGFloat = 320, sceneHeight: CGFloat = 150
    /// One trip along the road, and the share at each end spent fading in and out.
    static let tripSeconds = 7.0
    static let tripFade = 0.08
    /// The car starts and stops this far in from the ends of the road.
    static let tripInset = 0.04
    /// Where the car rests when the card isn't looping.
    static let restProgress = 0.5
    /// Road dashes (on, off) and one march of the dashes.
    static let dash: [CGFloat] = [6, 8]
    static let marchSeconds = 1.2
    /// The time pill bobs this far, this often.
    static let bobHeight: CGFloat = 3, bobSeconds = 3.0
    /// Vehicle size in scene units.
    static let vehicleWidth: CGFloat = 26, vehicleHeight: CGFloat = 20
    static let walkerWidth: CGFloat = 18, walkerHeight: CGFloat = 30
    static let endFont = Font.system(size: 13, weight: .semibold)
    static let addressFont = Font.system(size: 12)
}

/// The road between the two places, in scene units, with arc-length lookups for the car.
struct TravelPath {
    static let road: Path = {
        var p = Path()
        p.move(to: .init(x: 34, y: 112))
        p.addCurve(to: .init(x: 175, y: 90), control1: .init(x: 90, y: 30), control2: .init(x: 130, y: 150))
        p.addCurve(to: .init(x: 288, y: 104), control1: .init(x: 220, y: 30), control2: .init(x: 250, y: 40))
        return p
    }()

    /// The point `progress` (0…1) of the way along the road, by length.
    static func point(at progress: Double) -> CGPoint {
        let p = min(max(progress, 0.0005), 1)
        return road.trimmedPath(from: 0, to: p).currentPoint ?? .zero
    }

    /// The road's heading (radians) at `progress`.
    static func angle(at progress: Double) -> Double {
        let a = point(at: max(progress - 0.004, 0)), b = point(at: min(progress + 0.004, 1))
        return atan2(b.y - a.y, b.x - a.x)
    }
}

/// How long to get somewhere: a little scene of the road between the two places with the vehicle on it.
struct TravelCardView: View {
    let card: TravelCard
    @Environment(\.cardMayLoop) private var mayLoop

    var body: some View {
        CardContainer(kind: "Maps · \(card.mode.rawValue.capitalized)") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Arrive \(card.arrival)").font(CardTunables.headlineFont).foregroundStyle(.white)
                Text(card.distance).font(.system(size: 14)).foregroundStyle(CardTunables.dimColor)
            }
            .lineLimit(1)
            LoopClock { t in scene(t) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(alignment: .top) {
                endLabel(card.from, alignment: .leading)
                Spacer(minLength: 12)
                endLabel(card.to, alignment: .trailing)
            }
        }
    }

    private func scene(_ t: Double) -> some View {
        let trip = mayLoop ? Loop.phase(t, Tunables.tripSeconds) : Tunables.restProgress
        let eased = trip < 0.5 ? 2 * trip * trip : 1 - pow(-2 * trip + 2, 2) / 2
        let progress = Tunables.tripInset + (1 - 2 * Tunables.tripInset) * eased
        let fade = mayLoop ? min(trip / Tunables.tripFade, (1 - trip) / Tunables.tripFade, 1) : 1
        let spot = TravelPath.point(at: progress)
        let heading = TravelPath.angle(at: progress)
        return Art(width: Tunables.sceneWidth, height: Tunables.sceneHeight) {
            Capsule().fill(.white.opacity(0.04)).frame(width: 300, height: 14).position(x: 160, y: 132)
            TravelPath.road.stroke(.white.opacity(0.07), style: StrokeStyle(lineWidth: 12, lineCap: .round))
            TravelPath.road.stroke(.white.opacity(0.4), style: StrokeStyle(
                lineWidth: 2, lineCap: .round, dash: Tunables.dash,
                dashPhase: -CGFloat(Loop.phase(t, Tunables.marchSeconds)) * Tunables.dash.reduce(0, +)))
            SoftPlaceGlyph(kind: card.from.kind, t: t).frame(width: 52, height: 48).position(x: 34, y: 106)
            SoftPlaceGlyph(kind: card.to.kind, t: t + 1.7).frame(width: 52, height: 72).position(x: 289, y: 94)
            let walking = card.mode == .walking
            vehicle(t)
                .frame(width: walking ? Tunables.walkerWidth : Tunables.vehicleWidth,
                       height: walking ? Tunables.walkerHeight : Tunables.vehicleHeight)
                // Flip instead of driving upside down when the road heads left; a walker stays upright.
                .scaleEffect(y: !walking && abs(heading) > .pi / 2 ? -1 : 1)
                .rotationEffect(.radians(walking ? 0 : heading))
                .opacity(fade)
                .position(x: spot.x, y: spot.y - (walking ? 12 : 6))
            Text(card.duration)
                .font(.system(size: 15, weight: .bold)).monospacedDigit().foregroundStyle(.black)
                .padding(.horizontal, 12).frame(height: 30)
                .background(.white, in: Capsule())
                .position(x: 162, y: 33 - Tunables.bobHeight * CGFloat(0.5 + 0.5 * Loop.wave(t, Tunables.bobSeconds)))
        }
    }

    @ViewBuilder private func vehicle(_ t: Double) -> some View {
        switch card.mode {
        case .driving: SoftCar(t: t, wheelsSpin: mayLoop)
        case .walking: SoftPerson(t: t)
        case .transit: SoftBus(t: t)
        case .cycling: SoftBike(t: t)
        }
    }

    private func endLabel(_ end: TravelCard.End, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(end.name).font(Tunables.endFont).foregroundStyle(.white)
            if !end.address.isEmpty && end.address != end.name {
                Text(end.address).font(Tunables.addressFont).foregroundStyle(CardTunables.dimColor)
            }
        }
        .lineLimit(1)
        .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
    }
}

#Preview {
    LoopPreview { _ in
        TravelCardView(card: TravelCard(from: .init(name: "Home", address: "1180 Lincoln Ave", kind: .home),
                                        to: .init(name: "Office", address: "1 Infinite Loop", kind: .building),
                                        mode: .driving, minutes: 24, duration: "24 min", distance: "12.4 mi", arrival: "3:42 PM"))
            .frame(height: 300)
    }
    .padding()
    .background(.black)
}
