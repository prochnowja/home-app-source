import CoreLocation
import Foundation

/// About where the home is, for sunrise and sunset (Room Patterns, R9). HomeKit doesn't say. Asked
/// for once, only from a tap in the card, rounded before it leaves here, and never logged.
///
/// `requestLocation()` rather than the newer `CLLocationUpdate.liveUpdates()`: it gives one fix and
/// stops by itself, and takes reduced accuracy as its own setting.
final class HomeUsageLocator: NSObject, CLLocationManagerDelegate {
    enum Answer: Equatable, Sendable {
        case found(HomeUsagePlace)
        case denied, failed
    }

    private var manager: CLLocationManager?
    private var done: ((Answer) -> Void)?

    func find(_ done: @escaping (Answer) -> Void) {
        guard manager == nil else { return }
        self.done = done
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        self.manager = manager
        // This also reports what's allowed now, which goes on from there.
        manager.delegate = self
    }

    private func finish(_ answer: Answer) {
        manager?.delegate = nil
        manager = nil
        done?(answer)
        done = nil
    }

    // The manager was made on the main thread, so it calls these there.

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            guard let manager = self.manager else { return }
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
            default: finish(.denied)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        let place = HomeUsagePlace(latitude: coordinate.latitude, longitude: coordinate.longitude)
        MainActor.assumeIsolated { finish(.found(place)) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        let isDenied = (error as? CLError)?.code == .denied
        MainActor.assumeIsolated { finish(isDenied ? .denied : .failed) }
    }
}

/// Where it's kept: on this device only, so in a folder that backups leave out (settings aren't).
struct HomeUsagePlaceStore {
    var folder = URL.applicationSupportDirectory.appending(path: "HomePlace", directoryHint: .isDirectory)
    private var file: URL { folder.appending(path: "place.json") }

    var place: HomeUsagePlace? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(HomeUsagePlace.self, from: $0) } }

    /// Nothing is written unless it's left out of backups.
    func save(_ place: HomeUsagePlace) {
        do {
            var folder = folder, values = URLResourceValues()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try JSONEncoder().encode(place).write(to: file, options: .atomic)
        } catch {
            Log.debug("home usage: couldn't save the place")
        }
    }
}
