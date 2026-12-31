import SwiftUI

struct SetupState: Decodable, Sendable {
  struct Destination: Identifiable, Decodable, Sendable {
    let id, name: String
  }
  struct Account: Identifiable, Decodable, Sendable {
    let id, stage: String
    let connected, allowChanges: Bool
    let account, detail, code, link, qr: String?
    let folders, aliases, unsubscribeHosts: [String]
    let signature: String
    let roles: [String: String]

    var title: String { Self.title(for: id) }
    static func title(for id: String) -> String {
      switch id {
      case "icloud": "iCloud"
      case "gmail": "Gmail"
      case "outlook": "Outlook"
      case "whatsapp": "WhatsApp"
      case "telegram": "Telegram"
      default: id
      }
    }
    var messaging: Bool { ["whatsapp", "telegram"].contains(id) }
    var waiting: Bool { ["connecting", "link", "code", "password"].contains(stage) }
    var progress: String {
      switch stage {
      case "link": id == "outlook" ? "Waiting for Microsoft" : "Waiting for WhatsApp"
      case "code": "Enter your Telegram code"
      case "password": "Enter your Telegram password"
      default: messaging ? "Connecting to \(title)…" : "Checking your account…"
      }
    }
  }
  let complete, background, chatFull, backgroundFull: Bool
  let autoCalendar, autoExternal, autoContacts: Bool
  let chatModel, mailModel, messagingModel: String
  let mailShadow, messagingShadow, telegramRegistered: Bool
  let history, timezone: String
  let calendar, assistantCalendar, addressbook, workerError: String?
  let calendars, addressbooks: [Destination]
  let connections: [Account]
}

@MainActor @Observable final class BokSetup {
  let connection: Connection
  private(set) var state: SetupState?
  private(set) var saving = false
  var problem: String?
  private var latest = UUID()

  init(_ connection: Connection) { self.connection = connection }

  // A slow pairing poll must never replace a newer save or disconnect.
  @discardableResult
  func request(
    _ path: String = "setup", _ method: String = "GET", _ values: [String: Any] = [:],
    params: [String: String] = [:]
  )
    async -> Bool
  {
    guard !saving else { return false }
    let id = UUID()
    latest = id
    saving = method != "GET"
    problem = nil
    defer { if id == latest { saving = false } }
    do {
      let body =
        ["PUT", "POST"].contains(method) ? try JSONSerialization.data(withJSONObject: values) : nil
      let (data, response) = try await Connection.session.data(
        for: connection.request(path, method, body, params: params))
      guard id == latest else { return false }
      if let http = response as? HTTPURLResponse, (400...499).contains(http.statusCode),
        let reason = try? JSONDecoder().decode([String: String].self, from: data)["detail"]
      {
        throw Failure(reason)
      }
      try connection.check(response)
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      let updated = try decoder.decode(SetupState.self, from: data)
      if updated.complete { UserDefaults.standard.set(updated.mailModel, forKey: "mailRouting") }
      state = updated
      return true
    } catch {
      if id == latest && !Task.isCancelled { problem = error.localizedDescription }
      return false
    }
  }

  func set(_ key: String, _ value: Any) {
    Task { await request("setup", "PUT", [key: value]) }
  }

  func binding<T>(_ key: String, _ value: T) -> Binding<T> {
    Binding(get: { value }, set: { self.set(key, $0) })
  }
}

struct BokLaunch<Home: View>: View {
  @Environment(Session.self) private var session
  @Environment(\.scenePhase) private var phase
  @State private var setup: BokSetup?
  @ViewBuilder let home: () -> Home

  var body: some View {
    Group {
      if let connection = session.connection {
        if let setup, setup.connection == connection {
          if let state = setup.state {
            if state.complete {
              home().onAppear { PushRegistration.activate(connection) }
                .onDisappear { PushRegistration.activeConnection = nil }
            } else {
              NavigationStack { Introduction(setup: setup) }
                .onAppear { PushRegistration.beginSetup() }
            }
          } else {
            NavigationStack {
              SetupLoading(setup: setup)
            }
          }
        } else {
          Ink.canvas.ignoresSafeArea()
        }
      } else {
        home()
      }
    }
    .task(id: session.connection) {
      setup = session.connection.map(BokSetup.init)
      await setup?.request()
    }
    .onChange(of: phase) { _, phase in
      if phase == .active, let setup, setup.state?.complete == true {
        Task { await setup.request() }
      }
    }
  }
}

