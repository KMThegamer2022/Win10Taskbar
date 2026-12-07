import AppKit
import CoreLocation
import SwiftUI

/// Open-Meteo's weather codes (WMO) in the Windows widget's words, with a symbol for each.
func weatherLook(_ code: Int, day: Bool) -> (text: String, symbol: String) {
    switch code {
    case 0: return (day ? "Sunny" : "Clear", day ? "sun.max.fill" : "moon.stars.fill")
    case 1: return (day ? "Mostly sunny" : "Mostly clear", day ? "sun.max.fill" : "moon.fill")
    case 2: return ("Partly cloudy", day ? "cloud.sun.fill" : "cloud.moon.fill")
    case 3: return ("Mostly cloudy", "cloud.fill")
    case 45, 48: return ("Fog", "cloud.fog.fill")
    case 51...57: return ("Drizzle", "cloud.drizzle.fill")
    case 61...67, 80...82: return ("Rain", "cloud.rain.fill")
    case 71...77, 85, 86: return ("Snow", "cloud.snow.fill")
    case 95...99: return ("Thunderstorms", "cloud.bolt.rain.fill")
    default: return ("Cloudy", "cloud.fill")
    }
}

/// Rounded to a tenth of a degree (about 11km), which is all the weather service is told.
func weatherURL(latitude: Double, longitude: Double) -> URL {
    URL(string: String(format: "https://api.open-meteo.com/v1/forecast?latitude=%.1f&longitude=%.1f&current=temperature_2m,weather_code,is_day",
                       locale: Locale(identifier: "en_US_POSIX"), latitude, longitude))!
}

/// The taskbar's weather, refreshed every half hour. Nothing shows without location access.
final class Weather: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = Weather()
    struct Now: Decodable, Equatable { let temperature_2m: Double; let weather_code: Int; let is_day: Int }
    private struct Reply: Decodable { let current: Now }
    @Published var now: Now?
    private let manager = CLLocationManager()
    private var timer: Timer?

    static func decode(_ data: Data) -> Now? { (try? JSONDecoder().decode(Reply.self, from: data))?.current }

    func start() {
        guard timer == nil else { return }
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func refresh() {
        // Asking for access is LocationAccess's job; this only uses what has been granted.
        if manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorized { manager.requestLocation() }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { refresh() }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { NSLog("Weather location: %@", "\(error)") }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let here = locations.last?.coordinate else { return }
        URLSession.shared.dataTask(with: weatherURL(latitude: here.latitude, longitude: here.longitude)) { [weak self] data, _, _ in
            guard let now = data.flatMap(Self.decode) else { return }   // offline: keep the last reading
            DispatchQueue.main.async { self?.now = now }
        }.resume()
    }
}

struct WeatherButton: View {
    @ObservedObject var weather = Weather.shared

    var body: some View {
        if let now = weather.now {
            let look = weatherLook(now.weather_code, day: now.is_day == 1)
            let degrees = Measurement(value: now.temperature_2m, unit: UnitTemperature.celsius)
                .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
            Button { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Weather.app")) } label: {
                HStack(spacing: 8) {
                    Image(systemName: look.symbol).symbolRenderingMode(.multicolor).font(.system(size: 20)).frame(width: 28)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(degrees)
                        Text(look.text).foregroundStyle(Color(white: 0.7))
                    }
                }
                .padding(.horizontal, 8).frame(height: 40).hoverFill()
            }
            .buttonStyle(.plain)
            .padding(.leading, 6)
            .accessibilityLabel("Weather: \(degrees), \(look.text)")
        }
    }
}
