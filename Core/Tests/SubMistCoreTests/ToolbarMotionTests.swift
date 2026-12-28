import SubMistCore
import Testing

@Test func staggerAndSwapConsumeOnlyTheRemainingFrame() {
  var late = ToolbarMotion()
  late.present(true, index: 2, swapping: true)
  late.step(dt: 0.11)
  #expect(late.spring.value == 0 && !late.isSettled)
  late.step(dt: 0.02)
  var first = ToolbarMotion()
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

@Test(arguments: [ToolbarMotion.Kind.capsule, .popover])
func opacityDoesNotBounce(kind: ToolbarMotion.Kind) {
  var motion = ToolbarMotion(kind)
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
