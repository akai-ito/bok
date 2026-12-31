import SwiftUI

struct AccountSections: View {
  let setup: BokSetup
  let state: SetupState

  var body: some View {
    Section {
      accounts(messaging: false)
    } header: {
      Text("Mail")
    } footer: {
      Text("Open iCloud to choose calendars and an address book.")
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
            } else if account.waiting {
              Text(account.progress).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            }
          }
          Spacer()
          if account.connected {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Ink.success)
              .accessibilityLabel("Connected")
          } else if account.waiting {
            LoadingMark().accessibilityHidden(true)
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
  private var needsAPI: Bool { id == "telegram" && setup.state?.telegramRegistered == false }
  private var number: String { phone.filter { !$0.isWhitespace && !"()-".contains($0) } }
  private var validNumber: Bool { number.wholeMatch(of: /\+[1-9][0-9]{6,14}/) != nil }
  private var needsPassword: Bool { id == "icloud" || id == "gmail" }
  private var emailAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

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
            NavigationLink("Attachment storage") {
              AttachmentStorage(connection: setup.connection, provider: id)
            }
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
                "Use your everyday calendar for plans. Bok’s notes can go on a separate calendar you can hide. These choices save automatically."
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
              Text("Your address book choice saves automatically.")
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
              Task { await setup.request(route, "DELETE", params: ["cancel_only": "true"]) }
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
    Group {
      if needsPassword {
        Section {
          if id == "icloud" {
            Text(
              "Sign in to your Apple Account. Under Sign-In and Security, open App-Specific Passwords. Generate one for Bok and copy it here."
            )
          } else {
            Text(
              "Sign in to Google with two-step verification on. Enter Bok as the app name, create the password and copy it here."
            )
          }
          if let url = URL(
            string: id == "icloud"
              ? "https://account.apple.com/" : "https://myaccount.google.com/apppasswords")
          {
            Link(destination: url) {
              Label(
                id == "icloud" ? "Open Apple Account" : "Create a Google app password",
                systemImage: "arrow.up.forward.square")
            }
          }
        } header: {
          Text("Create a password just for Bok")
        } footer: {
          Text("You can revoke this password separately. Keep your usual account password private.")
        }
      }
      Section {
        TextField(id == "icloud" ? "Primary iCloud Mail address" : "Email address", text: $address)
          .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
          .textContentType(.emailAddress)
        if needsPassword {
          SecureField("App password", text: $password).textContentType(.password)
        }
        Button(id == "outlook" ? "Continue with Microsoft" : "Connect account") {
          var body = ["address": emailAddress]
          if needsPassword { body["password"] = password }
          password = ""
          Task { await setup.request(route + "/connect", "POST", body) }
        }.disabled(
          emailAddress.isEmpty
            || (needsPassword && password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
      } header: {
        Text(id == "outlook" ? "Personal Outlook account" : "Connect your mailbox")
      } footer: {
        switch id {
        case "icloud":
          Text(
            "Enter your primary iCloud Mail address, usually ending in @icloud.com. You can add your custom domain address or other aliases after signing in."
          )
        case "gmail":
          Text(
            "Use the email address for the same Google account that created the app password."
          )
        default:
          Text(
            "Enable IMAP in Outlook so Bok can read mail. Next, you’ll get a one-time code to enter on Microsoft’s website."
          )
        }
      }
    }
  }

  private var messaging: some View {
    Group {
      Section {
        TextField("Phone number", text: $phone, prompt: Text("+ country code and number"))
          .keyboardType(.phonePad).textContentType(.telephoneNumber)
        if !phone.isEmpty && !validNumber {
          Text(
            number.hasPrefix("+")
              ? "Check the country code and number. Use 7 to 15 digits."
              : "Start with + and your country code."
          )
          .font(TypeStyle.detail).foregroundStyle(Ink.warning)
        }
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
        }.disabled(!validNumber || (needsAPI && (apiID.isEmpty || apiHash.isEmpty)))
      } header: {
        Text("International phone number")
      } footer: {
        Text("Hold 0 to type +. For a UK mobile, replace the first 0 with +44.")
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
          Text(
            "Copy the code, open Microsoft and enter it there, even if you’re already signed in. Approve access, then return to Bok."
          )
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
    default: EmptyView()
    }
    if account.stage == "connecting" || account.stage == "link" {
      Section {
        HStack {
          LoadingMark().accessibilityHidden(true)
          Text(account.progress)
        }
      } footer: {
        if id == "whatsapp" {
          Text(
            "After linking, leave the device connected in WhatsApp. Setup can take a moment. You can continue with other accounts while Bok checks automatically."
          )
        } else if id == "outlook" {
          Text(
            "After approval, allow a few seconds for Microsoft to respond. Bok checks automatically, even if you go back to Connections."
          )
        } else {
          Text("You can go back to Connections. Bok checks automatically.")
        }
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
  private var duplicate: Bool { Set(roles.values).count != roles.count }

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
      } else if duplicate {
        Text("Choose a different folder for each purpose.").foregroundStyle(Ink.warning)
      } else {
        Text(
          "Bok uses these folders for sent mail, drafts, archiving and deleted mail. Keep the suggested choices if they look right."
        )
      }
    }
    Section {
      TextField("Aliases, separated by commas", text: $aliases, axis: .vertical)
        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
      TextField("Signature", text: $signature, axis: .vertical).lineLimit(2...8)
    } header: {
      Text("Drafts · Optional")
    } footer: {
      Text(
        "Aliases are other addresses you send from with this mailbox. A signature is the sign-off Bok adds to your drafts."
      )
    }
    Section {
      TextField("Allowed domains, separated by commas", text: $unsubscribe, axis: .vertical)
        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
    } header: {
      Text("One-click unsubscribe · Optional")
    } footer: {
      Text(
        "Leave blank to keep this off. With mailbox changes enabled, Bok may use a signed unsubscribe link only if its exact domain is listed here."
      )
    }
    if changed {
      Section {
        Button("Save mailbox settings") {
          Task {
            guard
              await setup.request(
                "setup/" + account.id, "PUT",
                [
                  "aliases": entries(aliases), "signature": signature, "roles": roles,
                  "unsubscribe_hosts": entries(unsubscribe),
                ]),
              let saved = setup.state?.connections.first(where: { $0.id == account.id })
            else { return }
            aliases = saved.aliases.joined(separator: ", ")
            unsubscribe = saved.unsubscribeHosts.joined(separator: ", ")
          }
        }.disabled(missing || duplicate)
      } footer: {
        Text("Save mailbox changes before leaving this screen.")
      }
    } else if !missing {
      Section {
        Label("Mailbox settings saved", systemImage: "checkmark.circle")
          .foregroundStyle(Ink.success)
      }
    }
  }
}
