import CoreLocation
import CoreWLAN
import Foundation
import MapKit
import Observation

/// On-demand location + Wi-Fi checker for place-based scheduled recordings.
/// Does not continuously poll GPS; only requests a fix when asked (e.g. near a scheduled meeting
/// or when configuring a place in Settings).
@MainActor @Observable
final class LocationMonitor: NSObject {
    enum PlaceMatch: Equatable {
        case matchedWiFi(String)
        case matchedLocation(distanceMeters: Double)
        case outside(distanceMeters: Double)
        case unknown(String)

        var isMatched: Bool {
            switch self {
            case .matchedWiFi, .matchedLocation: true
            case .outside, .unknown: false
            }
        }

        var description: String {
            switch self {
            case let .matchedWiFi(ssid):
                "Here now (Wi-Fi: \(ssid))"
            case let .matchedLocation(meters):
                "Here now (\(Self.formatDistance(meters)) away)"
            case let .outside(meters):
                "Not here (\(Self.formatDistance(meters)) away)"
            case let .unknown(reason):
                reason
            }
        }

        private static func formatDistance(_ meters: Double) -> String {
            meters >= 1000 ? String(format: "%.1f km", meters / 1000) : "\(Int(meters.rounded())) m"
        }
    }

    struct AddressResult: Sendable {
        var name: String
        var address: String
        var latitude: Double
        var longitude: Double
    }

    private let manager = CLLocationManager()

    private(set) var authorizationStatus: CLAuthorizationStatus
    private(set) var currentLocation: CLLocation?
    private(set) var lastUpdated: Date?
    private(set) var lastError: String?
    private(set) var isFetching = false

    private var pendingContinuations: [CheckedContinuation<CLLocation?, Never>] = []
    private var timeoutTask: Task<Void, Never>?

    override init() {
        authorizationStatus = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorizedAlways
    }

    var isDeniedOrRestricted: Bool {
        authorizationStatus == .denied || authorizationStatus == .restricted
    }

    func refreshAuthorizationStatus() {
        authorizationStatus = manager.authorizationStatus
    }

    func requestAuthorization() {
        authorizationStatus = manager.authorizationStatus
        if authorizationStatus == .notDetermined {
            manager.requestAlwaysAuthorization()
        }
    }

    /// Current Wi-Fi SSID if connected and Location permission is granted.
    func currentWiFiSSID() -> String? {
        CWWiFiClient.shared().interface()?.ssid()
    }

