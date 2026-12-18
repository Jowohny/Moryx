import CoreLocation
import Foundation
import MapKit

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Places sent to the 8B (and shown on the card) per search.
    static let maxPlaces = 6
}

/// The Maps family (Apple MapKit): how long it takes to get somewhere, and places nearby. Results fill a List card.
nonisolated enum MapsTools {
    static func all() -> [Tool] { [travelTime(), searchPlaces()] }

    private static func travelTime() -> Tool {
        Tool(name: "maps_travel_time", family: "Maps",
             description: "How long it takes to get somewhere, with live traffic: minutes, distance and arrival time. "
                + "to and from are places or addresses; without from it starts where the user is. mode is driving "
                + "(default), walking, transit or cycling. depart_at is an ISO date and time to leave later.",
             signature: "maps_travel_time({to: string, from?: string, mode?: string, depart_at?: string})", kind: .read,
             stepSummary: "Checking travel time") { input in
            let a = try args(input)
            guard let to = text(a["to"]) else { throw ToolError.badInput("to") }
            let (mode, transport) = try transportType(text(a["mode"]))
            let depart = try text(a["depart_at"]).map { s in
                guard let d = CalendarTools.date(s) else { throw ToolError.badInput("depart_at must be an ISO date and time, not \(s)") }
                return d
            }
            let origin: MKMapItem, originName: String, fromEnd: TravelCard.End
            if let from = text(a["from"]) {
                origin = try await Places.find(from, near: nil)
                originName = origin.name ?? from
                fromEnd = end(origin, fallback: from, isUserLocation: false)
            } else {
                let (location, city) = try await Places.here()
                origin = MKMapItem(location: location, address: nil)
                originName = "your location"
                fromEnd = TravelCard.End(name: "You", address: city, kind: .home)
            }
            let destination = try await Places.find(to, near: origin.location)

            let request = MKDirections.Request()
            request.source = origin
            request.destination = destination
            request.transportType = transport
            request.departureDate = depart
            let seconds: TimeInterval, meters: CLLocationDistance, arrive: Date, via: String?
            do {
                if transport == .transit { // routes aren't given for transit, only an ETA
                    let eta = try await MKDirections(request: request).calculateETA()
                    (seconds, meters, arrive, via) = (eta.expectedTravelTime, eta.distance, eta.expectedArrivalDate, nil)
                } else {
                    guard let route = try await MKDirections(request: request).calculate().routes.first else {
                        throw ToolError.failed("no \(mode) route to \(to)")
                    }
                    (seconds, meters, via) = (route.expectedTravelTime, route.distance, route.name.isEmpty ? nil : route.name)
                    arrive = (depart ?? .now).addingTimeInterval(route.expectedTravelTime)
                }
            } catch let e as ToolError { throw e } catch {
                throw ToolError.failed("no \(mode) directions from \(originName) to \(to): \(error.localizedDescription)")
            }
            let minutes = Int((seconds / 60).rounded())
            var out: [String: Any] = ["from": originName, "to": Places.label(destination), "mode": mode, "minutes": minutes,
                                      "duration": durationText(minutes), "distance": Places.distanceText(meters),
                                      "arrive_at": CalendarTools.iso(arrive)]
            if let via { out["via"] = via }
            if let depart { out["depart_at"] = CalendarTools.iso(depart) }
            let card = TravelCard(from: fromEnd, to: end(destination, fallback: to, isUserLocation: false),
                                  mode: TravelMode(rawValue: mode) ?? .driving, minutes: minutes, duration: durationText(minutes),
                                  distance: Places.distanceText(meters), arrival: arrive.formatted(.dateTime.hour().minute()),
                                  via: via)
            return .result(json: json(out), card: ResultCard(content: .travel(card)))
        }
    }

    private static func searchPlaces() -> Tool {
        Tool(name: "maps_search_places", family: "Maps",
             description: "Find places on the map: shops, restaurants, coffee, gas, a business by name. Nearest first, "
                + "with address, distance and phone. Without near it searches around where the user is.",
             signature: "maps_search_places({query: string, near?: string})", kind: .read,
             stepSummary: "Searching the map") { input in
            let a = try args(input)
            guard let query = text(a["query"]) else { throw ToolError.badInput("query") }
            let center: CLLocation, centerName: String
            if let near = text(a["near"]) { (center, centerName) = try await Places.geocode(near) } else {
                (center, _) = try await Places.here()
                centerName = "you"
            }
            let found = try await Places.search(query, near: center)
                .sorted { $0.location.distance(from: center) < $1.location.distance(from: center) }
                .prefix(Tunables.maxPlaces)
            guard !found.isEmpty else {
                throw ToolError.failed("nothing found for \(query) near \(centerName). If it's a person or a place the "
                    + "user saved, try contacts_search.")
            }
            let places: [[String: Any]] = found.map { item in
                var p: [String: Any] = ["name": item.name ?? query,
                                        "address": item.address?.shortAddress ?? item.address?.fullAddress ?? "",
                                        "distance": Places.distanceText(item.location.distance(from: center))]
                if let phone = item.phoneNumber { p["phone"] = phone }
                return p
            }
            let card = PlacesCard(query: query, near: centerName, places: found.map { item in
                PlacesCard.Place(name: item.name ?? query, address: item.address?.shortAddress ?? item.address?.fullAddress ?? "",
                                 distance: Places.distanceText(item.location.distance(from: center)), phone: item.phoneNumber,
                                 kind: CardFacts.placeKind(category: item.pointOfInterestCategory, isUserLocation: false),
                                 bearing: bearing(from: center, to: item.location), meters: item.location.distance(from: center))
            })
            return .result(json: json(["near": centerName, "places": places]), card: ResultCard(content: .places(card)))
        }
    }

    // MARK: Helpers

    /// One end of a trip, for the travel card.
    private static func end(_ item: MKMapItem, fallback: String, isUserLocation: Bool) -> TravelCard.End {
        TravelCard.End(name: item.name ?? fallback, address: item.address?.shortAddress ?? item.address?.fullAddress ?? "",
                       kind: CardFacts.placeKind(category: item.pointOfInterestCategory, isUserLocation: isUserLocation))
    }

    /// Initial compass bearing from `a` to `b`, radians clockwise from north.
    static func bearing(from a: CLLocation, to b: CLLocation) -> Double {
        let φ1 = a.coordinate.latitude * .pi / 180, φ2 = b.coordinate.latitude * .pi / 180
        let Δλ = (b.coordinate.longitude - a.coordinate.longitude) * .pi / 180
        return atan2(sin(Δλ) * cos(φ2), cos(φ1) * sin(φ2) - sin(φ1) * cos(φ2) * cos(Δλ))
    }

    private static func transportType(_ s: String?) throws -> (String, MKDirectionsTransportType) {
        switch s?.lowercased() {
        case nil, "driving", "drive", "car", "automobile": ("driving", .automobile)
        case "walking", "walk", "foot", "on foot": ("walking", .walking)
        case "transit", "public transit", "bus", "train", "subway": ("transit", .transit)
        case "cycling", "bike", "bicycle", "biking": ("cycling", .cycling)
        case let other?: throw ToolError.badInput("mode must be driving, walking, transit or cycling, not \(other)")
        }
    }

    /// "25 min", "1 hr 5 min".
    private static func durationText(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) min" : "\(minutes / 60) hr" + (minutes % 60 > 0 ? " \(minutes % 60) min" : "")
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    private static func args(_ input: String) throws -> [String: Any] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let d = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
            throw ToolError.badInput("expected a JSON object")
        }
        return d
    }

    private static func text(_ v: Any?) -> String? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return s
    }
}
