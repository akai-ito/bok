import SwiftUI
import UserNotifications

final class LocalAlerts: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return true
  }
  func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken data: Data
  ) {
    guard let c = PushRegistration.activeConnection,
      UserDefaults.standard.bool(forKey: "updatesEnabled")
    else { return }
    PushRegistration.submit {
      do {
        guard c == PushRegistration.activeConnection, c == (try Connection.current()) else {
          return
        }
        guard
          let environment = Bundle.main.object(forInfoDictionaryKey: "BokPushEnvironment")
            as? String,
          ["production", "development"].contains(environment)
        else { throw Failure("Check push signing configuration.") }
        let sandbox = environment == "development"
        guard let key = AlertKey.read(create: true) else { throw Failure("Preview key unavailable.") }
        let body = try JSONSerialization.data(withJSONObject: [
          "preview_key": key.base64EncodedString(),
          "token": data.map { String(format: "%02x", $0) }.joined(), "sandbox": sandbox,
        ])
        let _: PushState = try await c.fetch("push", method: "POST", json: body)
        UserDefaults.standard.removeObject(forKey: "updatesError")
      } catch {
        UserDefaults.standard.set(
          "Server alert registration failed. Check your server and notification settings.",
          forKey: "updatesError")
      }
    }
  }
  func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    guard PushRegistration.activeConnection != nil else { return }
    UserDefaults.standard.set(
      "Apple could not register this device for alerts.", forKey: "updatesError")
  }
  @MainActor static var visibleThread: String?

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    if notification.request.trigger is UNTimeIntervalNotificationTrigger {
      return [.banner, .list, .sound]
    }
    guard let thread = notification.request.content.userInfo["bok_thread"] as? String,
          UserDefaults.standard.bool(forKey: "updatesEnabled") else { return [] }
    let visible = await MainActor.run { Self.visibleThread }
    return visible == thread ? [] : [.banner, .list]
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping @Sendable () -> Void
  ) {
    if UserDefaults.standard.bool(forKey: "updatesEnabled"),
       let thread = response.notification.request.content.userInfo["bok_thread"] as? String,
       UUID(uuidString: thread) != nil {
      UserDefaults.standard.set(thread, forKey: "pendingThread")
    }
    let request = response.notification.request
    if request.trigger is UNTimeIntervalNotificationTrigger,
       response.actionIdentifier == UNNotificationDefaultActionIdentifier,
       request.identifier.hasPrefix("discovery.") || request.identifier.hasPrefix("draft.") {
      UserDefaults.standard.set(String(request.identifier.drop(while: { $0 != "." }).dropFirst()),
                                forKey: "pendingReview")
    }
    if UserDefaults.standard.bool(forKey: "updatesEnabled"),
      response.notification.request.content.userInfo["bok_updates"] as? Bool == true
    {
      UserDefaults.standard.set(true, forKey: "pendingUpdates")
    }
    DispatchQueue.main.async { completionHandler() }
  }
}
@main struct Parallax: App {
  @UIApplicationDelegateAdaptor(LocalAlerts.self) var alerts
  @AppStorage("intentTarget") private var intentTarget = ""
  @AppStorage("pendingReview") private var pendingReview = ""
  @AppStorage("pendingThread") private var pendingThread = ""
  @AppStorage("pendingUpdates") private var pendingUpdates = false
  @State private var model = Session()
  @State private var bootstrapped = false
  #if DEBUG
    @State private var showStudies = ProcessInfo.processInfo.arguments.contains("-answer-studies")
  #endif
  @Environment(\.scenePhase) private var phase
  var body: some Scene {
    WindowGroup {
      Group {
        if bootstrapped {
          BokLaunch { home }
            #if DEBUG
              .sheet(isPresented: $showStudies) { AnswerStudies() }
            #endif
        } else {
          Ink.canvas.ignoresSafeArea()
        }
      }.environment(model).preferredColorScheme(.dark).tint(.white)
        .task {
          #if DEBUG
            #if targetEnvironment(simulator)
              let bootstrap = URL.documentsDirectory.appending(path: "setup.private")
            #else
              let bootstrap = URL.cachesDirectory.appending(path: "setup.private")
            #endif
            if FileManager.default.fileExists(atPath: bootstrap.path) {
              do {
                let config = try JSONDecoder().decode(
                  Connection.self, from: Data(contentsOf: bootstrap))
                try FileManager.default.removeItem(at: bootstrap)
                try config.save()
                model.connection = config
                let _: Status = try await config.fetch("status")
                #if !targetEnvironment(simulator)
                  let receipt = URL.cachesDirectory.appending(path: "connected.private")
                  try Data("connected".utf8).write(
                    to: receipt, options: [.atomic, .completeFileProtection])
                #endif
              } catch { model.warning = error.localizedDescription }
            }
          #endif
          bootstrapped = true
        }
    }
  }

