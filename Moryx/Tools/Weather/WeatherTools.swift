import CoreLocation
import Foundation
import MapKit
import WeatherKit

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Hours on the card: from now for today; at these hours for another day.
    static let cardHours = 6
    static let otherDayHours = [9, 12, 15, 18, 21]
    /// How long to wait for a current location fix.
    static let locationTimeout: Duration = .seconds(8)
}

/// The Weather family: Apple WeatherKit for a named place, or where you are.
nonisolated enum WeatherTools {
    static func all() -> [Tool] { [forecast()] }

    private static func forecast() -> Tool {
        Tool(name: "weather_forecast", family: "Weather",
             description: "Get the weather forecast: temperature, conditions, high and low, chance of rain, by hour. "
                + "Without a place it uses where the user is. day is today, tomorrow or a date up to 9 days ahead.",
             signature: "weather_forecast({place?: string, day?: string})", kind: .read,
             stepSummary: "Checking the weather") { input in
            let a = try args(input)
            let day = try forecastDay(a["day"] as? String)
            let place = (a["place"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let (location, name) = place.isEmpty ? try await here() : try await geocode(place)
            let weather: (CurrentWeather, Forecast<HourWeather>, Forecast<DayWeather>)
            do {
                weather = try await WeatherService.shared.weather(for: location, including: .current, .hourly, .daily)
            } catch {
                throw ToolError.failed("weather service: \(error.localizedDescription)")
            }
            return try result(weather, day: day, place: name)
        }
    }

    // MARK: Result

    private static func result(_ w: (CurrentWeather, Forecast<HourWeather>, Forecast<DayWeather>), day: Date,
                               place: String) throws -> Prepared {
        let (current, hourly, daily) = w
        let cal = Calendar.current
        guard let today = daily.first(where: { cal.isDate($0.date, inSameDayAs: day) }) else {
            throw ToolError.badInput("day is past the forecast (about 9 days)")
        }
        let isToday = cal.isDateInToday(day)
        let hours: [HourWeather] = isToday
            ? Array(hourly.filter { $0.date >= cal.date(byAdding: .hour, value: -1, to: .now)! }.prefix(Tunables.cardHours))
            : hourly.filter { cal.isDate($0.date, inSameDayAs: day) && Tunables.otherDayHours.contains(cal.component(.hour, from: $0.date)) }
        let hourText = Date.FormatStyle().hour(.defaultDigits(amPM: .abbreviated))
        let high = deg(today.highTemperature), low = deg(today.lowTemperature)
        let condition = today.condition.description
        var json: [String: Any] = [
            "place": place,
            "day": isToday ? "today" : cal.isDateInTomorrow(day) ? "tomorrow" : day.formatted(.dateTime.weekday(.wide).month().day()),
            "unit": unitSymbol,
            "condition": condition,
            "high": high, "low": low,
            "rain_chance_percent": Int((today.precipitationChance * 100).rounded()),
            "hourly": hours.map { ["time": $0.date.formatted(hourText), "temp": deg($0.temperature),
                                   "condition": $0.condition.description] },
        ]
        if isToday {
            json["now"] = ["temp": deg(current.temperature), "feels_like": deg(current.apparentTemperature),
                           "condition": current.condition.description]
        }
        let card = WeatherCard(location: place,
                               temperature: isToday ? deg(current.temperature) : high,
                               condition: isToday ? current.condition.description : condition,
                               high: high, low: low,
                               hourly: hours.map { .init(time: $0.date.formatted(hourText), temperature: deg($0.temperature)) })
        return .result(json: encode(json), card: ResultCard(content: .weather(card)))
    }

    /// Degrees in the user's units (°F in the US, else °C), rounded.
    private static func deg(_ t: Measurement<UnitTemperature>) -> Int {
        Int(t.converted(to: usesFahrenheit ? .fahrenheit : .celsius).value.rounded())
    }
    private static var usesFahrenheit: Bool { Locale.current.measurementSystem == .us }
    private static var unitSymbol: String { usesFahrenheit ? "°F" : "°C" }

    // MARK: Place

    private static func geocode(_ place: String) async throws -> (CLLocation, String) {
        guard let request = MKGeocodingRequest(addressString: place),
              let item = try? await request.mapItems.first else {
            throw ToolError.badInput("couldn't find a place called \(place)")
        }
        return (item.location, item.addressRepresentations?.cityName ?? item.name ?? place)
    }

    /// Where the user is (asks for location permission the first time).
    private static func here() async throws -> (CLLocation, String) {
        let session = CLServiceSession(authorization: .whenInUse)
        defer { session.invalidate() }
        let fix = try await withThrowingTaskGroup(of: CLLocation?.self) { group in
            group.addTask {
                for try await update in CLLocationUpdate.liveUpdates() {
                    if let location = update.location { return location }
                    if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted {
                        throw ToolError.failed("location access is off: ask the user for a place, or to allow location in Settings › Moryx")
                    }
                }
                return nil
            }
            group.addTask { try await Task.sleep(for: Tunables.locationTimeout); return nil }
            let first = try await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let fix else { throw ToolError.failed("couldn't get the user's location; ask them for a place") }
        let name = await (try? MKReverseGeocodingRequest(location: fix)?.mapItems.first)
            .flatMap { $0?.addressRepresentations?.cityName ?? $0?.name } ?? "Your location"
        return (fix, name)
    }

    // MARK: Input

    /// today (default), tomorrow, or a yyyy-MM-dd date from today on.
    private static func forecastDay(_ text: String?) throws -> Date {
        let cal = Calendar.current, today = cal.startOfDay(for: .now)
        switch text?.lowercased().trimmingCharacters(in: .whitespaces) {
        case nil, "", "today", "now", "tonight": return today
        case "tomorrow": return cal.date(byAdding: .day, value: 1, to: today)!
        case let s?:
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
            guard let d = f.date(from: String(s.prefix(10))) else {
                throw ToolError.badInput("day must be today, tomorrow or yyyy-MM-dd, not \(s)")
            }
            guard d >= today else { throw ToolError.badInput("day is in the past") }
            return d
        }
    }

    private static func args(_ input: String) throws -> [String: Any] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let d = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
            throw ToolError.badInput("expected a JSON object")
        }
        return d
    }

    private static func encode(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
