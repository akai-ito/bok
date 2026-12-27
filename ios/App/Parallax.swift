import SwiftUI
import UserNotifications

extension Color {
  init(_ hex: Int) {
    self.init(
      red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
      blue: Double(hex & 255) / 255)
  }
}
let sea = Color(0x82e2cc)
enum Ink {
  static let border = Color.white.opacity(0.1)
  static let secondary = Color(0xa4a4aa)
}
extension View {
  func tile() -> some View {
    background(Color(0x19191b), in: .rect(cornerRadius: 23))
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
        .onChange(of: pendingDraft, initial: true) { _, id in
          if !id.isEmpty {
            Task {
              await model.refresh()
              model.editing = model.drafts.first { $0.id == id }
              model.sheet = .draft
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
          case "home": model.area = .home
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
  @State private var running = false
  var body: some View {
    @Bindable var m = m
    ZStack {
      Color.black.ignoresSafeArea()
      ZStack {
        Group {
          switch m.area {
          case .home:
            if m.turns.isEmpty { Welcome(hero: hero) } else { Conversation() }
          case .plans: CalendarPage(health: false)
          case .health: CalendarPage(health: true)
          case .tools: Tools()
          }
        }.id(m.area).frame(maxWidth: .infinity, maxHeight: .infinity).transition(.opacity)
        VStack(spacing: 0) {
          header.controlBackdrop(top: true)
          Spacer(minLength: 0)
          VStack(spacing: 10) {
            if let message = m.warning {
              Button {
                m.warning = nil
              } label: {
                Text(message).font(.footnote).foregroundStyle(.orange).padding(10).glass()
              }
            }
            if m.area == .home { Composer().padding(.horizontal, 17) }
            if !m.composerFocused { Dock() }
          }.background {
            EdgeMist(dock: true).padding(.top, -26).ignoresSafeArea(edges: .bottom)
              .allowsHitTesting(false)
          }
        }
      }
      .blur(radius: m.menu ? 18 : 0).allowsHitTesting(!m.menu).accessibilityHidden(m.menu)
      if m.menu { Sidebar().transition(Rhythm.slide(reduce)) }
    }
    .animation(Rhythm.layer(reduce), value: m.menu)
    .animation(Rhythm.change(reduce), value: m.area)
    .animation(Rhythm.change(reduce), value: m.turns.isEmpty)
    .animation(Rhythm.change(reduce), value: m.composerFocused)
    .simultaneousGesture(
      DragGesture(minimumDistance: 25).onEnded { v in
        if v.startLocation.x < 26 && v.translation.width > 60 {
          m.composerFocused = false
          m.menu = true
        }
      }
    )
    .sheet(item: $m.sheet) { page in
      Destination(page: page).navigationTransition(.zoom(sourceID: page, in: hero))
    }
    .sensoryFeedback(.selection, trigger: m.area)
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
      } else if !m.drafts.isEmpty && m.turns.isEmpty {
        Button {
          m.sheet = .draft
        } label: {
          HStack(spacing: 7) {
            Circle().fill(.orange).frame(width: 6, height: 6)
            Text("\(m.drafts.count) to review")
            Image(systemName: "chevron.right").glyph(11)
          }
        }.font(.subheadline)
      }
      Spacer()
      if m.area == .home && m.turns.isEmpty {
        Button {
          m.temporary.toggle()
          m.draftFor = nil
        } label: {
          Image(systemName: m.temporary ? "checkmark.circle" : "circle.dashed").glyph(20)
            .roundGlass()
        }.accessibilityLabel("Temporary chat")
      } else if m.area == .health {
        Button {
          m.trainingDate = .now
          m.sheet = .workout
        } label: {
          Image(systemName: "plus").roundGlass()
        }.accessibilityLabel("Log training")
      } else {
        Button {
          m.clear()
        } label: {
          Image(systemName: "square.and.pencil").roundGlass()
        }.accessibilityLabel("New chat")
      }
    }.padding(.horizontal, 17).padding(.top, 4)
  }
}
struct Dock: View {
  static let height: CGFloat = 64
  @Environment(Session.self) var m
  @Namespace private var group
  var body: some View {
    HStack(spacing: 7) {
      ForEach(Area.allCases) { area in
        Button {
          if area == .home && m.area == .home && !m.busy && !m.turns.isEmpty {
            m.clear()
          } else {
            m.area = area
          }
        } label: {
          Group {
            if area == .home {
              HomeGlyph().frame(width: 19, height: 19)
            } else {
              Image(systemName: area.symbol).glyph(19, weight: .semibold)
            }
          }.frame(width: 63, height: 40).foregroundStyle(m.area == area ? .white : Ink.secondary)
            .background {
              if m.area == area {
                Capsule().fill(.white.opacity(0.28)).matchedGeometryEffect(id: "tab", in: group)
              }
            }
        }.accessibilityLabel(area.rawValue).accessibilityAddTraits(
          m.area == area ? .isSelected : [])
      }
    }.padding(.top, 5).padding(.bottom, 3)
  }
}
struct Welcome: View {
  let hero: Namespace.ID
  @Environment(Session.self) var m
  @Environment(\.accessibilityReduceMotion) var reduce
  @State private var expanded = false
  var body: some View {
    VStack(spacing: 18) {
      Spacer()
      if !expanded {
        Text(m.temporary ? "Just this conversation." : Daily.line(.now))
          .multilineTextAlignment(.center).lineSpacing(4).tracking(-0.48)
          .font(.system(size: 21, weight: .regular)).padding(.horizontal, 26)
        Text(m.temporary ? "Kept here until you leave this chat." : "Today’s line")
          .font(.subheadline).foregroundStyle(Ink.secondary)
      }
      VStack(spacing: 10) {
        Button {
          m.sheet = .train
        } label: {
          HStack(spacing: 14) {
            Image(systemName: "tram.fill").font(.title3).foregroundStyle(sea).frame(
              width: 48, height: 48
            )
            .background(Color(0x193834), in: .rect(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 4) {
              Text("The last train home").font(.body.weight(.medium))
              Text("Try a different point of view").font(.subheadline).foregroundStyle(
                Ink.secondary)
            }
            Spacer(minLength: 0)
          }.padding(11).tile()
        }.matchedTransitionSource(id: Sheet.train, in: hero)
        if expanded {
          ForEach(
            [
              "Show a chart of 3, 5 and 8 km across three runs.",
              "Make a shopping list for a lemon tart.",
            ], id: \.self
          ) { prompt in
            Button {
              m.input = prompt
              m.composerFocused = true
              expanded = false
            } label: {
              HStack {
                Text(prompt)
                Spacer()
                Image(systemName: "arrow.up.left")
              }.padding(17).tile()
            }
          }
        }
      }.multilineTextAlignment(.leading).padding(.top, 12).padding(.horizontal, 20)
        .simultaneousGesture(
          DragGesture(minimumDistance: 20).onEnded { v in
            withAnimation(Rhythm.unfold(reduce)) { expanded = v.translation.height < 0 }
          })
      Button {
        withAnimation(Rhythm.unfold(reduce)) { expanded.toggle() }
      } label: {
        Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 180 : 0)).glyph(14)
          .frame(width: 54, height: 40)
      }.foregroundStyle(Ink.secondary).accessibilityLabel(
        expanded ? "Collapse" : "More suggestions")
      Spacer()
    }.padding(.bottom, 35)
      .opacity(m.composerFocused ? 0 : 1).allowsHitTesting(!m.composerFocused)
  }
}
