import ParallaxLogic
import Testing

@Test(arguments: [2, 3, 4, 5, 6, 8])
func tickMatchesSelection(count: Int) {
  for width: Double in [190, 312, 480] {
    let track = LevelTrack(count: count, width: width, thumb: 32)
    #expect(track.index(at: -20) == 0)
    #expect(track.index(at: width + 20) == count - 1)
    for i in 0..<count {
      #expect(track.index(at: track.center(i)) == i)
      if i > 0 {
        let halfway = (track.center(i - 1) + track.center(i)) / 2
        #expect(track.index(at: halfway - 0.1) == i - 1)
        #expect(track.index(at: halfway + 0.1) == i)
      }
    }
  }
}
