import SwiftUI

private enum Tunables {
    /// Size of the big current-temperature readout.
    static let temperatureSize: CGFloat = 54
    /// Letter spacing of the big temperature.
    static let temperatureTracking: CGFloat = -1.5
    /// Size of the condition and high/low text.
    static let detailSize: CGFloat = 14
    /// Size of the hourly time and temperature text.
    static let hourlySize: CGFloat = 13
    /// Gap between an hour's time and its temperature.
    static let hourSpacing: CGFloat = 4
}

struct WeatherCardView: View {
    let card: WeatherCard

    var body: some View {
        CardContainer(kind: "Weather · \(card.location)") {
            HStack(alignment: .firstTextBaseline) {
                Text("\(card.temperature)°")
                    .font(.system(size: Tunables.temperatureSize, weight: .light))
                    .tracking(Tunables.temperatureTracking)
                    .foregroundStyle(.white)
                Spacer()
                VStack(alignment: .trailing) {
                    Text(card.condition)
                    Text("H \(card.high)° · L \(card.low)°")
                }
                .font(.system(size: Tunables.detailSize))
                .foregroundStyle(CardTunables.dimColor)
            }
            .monospacedDigit()
            Spacer(minLength: 0)
            HStack {
                ForEach(card.hourly, id: \.self) { hour in
                    VStack(spacing: Tunables.hourSpacing) {
                        Text(hour.time)
                            .font(.system(size: Tunables.hourlySize))
                            .foregroundStyle(CardTunables.dimColor)
                        Text("\(hour.temperature)°")
                            .font(.system(size: Tunables.hourlySize, weight: .medium))
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .monospacedDigit()
        }
    }
}

#Preview {
    WeatherCardView(card: WeatherCard(
        location: "San Jose", temperature: 68, condition: "Partly cloudy", high: 72, low: 54,
        hourly: [.init(time: "3 PM", temperature: 70), .init(time: "4 PM", temperature: 69),
                 .init(time: "5 PM", temperature: 67), .init(time: "6 PM", temperature: 64),
                 .init(time: "7 PM", temperature: 61)]))
        .padding()
        .background(.black)
}
