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
  #expect(motion.isSettled && motion.opacity == 1 && motion.scale == 1)
  motion.present(false, immediate: true)
  #expect(motion.isSettled && motion.opacity == 0)
  motion.present(true, index: 2, swapping: true, immediate: true)
  #expect(motion.isSettled && motion.opacity == 1)
}

@Test(arguments: [ToolbarMotion.Kind.capsule, .popover])
func opacityDoesNotBounce(kind: ToolbarMotion.Kind) {
  var motion = ToolbarMotion(kind)
  #expect(motion.scale == (kind == .popover ? 0.6 : 0.9))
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

@Test func staggerDoesNotMakeCapsulesTouch() {
  var group = Array(repeating: ToolbarMotion(), count: 3)
  for i in group.indices { group[i].present(true, index: i) }
  for frame in 0..<120 {
    if frame == 48 { for i in group.indices { group[i].present(false) } }
    for i in group.indices { group[i].step(dt: 1 / 120) }
    let centers = [-92.0, 50, 142]
    let widths = [144.0, 124, 44]
    var right = -200.0
    for i in group.indices {
      let mid = centers[i] + group[i].offsetX(centerFromRow: centers[i])
      let radius = widths[i] * group[i].scale / 2
      #expect(mid - radius - right > 3)
      right = mid + radius
    }
  }
}
