import ActivityKit
import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
  let date: Date
  var line: WidgetLine?
}
struct Lines: TimelineProvider {
  func placeholder(in context: Context) -> Entry { Entry(date: .now) }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    completion(Entry(date: .now, line: WidgetLine.current(at: .now)))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    let now = Date.now
    let line = WidgetLine.current(at: now)
    var entries = [Entry(date: now, line: line)]
    if let line {
      // Even if WidgetKit delays the next timeline, never label yesterday's pick as today's.
      entries.append(Entry(date: line.expires))
    }
    completion(Timeline(entries: entries, policy: line == nil ? .never : .atEnd))
  }
}
struct Glance: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WidgetLine.kind, provider: Lines()) { entry in
      VStack(alignment: .leading, spacing: 7) {
        if let line = entry.line {
          Text(verbatim: line.text).font(TypeStyle.body).minimumScaleFactor(0.7)
          Text(verbatim: line.author).font(.caption).foregroundStyle(.secondary).layoutPriority(1)
        } else {
          Label("Today’s quote", systemImage: "quote.opening")
            .font(TypeStyle.detail)
          Text("Open Bok to choose a line").font(.caption).foregroundStyle(.secondary)
        }
      }.containerBackground(Ink.canvas, for: .widget)
        .widgetURL(URL(string: "parallaxpersonal://line"))
    }.configurationDisplayName("Today’s line").description("A short line for the day.")
      .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
  }
}

struct TrainingLive: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: TrainingActivity.self) { context in
      HStack {
        Image(systemName: "dumbbell.fill").foregroundStyle(Ink.accent)
        VStack(alignment: .leading, spacing: 4) {
          Text("Strength training").font(TypeStyle.headline)
          Text("\(context.state.sets) sets logged").foregroundStyle(.secondary)
        }
        Spacer()
        Text(timerInterval: (context.state.elapsedStart ?? context.attributes.start)...Date.distantFuture, pauseTime: context.state.paused, countsDown: false).font(.title2.monospacedDigit())
          .multilineTextAlignment(.trailing)
      }.padding(18).activityBackgroundTint(Ink.canvas).foregroundStyle(Ink.primary)
        .widgetURL(URL(string: "parallaxpersonal://training"))
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) { Label("Strength", systemImage: "dumbbell") }
        DynamicIslandExpandedRegion(.trailing) {
          Text("\(context.state.sets) sets").foregroundStyle(Ink.accent)
        }
        DynamicIslandExpandedRegion(.bottom) {
          HStack {
            Text("Since last set")
            Spacer()
            Text(timerInterval: context.state.lastSet...Date.distantFuture, pauseTime: context.state.paused, countsDown: false).monospacedDigit().multilineTextAlignment(
              .trailing)
          }
        }
      } compactLeading: {
        Image(systemName: "dumbbell").foregroundStyle(Ink.accent)
      } compactTrailing: {
        Text("\(context.state.sets)")
      } minimal: {
        Image(systemName: "dumbbell")
      }
      .widgetURL(URL(string: "parallaxpersonal://training"))
    }
  }
}

struct ShortcutsWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "Shortcuts", provider: Lines()) { _ in
      HStack(spacing: 18) {
        ForEach(["plans", "training", "drafts"], id: \.self) { action in
          Link(destination: URL(string: "parallaxpersonal://" + action)!) {
            VStack(spacing: 12) {
              Image(
                systemName: action == "plans"
                  ? "calendar" : action == "training" ? "dumbbell" : "square.and.pencil"
              ).font(.title2)
              Text(action.capitalized).font(.caption)
            }.frame(maxWidth: .infinity)
          }
        }
      }.containerBackground(Ink.canvas, for: .widget)
    }.configurationDisplayName("Jump in").description("Open your plans, training log or drafts.")
      .supportedFamilies([.systemMedium])
  }
}

@main struct ParallaxWidgets: WidgetBundle {
  var body: some Widget {
    Glance()
    ShortcutsWidget()
    TrainingLive()
  }
}
