import SwiftUI
import UIKit

private enum AppIcon: String, CaseIterable {
  case listening = "Listening"
  case resting = "Resting"
  case reflecting = "Reflecting"

  var alternateName: String? { self == .listening ? nil : "Bok" + rawValue }
  var preview: String { "Bok" + rawValue + "Preview" }
}

struct AppIconLink: View {
  @Environment(\.scenePhase) private var phase
  @State private var activeName = UIApplication.shared.alternateIconName
  @State private var changing = false
  @State private var error: String?
  private let app = UIApplication.shared
  private var selected: AppIcon? { AppIcon.allCases.first { $0.alternateName == activeName } }

  var body: some View {
    NavigationLink {
      List {
        Section {
          ForEach(AppIcon.allCases, id: \.self) { icon in
            let active = selected == icon
            Button {
              change(to: icon)
            } label: {
              HStack(spacing: Measure.content) {
                preview(icon, size: 62)
                VStack(alignment: .leading, spacing: Measure.tight) {
                  Text(icon.rawValue).font(TypeStyle.label)
                  if icon == .listening {
                    Text("Default").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
                  }
                }
                Spacer()
                if active { Image(systemName: "checkmark").glyph(17, weight: .semibold) }
              }.padding(.vertical, Measure.tight).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(icon.rawValue)
            .accessibilityAddTraits(active ? .isSelected : [])
            .disabled(changing || !app.supportsAlternateIcons)
          }
        } footer: {
          if !app.supportsAlternateIcons {
            Text("This device doesn’t support alternate app icons.")
          } else if let error {
            Text(error).foregroundStyle(Ink.warning).accessibilityAddTraits(.updatesFrequently)
          }
        }
      }
      .scrollContentBackground(.hidden).background(Ink.canvas)
      .navigationTitle("App Icon").navigationBarTitleDisplayMode(.inline)
      .sensoryFeedback(Feedback.selection, trigger: activeName)
    } label: {
      LabeledContent("App Icon") {
        if let selected {
          preview(selected, size: 30)
        }
      }
    }
    .accessibilityLabel("App Icon")
    .accessibilityValue(selected?.rawValue ?? "")
    .onChange(of: phase, initial: true) { _, value in
      if value == .active { activeName = app.alternateIconName }
    }
  }

  private func preview(_ icon: AppIcon, size: CGFloat) -> some View {
    Image(icon.preview).resizable().scaledToFit().frame(width: size, height: size)
      .clipShape(.rect(cornerRadius: size * 0.225, style: .continuous))
      .accessibilityHidden(true)
  }

  private func change(to icon: AppIcon) {
    guard app.supportsAlternateIcons, !changing, icon.alternateName != app.alternateIconName else {
      return
    }
    changing = true
    error = nil
    Task { @MainActor in
      defer {
        activeName = app.alternateIconName
        changing = false
      }
      do {
        try await app.setAlternateIconName(icon.alternateName)
      } catch {
        self.error = "Couldn’t change the app icon. " + error.localizedDescription
      }
    }
  }
}
