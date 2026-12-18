import SwiftUI
import UIKit

// MARK: - Tunables
private enum Tunables {
    /// House and tower gradients (top → bottom), from the mockup.
    static let houseTop: UInt32 = 0xC9DAFF, houseBottom: UInt32 = 0x7E9BE0
    static let towerTop: UInt32 = 0xB9CCF5
    static let wheel: UInt32 = 0x1B1F2A
    /// Sun disc gradient (centre → edge).
    static let sunEdge: UInt32 = 0xFFB35C
    /// Loop periods (s).
    static let smokePeriod = 3.0, twinklePeriod = 4.0, wheelTurn = 0.6, rayTurn = 18.0, steamPeriod = 2.4
    static let walkPeriod = 0.8
    /// Window light swings between these opacities.
    static let twinkleLow = 0.45
    /// Avatar gradients (top-left → bottom-right), picked by name so a person keeps theirs.
    static let avatarGradients: [(UInt32, UInt32)] = [(0xC9DAFF, 0x5D74B0), (0xD6F0CC, 0x7FAF70), (0xFFE7C7, 0xE79A55)]
}

// MARK: - Drawing in design coordinates

/// Lays its content out in a fixed design box (the mockup's SVG units) and scales it to fit the space it's given.
struct Art<Content: View>: View {
    let width: CGFloat, height: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width / width, g.size.height / height)
            ZStack(alignment: .topLeading) { content }
                .frame(width: width, height: height, alignment: .topLeading)
                .scaleEffect(s, anchor: .topLeading)
                .frame(width: width * s, height: height * s, alignment: .topLeading)
                .frame(width: g.size.width, height: g.size.height)
        }
        .aspectRatio(width / height, contentMode: .fit)
    }
}

/// A rounded rect at design coordinates.
func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 0) -> Path {
    Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r)
}

/// A circle at design coordinates.
func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
    Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
}

@MainActor extension LinearGradient {
    static func soft(_ top: UInt32, _ bottom: UInt32) -> LinearGradient {
        LinearGradient(colors: [Color(hex: top), Color(hex: bottom)], startPoint: .top, endPoint: .bottom)
    }
}

/// How lit a window is at time `t` (each window its own offset).
private func twinkle(_ t: Double, _ offset: Double) -> Double {
    Tunables.twinkleLow + (1 - Tunables.twinkleLow) * (0.5 + 0.5 * Loop.wave(t, Tunables.twinklePeriod, offset: offset))
}

// MARK: - Places

/// A little house: amber roof, chimney with smoke, a lit window.
struct SoftHouse: View {
    var t: Double = 0
    var smoke = true

    var body: some View {
        Art(width: 52, height: 48) {
            if smoke {
                let p = Loop.phase(t, Tunables.smokePeriod)
                dot(41, 4 - 10 * p, 3).fill(.white.opacity(0.25 * (1 - p)))
            }
            box(37, 8, 7, 12, 1.5).fill(Palette.deep)
            Path { p in p.move(to: .init(x: 2, y: 26)); p.addLine(to: .init(x: 26, y: 6)); p.addLine(to: .init(x: 50, y: 26)); p.closeSubpath() }
                .fill(Palette.amber)
                .overlay(Path { p in p.move(to: .init(x: 2, y: 26)); p.addLine(to: .init(x: 26, y: 6)); p.addLine(to: .init(x: 50, y: 26)); p.closeSubpath() }
                    .stroke(Palette.amber, style: StrokeStyle(lineWidth: 4, lineJoin: .round)))
            box(7, 24, 38, 24, 4).fill(LinearGradient.soft(Tunables.houseTop, Tunables.houseBottom))
            box(21, 33, 10, 15, 2).fill(Palette.ink)
            box(11, 30, 7, 7, 1.5).fill(Palette.cream.opacity(twinkle(t, 0)))
        }
    }
}

/// An office tower with twinkling windows.
struct SoftTower: View {
    var t: Double = 0

    var body: some View {
        Art(width: 38, height: 72) {
            box(0, 8, 38, 64, 6).fill(LinearGradient.soft(Tunables.towerTop, Palette.deepHex))
            box(14, 0, 10, 9, 2).fill(Palette.deep)
            ForEach(0..<6, id: \.self) { i in
                box(i % 2 == 0 ? 7 : 22, 18 + CGFloat(i / 2) * 14, 9, 7, 2)
                    .fill(Palette.cream.opacity(twinkle(t, Double(i) * 1.3)))
            }
        }
    }
}

