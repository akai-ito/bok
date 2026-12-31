import ParallaxLogic
import Testing

@Test func pullAtEndRequiresFreshDragAndRelease() {
  var state = ReadingPull()
  state.begin(distancePastEnd: -100)
  state.move(distancePastEnd: 100)
  #expect(state.release() == false)
  state.begin(distancePastEnd: 0)
  state.move(distancePastEnd: 68)
  #expect(state.armed)
  state.move(distancePastEnd: 25)
  #expect(state.release() == false)
  state.begin(distancePastEnd: -2)
  state.move(distancePastEnd: 70)
  state.move(distancePastEnd: 54)
  #expect(state.release() == true)
  #expect(state.release() == false)
  state.move(distancePastEnd: 90)
  #expect(!state.armed)
}
