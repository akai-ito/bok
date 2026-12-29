import SwiftUI

struct Composer: View {
  @Environment(\.reducedMotion) private var reduce
  @Environment(Session.self) private var m

  var body: some View {
    VStack(spacing: Measure.gap) {
      if let call = m.liveVoice {
        LiveVoiceBar(call: call).transition(Rhythm.lift(reduce))
      } else if let panel = m.spokenChat.panel {
        SpokenChatPanel(panel: panel).id(panel.id)
      } else {
        // Keep the editable field independent of the stream's updates to the turns array.
        ComposerField(isHome: m.turns.isEmpty)
      }
    }
    .disabled(m.opening || m.openFailure != nil)
    .animation(Rhythm.unfold(reduce), value: m.liveVoice != nil)
    .sensoryFeedback(Feedback.record, trigger: m.liveVoice != nil) { _, active in active }
  }
}

private struct ComposerField: View {
  let isHome: Bool
  private var placeholder: String { isHome ? "Ask anything" : "Send a message" }
  @Environment(Session.self) private var m
  @Environment(\.reducedMotion) private var reduce
  @Environment(\.dynamicTypeSize) private var type
  @FocusState private var focus: Bool
  @FocusState private var editorFocus: Bool
  @State private var selection: TextSelection?
  @State private var expandedEditor = false
  @State private var inspecting = false
  @State private var choiceCount = 0

  private var expanded: Bool {
    focus || !m.input.isEmpty || m.attachment != nil || !m.localFiles.isEmpty
  }
  private var ready: Bool { m.input.contains { !$0.isWhitespace } }
  private var long: Bool {
    m.input.utf8.count > 144 || m.input.lazy.filter { $0.isNewline }.prefix(4).count == 4
  }