  private var foregroundThread: String? {
    model.area == .home && !model.menu && model.sheet == nil && phase == .active ? model.thread : nil
  }

  private var home: some View {
    Shell()
      .task { await model.refresh() }
      .task(id: model.menu) {
        guard model.menu else { return }
        await model.refresh()
        try? await Task.sleep(for: .seconds(4))
        if !Task.isCancelled && model.menu { await model.refresh() }
      }
      .task(id: model.connection) { await model.loadModels() }
      .task(id: model.hasStudio && model.mode == .studio) {
        if model.mode == .studio && model.hasStudio && model.studioModel == nil { await model.loadStudio() }
      }
      .onChange(of: phase) { _, value in
        if value == .active, Date().timeIntervalSince(model.lastRefresh) > 60 {
          Task { await model.refresh() }
        }
      }
      .onChange(of: foregroundThread, initial: true) { _, thread in LocalAlerts.visibleThread = thread }
      .onChange(of: !model.opening && model.openFailure == nil && !model.turns.isEmpty
        ? foregroundThread : nil, initial: true) { _, thread in model.visibleChat = thread }
      .task(id: model.connection == nil ? "" : pendingThread) {
        guard model.connection != nil, !pendingThread.isEmpty else { return }
        let id = pendingThread
        await model.open(Item(id: id, kind: "chat", title: "", body: "", date: "", source: "Bok"))
        if pendingThread == id { pendingThread = "" }
      }
      .task(id: pendingUpdates && model.connection != nil) {
        if pendingUpdates, model.connection != nil {
          await model.openUpdates()
          pendingUpdates = false
        }
      }
      .task(id: pendingReview + (model.connection == nil ? "-disconnected" : "-connected")) {
        let id = pendingReview
        guard !id.isEmpty else { return }
        await model.review(id)
        if !Task.isCancelled, model.connection != nil, pendingReview == id { pendingReview = "" }
      }
      .onChange(of: intentTarget, initial: true) { _, target in
        if target == "drafts" { model.sheet = .draft }
        if target == "training" {
          model.trainingDate = .now
          model.sheet = .workout
        }
        intentTarget = ""
      }
      .onOpenURL { url in
        model.menu = false
        model.composerFocused = false
        switch url.host {
        case "home": model.area = .home
        case "line": model.sheet = .passage
        case "training":
          model.trainingDate = .now
          model.sheet = .workout
        case "drafts": model.sheet = .draft
        case "plans":
          model.sheet = .plans
        default: break
        }
      }
  }
}
struct Shell: View {
  @Environment(Session.self) var m
  @Environment(\.reducedMotion) var reduce
  @State private var librarySection: LibrarySection?
  @Namespace private var callShape
  private var readingLibrary: Bool { m.area == .library && librarySection != nil }
  @AppStorage("training.inprogress") private var pendingTraining = Data()
  var body: some View {
    @Bindable var m = m
    ZStack {
      Ink.canvas.ignoresSafeArea()
      ZStack {
        ZStack {
          ForEach(Area.allCases) { area in
            if m.visited.contains(area) {
              page(area)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(area == m.area ? 1 : 0)
                .allowsHitTesting(area == m.area)
                .accessibilityHidden(area != m.area)
                .zIndex(area == m.area ? 1 : 0)
            }
          }
        }.id(m.account)
          .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 9) {
              if let message = m.warning {
                Button {
                  m.warning = nil
                } label: {
                  Label(message, systemImage: "xmark.circle").font(TypeStyle.caption)
                    .foregroundStyle(
                      Ink.warning
                    )
                    .padding(12).glass()
                }
              }
              if m.area == .home {
                if let call = m.liveVoice, call.isCurrent(in: m) {
                  CallCaption(call: call)
                }
                Composer().padding(.horizontal, 16).transition(.opacity)
                  .onGeometryChange(for: CGFloat.self) {
                    $0.frame(in: .global).minY.rounded()
                  } action: {
                    m.composerBoundary = $0
                  }
              }
              if !m.composerFocused && !readingLibrary {
                Dock().padding(.top, m.area == .home ? -13 : 0).transition(.opacity)
              }
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, m.composerFocused ? 12 : 0)
            .background {
              if !readingLibrary || m.warning != nil {
                EdgeMist(dock: true)
                  .padding(.top, -30).ignoresSafeArea(edges: .bottom)
                  .allowsHitTesting(false)
              }
            }
          }
          .overlay(alignment: .top) {
            if m.area != .library { header.controlBackdrop(top: true) }
          }
          .onChange(of: m.account) { librarySection = nil }
      }.blur(radius: m.menu ? (reduce ? 0 : 14) : 0)
        .allowsHitTesting(!m.menu).accessibilityHidden(m.menu)
      if m.menu {
        Sidebar().callInset(m.sheet == nil ? m.liveVoice : nil)
          .accessibilityHidden(m.sheet != nil).transition(Rhythm.slide(reduce)).zIndex(1)
      }
    }
    .animation(Rhythm.layer(reduce), value: m.menu)
    .animation(Rhythm.change(reduce), value: m.area)
    .onChange(of: m.liveVoice?.matches(m)) { _, matches in
      if matches == false { m.liveVoice?.stop() }
    }

    .simultaneousGesture(
      DragGesture(minimumDistance: 20, coordinateSpace: .global).onEnded { v in
        if !m.menu && !readingLibrary && v.startLocation.x < 34 && v.translation.width > 48
          && v.translation.width > abs(v.translation.height) * 1.7
        {
          m.composerFocused = false
          m.menu = true
        }
      }
    )
    .sheet(
      item: $m.sheet,
      onDismiss: {
        m.editing = nil
        m.libraryItem = nil
      }
    ) { page in
      Group {
        if page == .plans { PlansSheet() } else { Destination(page: page) }
      }.callInset(m.liveVoice)
    }
    .sensoryFeedback(Feedback.record, trigger: m.liveVoice != nil) { _, active in active }
    .sensoryFeedback(Feedback.layer, trigger: m.menu)
    .sensoryFeedback(Feedback.selection, trigger: m.area)
    .sensoryFeedback(Feedback.send, trigger: m.sentCount)
  }

  @ViewBuilder private func page(_ area: Area) -> some View {
    switch area {
    case .home: HomePage()
    case .health: HealthPage()
    case .library:
      NavigationStack {
        LibraryPage(section: $librarySection)
          .overlay(alignment: .top) {
            if m.area == .library && !readingLibrary { header.controlBackdrop(top: true) }
          }
          .navigationTitle("Library")
          .toolbar(.hidden, for: .navigationBar)
          .navigationDestination(item: $librarySection) { section in
            section.page(for: m).navigationTitle(section.rawValue)
              .navigationBarTitleDisplayMode(.inline)
              .toolbar(.visible, for: .navigationBar)
          }
      }.callInset(readingLibrary && m.sheet == nil && !m.menu ? m.liveVoice : nil)
    }
  }

  private var header: some View {
    HStack(spacing: m.liveVoice == nil ? 6 : 2) {
      Button {
        m.composerFocused = false
        m.menu = true
      } label: {
        VStack(alignment: .leading, spacing: 5) {
          Capsule().frame(width: 16, height: 1.8)
          Capsule().frame(width: 10, height: 1.8)
        }.roundGlass()
      }.accessibilityLabel("Menu")
      Spacer(minLength: 0)
      if let call = m.liveVoice {
        if m.sheet == nil && !m.menu {
          LiveVoiceBar(call: call).layoutPriority(1).matchedGeometryEffect(id: "call", in: callShape)
        } else {
          Spacer(minLength: 0).frame(height: Measure.hit + 4)
        }
      } else if m.area != .home {
        Text(m.area.rawValue).font(TypeStyle.headline)
      } else if m.temporary {
        Label("Temporary", systemImage: "clock.badge.xmark").font(TypeStyle.detail)
      } else if !m.drafts.isEmpty && m.turns.isEmpty && !m.composerFocused {
        Button {
          m.sheet = .draft
        } label: {
          HStack(spacing: 7) {
            Circle().fill(Ink.review).frame(width: 6, height: 6)
            Text("\(m.drafts.count) to review").lineLimit(1)
            Image(systemName: "chevron.right").glyph(11)
          }
        }.font(TypeStyle.detail).frame(minHeight: Measure.hit).contentShape(Rectangle())
        CallLauncher(compact: true).matchedGeometryEffect(id: "call", in: callShape)
      } else {
        CallLauncher(compact: false).matchedGeometryEffect(id: "call", in: callShape)
      }
      Spacer(minLength: 0)
      if m.area == .home {
        if m.liveVoice != nil {
          plans
        } else if m.turns.isEmpty && m.thread == nil {
          if (m.composerFocused || !m.input.isEmpty || m.temporary) && m.draftFor == nil {
            Button {
              m.switchPrivacy()
            } label: {
              Image(systemName: m.temporary ? "eyeglasses" : "circle.dashed").glyph(20).roundGlass()
            }.accessibilityLabel("Temporary chat")
              .accessibilityValue(m.temporary ? "On" : "Off")
          }
          plans
        } else {
          Button {
            m.fresh()
          } label: {
            Image(systemName: "square.and.pencil").roundGlass()
          }.accessibilityLabel("New chat")
        }
      } else if m.area == .health {
        Button {
          m.trainingDate = .now
          m.sheet = .workout
        } label: {
          if m.liveVoice != nil {
            Image(systemName: "dumbbell").glyph().roundGlass()
          } else {
            Label(pendingTraining.isEmpty ? "Start" : "Resume", systemImage: "dumbbell").font(
              TypeStyle.filter
            )
            .padding(.horizontal, 12).frame(height: Measure.hit).glass()
          }
        }.accessibilityLabel("Log training")
      } else {
        Button {
          m.sheet = .search
        } label: {
          Image(systemName: "magnifyingglass").glyph(18).roundGlass()
        }.accessibilityLabel("Search")
      }
    }.padding(.horizontal, m.liveVoice == nil ? 17 : 12).padding(.top, 4)
      .animation(Rhythm.unfold(reduce), value: m.liveVoice != nil)
  }

  private var plans: some View {
    Button {
      m.composerFocused = false
      m.sheet = .plans
    } label: {
      TimelineView(.everyMinute) { context in
        Image(systemName: "calendar").glyph(21)
          .overlay {
            Text(context.date.formatted(.dateTime.day())).font(
              .system(size: 10, weight: .semibold)
            ).padding(.top, 5).frame(width: 16, height: 12).background(
              Ink.surface, in: .rect(cornerRadius: 2)
            ).offset(y: 2)
          }
      }.roundGlass()
    }.accessibilityLabel("Plans")
  }
}

