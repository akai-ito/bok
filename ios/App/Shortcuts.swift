import AppIntents

struct OpenDrafts: AppIntent {
  static let title: LocalizedStringResource = "Review drafts"
  static let description = IntentDescription("Open drafts waiting for your review.")
  static let supportedModes: IntentModes = .foreground
  func perform() async throws -> some IntentResult {
    UserDefaults.standard.set("drafts", forKey: "intentTarget")
    return .result()
  }
}
struct OpenTraining: AppIntent {
  static let title: LocalizedStringResource = "Log a set"
  static let supportedModes: IntentModes = .foreground
  func perform() async throws -> some IntentResult {
    UserDefaults.standard.set("training", forKey: "intentTarget")
    return .result()
  }
}
struct PersonalShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: OpenDrafts(), phrases: ["Review drafts in \(.applicationName)"],
      shortTitle: "Review drafts", systemImageName: "envelope")
    AppShortcut(
      intent: OpenTraining(), phrases: ["Log a set in \(.applicationName)"],
      shortTitle: "Log a set", systemImageName: "dumbbell")
  }
}
