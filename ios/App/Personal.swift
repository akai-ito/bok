import ContactsUI
import SwiftUI
import UserNotifications

@MainActor enum PushRegistration {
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
  let shell: Bool
}

struct PersonalSettings: View {
  @Environment(Session.self) private var session
  @AppStorage("updatesEnabled") private var enabled = false
  @AppStorage("updatesError") private var pushError = ""
  @State private var notes = Notes()
  @State private var original: Notes?
  @State private var shell = false
  @State private var busy = false
  @State private var problem: String?
  @State private var localOff = false
  @State private var showContact = false
  @State private var name = ""
  var body: some View {
    @Bindable var model = session
    Form {
      Section {
        Button(enabled ? "Turn off server alerts" : "Enable server alerts") {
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
                  UIApplication.shared.unregisterForRemoteNotifications()
                  enabled = false
                  pushError = ""
                  UserDefaults.standard.removeObject(forKey: "pendingUpdates")
                }
              }
          }
        }
        Button("Open Assistant Updates") { Task { await session.openUpdates() } }
      } header: {
        Text("Assistant Updates")
      } footer: {
        Text("Alerts contain no message text. Tap one to open the updates chat.")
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
          Button("Clear memory", role: .destructive) { notes = Notes() }.disabled(busy)
        } header: {
          Text("Personal memory")
        } footer: {
          Text(
            "Save to apply or clear. Your profile goes to the model for regular chats. Writing preferences go to mail drafts. These can include hosted requests. Temporary chats skip both."
          )
        }
        Section {
          Toggle("Read-only shell for next question", isOn: $model.shellOnce)
            .disabled(
              !shell || model.mode != .codex || model.thread != nil || model.temporary
                || model.attachment != nil)
        } header: {
          Text("Codex tools")
        } footer: {
          Text(
            shell
              ? "Use only with a new Codex chat. The model can read files accessible to the server account. No network or writes. Never attach private material."
              : "Disabled on this server.")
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
        shell = settings.shell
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
  private func alerts() async {
    guard let c = session.connection else { return }
    busy = true
    defer { busy = false }
    do {
      if enabled {
        try await PushRegistration.remove {
          let _: PushState = try await c.fetch("push", method: "DELETE")
          enabled = false
          UserDefaults.standard.removeObject(forKey: "pendingUpdates")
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
        UIApplication.shared.registerForRemoteNotifications()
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
