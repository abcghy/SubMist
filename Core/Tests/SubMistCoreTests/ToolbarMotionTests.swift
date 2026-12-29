import SubMistCore
import Testing

@Test(arguments: ToolbarAnimationSpeed.allCases)
func staggerAndSwapConsumeOnlyTheRemainingFrame(speed: ToolbarAnimationSpeed) {
  let wait = 2 * speed.timing.stagger + speed.timing.swapDelay
  var late = ToolbarMotion(timing: speed.timing)
  late.present(true, index: 2, swapping: true)
  late.step(dt: wait - 0.01)
  #expect(late.spring.value == 0 && !late.isSettled)
  late.step(dt: 0.02)
  var first = ToolbarMotion(timing: speed.timing)
  first.present(true)
  first.step(dt: 0.01)
  #expect(abs(late.spring.value - first.spring.value) < 0.001)
  var cancelled = ToolbarMotion()
  cancelled.present(true, index: 1)
  cancelled.present(false)
  cancelled.step(dt: 1)
  #expect(cancelled.isSettled && cancelled.opacity == 0)
}

@Test(arguments: [ToolbarMotion.Kind.capsule, .popover])
func motionCanReverseTwice(kind: ToolbarMotion.Kind) {
  var motion = ToolbarMotion(kind)
  motion.present(true)
  motion.step(dt: 0.1)
  for visible in [false, true] {
    let old = motion.spring
    motion.present(visible, index: 2)
    #expect(motion.spring.value == old.value && motion.spring.velocity == old.velocity)
    motion.step(dt: 0.005)
    #expect((motion.spring.value - old.value) * old.velocity > 0)
    motion.step(dt: 0.055)
  }
  motion.step(dt: 1)
  #expect(motion.isSettled && motion.opacity == 1)
  motion.present(false, immediate: true)
  #expect(motion.isSettled && motion.opacity == 0)
  motion.present(true, index: 2, swapping: true, immediate: true)
  #expect(motion.isSettled && motion.opacity == 1)
}

@Test(arguments: [ToolbarMotion.Kind.capsule, .popover], ToolbarAnimationSpeed.allCases)
func opacityDoesNotBounce(kind: ToolbarMotion.Kind, speed: ToolbarAnimationSpeed) {
  var motion = ToolbarMotion(kind, timing: speed.timing)
  #expect(motion.offsetY(side: .above) == (kind == .popover ? 10 : 24))
  #expect(motion.offsetY(side: .below) == -motion.offsetY(side: .above))
  #expect(motion.offsetY(side: .inside) == 0)
  for visible in [true, false] {
    motion.present(visible)
    for _ in 0..<120 {
      let before = motion.opacity
      motion.step(dt: 1 / 120)
      #expect((0...1).contains(motion.opacity))
      #expect(visible ? motion.opacity >= before : motion.opacity <= before)
    }
    #expect(motion.isSettled)
  }
}

@Test(arguments: [ToolbarSide.above, .below, .inside])
func capsulesTranslateWithoutResizing(side: ToolbarSide) {
  let resting = [
    Rect(x: 0, y: 100, width: 144, height: 44), Rect(x: 152, y: 100, width: 124, height: 44),
    Rect(x: 284, y: 100, width: 44, height: 44),
  ]
  let pivot = resting[1].midX
  let dy: Double = side == .above ? 24 : side == .below ? -24 : 0
  for (index, rect) in resting.enumerated() {
    var motion = ToolbarMotion()
    let start = motion.frame(resting: rect, pivotX: pivot, side: side)
    #expect(abs(start.x - rect.x - [49.7, 0, -32.2][index]) < 0.001)
    #expect(start.y == rect.y + dy)
    for visible in [true, false] {
      motion.present(visible, index: index)
      for _ in 0..<120 {
        motion.step(dt: 1 / 120)
        let frame = motion.frame(resting: rect, pivotX: pivot, side: side)
        #expect(frame.width == rect.width && frame.height == rect.height)
        #expect(abs(frame.x - start.x - (rect.x - start.x) * motion.spring.value) < 0.001)
        #expect(abs(frame.y - start.y + dy * motion.spring.value) < 0.001)
      }
      #expect(motion.frame(resting: rect, pivotX: pivot, side: side) == (visible ? rect : start))
    }
    motion.present(true, index: index, immediate: true)
    #expect(motion.frame(resting: rect, pivotX: pivot, side: side) == rect)
  }
}

