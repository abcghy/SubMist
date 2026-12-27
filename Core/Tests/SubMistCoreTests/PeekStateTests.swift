import SubMistCore
import Testing

@Test func peekStateHandlesMultipleSourcesIndependently() {
  var state = PeekState()
  #expect(!state.isPeeking)
  let first = state.begin(.hotKey)
  #expect(first)
  #expect(state.isPeeking)
  // Repeated begin from the same source does not re-trigger a state change.
  let repeatHotKey = state.begin(.hotKey)
  let secondSource = state.begin(.toolbar)
  #expect(!repeatHotKey)
  #expect(!secondSource)
  #expect(state.isPeeking)

  // Ending one source keeps peeking active until the other ends too.
  let endHotKey = state.end(.hotKey)
  #expect(!endHotKey)
  #expect(state.isPeeking)
  let endToolbar = state.end(.toolbar)
  #expect(endToolbar)
  #expect(!state.isPeeking)
  let repeatEnd = state.end(.toolbar)
  #expect(!repeatEnd)
}

@Test func peekStateClearResetsAllSources() {
  var state = PeekState()
  state.begin(.hotKey)
  state.begin(.toolbar)
  let cleared = state.clear()
  #expect(cleared)
  #expect(!state.isPeeking)
  let clearedAgain = state.clear()
  #expect(!clearedAgain)
}

@Test func smoothSpringPeeksAndClosesMonotonically() {
  var spring = SmoothSpring(value: 1)
  spring.setTarget(0, duration: SmoothSpring.peekDuration, reducedMotion: false)
  var previous = spring.value
  for _ in 0..<24 {
    spring.step(dt: 1.0 / 60)
    #expect(spring.value <= previous)
    #expect(spring.value >= 0)
    previous = spring.value
  }
  #expect(spring.isSettled)
  #expect(spring.value == 0)

  // Closing takes longer (0.34s) and also settles monotonically at 1.
  spring.setTarget(1, duration: SmoothSpring.closeDuration, reducedMotion: false)
  previous = spring.value
  for _ in 0..<45 {
    spring.step(dt: 1.0 / 60)
    #expect(spring.value >= previous)
    #expect(spring.value <= 1)
    previous = spring.value
  }
  #expect(spring.isSettled)
  #expect(spring.value == 1)
}

@Test func smoothSpringInterruptionPreservesPositionAndVelocity() {
  var spring = SmoothSpring(value: 1)
  spring.setTarget(0, duration: SmoothSpring.peekDuration, reducedMotion: false)
  for _ in 0..<4 { spring.step(dt: 1.0 / 60) }
  let midValue = spring.value
  let midVelocity = spring.velocity
  #expect(midValue > 0.1 && midValue < 0.9)
  #expect(midVelocity < 0)

  // Interrupt mid-peek and head back to 1: position and velocity stay continuous.
  spring.setTarget(1, duration: SmoothSpring.closeDuration, reducedMotion: false)
  #expect(spring.value == midValue)
  #expect(spring.velocity == midVelocity)

  for _ in 0..<45 { spring.step(dt: 1.0 / 60) }
  #expect(spring.isSettled)
  #expect(spring.value == 1)
}

@Test func smoothSpringSnapsImmediatelyWhenReducedMotionIsEnabled() {
  var spring = SmoothSpring(value: 1)
  spring.setTarget(0, duration: SmoothSpring.peekDuration, reducedMotion: true)
  #expect(spring.isSettled)
  #expect(spring.value == 0)

  spring.setTarget(1, duration: SmoothSpring.closeDuration, reducedMotion: true)
  #expect(spring.isSettled)
  #expect(spring.value == 1)
}