    /// Fetches a fresh location fix (or returns a cached one if younger than `maxAge` seconds).
    func fetchCurrentLocation(maxAge: TimeInterval = 0, timeout: TimeInterval = 12) async -> CLLocation? {
        if maxAge > 0, let loc = currentLocation, let updated = lastUpdated,
           Date().timeIntervalSince(updated) < maxAge {
            return loc
        }

        refreshAuthorizationStatus()
        if isDeniedOrRestricted {
            lastError = "Location access is turned off in System Settings."
            return nil
        }

        lastError = nil
        if authorizationStatus == .notDetermined {
            manager.requestAlwaysAuthorization()
        }

        return await withCheckedContinuation { continuation in
            pendingContinuations.append(continuation)
            if !isFetching {
                isFetching = true
                manager.startUpdatingLocation()
                timeoutTask?.cancel()
                timeoutTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard !Task.isCancelled, let self, self.isFetching else { return }
                    Diag.log("location: timed out waiting for fix")
                    self.finishFetch(with: self.currentLocation, error: self.currentLocation == nil ? "Could not get location (timed out)." : nil)
                }
            }
        }
    }

    /// Evaluates whether the Mac is currently at `place`, using Wi-Fi SSID first and then coordinates.
    func matchStatus(for place: SavedPlace) -> PlaceMatch {
        if !place.isConfigured {
            return .unknown("Location not configured yet.")
        }

        let targetSSID = place.cleanWifiSSID
        if !targetSSID.isEmpty, let currentSSID = currentWiFiSSID(),
           currentSSID.caseInsensitiveCompare(targetSSID) == .orderedSame {
            return .matchedWiFi(currentSSID)
        }

        if let lat = place.latitude, let lon = place.longitude {
            if isDeniedOrRestricted {
                return .unknown("Location permission is off.")
            }
            guard let loc = currentLocation else {
                return .unknown(lastError ?? "Location not checked yet.")
            }
            let target = CLLocation(latitude: lat, longitude: lon)
            let distance = loc.distance(from: target)
            if distance <= place.radiusMeters {
                return .matchedLocation(distanceMeters: distance)
            } else {
                return .outside(distanceMeters: distance)
            }
        }

        // Wi-Fi-only place that didn't match.
        if isDeniedOrRestricted {
            return .unknown("Location permission is needed on macOS to read the Wi-Fi network name.")
        }
        if let currentSSID = currentWiFiSSID() {
            return .unknown("On Wi-Fi “\(currentSSID)” (waiting for “\(targetSSID)”).")
        }
        return .unknown("Not connected to Wi-Fi “\(targetSSID)”.")
    }

    /// Searches for an address or place name using Apple Maps (`MKLocalSearch`).
    func searchAddress(_ query: String) async throws -> AddressResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "Location", code: 1, userInfo: [NSLocalizedDescriptionKey: "Enter an address or place name."])
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        let response = try await MKLocalSearch(request: request).start()
        guard let item = response.mapItems.first else {
            throw NSError(domain: "Location", code: 2, userInfo: [NSLocalizedDescriptionKey: "No matching place found."])
        }
        let coordinate: CLLocationCoordinate2D
        let formattedAddress: String
        if #available(macOS 26.0, *) {
            coordinate = item.location.coordinate
            formattedAddress = item.addressRepresentations?.fullAddress(includingRegion: false, singleLine: true)
                ?? item.address?.shortAddress
                ?? item.name
                ?? trimmed
        } else {
            coordinate = item.placemark.coordinate
            let parts = [item.placemark.thoroughfare, item.placemark.subThoroughfare, item.placemark.locality, item.placemark.country]
                .compactMap { $0 }.filter { !$0.isEmpty }
            formattedAddress = parts.isEmpty ? (item.name ?? trimmed) : parts.joined(separator: ", ")
        }
        return AddressResult(
            name: item.name ?? trimmed,
            address: formattedAddress,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
    }

    /// Turns coordinates into a short human-readable address label.
    func reverseGeocode(_ location: CLLocation) async -> String? {
        if #available(macOS 26.0, *) {
            guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
            let items = try? await request.mapItems
            guard let item = items?.first else { return nil }
            return item.addressRepresentations?.fullAddress(includingRegion: false, singleLine: true)
                ?? item.address?.shortAddress
                ?? item.name
        } else {
            let placemarks = try? await CLGeocoder().reverseGeocodeLocation(location)
            guard let p = placemarks?.first else { return nil }
            let street = [p.thoroughfare, p.subThoroughfare].compactMap { $0 }.joined(separator: " ")
            let parts = [street.isEmpty ? p.name : street, p.locality].compactMap { $0 }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
    }

    private func finishFetch(with location: CLLocation?, error: String?) {
        timeoutTask?.cancel()
        timeoutTask = nil
        manager.stopUpdatingLocation()
        isFetching = false
        if let location {
            currentLocation = location
            lastUpdated = Date()
            lastError = nil
        } else if let error {
            lastError = error
        }
        let continuations = pendingContinuations
        pendingContinuations.removeAll()
        for c in continuations { c.resume(returning: location) }
    }
}

extension LocationMonitor: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorizationStatus = status
            if status == .denied || status == .restricted {
                if self.isFetching {
                    self.finishFetch(with: nil, error: "Location access was denied in System Settings.")
                }
            } else if status == .authorizedAlways, self.isFetching {
                self.manager.startUpdatingLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor in
            self.currentLocation = latest
            self.lastUpdated = Date()
            self.lastError = nil
            if self.isFetching {
                Diag.log("location: fix ±\(Int(latest.horizontalAccuracy))m")
                self.finishFetch(with: latest, error: nil)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let nsError = error as NSError
        // kCLErrorLocationUnknown is transient while macOS acquires a fix.
        if nsError.domain == kCLErrorDomain && nsError.code == CLError.locationUnknown.rawValue {
            return
        }
        let message = error.localizedDescription
        Task { @MainActor in
            Diag.log("location: error \(message)")
            if self.isFetching {
                self.finishFetch(with: nil, error: message)
            } else {
                self.lastError = message
            }
        }
    }
}
