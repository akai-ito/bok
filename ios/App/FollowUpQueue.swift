import ParallaxLogic
import SwiftUI

struct FollowUpQueue: View {
  @Environment(Session.self) private var session
  @State private var showing = false
  @State private var target: String?

  var body: some View {
    let queue = session.followUps
    if let first = queue.items.first(where: { $0.id == queue.steering }) ?? queue.items.first {
      HStack(spacing: Measure.gap) {
        Button {
          session.composerFocused = false
          target = session.thread
          session.followUps.editing = true
          showing = true
        } label: {
          HStack(spacing: Measure.gap) {
            Image(systemName: "text.line.first.and.arrowtriangle.forward")
            if queue.steering != nil {
              Text("Steering…")
            } else {
              Text(queue.paused ? "Paused" : "\(queue.items.count) queued")
            }
            Text(verbatim: first.draft.question).lineLimit(1).foregroundStyle(Ink.secondary)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up").glyph(12)
          }.font(TypeStyle.detail).padding(.horizontal, Measure.content)
            .frame(minHeight: Measure.hit).contentShape(Rectangle())
        }.accessibilityIdentifier("Manage queue").disabled(queue.steering != nil)
        if queue.paused {
          Button("Resume") { session.resumeQueue() }
            .disabled(session.turns.last?.disconnected == true || queue.steering != nil)
            .font(TypeStyle.filter).padding(.trailing, Measure.content)
            .frame(minHeight: Measure.hit)
        }
      }.glass()
      .sheet(isPresented: $showing, onDismiss: { session.finishManagingQueue(target) }) {
        QueueManager().presentationDetents([.medium, .large])
      }
      .onChange(of: session.thread) { _, _ in showing = false }
    }
  }
}

private struct QueueManager: View {
  @Environment(Session.self) private var session
  @Environment(\.dismiss) private var dismiss
  @State private var editing: FollowUps<Item>.Entry?

  var body: some View {
    NavigationStack {
      List {
        Section {
          ForEach(session.followUps.items) { item in
            VStack(alignment: .leading, spacing: Measure.gap) {
              Text(verbatim: item.draft.question).lineLimit(4).font(TypeStyle.body)
              if let attachment = item.draft.attachment {
                Label(attachment.title, systemImage: "paperclip")
                  .font(TypeStyle.detail).foregroundStyle(Ink.secondary).lineLimit(1)
              }
              ForEach(item.draft.uploads) { file in
                Label(file.name, systemImage: "doc")
                  .font(TypeStyle.detail).foregroundStyle(Ink.secondary).lineLimit(1)
              }
              HStack(spacing: Measure.content) {
                Button("Edit") { editing = item }
                Button("Remove", role: .destructive) {
                  if session.followUps.items.count == 1 { dismiss() }
                  session.followUps.remove(item.id)
                }
                Spacer(minLength: 0)
                if session.canSteer && item.draft.attachment == nil && item.draft.uploads.isEmpty {
                  Button("Steer now") {
                    session.steer(item.id)
                    dismiss()
                  }
                }
              }.font(TypeStyle.filter).buttonStyle(.borderless).frame(minHeight: Measure.hit)
            }
          }
        } footer: {
          Text(session.followUps.paused
            ? "The queue is paused. Tap Resume when you’re ready."
            : "Messages wait while this sheet is open. Steer now adds text to the reply in progress.")
        }
      }
      .navigationTitle("Queued messages").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("Done") { dismiss() } }
      .sheet(item: $editing) { item in
        EditFollowUp(item: item)
      }
    }
  }
}

private struct EditFollowUp: View {
  @Environment(Session.self) private var session
  @Environment(\.dismiss) private var dismiss
  let item: FollowUps<Item>.Entry
  @State private var text = ""
  @FocusState private var focused: Bool

  var body: some View {
    NavigationStack {
      TextEditor(text: $text)
        .focused($focused)
        .font(TypeStyle.body)
        .autocorrectionDisabled(item.draft.temporary)
        .padding()
        .navigationTitle("Edit message").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              session.followUps.edit(item.id, text: text)
              dismiss()
            }.disabled(!valid)
          }
        }.onAppear {
          text = item.draft.text
          focused = true
        }
    }
  }

  private var valid: Bool {
    var draft = item.draft
    draft.text = text
    return draft.canSend
  }
}
