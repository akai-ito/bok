import Foundation
import Testing
import ParallaxLogic

struct AttachmentTests {
  @Test func sixPhotosFitAtTheCombinedLimit() {
    var book = DraftBook<String>()
    let photos = (1...6).map { DraftFile(name: "\($0).jpg", data: Data(count: 3 * 1024 * 1024)) }
    let extra = DraftFile(name: "larger.png", data: Data(count: photos[0].data.count + 1))
    let rejected = book.addFiles(Array(photos.dropLast()) + [extra])
    #expect(!rejected && book.current.uploads.isEmpty)
    let accepted = book.addFiles(photos)
    #expect(accepted)
    #expect(book.current.uploads == photos)
  }

  @Test func draftKeepsFilesAndSourceTogether() throws {
    var book = DraftBook<String>()
    let first = DraftFile(name: "Camera.jpg", data: Data([1]))
    let next = DraftFile(name: "camera.jpg", data: Data([2]))
    let added = book.addFiles([first, next])
    #expect(added)
    #expect(!book.current.isEmpty)
    #expect(book.current.uploads.map(\.name) == ["Camera.jpg", "camera 2.jpg"])
    book.attach("source")
    book.leave(thread: "thread")
    book.resume(thread: "thread")
    #expect(book.current.uploads.count == 2)
    book.removeFile(first.id)
    #expect(book.current.uploads.first?.id == next.id)
    book.text = "Inspect"
    let value = book.submit()
    let draft = try #require(value)
    #expect(book.current.isEmpty)
    var queue = FollowUps<String>()
    let id = queue.append(draft)
    let data = try #require(queue.archive { ($0, $0) })
    let restored = try FollowUps<String>(restoring: data, seen: []) { id, _ in id }
    #expect(restored.items.first?.draft.uploads == draft.uploads)
    #expect(restored.items.first?.draft.attachment == "source")
    let accepted = try FollowUps<String>(restoring: data, seen: [id]) { id, _ in id }
    #expect(accepted.isEmpty)
  }

  @Test func fileCannotBecomeTextOnlySteerOrPersistInTemporaryQueue() throws {
    var book = DraftBook<String>()
    book.togglePrivacy()
    book.text = "Read the note"
    let added = book.addFiles([DraftFile(name: "note.txt", data: Data("note".utf8))])
    #expect(added)
    var queue = FollowUps<String>()
    let id = queue.append(book.current)
    let steering = queue.beginSteer(id)
    #expect(steering == nil)
    let data = try queue.archive { ($0, $0) }
    #expect(data == nil)
  }

  @Test func rejectedBatchDoesNotChangeExistingFiles() {
    var book = DraftBook<String>()
    let first = DraftFile(name: "file", data: Data([1]))
    _ = book.addFiles([first])
    for batch in [[DraftFile(name: "empty", data: Data())],
                  [DraftFile(name: "large", data: Data(count: DraftFile.maxBytes))],
                  Array(repeating: first, count: DraftFile.maxCount)] {
      let added = book.addFiles(batch)
      #expect(!added)
      #expect(book.current.uploads == [first])
    }
  }
}