private struct SetupLoading: View {
  let setup: BokSetup
  var body: some View {
    ZStack {
      Ink.canvas.ignoresSafeArea()
      if let problem = setup.problem {
        ContentUnavailableView {
          Label("Can’t open Bok", systemImage: "antenna.radiowaves.left.and.right.slash")
        } description: {
          Text(problem)
        } actions: {
          Button("Try again") { Task { await setup.request() } }.buttonStyle(.glass)
          NavigationLink("Server settings") { SettingsView().navigationTitle("Settings") }
        }
      } else {
        WorkingLabel(title: "Opening Bok")
      }
    }
  }
}

private struct Introduction: View {
  let setup: BokSetup
  @Environment(\.reducedMotion) private var reduce
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var appeared = false
  private var activationNote: some View {
    Text("Nothing runs in the background until you finish setup.")
      .font(TypeStyle.caption).foregroundStyle(Ink.secondary).multilineTextAlignment(.center)
  }
  var body: some View {
    GeometryReader { frame in
      ScrollView {
        VStack(spacing: Measure.gutter) {
          Spacer(minLength: Measure.gutter)
          Image("BokListeningPreview").resizable().scaledToFit().frame(maxWidth: 168)
            .contrast(1.3)
            .colorMultiply(Ink.passage)
            .accessibilityHidden(true)
            .offset(y: appeared || reduce ? 0 : 9)
            .opacity(appeared || reduce ? 1 : 0)
          Text("Welcome to Bok")
            .font(.system(.largeTitle, design: .serif).weight(.medium)).tracking(-0.8)
            .accessibilityAddTraits(.isHeader)
          Text(
            "Bring your mail, messages and plans together. Choose what Bok remembers and what it can do for you."
          )
          .font(TypeStyle.body).lineSpacing(3).foregroundStyle(Ink.secondary)
          .frame(maxWidth: 310)
          if typeSize.isAccessibilitySize { activationNote }
          Spacer(minLength: Measure.gutter)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Measure.gutter)
        .frame(minHeight: frame.size.height)
      }.scrollBounceBehavior(.basedOnSize)
    }
    .safeAreaInset(edge: .bottom) {
      VStack(spacing: Measure.inset) {
        NavigationLink {
          SetupPage(step: .accounts, setup: setup)
        } label: {
          ContinueLabel("Get started")
        }
        if !typeSize.isAccessibilitySize { activationNote }
      }
      .padding(Measure.gutter)
      .background(Ink.canvas)
    }
    .background(Ink.canvas)
    .onAppear { withAnimation(Rhythm.unfold(reduce)) { appeared = true } }
  }
}

struct ContinueLabel: View {
  let text: String
  init(_ text: String) { self.text = text }
  var body: some View {
    Text(text).font(TypeStyle.headline).padding(.vertical, Measure.content)
      .frame(maxWidth: 440).frame(minHeight: Measure.hit)
      .foregroundStyle(Ink.canvas).background(Ink.primary, in: Capsule())
  }
}

private enum SetupStep: Int, CaseIterable, Identifiable {
  case accounts, memory, models, activation
  var id: Int { rawValue }
  var title: String {
    switch self {
    case .accounts: "Connections"
    case .memory: "Memory"
    case .models: "Models & access"
    case .activation: "Automation"
    }
  }
  var subtitle: String {
    switch self {
    case .accounts: "Sign in to the accounts you want. You can always add more in Settings."
    case .memory:
      "Give Bok a starting point. Choose how far back to look and which pages to bring over."
    case .models: "Choose who handles a conversation and how much access each task gets."
    case .activation:
      "Review what Bok can do while you’re away. Its built-in tools only draft replies."
    }
  }
}

struct SetupPreferences: View {
  @State private var setup: BokSetup
  init(connection: Connection) {
    _setup = State(initialValue: BokSetup(connection))
  }
  var body: some View {
    Group {
      if let state = setup.state {
        List {
          ForEach(SetupStep.allCases) { step in
            NavigationLink(step.title) { SetupPage(step: step, setup: setup) }
          }
          if let error = state.workerError { Text(error).foregroundStyle(Ink.warning) }
          if let issue = setup.problem { Text(issue).foregroundStyle(Ink.warning) }
        }
        .refreshable { await setup.request() }
      } else {
        SetupLoading(setup: setup)
      }
    }
    .navigationTitle("Accounts & automation")
    .task { await setup.request() }
  }
}

private struct SetupPage: View {
  let step: SetupStep
  let setup: BokSetup
  @Environment(Session.self) private var session

