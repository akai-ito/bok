import Charts
import MapKit
import ParallaxLogic
import SwiftUI

private func coordinate(_ pair: [Double]) -> CLLocationCoordinate2D {
  CLLocationCoordinate2D(latitude: pair[0], longitude: pair[1])
}

private struct TravelPin: Identifiable {
  let stop: TravelDetails.Stop
  let point: CLLocationCoordinate2D
  var id: String { stop.name }
}

struct TravelJourney: View {
  let trip: TravelDetails.Outing
  let region: String
  @State private var current: URL?
  @State private var expanded = false
  @State private var local: [String: CLLocationCoordinate2D] = [:]

  private var path: [CLLocationCoordinate2D] { trip.track?.path.map(coordinate) ?? [] }
  private var pins: [TravelPin] {
    trip.stops.compactMap { stop in
      guard let point = local[stop.name] ?? stop.location.map(coordinate) else { return nil }
      return TravelPin(stop: stop, point: point)
    }
  }

  var body: some View {
    let pictures = DiscoveryDetails.photos(trip.gallery)
    let stop = trip.subject(of: current ?? pictures.first?.url)
    let focus = pins.first { $0.id == stop?.name }
    VStack(alignment: .leading, spacing: Measure.inset) {
      if !pictures.isEmpty {
        DiscoveryGallery(photos: pictures, credits: trip.gallery, source: trip.url, current: $current,
          identifier: "Travel gallery")
      }
      if let stop {
        HStack(spacing: Measure.gap) {
          Image(systemName: focus == nil ? "photo" : "mappin.and.ellipse")
            .foregroundStyle(Ink.Data.water).accessibilityHidden(true)
          Text(verbatim: stop.name).font(TypeStyle.filter)
            .accessibilityIdentifier("Travel sight")
        }
      }
      if !pins.isEmpty || !path.isEmpty {
        ZStack(alignment: .topTrailing) {
          JourneyMap(pins: pins, focus: focus, path: path, full: false)
            .allowsHitTesting(false).accessibilityHidden(true)
          Button { expanded = true } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right").glyph(15).roundGlass()
              .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
              .contentShape(Rectangle())
          }.buttonStyle(.plain)
            .accessibilityLabel("Expand map")
            .accessibilityValue(focus?.id ?? trip.title)
            .accessibilityIdentifier("Travel map")
        }.frame(height: 174).clipShape(.rect(cornerRadius: Measure.artRadius))
          .sensoryFeedback(Feedback.layer, trigger: expanded)
      }
      if let stop, !stop.note.isEmpty {
        Text(verbatim: stop.note).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          .lineSpacing(2).textSelection(.enabled)
      }
    }
    .sheet(isPresented: $expanded) {
      NavigationStack {
        VStack(spacing: 0) {
          JourneyMap(pins: pins, focus: focus, path: path, full: true)
          ScrollView {
            VStack(alignment: .leading, spacing: Measure.inset) {
              if let track = trip.track, track.profile.count > 1 {
                HeightProfile(track: track)
              }
              if let focus {
                Text(verbatim: focus.id).font(TypeStyle.readingRow)
                if let url = focus.stop.googleMaps(in: region) {
                  Link("Open in Google Maps", destination: url).frame(minHeight: Measure.hit)
                }
              }
              if let track = trip.track, !path.isEmpty, let url = URL(string: trip.url),
                AnswerMedia.canEmbed(url) {
                Text("Route overview for planning. Check the published guide before setting out.")
                  .foregroundStyle(Ink.secondary).font(TypeStyle.detail)
                Link("Open route guide", destination: url).frame(minHeight: Measure.hit)
                if let file = URL(string: track.url), AnswerMedia.canEmbed(file) {
                  Link("Published track · GPX", destination: file).frame(minHeight: Measure.hit)
                }
              }
              ForEach(pins.filter { $0.id != focus?.id }) { pin in
                if let url = pin.stop.googleMaps(in: region) {
                  Link(destination: url) {
                    Label(pin.id, systemImage: "mappin").frame(minHeight: Measure.hit)
                  }
                }
              }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(Measure.gutter)
          }.frame(maxHeight: trip.track == nil ? 180 : 320)
        }
        .navigationTitle(trip.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done", systemImage: "checkmark") { expanded = false }
          }
        }
      }.presentationDragIndicator(.visible).tint(Ink.Data.water)
    }
    .task(id: trip.id) {
      // A gazetteer can describe a district where the traveller means its village.
      // Use MapKit's named place only with an unambiguous regional match.
      guard path.isEmpty, !region.isEmpty else { return }
      for stop in trip.stops {
        guard !Task.isCancelled else { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = stop.name + ", " + region
        let results = try? await MKLocalSearch(request: request).start().mapItems
        guard !Task.isCancelled else { return }
        let matches = (results ?? []).filter { item in
          guard let title = item.name, let address = item.address?.fullAddress,
            ([stop.name] + stop.aliases).contains(where: { AnswerVenue.sameName(title, $0) })
          else { return false }
          let nearby = stop.location.map {
            item.location.distance(from: CLLocation(latitude: $0[0], longitude: $0[1])) < 15_000
          } ?? true
          return nearby && region.split(whereSeparator: { !$0.isLetter }).contains {
            $0.count >= 4 && address.localizedStandardContains(String($0))
          }
        }
        if matches.count == 1, let match = matches.first {
          local[stop.name] = match.location.coordinate
        }
      }
    }
  }
}