/// A coffee cup with rising steam.
struct SoftCafe: View {
    var t: Double = 0

    var body: some View {
        Art(width: 44, height: 44) {
            ForEach(0..<2, id: \.self) { i in
                let p = Loop.phase(t, Tunables.steamPeriod, offset: Double(i) * 1.2)
                box(15 + CGFloat(i) * 9, 10 - 8 * p, 3, 9, 1.5).fill(.white.opacity(0.35 * (1 - p)))
            }
            box(32, 24, 10, 10, 5).stroke(Palette.cream, lineWidth: 3)
            Path { p in
                p.move(to: .init(x: 6, y: 20)); p.addLine(to: .init(x: 36, y: 20))
                p.addQuadCurve(to: .init(x: 21, y: 42), control: .init(x: 36, y: 42))
                p.addQuadCurve(to: .init(x: 6, y: 20), control: .init(x: 6, y: 42))
            }.fill(Palette.amber)
            box(4, 18, 34, 5, 2.5).fill(Palette.cream)
        }
    }
}

/// A plane, nose up a little.
struct SoftPlane: View {
    var body: some View {
        Art(width: 48, height: 40) {
            Path { p in
                p.move(to: .init(x: 4, y: 26)); p.addLine(to: .init(x: 40, y: 10))
                p.addQuadCurve(to: .init(x: 44, y: 16), control: .init(x: 47, y: 9))
                p.addLine(to: .init(x: 10, y: 32)); p.closeSubpath()
            }.fill(LinearGradient.soft(Tunables.houseTop, Palette.deepHex))
            Path { p in p.move(to: .init(x: 22, y: 19)); p.addLine(to: .init(x: 14, y: 6)); p.addLine(to: .init(x: 19, y: 5)); p.addLine(to: .init(x: 30, y: 16)); p.closeSubpath() }
                .fill(Palette.amber)
            Path { p in p.move(to: .init(x: 22, y: 27)); p.addLine(to: .init(x: 26, y: 38)); p.addLine(to: .init(x: 31, y: 37)); p.addLine(to: .init(x: 29, y: 24)); p.closeSubpath() }
                .fill(Palette.amber)
            box(2, 36, 44, 3, 1.5).fill(.white.opacity(0.12))
        }
    }
}

/// A round tree on a short trunk.
struct SoftTree: View {
    var t: Double = 0

    var body: some View {
        Art(width: 40, height: 48) {
            box(17, 28, 6, 18, 3).fill(Palette.deep)
            dot(20, 20, 16).fill(LinearGradient.soft(0xD6F0CC, 0x7FAF70))
                .rotationEffect(.degrees(2 * Loop.wave(t, 3)), anchor: .bottom)
            dot(14, 15, 4).fill(.white.opacity(0.25))
        }
    }
}

/// The building drawn for a place kind.
struct SoftPlaceGlyph: View {
    let kind: PlaceKind
    var t: Double = 0

    var body: some View {
        switch kind {
        case .home: SoftHouse(t: t)
        case .building: SoftTower(t: t)
        case .cafe: SoftCafe(t: t)
        case .airport: SoftPlane()
        case .park: SoftTree(t: t)
        }
    }
}

/// A map pin, optionally numbered.
struct SoftPin: View {
    var number: Int? = nil

    var body: some View {
        Art(width: 16, height: 26) {
            Path { p in
                p.move(to: .init(x: 0, y: 12))
                p.addCurve(to: .init(x: 16, y: 12), control1: .init(x: 0, y: 0), control2: .init(x: 16, y: 0))
                p.addCurve(to: .init(x: 8, y: 26), control1: .init(x: 16, y: 20), control2: .init(x: 8, y: 26))
                p.addCurve(to: .init(x: 0, y: 12), control1: .init(x: 8, y: 26), control2: .init(x: 0, y: 20))
            }.fill(Palette.amber)
            if let number {
                Text("\(number)").font(.system(size: 9, weight: .heavy)).foregroundStyle(Palette.ink)
                    .frame(width: 16, height: 22)
            }
        }
    }
}

// MARK: - Vehicles and people

/// The amber car, spinning wheels.
struct SoftCar: View {
    var t: Double = 0
    var wheelsSpin = true