  var body: some View {
    Form {
      if let state = setup.state {
        if !state.complete {
          VStack(alignment: .leading, spacing: Measure.inset) {
            ProgressView(value: Double(step.id + 1), total: Double(SetupStep.allCases.count))
              .tint(Ink.accent)
              .accessibilityLabel("Setup progress")
            Text(step.subtitle).font(TypeStyle.body).foregroundStyle(Ink.secondary)
          }.listRowBackground(Color.clear).listRowInsets(.horizontal, Measure.tight)
        }
        switch step {
        case .accounts: AccountSections(setup: setup, state: state)
        case .memory: LearningSections(setup: setup, state: state)
        case .models: ModelSections(setup: setup, state: state)
        case .activation: ActivationSections(setup: setup, state: state)
        }
      }
    }
    .navigationTitle(step.title)
    .tint(Ink.success)
    .scrollContentBackground(.hidden)
    .background(Ink.canvas)
    .safeAreaInset(edge: .bottom) {
      if setup.state?.complete == false {
        Group {
          if let next = SetupStep(rawValue: step.id + 1) {
            NavigationLink {
              SetupPage(step: next, setup: setup)
            } label: {
              ContinueLabel(next == .activation ? "Review automation" : "Continue")
            }
          } else {
            Button {
              Task {
                guard await setup.request("setup/finish", "POST"),
                  let state = setup.state, state.complete, session.connection == setup.connection
                else { return }
                if let mode = AnswerMode(rawValue: state.chatModel) { session.setChatDefault(mode) }
              }
            } label: {
              ContinueLabel(setup.saving ? "Saving…" : "Start Bok")
            }
            .disabled(setup.state?.connections.contains(where: \.waiting) == true)
          }
        }.padding(.horizontal, Measure.gutter).padding(.vertical, Measure.inset).background(
          Ink.canvas)
      }
    }
    .setupStatus(setup)
    .task {
      if step == .accounts, let state = setup.state, !state.complete,
        state.timezone != TimeZone.current.identifier
      {
        await setup.request("setup", "PUT", ["timezone": TimeZone.current.identifier])
      }
    }
  }
}

extension View {
  func setupStatus(_ setup: BokSetup) -> some View {
    modifier(SetupStatus(setup: setup))
  }
}

private struct SetupStatus: ViewModifier {
  let setup: BokSetup
  @Environment(\.scenePhase) private var phase
  private var pending: Bool {
    phase == .active && setup.problem == nil
      && setup.state?.connections.contains(where: \.waiting) == true
  }

  func body(content: Content) -> some View {
    content.disabled(setup.saving)
      .task(id: pending) {
        // Check immediately on returning from the provider, even on a different setup page.
        while pending && !Task.isCancelled {
          await setup.request()
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
      }
      .safeAreaInset(edge: .bottom) {
        if let error = setup.problem {
          HStack {
            Text(error).foregroundStyle(Ink.warning).font(TypeStyle.detail)
            Spacer()
            Button("Dismiss", systemImage: "xmark") { setup.problem = nil }
              .labelStyle(.iconOnly).roundGlass()
          }.padding(.horizontal, Measure.gutter).background(Ink.canvas)
        }
      }
      .overlay(alignment: .top) {
        if setup.saving { LoadingMark().accessibilityLabel("Saving setup").padding().glass() }
      }
  }
}

private struct LearningSections: View {
  let setup: BokSetup
  let state: SetupState
  var body: some View {
    Section {
      Picker("Learn from", selection: setup.binding("history", state.history)) {
        Text("All available history").tag("all")
        Text("Past year").tag("365")
        Text("Past 90 days").tag("90")
        Text("New activity only").tag("none")
      }
    } header: {
      Text("Connected accounts")
    } footer: {
      if state.history == "none" {
        Text("Bok skips learning from past activity. You can still import notebook pages below.")
      } else {
        Text(
          "After setup, Bok studies excerpts from your connected accounts to learn your writing style and filing habits. Older mail stays where it is. Learning can run even when background actions are off."
        )
      }
    }
    NotebookSection(connection: setup.connection)
  }
}

private struct ModelSections: View {
  let setup: BokSetup
  let state: SetupState
  @Environment(Session.self) private var session
  @State private var grant: String?
  var body: some View {
    Section {
      provider("Chats", key: "chat_model", selection: state.chatModel)
      provider("Mail", key: "mail_model", selection: state.mailModel)
      provider("WhatsApp & Telegram", key: "messaging_model", selection: state.messagingModel)
    } header: {
      Text("Models")
    } footer: {
      Text(
        "Codex processes context with OpenAI. Qwen runs on your Mac Studio. Both can use connected sources and memory."
      )
    }
    Section {
      access("Chats", key: "chat_full", enabled: state.chatFull)
      access("Background tasks", key: "background_full", enabled: state.backgroundFull)
    } header: {
      Text("Full access")
    } footer: {
      Text(
        "Gives shell, file and network access on your server. Commands can bypass tool limits and send messages. Turning this off affects new turns. Active turns keep their access."
      )
    }
    .confirmationDialog(
      "Allow full access?",
      isPresented: Binding(get: { grant != nil }, set: { if !$0 { grant = nil } }),
      titleVisibility: .visible, presenting: grant
    ) { key in
      Button("Allow full access", role: .destructive) { setup.set(key, true) }
      Button("Cancel", role: .cancel) {}
    } message: { key in
      Text(
        key == "chat_full"
          ? "Chat commands can change files or send messages without asking you, using your server account’s permissions."
          : "Messages and attachments can influence commands while you’re away. Commands can change files or send messages without asking you."
      )
    }
    Section {
      Toggle("Mail", isOn: setup.binding("mail_shadow", state.mailShadow))
      Toggle("WhatsApp & Telegram", isOn: setup.binding("messaging_shadow", state.messagingShadow))
    } header: {
      Text("Compare with the classifier")
    } footer: {
      Text(
        "Mac Studio records a second opinion for review. The model above still handles every turn.")
    }
  }

