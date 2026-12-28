import SwiftUI

/// A compact, shared indicator. Only the three dots redraw as the light passes.
struct LoadingMark: View {
  @Environment(\.reducedMotion) private var reduce
  @Environment(\.controlSize) private var size

  var body: some View {
    let diameter: CGFloat = size == .small || size == .mini ? 3 : 4
    TimelineView(.animation(minimumInterval: 1 / 20, paused: reduce)) { tick in
      let phase = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
      HStack(spacing: diameter * 0.75) {
        ForEach(0..<3, id: \.self) { index in
          let glow = (1 + cos((phase - Double(index) * 0.18) * 2 * .pi)) / 2
          Circle().fill(Ink.Data.water).frame(width: diameter, height: diameter)
            .scaleEffect(reduce ? 1 : 0.8 + 0.35 * glow)
            .opacity(reduce ? 0.85 : 0.32 + 0.68 * glow)
        }
      }
    }
    .frame(width: diameter * 5, height: diameter * 5)
    .accessibilityElement(children: .ignore).accessibilityLabel("Loading")
  }
}

struct WorkingLabel: View {
  var title = "Working"
  var body: some View {
    HStack(spacing: Measure.gap) {
      LoadingMark().accessibilityHidden(true)
      Text(verbatim: title).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
    }
    .accessibilityElement(children: .combine)
  }
}

/// Reserve space for a short list, but don't flash placeholders during fast reads.
struct LoadingRows: View {
  let title: String
  let count: Int
  @State private var visible = false
  @Environment(\.reducedMotion) private var reduce
  @ScaledMetric(relativeTo: .body) private var height: CGFloat = 11

  init(_ title: String, count: Int = 3) {
    self.title = title
    self.count = count
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gutter) {
      WorkingLabel(title: title)
      ForEach(0..<count, id: \.self) { index in
        VStack(alignment: .leading, spacing: Measure.inset) {
          stripe(fraction: [0.55, 0.40, 0.61][index % 3], height: height)
          stripe(fraction: [0.91, 0.74, 0.84][index % 3], height: height * 0.75)
            .opacity(0.55)
        }.accessibilityHidden(true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, Measure.inset)
    .opacity(visible ? 1 : 0).accessibilityHidden(!visible)
    .task {
      do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
      withAnimation(Rhythm.change(reduce)) { visible = true }
    }
  }

  private func stripe(fraction: CGFloat, height: CGFloat) -> some View {
    GeometryReader { frame in
      Capsule().fill(Ink.secondary.opacity(0.17)).frame(width: frame.size.width * fraction)
    }.frame(height: height)
  }
}

extension View {
  func readingPage() -> some View {
    background(Ink.reading.ignoresSafeArea())
  }
}

struct ReadingHeading: View {
  let title: AttributedString
  let eyebrow: String?
  let detail: String?

  init(_ title: String, eyebrow: String? = nil, detail: String? = nil) {
    self.init(AttributedString(title), eyebrow: eyebrow, detail: detail)
  }

  init(_ title: AttributedString, eyebrow: String? = nil, detail: String? = nil) {
    self.title = title
    self.eyebrow = eyebrow
    self.detail = detail
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      if let eyebrow, !eyebrow.isEmpty {
        Text(verbatim: eyebrow).font(TypeStyle.caption.weight(.medium)).foregroundStyle(Ink.Figure.gold)
      }
      Text(title).font(TypeStyle.readingTitle).foregroundStyle(Ink.primary)
        .tint(Ink.Data.water).textSelection(.enabled).accessibilityAddTraits(.isHeader)
      if let detail, !detail.isEmpty {
        Text(verbatim: detail).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
  }
}

struct ReadingRow: View {
  let title: String
  let preview: String
  var detail: String? = nil
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      if let detail, !detail.isEmpty {
        Text(verbatim: detail).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      }
      Text(verbatim: title).font(TypeStyle.readingRow).foregroundStyle(Ink.primary)
      if !preview.isEmpty && preview != title {
        Text(verbatim: preview).font(TypeStyle.detail).foregroundStyle(Ink.passage)
          .lineLimit(size.isAccessibilitySize ? 4 : 2).lineSpacing(3)
      }
    }
    .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
    .padding(.vertical, Measure.inset).contentShape(Rectangle()).multilineTextAlignment(.leading)
    .accessibilityElement(children: .combine)
  }
}

struct MailReviewRow: View {
  let title, source: String
  let queued: Date?
  let status: String
  let actions: [String]

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Measure.inset) {
          provider.fixedSize()
          Spacer(minLength: 0)
          timestamp.fixedSize()
        }
        VStack(alignment: .leading, spacing: Measure.tight) { provider; timestamp }
      }.font(TypeStyle.caption)
      Text(verbatim: title).font(TypeStyle.label).foregroundStyle(Ink.primary)
      if status == "working" || status == "pending" {
        WorkingLabel(title: status == "pending" ? "Awaiting review" : "Reviewing")
      } else if status != "complete" {
        Text(verbatim: status.capitalized).font(TypeStyle.detail).foregroundStyle(Ink.warning)
      } else if actions.isEmpty {
        Text("Reviewed without a mailbox change").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
      ForEach(actions.indices, id: \.self) { i in
        Text(verbatim: actions[i]).font(TypeStyle.detail).foregroundStyle(Ink.passage)
      }
    }
    .padding(.vertical, Measure.inset).accessibilityElement(children: .combine)
  }

  private var provider: some View {
    Text(verbatim: source).foregroundStyle(Ink.Data.water)
  }

  @ViewBuilder private var timestamp: some View {
    if let queued {
      let localTime = queued.formatted(date: .abbreviated, time: .shortened)
      Text("Queued \(localTime)").foregroundStyle(Ink.secondary).monospacedDigit()
    }
  }
}