    var body: some View {
        Art(width: 28, height: 22) {
            Path { p in
                p.move(to: .init(x: 2, y: 13)); p.addQuadCurve(to: .init(x: 7, y: 8), control: .init(x: 3, y: 8))
                p.addLine(to: .init(x: 10, y: 3)); p.addQuadCurve(to: .init(x: 13, y: 2), control: .init(x: 11, y: 2))
                p.addLine(to: .init(x: 18, y: 2)); p.addQuadCurve(to: .init(x: 21, y: 4), control: .init(x: 20, y: 2))
                p.addLine(to: .init(x: 23, y: 8)); p.addQuadCurve(to: .init(x: 26, y: 12), control: .init(x: 26, y: 8))
                p.addLine(to: .init(x: 26, y: 15)); p.addQuadCurve(to: .init(x: 24, y: 17), control: .init(x: 26, y: 17))
                p.addLine(to: .init(x: 3, y: 17)); p.addQuadCurve(to: .init(x: 2, y: 13), control: .init(x: 1, y: 17))
            }.fill(Palette.amber)
            Path { p in p.move(to: .init(x: 11, y: 4)); p.addLine(to: .init(x: 17, y: 4)); p.addLine(to: .init(x: 19, y: 8)); p.addLine(to: .init(x: 9, y: 8)); p.closeSubpath() }
                .fill(Palette.ink)
            ForEach([8.0, 20.0], id: \.self) { x in Wheel(t: wheelsSpin ? t : 0).frame(width: 7, height: 7).position(x: x, y: 17) }
        }
    }
}

/// A dark wheel with a dashed white rim that turns.
private struct Wheel: View {
    let t: Double

    var body: some View {
        Circle().fill(Color(hex: Tunables.wheel))
            .overlay(Circle().strokeBorder(.white, style: StrokeStyle(lineWidth: 1, dash: [2, 1.5])))
            .rotationEffect(.degrees(360 * Loop.phase(t, Tunables.wheelTurn)))
    }
}

/// Someone walking: swinging legs.
struct SoftPerson: View {
    var t: Double = 0

    var body: some View {
        let swing = 10 * Loop.wave(t, Tunables.walkPeriod)
        Art(width: 18, height: 28) {
            dot(9, 5, 4).fill(Palette.cream)
            box(6, 14, 3, 12, 1.5).fill(Palette.deep).rotationEffect(.degrees(swing), anchor: UnitPoint(x: 0.4, y: 0.5))
            box(9, 14, 3, 12, 1.5).fill(Palette.deep).rotationEffect(.degrees(-swing), anchor: UnitPoint(x: 0.6, y: 0.5))
            box(4, 10, 10, 10, 5).fill(Palette.amber)
        }
    }
}

/// A rounded bus.
struct SoftBus: View {
    var t: Double = 0

    var body: some View {
        Art(width: 32, height: 22) {
            box(1, 1, 30, 16, 5).fill(Palette.amber)
            ForEach(0..<3, id: \.self) { i in box(4 + CGFloat(i) * 8, 4, 6, 6, 1.5).fill(Palette.ink) }
            box(1, 12, 30, 2, 0).fill(Palette.cream.opacity(0.6))
            ForEach([8.0, 24.0], id: \.self) { x in Wheel(t: t).frame(width: 7, height: 7).position(x: x, y: 18) }
        }
    }
}

/// A bike with turning wheels.
struct SoftBike: View {
    var t: Double = 0

    var body: some View {
        Art(width: 32, height: 22) {
            ForEach([7.0, 25.0], id: \.self) { x in
                Circle().stroke(Palette.cream, lineWidth: 2).frame(width: 12, height: 12).position(x: x, y: 15)
                Wheel(t: t).frame(width: 4, height: 4).position(x: x, y: 15)
            }
            Path { p in
                p.move(to: .init(x: 7, y: 15)); p.addLine(to: .init(x: 13, y: 6)); p.addLine(to: .init(x: 22, y: 6))
                p.addLine(to: .init(x: 25, y: 15)); p.move(to: .init(x: 13, y: 6)); p.addLine(to: .init(x: 16, y: 15))
                p.addLine(to: .init(x: 22, y: 6)); p.move(to: .init(x: 11, y: 3)); p.addLine(to: .init(x: 15, y: 3))
            }.stroke(Palette.amber, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
        }
    }
}

// MARK: - Sky

/// The sun: a soft disc with slowly turning rays.
struct SoftSun: View {
    var t: Double = 0
    var rays = true

