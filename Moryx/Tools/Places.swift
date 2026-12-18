import CoreLocation
import Foundation
import MapKit

// MARK: - Tunables
private nonisolated enum Tunables {
    /// How long to wait for a current location fix.
    static let locationTimeout: Duration = .seconds(8)
    /// A place search looks this far around its centre.
    static let searchRadiusMeters: CLLocationDistance = 40_000
}

/// Where things are, for the tools that need it (weather, maps): the user's location, an address, or a place
/// by name ("Apple Park", "coffee").
nonisolated enum Places {
    /// Where the user is (asks for location permission the first time), and its city name.
    static func here() async throws -> (CLLocation, String) {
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

    /// An address or town, and the city name to show.
    static func geocode(_ place: String) async throws -> (CLLocation, String) {
        guard let request = MKGeocodingRequest(addressString: place),
              let item = try? await request.mapItems.first else {
            throw ToolError.badInput("couldn't find a place called \(place)")
        }
        return (item.location, item.addressRepresentations?.cityName ?? item.name ?? place)
    }

    /// Places matching `query` (a name, a kind of place or an address) around `near`, as Maps ranks them.
    static func search(_ query: String, near: CLLocation?) async throws -> [MKMapItem] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let near {
            request.region = MKCoordinateRegion(center: near.coordinate, latitudinalMeters: Tunables.searchRadiusMeters,
                                                longitudinalMeters: Tunables.searchRadiusMeters)
        }
        return (try? await MKLocalSearch(request: request).start().mapItems) ?? []
    }

    /// One destination: the best place search hit near `near`, else the address geocoded. Both answer almost
    /// anything (search took "Qzxqv Nowhereville 99999" for a Mexican postcode), so a hit must be plausible.
    static func find(_ query: String, near: CLLocation?) async throws -> MKMapItem {
        if let hit = try await search(query, near: near).first, plausible(hit, for: query) { return hit }
        if let request = MKGeocodingRequest(addressString: query), let item = try? await request.mapItems.first,
           plausible(item, for: query) { return item }
        throw ToolError.badInput("couldn't find a place called \(query)")
    }

    /// A point of interest ("SFO" → the airport), or it shares a word of 3+ letters with the query.
    private static func plausible(_ item: MKMapItem, for query: String) -> Bool {
        if item.pointOfInterestCategory != nil { return true }
        let found = [label(item), item.address?.fullAddress ?? "", item.addressRepresentations?.cityName ?? ""]
            .joined(separator: " ").lowercased()
        return query.lowercased().split(whereSeparator: { !$0.isLetter }).contains { $0.count >= 3 && found.contains($0) }
    }

    /// "Apple Park, 1 Apple Park Way, Cupertino".
    static func label(_ item: MKMapItem) -> String {
        let address = item.address?.shortAddress ?? item.address?.fullAddress
        return [item.name, address].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // MARK: Units

    static var usesMiles: Bool { Locale.current.measurementSystem == .us }

    /// "3.2 mi", "850 ft", "5.1 km", "300 m".
    static func distanceText(_ meters: CLLocationDistance) -> String {
        let m = Measurement(value: meters, unit: UnitLength.meters)
        let short = usesMiles ? meters < 300 : meters < 1000
        let unit: UnitLength = usesMiles ? (short ? .feet : .miles) : (short ? .meters : .kilometers)
        let v = m.converted(to: unit).value
        return short ? "\(Int(v.rounded())) \(unit.symbol)" : String(format: "%.1f %@", v, unit.symbol)
    }
}
