import SwiftUI

struct MessageContext: View {
  @Environment(Session.self) private var session
  let item: Item
  @State private var earlier: [Item] = []
  @State private var current: Item?
  @State private var issue: String?
  @State private var expanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gutter) {
      if !earlier.isEmpty {
        DisclosureGroup("Earlier in this chat · " + String(earlier.count), isExpanded: $expanded) {
          ForEach(earlier) { entry in
            row(entry).padding(.vertical, Measure.gap)
            Divider()
          }
        }.font(TypeStyle.detail)
      }
      if let issue { Text(issue).foregroundStyle(Ink.warning).font(TypeStyle.caption) }
      row(current ?? item)
      if let url = conversation {
        Link(destination: url) {
          Label("Open chat in \(item.source)", systemImage: "arrow.up.forward.app")
            .font(TypeStyle.detail).frame(minHeight: Measure.hit)
        }
      }
    }.task(id: item.id) {
      earlier = []
      current = nil
      issue = nil
      expanded = false
      guard let connection = session.connection else { return }
      do {
        let rows: [Item] = try await connection.fetch("messages/" + item.id + "/context")
        if !Task.isCancelled && session.connection == connection {
          current = rows.first { $0.id == item.id }
          earlier = rows.filter { $0.id != item.id }
        }
      } catch { if !Task.isCancelled { issue = "Couldn’t load earlier messages." } }
    }
  }

  private func phone(_ value: String?) -> String? {
    guard let value, value.range(of: #"^\+[1-9][0-9]{6,14}$"#, options: .regularExpression) != nil
    else { return nil }
    return value
  }

  private var conversation: URL? {
    guard let meta = (current ?? item).meta, meta.self_chat != true else { return nil }
    if item.source == "Telegram", let handle = meta.conversation_username,
      handle.range(of: "^[a-zA-Z0-9_]+$", options: .regularExpression) != nil
    {
      return URL(string: "https://t.me/" + handle)
    }
    guard meta.group != true, let number = phone(meta.conversation_phone) else { return nil }
    switch item.source {
    case "Telegram": return URL(string: "https://t.me/" + number)
    case "WhatsApp": return URL(string: "https://wa.me/" + String(number.dropFirst()))
    default: return nil
    }
  }

  @ViewBuilder private func sender(_ entry: Item) -> some View {
    let number = phone(entry.meta?.sender_phone)
    let label = entry.meta?.speaker?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if entry.meta?.outgoing == true || entry.meta?.self_chat == true {
      Text("You")
    } else if !label.isEmpty && label.contains(where: \.isLetter) {
      PersonLink(label: label, address: nil, phone: number, confirmName: true)
    } else if let number {
      PersonLink(label: number, address: nil, phone: number)
    } else {
      Text("Unknown sender")
    }
  }

  private func row(_ entry: Item) -> some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      HStack {
        sender(entry).font(TypeStyle.label)
        if entry.id != item.id, let date = LibraryGroup.date(entry.date) {
          Text(date, format: .dateTime.day().month().hour().minute())
            .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
        }
      }
      if let quote = entry.meta?.quote, !quote.isEmpty {
        Text(verbatim: quote).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          .padding(.leading, 10).overlay(alignment: .leading) { Capsule().fill(Ink.secondary).frame(width: 2) }
      }
      if let file = entry.meta?.media {
        Label(file.name ?? "Attachment", systemImage: "paperclip").font(TypeStyle.detail)
      }
      Text(verbatim: entry.body).lineSpacing(4).textSelection(.enabled)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
