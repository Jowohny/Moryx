import CoreGraphics
import Foundation
import MapKit
import WeatherKit

// MARK: - Tunables
private nonisolated enum Tunables {
    /// An event gets an "in N min" chip when it starts within this long (and today).
    static let countdownWindow: TimeInterval = 3 * 3600
    /// A reminder's due chip turns amber when it's due within this long (overdue counts).
    static let dueSoonWindow: TimeInterval = 3 * 3600
}

/// The small rules behind what each card's scene shows. Pure, so the selftest can pin them.
nonisolated enum CardFacts {
    /// The building drawn for a place: the user's location and plain addresses are home, a business a tower.
    static func placeKind(category: MKPointOfInterestCategory?, isUserLocation: Bool) -> PlaceKind {
        guard !isUserLocation, let category else { return .home }
        switch category {
        case .cafe, .bakery, .restaurant, .winery, .brewery: return .cafe
        case .airport: return .airport
        case .park, .nationalPark, .beach, .campground: return .park
        default: return .building
        }
    }

    static func weatherScene(_ condition: WeatherCondition) -> WeatherScene {
        switch condition {
        case .clear, .mostlyClear, .hot: .clear
        case .partlyCloudy: .partlyCloudy
        case .drizzle, .rain, .heavyRain, .sunShowers, .freezingDrizzle, .freezingRain: .rain
        case .flurries, .snow, .heavySnow, .sleet, .blizzard, .blowingSnow, .sunFlurries, .wintryMix, .hail: .snow
        case .thunderstorms, .isolatedThunderstorms, .scatteredThunderstorms, .strongStorms, .tropicalStorm, .hurricane: .storm
        case .foggy, .haze, .smoky, .blowingDust: .fog
        case .windy, .breezy: .wind
        default: .cloudy
        }
    }

    /// "in 8 min", "in 1 hr 28 min": only for an event later today within `countdownWindow`.
    static func countdownChip(start: Date, now: Date, calendar: Calendar = .current) -> String? {
        let gap = start.timeIntervalSince(now)
        guard gap > 0, gap <= Tunables.countdownWindow, calendar.isDate(start, inSameDayAs: now) else { return nil }
        let minutes = Int((gap / 60).rounded(.up))
        guard minutes >= 60 else { return "in \(minutes) min" }
        return "in \(minutes / 60) hr" + (minutes % 60 > 0 ? " \(minutes % 60) min" : "")
    }

    static func dueIsSoon(_ due: Date, now: Date) -> Bool {
        due <= now.addingTimeInterval(Tunables.dueSoonWindow)
    }

    /// "Mar 4 · in 76 days", "Dec 18 · today", "Dec 19 · tomorrow": the next birthday from `now`.
    static func birthdayText(month: Int, day: Int, now: Date, calendar: Calendar = .current) -> String {
        let today = calendar.startOfDay(for: now)
        let year = calendar.component(.year, from: today)
        var next = calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? today
        if next < today { next = calendar.date(byAdding: .year, value: 1, to: next) ?? next }
        let days = calendar.dateComponents([.day], from: today, to: next).day ?? 0
        let label = next.formatted(.dateTime.month(.abbreviated).day())
        return label + " · " + (days == 0 ? "today" : days == 1 ? "tomorrow" : "in \(days) days")
    }

    /// Where a place's pin goes on the drawn map: out from the centre along `bearing` (north up), scaled so
    /// `maxMeters` reaches the edge less `inset`, and never past it.
    static func pinPoint(bearing: Double, meters: Double, maxMeters: Double, in size: CGSize, inset: CGFloat) -> CGPoint {
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        guard maxMeters > 0 else { return centre }
        let reach = min(max(meters / maxMeters, 0), 1)
        let rx = max(size.width / 2 - inset, 0), ry = max(size.height / 2 - inset, 0)
        return CGPoint(x: centre.x + CGFloat(sin(bearing) * reach) * rx, y: centre.y - CGFloat(cos(bearing) * reach) * ry)
    }
}

extension CalendarCard {
    /// Events grouped by the day they start on, in order (one group for a single day).
    func groups(calendar: Calendar = .current) -> [(day: Date, events: [Event])] {
        var out: [(day: Date, events: [Event])] = []
        for e in events {
            let day = calendar.startOfDay(for: e.start)
            if out.last?.day == day { out[out.count - 1].events.append(e) } else { out.append((day, [e])) }
        }
        return out
    }
}
