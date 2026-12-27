import ActivityKit
import SwiftUI
import WidgetKit

struct Entry: TimelineEntry { let date: Date }
struct Lines: TimelineProvider {
  func placeholder(in context: Context) -> Entry { Entry(date: .now) }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    completion(Entry(date: .now))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    let next = Calendar.current.dateInterval(of: .day, for: .now)!.end
    completion(Timeline(entries: [Entry(date: .now)], policy: .after(next)))
  }
}
struct Glance: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "DailyLine", provider: Lines()) { entry in
      VStack(alignment: .leading, spacing: 7) {
        Text(Daily.line(entry.date)).font(TypeStyle.body).minimumScaleFactor(0.7)
        Text(Daily.passage(entry.date).author).font(.caption).foregroundStyle(.secondary)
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
