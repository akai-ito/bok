import SwiftUI
import UserNotifications

extension Color {
  init(_ hex: Int) {
    self.init(
      red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
      blue: Double(hex & 255) / 255)
  }
}
let sea = Color(0xe4e3df)
enum Ink {
  static let border = Color.white.opacity(0.085)
  static let message = Color(0x242424)
  static let surface = Color(0x1c1c1c)
  static let primary = Color(0xf6f5f2)
  static let secondary = Color(0xa4a4aa)
}
extension View {
  func tile() -> some View {
    background(Ink.surface, in: .rect(cornerRadius: 23))
      .overlay(
        RoundedRectangle(cornerRadius: 23).stroke(Ink.border, lineWidth: 0.7).allowsHitTesting(
          false))
  }
  func roundGlass() -> some View { frame(width: 44, height: 44).glass(22) }
}
final class LocalAlerts: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return true
  }
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if let draft = response.notification.request.content.userInfo["draft"] as? String {
      UserDefaults.standard.set(draft, forKey: "pendingDraft")
    }
    completionHandler()
  }
}
@main struct Parallax: App {
  @UIApplicationDelegateAdaptor(LocalAlerts.self) var alerts
  @AppStorage("intentTarget") private var intentTarget = ""
  @AppStorage("pendingDraft") private var pendingDraft = ""
  @State private var model = Session()
  @Environment(\.scenePhase) private var phase
  var body: some Scene {
    WindowGroup {
      Shell().environment(model).preferredColorScheme(.dark).tint(.white)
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
          await model.refresh()
        }
        .onChange(of: phase) { _, value in
          if value == .active, Date().timeIntervalSince(model.lastRefresh) > 60 {
            Task { await model.refresh() }
          }
        }
        .onChange(of: pendingDraft, initial: true) { _, id in
          if !id.isEmpty {
            Task {
              await model.review(id)
              pendingDraft = ""
            }
          }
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
          case "home": model.fresh()
          case "training":
            model.trainingDate = .now
            model.sheet = .workout
          case "drafts": model.sheet = .draft
          case "plans":
            model.area = .plans
            model.sheet = nil
          default: break
          }
        }
    }
  }
}
struct Shell: View {
  @Environment(Session.self) var m
  @Environment(\.accessibilityReduceMotion) var reduce
  @Namespace private var hero
  @State private var activeSheetSource = false
  var body: some View {
    @Bindable var m = m
    ZStack {
      Color.black.ignoresSafeArea()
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
                  Label(message, systemImage: "xmark.circle").font(.footnote).foregroundStyle(
                    .orange
                  )
                  .padding(12).glass()
                }
              }
              if m.area == .home {
                Composer().padding(.horizontal, 16).transition(.opacity)
                  .onGeometryChange(for: CGFloat.self) {
                    $0.frame(in: .global).minY.rounded()
                  } action: {
                    m.composerBoundary = $0
                  }
              }
              if !m.composerFocused {
                Dock().padding(.top, m.area == .home ? -13 : 0).transition(.opacity)
              }
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, m.composerFocused ? 12 : 0)
            .background {
              EdgeMist(dock: true)
                .padding(.top, -30).ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
            }
          }
          .overlay(alignment: .top) { header.controlBackdrop(top: true) }
      }.blur(radius: m.menu ? (reduce ? 0 : 14) : 0)
        .allowsHitTesting(!m.menu).accessibilityHidden(m.menu)
      if m.menu { Sidebar().transition(Rhythm.slide(reduce)).zIndex(1) }
    }
    .animation(Rhythm.layer(reduce), value: m.menu)
    .animation(Rhythm.change(reduce), value: m.area)

    .simultaneousGesture(
      DragGesture(minimumDistance: 20, coordinateSpace: .global).onEnded { v in
        if !m.menu && v.startLocation.x < 34 && v.translation.width > 48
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
        if activeSheetSource {
          activeSheetSource = false
          Task { await m.refresh() }
        }
        m.editing = nil
      }
    ) { page in
      if page == .finding && !reduce {
        Destination(page: page).navigationTransition(.zoom(sourceID: Sheet.finding, in: hero))
          .onAppear { activeSheetSource = true }
      } else {
        Destination(page: page)
      }
    }
    .sensoryFeedback(.selection, trigger: m.area)
    .sensoryFeedback(.impact(weight: .light, intensity: 0.48), trigger: m.busy) { _, active in
      active && m.area == .home
    }
  }
  @ViewBuilder private func page(_ area: Area) -> some View {
    switch area {
    case .home: HomePage(hero: hero)
    case .plans: CalendarPage(health: false)
    case .health: CalendarPage(health: true)
    case .tools: Tools()
    }
  }
  private var header: some View {
    HStack {
      Button {
        m.composerFocused = false
        m.menu = true
      } label: {
        VStack(alignment: .leading, spacing: 5) {
          Capsule().frame(width: 16, height: 1.8)
          Capsule().frame(width: 10, height: 1.8)
        }.roundGlass()
      }.accessibilityLabel("Menu")
      Spacer()
      if m.area != .home {
        Text(m.area.rawValue).font(.headline)
      } else if m.temporary {
        Label("Temporary", systemImage: "clock.badge.xmark").font(.subheadline)
      } else if !m.drafts.isEmpty && m.turns.isEmpty && !m.composerFocused {
        Button {
          m.sheet = .draft
        } label: {
          HStack(spacing: 7) {
            Circle().fill(.orange).frame(width: 6, height: 6)
            Text("\(m.drafts.count) to review")
            Image(systemName: "chevron.right").glyph(11)
          }
        }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
      }
      Spacer()
      if m.area == .home && m.turns.isEmpty && m.thread == nil {
        if (m.composerFocused || !m.input.isEmpty || m.temporary) && m.draftFor == nil {
          Button {
            m.switchPrivacy()
          } label: {
            Image(systemName: m.temporary ? "eyeglasses" : "circle.dashed").glyph(20).roundGlass()
          }.accessibilityLabel("Temporary chat")
            .accessibilityValue(m.temporary ? "On" : "Off")
            .transition(.opacity)
        } else {
          Color.clear.frame(width: 44, height: 44).allowsHitTesting(false)
        }
      } else if m.area == .health {
        Button {
          m.sheet = .workout
        } label: {
          Image(systemName: "plus").roundGlass()
        }.accessibilityLabel("Log training")
      } else if m.area == .tools || m.area == .plans {
        Button {
          m.sheet = .search
        } label: {
          Image(systemName: "magnifyingglass").glyph(18).roundGlass()
        }.accessibilityLabel("Search")
      } else {
        Button {
          m.fresh()
        } label: {
          Image(systemName: "square.and.pencil").roundGlass()
        }.accessibilityLabel("New chat")
      }
    }.padding(.horizontal, 17).padding(.top, 4)
  }
}

struct HomePage: View {
  let hero: Namespace.ID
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
      Welcome(hero: hero)
    } else {
      Conversation().id(m.thread ?? "temporary")
    }
  }
}
struct Dock: View {
  static let height: CGFloat = 58
  @Environment(Session.self) private var m
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Namespace private var group
  var body: some View {
    HStack(spacing: 10) {
      ForEach(Area.allCases) { area in
        let here = m.area == area
        Button {
          m.area = area
        } label: {
          Group {
            if area == .home {
              if here {
                HomeGlyph().fill()
              } else {
                HomeGlyph().stroke(
                  style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
              }
            } else if area == .tools {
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
          }.frame(width: 20, height: 20).frame(width: 62, height: 44)
            .foregroundStyle(here ? .white : Color(0x939397))
            .background {
              if here {
                Capsule().fill(.white.opacity(0.29)).padding(.vertical, 1)
                  .matchedGeometryEffect(id: "tab", in: group)
              }
            }.contentShape(Capsule())
        }.accessibilityLabel(area.rawValue).accessibilityAddTraits(here ? .isSelected : [])
      }
    }.frame(height: Self.height).animation(reduce ? nil : Rhythm.change(reduce), value: m.area)
  }
}
