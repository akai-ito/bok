import SwiftUI

struct AccountSections: View {
  let setup: BokSetup
  let state: SetupState
  @Environment(\.scenePhase) private var phase
  private var pending: Bool { state.connections.contains { $0.waiting } && phase == .active }

  var body: some View {
    Section {
      accounts(messaging: false)
    } header: {
      Text("Mail")
    } footer: {
      Text("Open iCloud to choose calendars and an address book.")
    }
    .task(id: pending) {
      while pending && !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        await setup.request()
      }
    }
    Section {
      accounts(messaging: true)
    } header: {
      Text("Messages")
    } footer: {
      Text("Bok can read conversations and suggest replies. You send them in the original app.")
    }

    Section {
      LabeledContent("Time zone", value: state.timezone.replacingOccurrences(of: "_", with: " "))
      if state.timezone != TimeZone.current.identifier {
        Button("Use this iPhone’s time zone") { setup.set("timezone", TimeZone.current.identifier) }
      }
    }
  }

  private func accounts(messaging: Bool) -> some View {
    ForEach(state.connections.filter { $0.messaging == messaging }) { account in
      NavigationLink {
        ProviderSettings(setup: setup, id: account.id)
      } label: {
        HStack(spacing: Measure.inset) {
          Image(systemName: symbol(account.id)).glyph(Measure.glyph).foregroundStyle(Ink.secondary)
            .frame(width: Measure.cardRadius).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: Measure.tight) {
            Text(account.title).font(TypeStyle.label)
            if let detail = account.detail, !detail.isEmpty {
              Text(detail).font(TypeStyle.caption).foregroundStyle(Ink.warning)
            } else if account.connected {
              Text(account.account ?? "Connected").font(TypeStyle.caption).foregroundStyle(
                Ink.secondary)
            } else if account.stage != "idle" {
              Text("Continue sign-in").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            }
          }
          Spacer()
          if account.connected {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Ink.success)
              .accessibilityLabel("Connected")
          }
        }.frame(minHeight: Measure.hit)
      }
    }
  }

  private func symbol(_ id: String) -> String {
    switch id {
    case "icloud": "icloud"
    case "outlook": "tray.full"
    case "whatsapp": "phone.bubble"
    case "telegram": "paperplane"
    default: "envelope"
    }
  }

}

struct ProviderSettings: View {
  let setup: BokSetup
  let id: String
  @Environment(\.scenePhase) private var phase
  @Environment(\.dismiss) private var dismiss
  @State private var address = ""
  @State private var password = ""
  @State private var phone = ""
  @State private var code = ""
  @State private var apiID = ""
  @State private var apiHash = ""
  @State private var disconnecting = false
  @State private var copied = false
  private var account: SetupState.Account? { setup.state?.connections.first { $0.id == id } }
  private var route: String { "setup/" + id }
  private var pending: Bool { account?.waiting == true && phase == .active }
  private var needsAPI: Bool { id == "telegram" && setup.state?.telegramRegistered == false }
  private var number: String { phone.filter { $0.isNumber || $0 == "+" } }
  private var needsPassword: Bool { id == "icloud" || id == "gmail" }

