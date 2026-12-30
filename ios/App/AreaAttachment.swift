import CoreLocation
import SwiftUI

struct AreaAttachment: View {
  @Environment(Session.self) private var session
  @State private var request = AreaRequest()

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.tight) {
      Button {
        request.begin()
      } label: {
        Label(request.waiting ? "Finding your area…" : "Share current area", systemImage: "location")
          .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
      }.disabled(request.waiting)
      Text(request.problem ?? "Adds approximate coordinates to your draft. Review before sending.")
        .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
    }
    .onChange(of: request.area) { _, value in
      guard let value else { return }
      session.input += (session.input.isEmpty ? "" : "\n") + "Approximate area: " + value + "\n"
      session.sheet = nil
      session.composerFocused = true
    }
    .onDisappear { request.cancel() }
  }
}

@Observable @MainActor
private final class AreaRequest: NSObject, @preconcurrency CLLocationManagerDelegate {
  private var manager: CLLocationManager?
  var waiting = false
  var area: String?
  var problem: String?

  func begin() {
    problem = nil
    waiting = true
    let locator = CLLocationManager()
    manager = locator
    locator.desiredAccuracy = kCLLocationAccuracyKilometer
    locator.delegate = self
    if locator.authorizationStatus == .notDetermined { locator.requestWhenInUseAuthorization() }
  }

  func cancel() {
    manager?.delegate = nil
    manager = nil
    waiting = false
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard waiting else { return }
    switch manager.authorizationStatus {
    case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
    case .notDetermined: break
    default:
      problem = "Allow location while using Bok in Settings to share your area."
      cancel()
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    defer { cancel() }
    guard waiting, let fix = locations.last, fix.horizontalAccuracy >= 0,
      abs(fix.timestamp.timeIntervalSinceNow) < 900 else {
      problem = "Couldn’t get a recent location. Try again."
      return
    }
    area = String(format: "%.2f, %.2f", locale: Locale(identifier: "en_US_POSIX"),
                  fix.coordinate.latitude, fix.coordinate.longitude)
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    problem = "Couldn’t find your area. Try again."
    cancel()
  }
}
