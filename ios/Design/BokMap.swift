import MapKit
import SwiftUI

struct BokMap: View {
  let name: String
  let center: CLLocationCoordinate2D
  @State private var open = false
  @State private var failed = false

  private func pin() {
    let item = MKMapItem(
      location: CLLocation(latitude: center.latitude, longitude: center.longitude), address: nil)
    item.name = name
    failed = !item.openInMaps(launchOptions: nil)
  }

  private func map(expanded: Bool) -> some View {
    Map(
      initialPosition: .region(
        MKCoordinateRegion(center: center, latitudinalMeters: 1800, longitudinalMeters: 1800)),
      interactionModes: expanded ? .all : [.zoom]
    ) {
      Annotation(name, coordinate: center, anchor: .bottom) {
        Button(action: pin) {
          Image(systemName: "mappin.circle.fill").font(.largeTitle)
            .symbolRenderingMode(.palette).foregroundStyle(Ink.canvas, Ink.Figure.gold)
            .frame(width: Measure.hit, height: Measure.hit)
        }.buttonStyle(.plain).accessibilityLabel("Open " + name + " in Maps")
      }
    }.id("\(center.latitude),\(center.longitude)")
      .alert("Couldn’t open Maps", isPresented: $failed) { Button("OK", role: .cancel) {} }
  }

  var body: some View {
    map(expanded: false).frame(height: 180).clipShape(.rect(cornerRadius: Measure.cardRadius))
      .overlay(alignment: .topTrailing) {
        Button {
          open = true
        } label: {
          Image(systemName: "arrow.up.left.and.arrow.down.right").glyph(15).roundGlass()
        }.accessibilityLabel("Expand map").padding(8)
      }
      .sensoryFeedback(Feedback.layer, trigger: open)
      .sheet(isPresented: $open) {
        NavigationStack {
          map(expanded: true).ignoresSafeArea(edges: .bottom).navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) { Button("Done") { open = false } }
              ToolbarItem(placement: .primaryAction) { Button("Maps", action: pin) }
            }
        }.presentationDetents([.large])
      }
  }
}