  var body: some View {
    Form {
      if let account {
        if let detail = account.detail, !detail.isEmpty {
          Text(detail).foregroundStyle(Ink.warning)
        }
        if account.connected {
          Section {
            Label(account.account ?? "Connected", systemImage: "checkmark.circle.fill")
              .foregroundStyle(Ink.success)
          }
          if id == "icloud", let state = setup.state {
            Section {
              if state.calendars.isEmpty {
                Text("No writable calendars found.").foregroundStyle(Ink.secondary)
              } else {
                destination(
                  "My plans", "calendar", state.calendar, state.calendars,
                  excluding: state.assistantCalendar)
                destination(
                  "Bok’s notes", "assistant_calendar", state.assistantCalendar, state.calendars,
                  excluding: state.calendar)
              }
            } header: {
              Text("iCloud Calendar")
            } footer: {
              Text(
                "Use your everyday calendar for plans. Optionally give Bok a separate calendar for context you can hide."
              )
            }
            Section {
              if state.addressbooks.isEmpty {
                Text("No writable address books found.").foregroundStyle(Ink.secondary)
              } else {
                destination("Address book", "addressbook", state.addressbook, state.addressbooks)
              }
            } header: {
              Text("iCloud Contacts")
            } footer: {
              if state.complete {
                Text(
                  "If you change your calendar or address book, allow updates again in Automation.")
              }
            }
          }
          if !account.messaging { MailSettings(account: account, setup: setup) }
          Section {
            Button("Disconnect " + account.title, role: .destructive) { disconnecting = true }
          }
        } else if account.waiting {
          challenge(account)
          Section {
            Button("Cancel sign-in", role: .destructive) {
              Task { await setup.request(route, "DELETE") }
            }
          }
        } else if account.messaging {
          messaging
        } else {
          email
        }
      }
    }
    .navigationTitle(account?.title ?? "Account")
    .scrollDismissesKeyboard(.interactively)
    .scrollContentBackground(.hidden).background(Ink.canvas)
    .setupStatus(setup)
    .confirmationDialog(
      "Disconnect this account?", isPresented: $disconnecting, titleVisibility: .visible
    ) {
      Button("Disconnect", role: .destructive) {
        Task { if await setup.request(route, "DELETE") { dismiss() } }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "Bok stops syncing and removes its credentials and synced copies. Drafts, saves, memory, history and the originals remain. Revoke access separately with the provider."
      )
    }
    .task(id: pending) {
      while pending && !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        await setup.request()
      }
    }
    .onChange(of: account?.code) { copied = false }
  }

  private func destination(
    _ label: String, _ key: String, _ selected: String?, _ options: [SetupState.Destination],
    excluding: String? = nil
  ) -> some View {
    Picker(
      label,
      selection: Binding<String?>(
        get: { selected },
        set: { new in
          if let new { setup.set(key, new) } else { setup.set(key, NSNull()) }
        })
    ) {
      Text("None").tag(nil as String?)
      ForEach(options.filter { $0.id != excluding }) { option in
        Text(option.name).tag(Optional(option.id))
      }
    }
  }

  private var email: some View {
    Section {
      TextField(id == "icloud" ? "Primary iCloud Mail address" : "Email address", text: $address)
        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
        .textContentType(.username)
      if needsPassword {
        SecureField("App password", text: $password).textContentType(.password)
      }
      Button(id == "outlook" ? "Continue with Microsoft" : "Connect account") {
        var body = ["address": address.trimmingCharacters(in: .whitespacesAndNewlines)]
        if needsPassword { body["password"] = password }
        password = ""
        Task { await setup.request(route + "/connect", "POST", body) }
      }.disabled(address.isEmpty || (needsPassword && password.isEmpty))
      if needsPassword,
        let url = URL(
          string: id == "icloud"
            ? "https://account.apple.com/" : "https://myaccount.google.com/apppasswords")
      {
        Link(destination: url) {
          Label("Create an app password", systemImage: "arrow.up.forward.square")
        }
      }
    } footer: {
      switch id {
      case "icloud":
        Text(
          "In your Apple Account, open Sign-In and Security → App-Specific Passwords. Create one for Bok and paste it here."
        ).tint(Ink.accent)
      case "gmail":
        Text(
          "Use a Google app password for Bok. Google requires two-step verification."
        ).tint(Ink.accent)
      default:
        Text(
          "Enable IMAP for your personal Outlook account. Microsoft will ask you to sign in with a one-time device code."
        )
      }
    }
  }

  private var messaging: some View {
    Group {
      Section {
        TextField("Phone number", text: $phone).keyboardType(.phonePad).textContentType(
          .telephoneNumber)
        if needsAPI {
          TextField("API ID", text: $apiID).keyboardType(.numberPad)
          SecureField("API hash", text: $apiHash)
        }
        Button(id == "whatsapp" ? "Get pairing code" : "Request login code") {
          var body = ["phone": number]
          if needsAPI {
            body["api_id"] = apiID
            body["api_hash"] = apiHash
          }
          apiHash = ""
          Task { await setup.request(route + "/connect", "POST", body) }
        }.disabled(number.isEmpty || (needsAPI && (apiID.isEmpty || apiHash.isEmpty)))
      } footer: {
        Text("Include the country code, beginning with +.")
        if needsAPI {
          Text(
            "Use API development tools at [Telegram](https://my.telegram.org/) to register an app."
          ).tint(Ink.accent)
        }
      }
      if id == "whatsapp" {
        Section {
          Button("Show a QR code instead") {
            Task { await setup.request(route + "/connect", "POST") }
          }
        } footer: {
          Text("Use this if WhatsApp is on another phone.")
        }
      }
    }
  }

  @ViewBuilder private func challenge(_ account: SetupState.Account) -> some View {
    switch account.stage {
    case "link":
      Section {
        if let value = account.code {
          Text(value).font(.title.monospaced()).textSelection(.enabled)
          Button(copied ? "Copied" : "Copy code") {
            UIPasteboard.general.setItems(
              [["public.utf8-plain-text": value]],
              options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
            copied = true
          }
        }
        if let encoded = account.qr, let data = Data(base64Encoded: encoded),
          let image = UIImage(data: data)
        {
          Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
            .accessibilityLabel("WhatsApp QR code")
        }
        if let link = account.link, let url = URL(string: link), url.scheme == "https" {
          Link("Sign in with Microsoft", destination: url)
        }
      } footer: {
        if id == "outlook" {
          Text("Copy the code, open Microsoft and enter it there. Return here after signing in.")
        } else if account.qr != nil {
          Text("In WhatsApp, open Settings → Linked Devices → Link a Device and scan the code.")
        } else {
          Text(
            "In WhatsApp, open Settings → Linked Devices → Link a Device → Link with phone number instead. Enter this code there."
          )
        }
      }
    case "code":
      Section("Telegram verification") {
        TextField("Code from Telegram", text: $code).keyboardType(.numberPad).textContentType(
          .oneTimeCode)
        Button("Verify code") {
          let value = code
          code = ""
          Task { await setup.request(route + "/confirm", "POST", ["code": value]) }
        }.disabled(code.isEmpty)
      }
    case "password":
      Section("Two-step verification") {
        SecureField("Telegram password", text: $password).textContentType(.password)
        Button("Sign in") {
          let value = password
          password = ""
          Task { await setup.request(route + "/confirm", "POST", ["password": value]) }
        }.disabled(password.isEmpty)
      }
    default:
      HStack {
        ProgressView()
        Text("Connecting…")
      }
    }
  }
}

