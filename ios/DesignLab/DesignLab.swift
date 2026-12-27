import SwiftUI

@main struct DesignLab: App {
  var body: some Scene {
    WindowGroup {
      Specimens().preferredColorScheme(.dark).tint(Ink.primary)
    }
  }
}
