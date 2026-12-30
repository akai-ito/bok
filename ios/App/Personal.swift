import ContactsUI
import SwiftUI
import UserNotifications

@MainActor enum PushRegistration {
  static var activeConnection: Connection?

  static func beginSetup() {
    activeConnection = nil
    AlertKey.clear()
    UserDefaults.standard.set(false, forKey: "updatesEnabled")
    for key in ["updatesError", "pendingUpdates", "pendingDraft", "mailRouting"] {
      UserDefaults.standard.removeObject(forKey: key)
    }
  }

  static func activate(_ connection: Connection) {
    activeConnection = connection
    if UserDefaults.standard.bool(forKey: "updatesEnabled") {
      UIApplication.shared.registerForRemoteNotifications()
    }
  }

  private static var pending: Task<Void, Never>?
  private static var removing = false
  static func submit(_ operation: @escaping @MainActor () async -> Void) {
    guard !removing else { return }
    let prior = pending
    pending = Task {
      await prior?.value
      guard !removing, UserDefaults.standard.bool(forKey: "updatesEnabled") else { return }
      await operation()
    }
  }
  static func remove(_ operation: @MainActor () async throws -> Void) async throws {
    removing = true
    defer { removing = false }
    await pending?.value
    try await operation()
  }
}

struct PushState: Decodable, Sendable {
  let enabled: Bool
}

private struct Notes: Codable, Sendable, Equatable {
  var profile = ""
  var voice = ""
}
private struct Preferences: Decodable, Sendable {
  let memory: Notes
}

struct PersonalSettings: View {
  @Environment(Session.self) private var session
  @State private var notes = Notes()
  @State private var original: Notes?
  @State private var busy = false
  @State private var problem: String?
  @State private var showContact = false
  @State private var name = ""
  var body: some View {
    Form {
      PushAlerts(showChat: true)
      if let connection = session.connection {
        Section {
          NavigationLink("Memory pages") { MemoryPages(connection: connection) }
        }
      }
      Section {
        TextField("Name to look up", text: $name)
        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          PersonLink(label: name, address: nil).id(name)
        }
        Button("Create contact") { showContact = true }
      } header: {
        Text("Contacts")
      } footer: {
        Text("Open a contact to edit details and photos on this iPhone.")
      }
      if original != nil {
        Section {
          TextField("What should Bok remember about you?", text: $notes.profile, axis: .vertical)
            .lineLimit(3...10)
          TextField("How should your emails sound?", text: $notes.voice, axis: .vertical).lineLimit(
            3...10)
          Button("Save memory") { Task { await save() } }.disabled(notes == original || busy)
          Button("Clear both fields", role: .destructive) { notes = Notes() }.disabled(busy)
        } header: {
          Text("Personal memory")
        } footer: {
          Text(
            "Save to apply or clear these fields. Bok uses your profile in regular chats and your writing preferences for drafts. This can include hosted requests."
          )
        }
      }
      if let problem { Text(problem).foregroundStyle(Ink.warning) }
    }
    .navigationTitle("Assistant")
    .sheet(isPresented: $showContact) { NewContact() }
    .task(id: session.account) {
      guard let c = session.connection else { return }
      do {
        let settings: Preferences = try await c.fetch("personal")
        guard c == session.connection else { return }
        original = settings.memory
        notes = settings.memory
      } catch { problem = error.localizedDescription }
    }
  }
  private func save() async {
    guard let c = session.connection else { return }
    busy = true
    defer { busy = false }
    do {
      let saved: Notes = try await c.fetch(
        "personal", method: "PUT", json: JSONEncoder().encode(notes))
      if c == session.connection {
        original = saved
        problem = nil
      }
    } catch { problem = error.localizedDescription }
  }
}

struct PushAlerts: View {
  let showChat: Bool
  @Environment(Session.self) private var session
  @AppStorage("updatesEnabled") private var enabled = false
  @AppStorage("updatesError") private var pushError = ""
  @State private var busy = false
  @State private var localOff = false

  var body: some View {
    Section {
      Button(enabled ? "Turn off notifications" : "Enable notifications") {
        Task { await alerts() }
      }.disabled(busy)
      if !pushError.isEmpty {
        Text(pushError).foregroundStyle(Ink.warning)
        if enabled {
          Button("Turn off on this phone only", role: .destructive) { localOff = true }
            .confirmationDialog(
              "The server may keep its registration until Apple rejects it.",
              isPresented: $localOff, titleVisibility: .visible
            ) {
              Button("Unregister on iPhone", role: .destructive) {
                AlertKey.clear()
                UIApplication.shared.unregisterForRemoteNotifications()
                enabled = false
                pushError = ""
                UserDefaults.standard.removeObject(forKey: "pendingUpdates")
              }
            }
        }
      }
      if showChat { Button("Open Assistant Updates") { Task { await session.openUpdates() } } }
    } header: {
      Text("Assistant Updates")
    } footer: {
      Text("Get alerts for completed answers and Assistant Updates. Bok decrypts the chat title and a short excerpt on this iPhone. Control lock screen visibility in iPhone Settings → Notifications → Show Previews.")
    }
  }
  private func alerts() async {
    guard let c = session.connection else { return }
    busy = true
    defer { busy = false }
    do {
      if enabled && !showChat {
        enabled = false
      } else if enabled {
        try await PushRegistration.remove {
          let _: PushState = try await c.fetch("push", method: "DELETE")
          enabled = false
          UserDefaults.standard.removeObject(forKey: "pendingUpdates")
          AlertKey.clear()
          UIApplication.shared.unregisterForRemoteNotifications()
        }
      } else {
        guard
          try await UNUserNotificationCenter.current().requestAuthorization(options: [
            .alert, .sound, .badge,
          ])
        else {
          throw Failure("Allow notifications in iPhone Settings.")
        }
        guard c == session.connection else { return }
        enabled = true
        if c == PushRegistration.activeConnection {
          UIApplication.shared.registerForRemoteNotifications()
        }
      }
      pushError = ""
    } catch { pushError = error.localizedDescription }
  }
}

private struct NewContact: UIViewControllerRepresentable {
  @Environment(\.dismiss) private var dismiss
  func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }
  func makeUIViewController(context: Context) -> UINavigationController {
    let page = CNContactViewController(forNewContact: nil)
    page.delegate = context.coordinator
    return UINavigationController(rootViewController: page)
  }
  func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
  final class Coordinator: NSObject, CNContactViewControllerDelegate {
    let dismiss: DismissAction
    init(dismiss: DismissAction) { self.dismiss = dismiss }
    func contactViewController(
      _ viewController: CNContactViewController, didCompleteWith contact: CNContact?
    ) {
      Task { @MainActor [dismiss] in dismiss() }
    }
  }
}