private struct MailSettings: View {
  let account: SetupState.Account
  let setup: BokSetup
  @State private var roles: [String: String]
  @State private var aliases: String
  @State private var signature: String
  @State private var unsubscribe: String
  private let folderKeys = ["sent", "drafts", "archive", "trash"]

  init(account: SetupState.Account, setup: BokSetup) {
    self.account = account
    self.setup = setup
    _roles = State(initialValue: account.roles)
    _aliases = State(initialValue: account.aliases.joined(separator: ", "))
    _signature = State(initialValue: account.signature)
    _unsubscribe = State(initialValue: account.unsubscribeHosts.joined(separator: ", "))
  }

  private func entries(_ value: String) -> [String] {
    value.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
  }
  private var changed: Bool {
    roles != account.roles || entries(aliases) != account.aliases || signature != account.signature
      || entries(unsubscribe) != account.unsubscribeHosts
  }
  private var missing: Bool { folderKeys.contains { roles[$0, default: ""].isEmpty } }

  var body: some View {
    Section {
      ForEach(folderKeys, id: \.self) { role in
        Picker(
          role == "trash" ? "Bin" : role.capitalized,
          selection: Binding(get: { roles[role] ?? "" }, set: { roles[role] = $0 })
        ) {
          Text("Choose a folder").tag("")
          ForEach(account.folders.filter { $0.uppercased() != "INBOX" }, id: \.self) { folder in
            Text(folder).tag(folder)
          }
        }
      }
    } header: {
      Text("Mailbox folders")
    } footer: {
      if missing {
        Text("Choose all four folders before finishing setup.").foregroundStyle(Ink.warning)
      }
    }
    Section("Drafts") {
      TextField("Aliases, separated by commas", text: $aliases, axis: .vertical)
        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
      TextField("Signature", text: $signature, axis: .vertical).lineLimit(2...8)
    }
    Section {
      TextField("Allowed hosts, separated by commas", text: $unsubscribe, axis: .vertical)
        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
    } header: {
      Text("One-click unsubscribe")
    } footer: {
      Text(
        "Only for signed mail with an HTTPS link on an exact host you list. Leave blank to keep this off."
      )
    }
    Section {
      Button("Save mailbox settings") {
        Task {
          await setup.request(
            "setup/" + account.id, "PUT",
            [
              "aliases": entries(aliases), "signature": signature, "roles": roles,
              "unsubscribe_hosts": entries(unsubscribe),
            ])
        }
      }.disabled(!changed || missing)
    }
  }
}
