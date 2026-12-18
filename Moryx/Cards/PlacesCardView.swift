import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// The drawn map's design box, and how far in from its edge the farthest pin sits.
    static let mapWidth: CGFloat = 300, mapHeight: CGFloat = 120
    static let pinInset: CGFloat = 16
    static let mapFill: UInt32 = 0x141823, blockFill: UInt32 = 0x1D2333
    static let mapCorner: CGFloat = 18
    /// Pins drop this long after the card appears, this far apart, with this overshoot.
    static let firstPinDelay = 0.2, pinGap = 0.2
    static let pinDrop = Animation.spring(duration: 0.7, bounce: 0.45)
    static let pinRise: CGFloat = 18
    /// The user's dot pulses out to this scale every `pulseSeconds`.
    static let pulseScale: CGFloat = 2.6, pulseSeconds = 2.4
    /// Rows listed under the map.
    static let maxRows = 3
    static let badgeSize: CGFloat = 20
    static let emptyLine = "Nothing nearby"
}

/// Places near somewhere: a little drawn map with numbered pins, and the nearest few listed.
struct PlacesCardView: View {
    let card: PlacesCard
    @State private var appeared = false
    @Environment(\.cardSettled) private var settled
    private var dropped: Bool { appeared || settled }

    var body: some View {
        CardContainer(kind: "Maps · \(card.query.capitalized) near \(card.near)") {
            map
                .clipShape(.rect(cornerRadius: Tunables.mapCorner))
            if card.places.isEmpty {
                Text(Tunables.emptyLine).font(CardTunables.bodyFont).foregroundStyle(CardTunables.dimColor)
            }
            VStack(spacing: 8) {
                ForEach(Array(card.places.prefix(Tunables.maxRows).enumerated()), id: \.offset) { i, place in
                    HStack(spacing: 10) {
                        Text("\(i + 1)").font(.system(size: 11, weight: .heavy)).foregroundStyle(Palette.ink)
                            .frame(width: Tunables.badgeSize, height: Tunables.badgeSize)
                            .background(Palette.amber, in: Circle())
                        Text(place.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(place.distance).font(.system(size: 14)).monospacedDigit().foregroundStyle(CardTunables.dimColor)
                    }
                    .cardEntrance(index: i + 2)
                }
            }
        }
        .onAppear { appeared = true }
    }

    private var map: some View {
        let farthest = card.places.map(\.meters).max() ?? 0
        let size = CGSize(width: Tunables.mapWidth, height: Tunables.mapHeight)
        return LoopClock { t in
            Art(width: Tunables.mapWidth, height: Tunables.mapHeight) {
                Rectangle().fill(Color(hex: Tunables.mapFill))
                ForEach(Self.blocks.indices, id: \.self) { i in
                    Path(roundedRect: Self.blocks[i], cornerRadius: 8).fill(Color(hex: Tunables.blockFill))
                }
                box(200, 74, 60, 26, 10).fill(Palette.sage.opacity(0.25))
                Path { p in
                    p.move(to: .init(x: 0, y: 57)); p.addLine(to: .init(x: 300, y: 57))
                    for x in [76.0, 168.0] { p.move(to: .init(x: x, y: 0)); p.addLine(to: .init(x: x, y: 120)) }
                    p.move(to: .init(x: 234, y: 0)); p.addLine(to: .init(x: 234, y: 60))
                }.stroke(.white.opacity(0.08), lineWidth: 7)
                let pulse = Loop.phase(t, Tunables.pulseSeconds)
                Circle().stroke(Palette.glacier, lineWidth: 1.5).frame(width: 12, height: 12)
                    .scaleEffect(0.6 + (Tunables.pulseScale - 0.6) * pulse).opacity(0.8 * (1 - pulse))
                    .position(x: 150, y: 60)
                Circle().fill(Palette.glacier).overlay(Circle().stroke(.white, lineWidth: 2))
                    .frame(width: 12, height: 12).position(x: 150, y: 60)
                ForEach(Array(card.places.prefix(Tunables.maxRows).enumerated()).reversed(), id: \.offset) { i, place in
                    let spot = CardFacts.pinPoint(bearing: place.bearing, meters: place.meters, maxMeters: farthest,
                                                  in: size, inset: Tunables.pinInset)
                    SoftPin(number: i + 1).frame(width: 16, height: 26)
                        .offset(y: dropped ? 0 : -Tunables.pinRise)
                        .opacity(dropped ? 1 : 0)
                        .animation(Tunables.pinDrop.delay(Tunables.firstPinDelay + Double(i) * Tunables.pinGap), value: dropped)
                        .position(x: spot.x, y: spot.y - 13)
                }
            }
        }
    }

    /// City blocks, in map units.
    private static let blocks: [CGRect] = [
        .init(x: 10, y: 10, width: 60, height: 40), .init(x: 82, y: 10, width: 80, height: 40),
        .init(x: 174, y: 10, width: 54, height: 40), .init(x: 240, y: 10, width: 54, height: 40),
        .init(x: 10, y: 64, width: 90, height: 46), .init(x: 112, y: 64, width: 50, height: 46),
        .init(x: 174, y: 64, width: 120, height: 46),
    ]
}

#Preview {
    LoopPreview { _ in
        PlacesCardView(card: PlacesCard(query: "coffee", near: "you", places: [
            .init(name: "Blue Bottle Coffee", address: "1 Main", distance: "0.3 mi", phone: nil, kind: .cafe, bearing: -0.6, meters: 480),
            .init(name: "Voyager Craft Coffee", address: "2 Main", distance: "0.8 mi", phone: nil, kind: .cafe, bearing: 0.9, meters: 1300),
            .init(name: "Chromatic Coffee", address: "3 Main", distance: "1.4 mi", phone: nil, kind: .cafe, bearing: 3.8, meters: 2250),
        ]))
        .frame(height: 300)
    }
    .padding()
    .background(.black)
}