private struct JourneyMap: View {
  let pins: [TravelPin]
  let focus: TravelPin?
  let path: [CLLocationCoordinate2D]
  let full: Bool
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var camera: MapCameraPosition = .automatic

  private var frame: MKCoordinateRegion {
    let places = (path + pins.map(\.point)).map(MKMapPoint.init)
    let rect = places.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: $1, size: MKMapSize(width: 1, height: 1))) }
    let middle = MKMapPoint(x: rect.midX, y: rect.midY).coordinate
    let center = full ? middle : focus?.point ?? middle
    let scale = MKMetersPerMapPointAtLatitude(center.latitude)
    let width = max(450, (full ? max(rect.width * 1.45, rect.height * 1.3)
      : max(rect.width, rect.height * 1.9) * (focus == nil ? 1.45 : 1.05)) * scale)
    return MKCoordinateRegion(center: center, latitudinalMeters: width * (full ? 1 : 0.48),
      longitudinalMeters: width)
  }

  var body: some View {
    Map(position: $camera, interactionModes: full ? .all : []) {
      if path.count > 1 {
        MapPolyline(coordinates: path).stroke(.black.opacity(0.55), lineWidth: 6)
        MapPolyline(coordinates: path).stroke(Ink.Data.walking, lineWidth: 3)
        if let start = path.first {
          Annotation("Start", coordinate: start) {
            Circle().fill(Ink.Data.walking).frame(width: 11, height: 11).overlay(Circle().stroke(.white, lineWidth: 2))
          }.annotationTitles(full ? .visible : .hidden)
        }
      }
      ForEach(pins) { pin in
        if pin.id == focus?.id {
          Marker(pin.id, coordinate: pin.point).tint(Ink.Figure.gold)
        } else {
          Annotation(pin.id, coordinate: pin.point) {
            Circle().fill(Ink.Data.water).frame(width: 10, height: 10)
              .overlay(Circle().stroke(.white, lineWidth: 2)).shadow(radius: 3)
          }.annotationTitles(full ? .visible : .hidden)
        }
      }
    }
    .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
    .onChange(of: frame.center.latitude, initial: true) { _, _ in update() }
    .onChange(of: frame.center.longitude) { _, _ in update() }
    .onChange(of: frame.span.longitudeDelta) { _, _ in update() }
  }

  private func update() {
    withAnimation(reduce || full ? nil : .easeInOut(duration: 0.36)) { camera = .region(frame) }
  }
}

private struct HeightProfile: View {
  let track: TravelDetails.Track
  var body: some View {
    let samples = track.profile
    VStack(alignment: .leading, spacing: Measure.gap) {
      Text(track.terrain == true ? "Estimated elevation" : "Elevation")
        .font(TypeStyle.headline).accessibilityAddTraits(.isHeader)
      if let low = samples.map(\.metres).min(), let high = samples.map(\.metres).max() {
        Text("\(Int(low.rounded()))–\(Int(high.rounded())) m along the published track")
          .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        Chart(samples.indices, id: \.self) { i in
          AreaMark(x: .value("km", samples[i].km), yStart: .value("Base", low),
            yEnd: .value("Metres", samples[i].metres))
            .foregroundStyle(Ink.Data.walking.opacity(0.18))
          LineMark(x: .value("km", samples[i].km), y: .value("Metres", samples[i].metres))
            .foregroundStyle(Ink.Data.walking)
        }
        .chartYScale(domain: low...max(low + 1, high))
        .chartXAxisLabel("km").frame(height: 105)
        .accessibilityIdentifier("Elevation profile")
      }
      if track.terrain == true, let url = URL(string: "https://open-meteo.com/en/docs/elevation-api") {
        Link("Copernicus DEM · Open-Meteo · 90 m grid", destination: url)
          .font(TypeStyle.caption).frame(minHeight: Measure.hit)
      }
    }
  }
}
