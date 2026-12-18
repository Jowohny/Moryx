import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// The tear-off date icon (design box 56×60), and how often it nods.
    static let iconWidth: CGFloat = 56, iconHeight: CGFloat = 60
    static let nodSeconds = 2.8
    static let nodDegrees = 4.0
    /// Event row tint (calendar colour, start → end opacity), corner and bar width.
    static let tintStart = 0.22, tintEnd = 0.06
    static let rowCorner: CGFloat = 14
    static let barWidth: CGFloat = 4
    static let rowSpacing: CGFloat = 8
    static let chipFont = Font.system(size: 11, weight: .bold)
    static let nowFont = Font.system(size: 11, weight: .bold).monospacedDigit()
    static let dayHeaderFont = Font.system(size: 12, weight: .semibold)
}

/// The agenda: a tear-off date, one tinted row per event, a countdown on the next one, and an amber "now" line.
struct CalendarCardView: View {
    let card: CalendarCard
    var now: Date = .now
    @Environment(\.openURL) private var openURL

    var body: some View {
        CardContainer(kind: "Calendar · \(card.dayLabel)") {
            HStack(spacing: 12) {
                LoopClock { t in DateIcon(date: card.events.first?.start ?? now, t: t) }
                    .frame(width: Tunables.iconWidth, height: Tunables.iconHeight)
                Text(card.headline).font(CardTunables.headlineFont).foregroundStyle(.white)
            }
            // Long days scroll inside the card; the button stays pinned at the bottom.
            CardScroll {
                VStack(alignment: .leading, spacing: Tunables.rowSpacing) {
                    let groups = card.groups()
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        if groups.count > 1 {
                            Text(group.day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                                .font(Tunables.dayHeaderFont).foregroundStyle(CardTunables.dimColor)
                        }
                        dayRows(group.events, isToday: Calendar.current.isDate(group.day, inSameDayAs: now))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Open Calendar") { openURL(URL(string: "calshow:\(now.timeIntervalSinceReferenceDate)")!) }
                .buttonStyle(CardButtonStyle(kind: .ghost))
        }
    }

    /// One day's rows; today's get the countdown chip on the next event and the "now" line between past and future.
    @ViewBuilder private func dayRows(_ events: [CalendarCard.Event], isToday: Bool) -> some View {
        let timed = events.contains { $0.start != .distantPast }
        let nowIndex = isToday && timed ? events.firstIndex { !$0.allDay && $0.start > now } ?? events.count : nil
        ForEach(Array(events.enumerated()), id: \.offset) { i, event in
            if i == nowIndex, i > 0 { nowLine }
            row(event, chip: i == nowIndex ? CardFacts.countdownChip(start: event.start, now: now) : nil,
                past: nowIndex.map { i < $0 && !event.allDay && event.end < now } ?? false)
                .cardEntrance(index: i + 1)
        }
        if let nowIndex, nowIndex == events.count, nowIndex > 0 { nowLine }
    }

    private func row(_ event: CalendarCard.Event, chip: String?, past: Bool) -> some View {
        let tint = Color(hex: event.colorHex)
        return HStack(spacing: 10) {
            tint.frame(width: Tunables.barWidth).clipShape(Capsule())
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(event.detail).font(CardTunables.detailFont).foregroundStyle(CardTunables.dimColor).lineLimit(1)
            }
            Spacer(minLength: 6)
            if let chip {
                Text(chip).font(Tunables.chipFont).foregroundStyle(Palette.ink)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Palette.amber, in: Capsule())
            }
        }
        .padding(.vertical, 8).padding(.leading, 8).padding(.trailing, 10)
        .background(LinearGradient(colors: [tint.opacity(Tunables.tintStart), tint.opacity(Tunables.tintEnd)],
                                   startPoint: .leading, endPoint: .trailing),
                    in: .rect(cornerRadius: Tunables.rowCorner))
        .opacity(past ? 0.5 : 1)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var nowLine: some View {
        HStack(spacing: 6) {
            Text(now.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute())).font(Tunables.nowFont).foregroundStyle(Palette.amber)
            Circle().fill(Palette.amber).frame(width: 6, height: 6)
            Palette.amber.frame(height: 1.5)
        }
    }
}

/// A tear-off calendar page: amber band with the month, the day number underneath. It nods now and then.
private struct DateIcon: View {
    let date: Date
    let t: Double

    var body: some View {
        let nod = Loop.phase(t, Tunables.nodSeconds)
        // A quick wiggle in the first fifth of each period, still otherwise.
        let angle = nod < 0.2 ? Tunables.nodDegrees * sin(nod / 0.2 * 2 * .pi) : 0
        Art(width: Tunables.iconWidth, height: Tunables.iconHeight) {
            box(2, 4, 52, 54, 12).fill(.white)
            Path { p in
                p.addRoundedRect(in: CGRect(x: 2, y: 4, width: 52, height: 18), cornerRadii: .init(topLeading: 12, topTrailing: 12))
            }.fill(Palette.amber)
            ForEach([16.0, 40.0], id: \.self) { x in box(x - 2, 0, 4, 9, 2).fill(Palette.deep) }
            Text(date.formatted(.dateTime.month(.abbreviated)).uppercased())
                .font(.system(size: 10, weight: .heavy)).foregroundStyle(Palette.ink)
                .frame(width: 52, height: 18).offset(x: 2, y: 5)
            Text(date.formatted(.dateTime.day()))
                .font(.system(size: 26, weight: .bold)).monospacedDigit().foregroundStyle(Palette.ink)
                .frame(width: 52, height: 36).offset(x: 2, y: 22)
        }
        .rotationEffect(.degrees(angle), anchor: .top)
    }
}

#Preview {
    let day = Calendar.current.startOfDay(for: .now)
    LoopPreview { _ in
        CalendarCardView(card: CalendarCard(dayLabel: "Today", headline: "3 events", events: [
            .init(title: "Standup", detail: "9:00 – 9:15 AM", start: day.addingTimeInterval(9 * 3600),
                  end: day.addingTimeInterval(9.25 * 3600), colorHex: 0x7FAF70),
            .init(title: "Design review", detail: "2:00 – 2:45 PM · Room B", start: day.addingTimeInterval(14 * 3600),
                  end: day.addingTimeInterval(14.75 * 3600), colorHex: 0xA8C5FF),
            .init(title: "Dinner with Sam", detail: "7:30 PM · Ramen Nagi", start: day.addingTimeInterval(19.5 * 3600),
                  end: day.addingTimeInterval(21 * 3600), colorHex: 0xFFC58A),
        ]), now: day.addingTimeInterval(13 * 3600))
        .frame(height: 360)
    }
    .padding()
    .background(.black)
}