@Test func gentleKeepsTheDesignCurvesAndFasterSpeedsShortenEveryPhase() {
  let gentle = ToolbarAnimationSpeed.gentle.timing
  #expect(gentle.enterDuration == 0.42 && gentle.enterBounce == 0.20 && gentle.exitDuration == 0.26 && gentle.stagger == 0.025)
  #expect(gentle.popoverEnterDuration == 0.36 && gentle.popoverEnterBounce == 0.16 && gentle.popoverExitDuration == 0.22)
  #expect(ToolbarAnimationSpeed.default == .snappy)
  let speeds = ToolbarAnimationSpeed.allCases.map(\.timing)
  #expect(speeds == [.snappy, .standard, .gentle])
  for (faster, slower) in zip(speeds, speeds.dropFirst()) {
    #expect(faster.enterDuration < slower.enterDuration && faster.exitDuration < slower.exitDuration)
    #expect(faster.stagger < slower.stagger && faster.swapDelay < slower.swapDelay)
    #expect(faster.enterBounce < slower.enterBounce)
    #expect(faster.popoverEnterDuration < slower.popoverEnterDuration && faster.popoverExitDuration < slower.popoverExitDuration)
  }
  for timing in speeds { #expect(timing.exitDuration < timing.enterDuration) }
}

/// Frames until the capsule shows, is opaque and has settled, at 144 Hz.
private func entrance(_ speed: ToolbarAnimationSpeed, index: Int = 0) -> (visible: Int, opaque: Int, settled: Int) {
  var motion = ToolbarMotion(timing: speed.timing)
  motion.present(true, index: index)
  var result = (visible: 0, opaque: 0, settled: 0)
  for frame in 1...400 {
    motion.step(dt: 1.0 / 144)
    if result.visible == 0 && motion.opacity > 0 { result.visible = frame }
    if result.opaque == 0 && motion.opacity == 1 { result.opaque = frame }
    if motion.isSettled {
      result.settled = frame
      break
    }
  }
  return result
}

@Test func snappyEntranceShowsAtOnceAndSettlesQuickly() {
  let snappy = entrance(.snappy)
  // Visible on the second frame, opaque within 0.1 s, settled within 0.3 s.
  #expect(snappy.visible <= 2)
  #expect(snappy.opaque <= 14)
  #expect(snappy.settled > 0 && snappy.settled <= 43)
  let gentle = entrance(.gentle)
  #expect(gentle.visible <= 3 && gentle.opaque > snappy.opaque && gentle.settled > snappy.settled)
  let last = entrance(.snappy, index: 2)
  #expect(last.visible - snappy.visible <= 5)
}

@Test(arguments: [ToolbarMotion.Kind.capsule, .popover], ToolbarAnimationSpeed.allCases)
func exitFadesOutBeforeTheSpringSnapsToRest(kind: ToolbarMotion.Kind, speed: ToolbarAnimationSpeed) {
  var motion = ToolbarMotion(kind, timing: speed.timing)
  motion.present(true, immediate: true)
  motion.present(false)
  var elapsed = 0.0
  var lastOpacity = 1.0
  while !motion.isSettled {
    lastOpacity = motion.opacity
    motion.step(dt: 1.0 / 120)
    elapsed += 1.0 / 120
  }
  #expect(lastOpacity == 0)
  #expect(elapsed < (kind == .popover ? speed.timing.popoverExitDuration : speed.timing.exitDuration) * 1.6)
}

@Test func changingSpeedAppliesFromTheNextPresent() {
  var motion = ToolbarMotion()
  motion.present(true)
  #expect(motion.spring.duration == ToolbarMotionTiming.snappy.enterDuration)
  motion.timing = .gentle
  #expect(motion.spring.duration == ToolbarMotionTiming.snappy.enterDuration)
  motion.present(false)
  #expect(motion.spring.duration == ToolbarMotionTiming.gentle.exitDuration && motion.spring.bounce == 0)
  var card = ToolbarMotion(.popover, timing: .standard)
  card.present(true)
  #expect(card.spring.duration == ToolbarMotionTiming.standard.popoverEnterDuration)
  #expect(card.spring.bounce == ToolbarMotionTiming.standard.popoverEnterBounce)
  for speed in ToolbarAnimationSpeed.allCases {
    var instant = ToolbarMotion(timing: speed.timing)
    instant.present(true, index: 2, swapping: true, immediate: true)
    #expect(instant.isSettled && instant.opacity == 1)
  }
}

@Test func horizontalTravelBoundsEveryOffset() {
  let rest = Rect(x: 0, y: 100, width: 144, height: 44)
  let pivot = 214.0
  let room = ToolbarMotion.horizontalTravel(resting: rest, pivotX: pivot)
  #expect(abs(room - 142 * 0.35 * 1.15) < 0.001)
  var motion = ToolbarMotion()
  // Reverse repeatedly at full speed; no offset may leave the room a fixed window reserves.
  for (visible, steps) in [(true, 9), (false, 3), (true, 2), (false, 12), (true, 40)] {
    motion.present(visible)
    for _ in 0..<steps {
      motion.step(dt: 1.0 / 144)
      #expect(abs(motion.offsetX(resting: rest, pivotX: pivot)) <= room)
      #expect(abs(motion.offsetY(side: .above)) <= ToolbarMotion.capsuleTravel * ToolbarMotion.maxOvershoot)
    }
  }
}