  private func provider(_ title: String, key: String, selection: String) -> some View {
    Picker(
      title,
      selection: Binding(
        get: { selection },
        set: { choice in
          Task {
            guard await setup.request("setup", "PUT", [key: choice]),
              session.connection == setup.connection
            else { return }
            if key == "chat_model", state.complete, let mode = AnswerMode(rawValue: choice) {
              session.setChatDefault(mode)
            }
          }
        })
    ) {
      Text("Codex").tag("codex")
      Text("Qwen · Studio").tag("studio")
    }
  }

  private func access(_ title: String, key: String, enabled: Bool) -> some View {
    Toggle(
      title,
      isOn: Binding(
        get: { enabled },
        set: { value in
          if value { grant = key } else { setup.set(key, false) }
        }))
  }
}

private struct ActivationSections: View {
  let setup: BokSetup
  let state: SetupState
  private var fullAccessScope: String {
    if state.chatFull && state.backgroundFull { return "chats and background tasks" }
    return state.chatFull ? "chats" : "background tasks"
  }

  var body: some View {
    let pending = state.connections.filter(\.waiting)
    if !pending.isEmpty {
      Section {
        ForEach(pending) { account in
          NavigationLink {
            ProviderSettings(setup: setup, id: account.id)
          } label: {
            LabeledContent(account.title, value: account.progress)
          }
        }
      } header: {
        Text("Finish or cancel sign-in")
      }
    }
    Section {
      if state.chatFull || state.backgroundFull {
        Label(
          "Full access is on for \(fullAccessScope). Shell commands can bypass these limits and send messages without your approval.",
          systemImage: "exclamationmark.triangle"
        )
        .font(TypeStyle.detail).foregroundStyle(Ink.warning)
      }
      Toggle("Run in the background", isOn: setup.binding("background", state.background))
      if let error = state.workerError { Text(error).foregroundStyle(Ink.warning) }
    } footer: {
      Text(
        "Bok can act on new mail and messages, including your replies. Connected accounts still sync when this is off."
      )
    }
    if state.connections.contains(where: { $0.connected && !$0.messaging }) {
      Section {
        ForEach(state.connections.filter { $0.connected && !$0.messaging }) { account in
          Toggle(
            account.title,
            isOn: Binding(
              get: { account.allowChanges },
              set: { value in
                Task { await setup.request("setup/" + account.id, "PUT", ["allow_changes": value]) }
              }))
        }
      } header: {
        Text("Mailbox changes")
      } footer: {
        Text(
          "Allow filing, read and flag changes, moving mail to the bin, blocking, approved unsubscribes and saving drafts."
        )
      }
    }
    if state.connections.contains(where: { $0.id == "icloud" && $0.connected }) {
      Section {
        if state.calendar == nil || state.addressbook == nil {
          NavigationLink("Choose calendars & contacts") {
            ProviderSettings(setup: setup, id: "icloud")
          }
        }
        if state.calendar != nil {
          Toggle("Manage my calendar", isOn: setup.binding("auto_calendar", state.autoCalendar))
          Toggle(
            "Update existing bookings", isOn: setup.binding("auto_external", state.autoExternal)
          )
          .disabled(!state.autoCalendar)
        }
        if state.addressbook != nil {
          Toggle("Keep contacts current", isOn: setup.binding("auto_contacts", state.autoContacts))
        }
      } header: {
        Text("iCloud changes")
      } footer: {
        Text(
          "Existing bookings include personal events you created outside Bok. Invitations with other participants stay read-only."
        )
      }
    }
    PushAlerts(showChat: state.complete)
  }
}