    var body: some View {
        Art(width: 64, height: 64) {
            if rays {
                Path { p in
                    for i in 0..<8 {
                        let a = Double(i) / 8 * 2 * .pi
                        p.move(to: .init(x: 32 + 25 * cos(a), y: 32 + 25 * sin(a)))
                        p.addLine(to: .init(x: 32 + 31 * cos(a), y: 32 + 31 * sin(a)))
                    }
                }
                .stroke(Palette.amber.opacity(0.7), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(360 * Loop.phase(t, Tunables.rayTurn)))
            }
            dot(32, 32, 20).fill(RadialGradient(colors: [Palette.cream, Color(hex: Tunables.sunEdge)], center: .center,
                                                startRadius: 0, endRadius: 20))
        }
    }
}

/// A soft cloud, white fading to glacier.
struct SoftCloud: View {
    var body: some View {
        Art(width: 62, height: 34) {
            Path { p in
                p.move(to: .init(x: 12, y: 34)); p.addQuadCurve(to: .init(x: 2, y: 22), control: .init(x: 0, y: 34))
                p.addQuadCurve(to: .init(x: 16, y: 14), control: .init(x: 4, y: 12))
                p.addQuadCurve(to: .init(x: 36, y: 2), control: .init(x: 20, y: 0))
                p.addQuadCurve(to: .init(x: 50, y: 16), control: .init(x: 50, y: 4))
                p.addQuadCurve(to: .init(x: 62, y: 26), control: .init(x: 62, y: 16))
                p.addQuadCurve(to: .init(x: 52, y: 34), control: .init(x: 62, y: 34))
                p.closeSubpath()
            }.fill(LinearGradient.soft(0xFFFFFF, Tunables.towerTop))
        }
    }
}

/// A crescent moon.
struct SoftMoon: View {
    var body: some View {
        Art(width: 40, height: 40) {
            Path(ellipseIn: CGRect(x: 4, y: 4, width: 32, height: 32))
                .subtracting(Path(ellipseIn: CGRect(x: 14, y: -2, width: 30, height: 30)))
                .fill(Palette.cream)
        }
    }
}

// MARK: - People

/// A contact's photo, or their initials on a soft gradient picked from their name.
struct SoftAvatar: View {
    let name: String
    var thumbnail: Data? = nil
    var size: CGFloat = 36

    var body: some View {
        Group {
            if let thumbnail, let image = UIImage(data: thumbnail) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                let g = Tunables.avatarGradients[abs(name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }) % Tunables.avatarGradients.count]
                LinearGradient(colors: [Color(hex: g.0), Color(hex: g.1)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay(Text(Self.initials(name)).font(.system(size: size * 0.36, weight: .bold)).foregroundStyle(.white))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    /// "Dana Park" → "DP", "Cher" → "C".
    static func initials(_ name: String) -> String {
        String(name.split(separator: " ").prefix(2).compactMap(\.first)).uppercased()
    }
}

#Preview("Soft kit") {
    LoopPreview { t in
        VStack(spacing: 18) {
            HStack(spacing: 18) {
                SoftHouse(t: t).frame(height: 48); SoftTower(t: t).frame(height: 72); SoftCafe(t: t).frame(height: 44)
                SoftPlane().frame(height: 40); SoftTree(t: t).frame(height: 48)
            }
            HStack(spacing: 18) {
                SoftCar(t: t).frame(height: 22); SoftBus(t: t).frame(height: 22); SoftBike(t: t).frame(height: 22)
                SoftPerson(t: t).frame(height: 28); SoftPin(number: 1).frame(height: 26)
            }
            HStack(spacing: 18) {
                SoftSun(t: t).frame(height: 64); SoftCloud().frame(height: 34); SoftMoon().frame(height: 40)
                SoftAvatar(name: "Dana Park", size: 48)
            }
        }
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.black)
}

/// Previews: a looping clock outside a carousel.
struct LoopPreview<Content: View>: View {
    @ViewBuilder let content: (Double) -> Content
    var body: some View { LoopClock(content: content).environment(\.cardMayLoop, true) }
}
