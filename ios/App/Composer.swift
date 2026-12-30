import SwiftUI

struct Composer: View {
  @Environment(Session.self) private var m

  var body: some View {
    VStack(spacing: Measure.gap) {
      FollowUpQueue()
      // The editable field, selection and keyboard outlive changes in call state.
      ComposerField(isHome: m.turns.isEmpty)
    }
    .disabled(m.opening || m.openFailure != nil)
  }
}

private struct ComposerField: View {
  let isHome: Bool
  private var currentCall: VoiceCall? {
    guard let call = m.liveVoice, call.isCurrent(in: m) else { return nil }
    return call
  }
  private var placeholder: String {
    if currentCall != nil { return "Type to Bok" }
    if m.liveVoice != nil { return "Message this chat" }
    return isHome ? "Ask anything" : "Send a message"
  }
  private var canSend: Bool {
    guard let call = currentCall else { return true }
    return call.connected && !call.reconnecting && !call.sending
      && m.attachment == nil && m.localFiles.isEmpty && m.draftFor == nil
  }
  @Environment(Session.self) private var m
  @Environment(\.reducedMotion) private var reduce
  @Environment(\.dynamicTypeSize) private var type
  @FocusState private var focus: Bool
  @FocusState private var editorFocus: Bool
  @State private var selection: TextSelection?
  @State private var expandedEditor = false
  @State private var inspecting = false
  @State private var picker = false
  @State private var restoreKeyboard = false

  private var expanded: Bool {
    picker || focus || !m.input.isEmpty || m.attachment != nil || !m.localFiles.isEmpty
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
                  .frame(maxWidth: .infinity, alignment: expanded || currentCall != nil ? .leading : .center)
                  .allowsHitTesting(false).accessibilityHidden(true).transition(.identity)
              }
            }
            .padding(.leading, expanded || currentCall != nil ? 17 : 47)
            .padding(.trailing, long ? 2 : (expanded || currentCall != nil ? 17 : 47))
            .padding(.top, expanded ? 12 : 0).padding(.bottom, expanded ? 7 : 0)
            .frame(minHeight: 45).contentShape(Rectangle()).onTapGesture { focus = true }
          if long {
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
          if currentCall == nil {
            Button {
              focus = false
              m.sheet = .attach
            } label: {
              Image(systemName: "plus").glyph(21).frame(width: Measure.hit, height: Measure.hit)
            }.accessibilityLabel("Attach")
            if expanded { modelMenu(inEditor: false) }
          }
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
            Label(source.attachmentLabel, systemImage: "paperclip").font(TypeStyle.detail).lineLimit(1)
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
          if currentCall == nil { modelMenu(inEditor: true) }
          Spacer()
          submission
        }
      }.padding(16).onAppear { editorFocus = true }
        .callInset(m.liveVoice, dismiss: { expandedEditor = false })
    }
    .sheet(isPresented: $inspecting) {
      if let item = m.attachment {
        NavigationStack {
          ScrollView {
            VStack(alignment: .leading, spacing: 14) {
              item.readingTitle.font(.title2.bold())
              Text(item.source + " · " + item.date.prefix(10)).foregroundStyle(Ink.secondary)
              item.readingBody
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
          }.navigationTitle("Source").navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .confirmationAction) {
                Button("Done") { inspecting = false }
              }
            }
        }.callInset(m.liveVoice, dismiss: { inspecting = false })
      }
    }
  }

  private func source(_ item: Item) -> some View {
    HStack(spacing: 0) {
      Button {
        focus = false
        inspecting = true
      } label: {
        Label(item.attachmentLabel, systemImage: m.draftFor == nil ? "paperclip" : "arrowshape.turn.up.left")
          .font(.subheadline.weight(.medium)).multilineTextAlignment(.leading).lineLimit(2).padding(.leading, 14)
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

  private func modelMenu(inEditor: Bool) -> some View {
    let title = m.mode == .codex ? (m.selectedModel?.name ?? m.mode.name) : m.mode.name
    return Button {
      restoreKeyboard = focus || editorFocus
      picker = true
    } label: {
      HStack(spacing: 5) {
        ViewThatFits(in: .horizontal) {
          Text(title + (m.pickedEffort.map { " · " + effortLabel($0) } ?? "")).fixedSize()
          Text(title).fixedSize()
          Text(m.mode.name).minimumScaleFactor(0.72)
        }.font(TypeStyle.filter).lineLimit(1)
        Image(systemName: "chevron.down").glyph(10).foregroundStyle(Ink.secondary)
      }.frame(minHeight: Measure.hit).padding(.horizontal, 4)
    }.accessibilityLabel("Answer with").accessibilityValue(
      [m.mode.name, title, m.pickedEffort.map(effortLabel)].compactMap { $0 }.joined(
        separator: ", ")
    ).accessibilityIdentifier("Model")
      .sheet(
        isPresented: Binding(get: { picker && expandedEditor == inEditor }, set: { picker = $0 }),
        onDismiss: {
          if restoreKeyboard { if expandedEditor { editorFocus = true } else { focus = true } }
        }
      ) {
        AnswerPicker().presentationDetents([.height(520), .large]).presentationDragIndicator(
          .visible)
          .callInset(m.liveVoice, dismiss: { picker = false })
      }
  }

  private func queue(steering: Bool) {
    focus = false
    editorFocus = false
    expandedEditor = false
    m.enqueue(steering: steering)
  }

  @ViewBuilder private var submission: some View {
    if m.busy {
      Button {
        m.stop()
      } label: {
        Image(systemName: "stop.fill").glyph(14).foregroundStyle(ready ? Ink.primary : Ink.canvas)
          .frame(width: 34, height: 34).background(ready ? Ink.quietControl : Ink.primary, in: Circle())
          .frame(width: Measure.hit, height: Measure.hit)
      }.accessibilityLabel("Stop")
      if ready {
        Menu {
          Button("Queue message", systemImage: "text.append") { queue(steering: false) }
            .keyboardShortcut(.return, modifiers: .command)
          if m.canSteer && m.attachment == nil && m.localFiles.isEmpty {
            Button("Steer now", systemImage: "arrow.turn.up.right") { queue(steering: true) }
          }
        } label: {
          Image(systemName: "arrow.up").glyph(19, weight: .semibold).foregroundStyle(.black)
            .frame(width: 34, height: 34).background(Ink.primary, in: Circle())
            .frame(width: Measure.hit, height: Measure.hit)
        }.accessibilityLabel("Queue or steer")
      }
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
        .disabled(m.opening || m.openFailure != nil || !canSend)
    } else if !expandedEditor && m.liveVoice == nil {
      DictationButton()
    }
  }
}
