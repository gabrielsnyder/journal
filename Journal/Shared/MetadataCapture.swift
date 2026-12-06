import Foundation
import CoreLocation
import WeatherKit

struct CapturedMetadata {
    var location: LocationInfo?
    var weather: WeatherInfo?
}

/// One-shot capture of where you are and what the weather is.
///
/// Best effort throughout: no permission, no fix within 15 seconds, or no
/// weather service just means those fields stay empty. Note that the place
/// name comes from Apple's reverse geocoder and the weather from WeatherKit,
/// so coordinates do go to Apple for those lookups; what's stored is sealed.
@MainActor
final class MetadataCapture: NSObject {
    private let manager = CLLocationManager()
    private var authorizationWaiters: [CheckedContinuation<Void, Never>] = []
    private var locationWaiters: [CheckedContinuation<CLLocation?, Never>] = []

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func capture() async -> CapturedMetadata {
        guard let location = await currentLocation() else { return CapturedMetadata() }
        async let foundPlace = place(for: location)
        async let foundWeather = weather(for: location)

        var info = LocationInfo(latitude: location.coordinate.latitude,
                                longitude: location.coordinate.longitude,
                                horizontalAccuracy: location.horizontalAccuracy)
        if let place = await foundPlace {
            info.placeName = place.name
            info.locality = place.locality
            info.administrativeArea = place.administrativeArea
            info.country = place.country
        }
        return CapturedMetadata(location: info, weather: await foundWeather)
    }

    // MARK: Location

    private func currentLocation() async -> CLLocation? {
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { continuation in
                authorizationWaiters.append(continuation)
                if authorizationWaiters.count == 1 { manager.requestWhenInUseAuthorization() }
            }
        }
        switch manager.authorizationStatus {
        case .denied, .restricted, .notDetermined: return nil
        default: break
        }

        if let recent = manager.location,
           recent.timestamp.timeIntervalSinceNow > -120,
           recent.horizontalAccuracy >= 0, recent.horizontalAccuracy < 1000 {
            return recent
        }

        return await withCheckedContinuation { continuation in
            locationWaiters.append(continuation)
            guard locationWaiters.count == 1 else { return }
            manager.requestLocation()
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                self?.resolveLocation(nil)
            }
        }
    }

    fileprivate func resolveLocation(_ location: CLLocation?) {
        let waiters = locationWaiters
        locationWaiters = []
        for waiter in waiters { waiter.resume(returning: location) }
    }

    fileprivate func authorizationChanged(_ status: CLAuthorizationStatus) {
        guard status != .notDetermined else { return }
        let waiters = authorizationWaiters
        authorizationWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    // MARK: Place and weather

    private struct Place {
        var name, locality, administrativeArea, country: String?
    }

    private func place(for location: CLLocation) async -> Place? {
        do {
            guard let mark = try await CLGeocoder().reverseGeocodeLocation(location).first else { return nil }
            return Place(name: mark.name, locality: mark.locality,
                         administrativeArea: mark.administrativeArea, country: mark.country)
        } catch {
            return nil
        }
    }

    private func weather(for location: CLLocation) async -> WeatherInfo? {
        do {
            let current = try await WeatherService.shared.weather(for: location, including: .current)
            return WeatherInfo(temperatureCelsius: current.temperature.converted(to: .celsius).value,
                               condition: current.condition.description,
                               symbolName: current.symbolName,
                               humidity: current.humidity,
                               cloudCover: current.cloudCover,
                               isDaylight: current.isDaylight)
        } catch {
            appLog.info("Weather unavailable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

extension MetadataCapture: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in self.authorizationChanged(status) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let location = locations.last
        Task { @MainActor in self.resolveLocation(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.resolveLocation(nil) }
    }
}
