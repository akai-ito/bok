import Foundation
import ParallaxLogic
import Testing

@Suite struct ChatActivityTests {
  @Test func openAndBackgroundConversationsFinishIndependently() {
    var activity = ChatActivity()
    let front = UUID(), other = UUID()
    activity.start(front, in: "open")
    activity.start(other, in: "background")
    activity.finish(front, in: "open", completed: true, visible: true)
    #expect(activity.running == ["background": other])
    #expect(activity.unread.isEmpty)
    activity.finish(other, in: "background", completed: true, visible: false)
    #expect(activity.running.isEmpty)
    #expect(activity.unread == ["background"])
    activity.read("open")
    #expect(activity.unread == ["background"])
    activity.read("background")
    #expect(activity.unread.isEmpty)
  }

  @Test func cancellationAndLateCompletionCannotOverwriteCurrentTurn() {
    var activity = ChatActivity()
    let original = UUID(), retry = UUID()
    activity.start(original, in: "a")
    activity.finish(original, in: "a", completed: false, visible: false)
    #expect(activity.running.isEmpty && activity.unread.isEmpty)
    activity.start(retry, in: "a")
    activity.finish(original, in: "a", completed: true, visible: false)
    #expect(activity.running["a"] == retry && activity.unread.isEmpty)
    activity.remove("a")
    activity.finish(retry, in: "a", completed: true, visible: false)
    #expect(activity == ChatActivity())
  }

  @Test func queuedAnswersAndPendingTurnsSurviveRelaunch() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var activity = ChatActivity()
    let first = UUID(), queued = UUID()
    activity.start(first, in: "a")
    activity.finish(first, in: "a", completed: true, visible: false)
    activity.start(queued, in: "a")
    activity.save(to: defaults)
    var restored = ChatActivity.load(from: defaults)
    #expect(restored.unread == ["a"] && restored.running["a"] == queued)
    restored.read("a")
    #expect(restored.unread.isEmpty && restored.running["a"] == queued)
    restored.finish(queued, in: "a", completed: true, visible: false)
    restored.save(to: defaults)
    #expect(ChatActivity.load(from: defaults).unread == ["a"])
    restored.remove("a")
    restored.save(to: defaults)
    #expect(ChatActivity.load(from: defaults) == ChatActivity())
  }
}
