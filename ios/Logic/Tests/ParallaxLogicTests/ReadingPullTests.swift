import ParallaxLogic
import Testing

@Test func pullAtEndRequiresFreshDragAndRelease() {
  var state = ReadingPull()
  state.begin(atEnd: false)
  state.move(upward: 100)
  #expect(state.release() == false)
  state.begin(atEnd: true)
  state.move(upward: 68)
  #expect(state.armed)
  state.move(upward: 25)
  #expect(state.release() == false)
  state.begin(atEnd: true)
  state.move(upward: 70)
  state.move(upward: 54)
  #expect(state.release() == true)
  #expect(state.release() == false)
  state.move(upward: 90)
  #expect(!state.armed)
}

@Test func modestPullNearTheEndArmsAndReversingCancels() {
  var state = ReadingPull()
  state.begin(atEnd: true)
  state.move(upward: 65)
  #expect(state.armed)
  state.move(upward: 50)
  #expect(state.release() == true)
  state.begin(atEnd: true)
  state.move(upward: 65)
  state.move(upward: 8)
  #expect(state.release() == false)
  state.begin(atEnd: true)
  state.move(upward: -100)
  state.move(upward: 100)
  #expect(state.release() == false)
}