  var body: some View {
    @Bindable var m = m
    VStack(alignment: .leading, spacing: 0) {
      DraftFileStrip()
      if let item = m.attachment {
        source(item).padding(.horizontal, 9).padding(.top, 8)
      }
      // One field stays mounted through focus, expansion, streaming and keyboard dismissal.
      ZStack(alignment: .bottom) {
        HStack(alignment: .top, spacing: 0) {
          TextField("", text: $m.input, selection: $selection, axis: .vertical)
            .focused($focus).font(TypeStyle.body).tint(.white)
            .lineLimit(1...(type.isAccessibilitySize ? 3 : 6))
            .autocorrectionDisabled(m.temporary)
            .accessibilityLabel(placeholder).accessibilityIdentifier("Composer")
            .overlay(alignment: .leading) {
              if m.input.isEmpty {
                Text(placeholder).font(expanded ? .body : .callout)
                  .foregroundStyle(Ink.placeholder).lineLimit(1).minimumScaleFactor(0.8)
                  .frame(maxWidth: .infinity, alignment: expanded ? .leading : .center)
                  .allowsHitTesting(false).accessibilityHidden(true).transition(.identity)
              }
            }
            .padding(.leading, expanded ? 17 : 47)
            .padding(.trailing, (long || m.staged != nil) ? 2 : (expanded ? 17 : 47))
            .padding(.top, expanded ? 12 : 0).padding(.bottom, expanded ? 7 : 0)
            .frame(minHeight: 45).contentShape(Rectangle()).onTapGesture { focus = true }
          if m.staged != nil {
            Button {
              focus = false
              selection = nil
              m.cancelSuggestion()
            } label: {
              Image(systemName: "xmark.circle.fill").glyph(20)
                .foregroundStyle(Ink.secondary).frame(width: Measure.hit, height: Measure.hit)
            }.accessibilityLabel("Discard suggestion")
          } else if long {
            Button {
              focus = false
              expandedEditor = true
            } label: {
              Image(systemName: "arrow.up.backward.and.arrow.down.forward")
                .glyph(15).frame(width: Measure.hit, height: Measure.hit)
            }.accessibilityLabel("Expand editor")
          }
        }.padding(.bottom, expanded ? 44 : 0)
        HStack(spacing: 0) {
          Button {
            focus = false
            m.sheet = .attach
          } label: {
            Image(systemName: "plus").glyph(21).frame(width: Measure.hit, height: Measure.hit)
          }.accessibilityLabel("Attach")
          if expanded { modelMenu }
          Spacer(minLength: 0)
          if focus {
            Button {
              focus = false
            } label: {
              Image(systemName: "keyboard.chevron.compact.down").glyph(17)
                .frame(width: Measure.hit, height: Measure.hit)
            }.accessibilityLabel("Hide keyboard")
          }
          submission
        }.padding(.horizontal, 3).padding(.bottom, expanded ? 3 : 1)
      }
    }
    .glass(expanded ? 22 : 23, rest: !expanded && isHome)
    .padding(.horizontal, expanded ? -4 : 4)
    .animation(reduce ? nil : Rhythm.change(false), value: expanded)
    .sensoryFeedback(Feedback.selection, trigger: m.mode)
    .sensoryFeedback(Feedback.selection, trigger: choiceCount)
    .onChange(of: focus) { _, value in m.composerFocused = value }
    .onChange(of: m.composerFocused, initial: true) { _, value in
      if !expandedEditor && !inspecting { focus = value }
    }
    .onChange(of: m.editEpoch, initial: true) { _, _ in
      selection = m.input.isEmpty ? nil : TextSelection(insertionPoint: m.input.endIndex)
    }
    .onChange(of: m.input) { old, new in
      if new.isEmpty {
        selection = nil
      } else if old.isEmpty && new.utf8.count > 1 {
        selection = TextSelection(insertionPoint: new.endIndex)
      }
    }
    .onDisappear { m.composerFocused = false }
    .sheet(
      isPresented: $expandedEditor,
      onDismiss: {
        if !m.input.isEmpty && m.sheet == nil { focus = true }
      }
    ) {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          if let source = m.attachment {
            Label(source.title, systemImage: "paperclip").font(TypeStyle.detail).lineLimit(1)
          }
          Spacer()
          Button {
            expandedEditor = false
          } label: {
            Image(systemName: "arrow.down.right.and.arrow.up.left").frame(
              width: Measure.hit, height: Measure.hit)
          }.accessibilityLabel("Collapse editor")
        }
        DraftFileStrip()
        TextEditor(text: $m.input, selection: $selection)
          .font(TypeStyle.body).scrollContentBackground(.hidden).focused($editorFocus)
          .autocorrectionDisabled(m.temporary).tint(.white)
          .accessibilityIdentifier("Large editor")
        HStack {
          modelMenu
          Spacer()
          submission
        }
      }.padding(16).onAppear { editorFocus = true }
    }
    .sheet(isPresented: $inspecting) {
      if let item = m.attachment {
        NavigationStack {
          ScrollView {
            VStack(alignment: .leading, spacing: 14) {
              Text(item.title).font(.title2.bold())
              Text(item.source + " · " + item.date.prefix(10)).foregroundStyle(Ink.secondary)
              Text(verbatim: item.body).lineSpacing(4).textSelection(.enabled)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
          }.navigationTitle("Source").navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .confirmationAction) {
                Button("Done") { inspecting = false }
              }
            }
        }
      }
    }
  }

  private func source(_ item: Item) -> some View {
    HStack(spacing: 0) {
      Button {
        focus = false
        inspecting = true
      } label: {
        Label(item.title, systemImage: m.draftFor == nil ? "paperclip" : "arrowshape.turn.up.left")
          .font(.subheadline.weight(.medium)).lineLimit(1).padding(.leading, 14)
          .frame(minHeight: Measure.hit)
      }.accessibilityIdentifier("Inspect source")
      Button {
        m.attach(nil)
      } label: {
        Image(systemName: "xmark").glyph(12, weight: .semibold).foregroundStyle(Ink.secondary)
          .frame(width: Measure.hit, height: Measure.hit)
      }.accessibilityLabel("Remove source")
    }.background(Ink.quietControl, in: Capsule())
  }

  private var modelMenu: some View {
    let title = m.selectedModel?.name ?? m.mode.name
    let name = m.mode.name
    return Menu {
      if !m.mode.needsStudio && m.connection != nil {
        if let catalogue = m.catalogue {
          Section("Next answer") {
            Menu {
              Button {
                if m.pickedModel != nil || m.pickedEffort != nil { choiceCount += 1 }
                m.pickedModel = nil
                m.pickedEffort = nil
              } label: {
                Text("Use default")
                Text(catalogue.lookup(catalogue.defaults[m.currentPurpose])?.name ?? "Unavailable")
                if m.pickedModel == nil { Image(systemName: "checkmark") }
              }
              Divider()
              ForEach(catalogue.models) { choice in
                Button {
                  if m.pickedModel != choice.id {
                    choiceCount += 1
                    m.pickedModel = choice.id
                    m.pickedEffort = nil
                  }
                } label: {
                  Text(choice.name)
                  if m.pickedModel == choice.id { Image(systemName: "checkmark") }
                }
              }
            } label: {
              Text("Model")
              Text(m.selectedModel?.name ?? "Unavailable")
            }
            if let choice = m.selectedModel, !choice.efforts.isEmpty {
              Menu {
                Button {
                  if m.pickedEffort != nil { choiceCount += 1 }
                  m.pickedEffort = nil
                } label: {
                  Text("Use default")
                  Text(effortLabel(choice.standard))
                  if m.pickedEffort == nil { Image(systemName: "checkmark") }
                }
                Divider()
                ForEach(choice.efforts, id: \.self) { effort in
                  Button {
                    if m.pickedEffort != effort { choiceCount += 1 }
                    m.pickedEffort = effort
                  } label: {
                    Text(effortLabel(effort))
                    if m.pickedEffort == effort { Image(systemName: "checkmark") }
                  }
                }
              } label: {
                Text("Reasoning effort")
                Text(effortLabel(m.pickedEffort ?? choice.standard))
              }
            }
          }
        } else {
          Button(m.catalogueProblem == nil ? "Loading models…" : "Retry loading models") {
            Task { await m.loadModels() }
          }
        }
      }
      Section("Answer with") {
        ForEach(AnswerMode.allCases, id: \.self) { mode in
          let available = !mode.needsStudio || m.hasStudio
          if available || mode == m.mode {
            Button {
              m.mode = mode
            } label: {
              Text(mode.name)
              Text(
                available
                  ? (m.draftFor != nil && mode == .codex
                    ? "Draft from email without web search" : mode.detail)
                  : "Mac Studio is unavailable")
              if m.mode == mode { Image(systemName: "checkmark") }
            }.disabled(!available)
              .accessibilityAddTraits(m.mode == mode ? .isSelected : [])
          }
        }
      }
    } label: {
      HStack(spacing: 5) {
        Text(title + (m.pickedEffort.map { " · " + effortLabel($0) } ?? "")).font(
          .subheadline.weight(.medium)
        ).lineLimit(1).minimumScaleFactor(0.75)
        Image(systemName: "chevron.down").glyph(10).foregroundStyle(Ink.secondary)
      }.frame(minHeight: Measure.hit).padding(.horizontal, 4)
    }.accessibilityLabel("Answer with").accessibilityValue(
      [name, title, m.pickedEffort.map(effortLabel)].compactMap { $0 }.joined(separator: ", ")
    )
    .accessibilityIdentifier("Model")
  }

  private func effortLabel(_ value: String) -> String {
    value == "xhigh" ? "Extra high" : value.capitalized
  }

  @ViewBuilder private var submission: some View {
    if m.busy {
      Button {
        m.stop()
      } label: {
        Image(systemName: "stop.fill").glyph(14).foregroundStyle(.black)
          .frame(width: 34, height: 34).background(.white, in: Circle())
          .frame(width: Measure.hit, height: Measure.hit)
      }.accessibilityLabel("Stop")
    } else if ready {
      Button {
        focus = false
        editorFocus = false
        expandedEditor = false
        Task { await m.send() }
      } label: {
        Image(systemName: "arrow.up").glyph(19, weight: .semibold).foregroundStyle(.black)
          .frame(width: 34, height: 34).background(Ink.primary, in: Circle())
          .frame(width: Measure.hit, height: Measure.hit)
      }.keyboardShortcut(.return, modifiers: .command)
        .accessibilityLabel("Send").accessibilityIdentifier("Send")
        .disabled(m.opening || m.openFailure != nil)
    } else if !expandedEditor && m.spokenChat.canStart(in: m) {
      let available = m.mode == .codex && !m.temporary && m.draftFor == nil
      Image(systemName: "waveform").glyph(19)
        .frame(width: Measure.hit, height: Measure.hit)
        .contentShape(Rectangle())
        .gesture(
          LongPressGesture(minimumDuration: 0.45).exclusively(before: TapGesture())
            .onEnded { value in
              switch value {
              case .first: if available { startLive() }
              case .second: startStudio()
              }
            }
        )
        .accessibilityLabel("Start voice chat")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { startStudio() }
        .accessibilityActions {
          if available { Button("Live Codex Voice") { startLive() } }
        }
        .accessibilityHint(available ? "Hold for Live Codex Voice" : "")
    }
  }

  private func startStudio() {
    focus = false
    m.spokenChat.begin(in: m)
  }

  private func startLive() {
    guard m.spokenChat.canStart(in: m), m.liveVoice == nil, m.mode == .codex, !m.temporary,
      m.draftFor == nil, let server = m.connection, m.area == .home, !m.menu, m.sheet == nil,
      UIApplication.shared.applicationState == .active
    else { return }
    focus = false
    m.composerFocused = false
    let call = VoiceCall(in: m, server: server)
    m.liveVoice = call
    call.start()
  }
}