private struct CallCaption: View {
  let call: VoiceCall

  var body: some View {
    if !call.partial.isEmpty {
      Text(verbatim: call.partial).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        .multilineTextAlignment(.trailing).lineLimit(2).truncationMode(.head)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, Measure.gutter).allowsHitTesting(false)
        .accessibilityLabel("Partial transcript, \(call.partial)")
    }
  }
}

struct HomePage: View {
  @Environment(Session.self) var m
  var body: some View {
    if m.opening {
      WorkingLabel(title: "Opening conversation")
    } else if let message = m.openFailure {
      ContentUnavailableView {
        Label("Couldn’t open this chat", systemImage: "bubble")
      } description: {
        Text(message)
      } actions: {
        Button("Try again") { m.retryOpening() }.buttonStyle(.glass)
      }
    } else if m.turns.isEmpty {
      Welcome()
    } else {
      Conversation(target: m.searchTurn, turns: m.turns).id(m.thread ?? "temporary")
    }
  }
}
struct Dock: View {
  static let height: CGFloat = 58
  @Environment(Session.self) private var m
  @Environment(\.reducedMotion) private var reduce
  @Namespace private var group
  var body: some View {
    HStack(spacing: 10) {
      ForEach(Area.allCases) { area in
        let here = m.area == area
        Button {
          if area == .home && here { m.fresh() } else { m.area = area }
        } label: {
          Group {
            if area == .home {
              if here {
                HomeGlyph().fill()
              } else {
                HomeGlyph().stroke(
                  style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
              }
            } else if area == .library {
              VStack(spacing: 3.6) {
                ForEach(0..<2, id: \.self) { _ in
                  HStack(spacing: 3.6) {
                    ForEach(0..<2, id: \.self) { _ in
                      Circle().fill(here ? .white : .clear).overlay(Circle().stroke(lineWidth: 1.9))
                        .frame(width: 7.2, height: 7.2)
                    }
                  }
                }
              }
            } else {
              Image(systemName: area.symbol).symbolVariant(here && area == .health ? .fill : .none)
                .glyph(19, weight: here ? .bold : .medium)
            }
          }.frame(width: 20, height: 20).frame(width: 62, height: Measure.hit)
            .foregroundStyle(here ? .white : Ink.control)
            .background {
              if here {
                Capsule().fill(Ink.selectedTab).padding(.vertical, 1)
                  .matchedGeometryEffect(id: "tab", in: group)
              }
            }.contentShape(Capsule())
        }.accessibilityLabel(area.rawValue).accessibilityAddTraits(here ? .isSelected : [])
      }
    }.frame(height: Self.height).animation(reduce ? nil : Rhythm.change(reduce), value: m.area)
  }
}
