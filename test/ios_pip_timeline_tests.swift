import CoreMedia


struct PictureInPictureTimelineTests {
  private func time(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: 1_000_000)
  }

  func testQueuedEpisodesKeepPresentationTimeContinuous() {
    var timeline = PictureInPictureTimeline()
    timeline.begin(position: time(12), duration: time(90), continues: true, continuingAt: nil)
    expectEqual(timeline.time(for: time(12)).seconds, 12, accuracy: 0.000001)
    timeline.begin(position: time(0.04), duration: time(65), continues: true,
                   continuingAt: time(90.02))
    expectEqual(timeline.time(for: time(0.04)).seconds, 90.02, accuracy: 0.000001)
    expectEqual(timeline.time(for: time(10.04)).seconds, 100.02, accuracy: 0.000001)
    timeline.begin(position: .zero, duration: time(45), continues: false,
                   continuingAt: time(155))
    expectEqual(timeline.time(for: .zero).seconds, 155, accuracy: 0.000001)
    expectTrue(timeline.range.containsTime(timeline.time(for: time(20))))
  }

  func testHandoffDoesNotReachSystemEOF() {
    var timeline = PictureInPictureTimeline()
    timeline.begin(position: .zero, duration: time(90), continues: true, continuingAt: nil)
    expectTrue(timeline.range.containsTime(time(90)))
    expectTrue(timeline.range.containsTime(time(91)))
    expectEqual(timeline.range.end.seconds, 92, accuracy: 0.000001)
    // Skipping still clamps to the actual episode, not the handoff allowance.
    expectLessThan(timeline.time(for: time(100)).seconds, 90)
  }

  func testLastEpisodeAndSleepHaveFiniteEnd() {
    var timeline = PictureInPictureTimeline()
    timeline.begin(position: .zero, duration: time(60), continues: true, continuingAt: time(90))
    timeline.continues = false
    expectEqual(timeline.range.start.seconds, 90, accuracy: 0.000001)
    expectEqual(timeline.range.end.seconds, 150, accuracy: 0.000001)
    expectFalse(timeline.range.containsTime(time(150)))
  }

  func testSeeksStayEpisodeRelativeAfterMultipleTransitions() {
    var timeline = PictureInPictureTimeline()
    timeline.begin(position: .zero, duration: time(90), continues: true, continuingAt: nil)
    timeline.begin(position: .zero, duration: time(60), continues: true, continuingAt: time(90))
    expectEqual(timeline.time(for: time(30)).seconds, 120, accuracy: 0.000001)
    expectEqual(timeline.time(for: time(20)).seconds, 110, accuracy: 0.000001)
    expectEqual(timeline.time(for: time(-10)).seconds, 90, accuracy: 0.000001)
    expectLessThan(timeline.time(for: time(80)).seconds, 150)
  }

  func testDurationCorrectionAndNewSession() {
    var timeline = PictureInPictureTimeline()
    expectFalse(timeline.range.isValid)
    timeline.begin(position: .zero, duration: time(60), continues: true, continuingAt: time(90))
    timeline.duration = time(61)
    expectEqual(timeline.range.end.seconds, 153, accuracy: 0.000001)
    timeline.begin(position: time(12), duration: time(90), continues: false, continuingAt: nil)
    expectEqual(timeline.range.start.seconds, 0, accuracy: 0.000001)
    expectEqual(timeline.time(for: time(12)).seconds, 12, accuracy: 0.000001)
  }

  func testShortHandoffHasBoundedRunningClock() {
    var timeline = PictureInPictureTimeline()
    timeline.begin(position: .zero, duration: time(44.372993), continues: true, continuingAt: nil)
    expectEqual(timeline.handoffWait(at: time(44.372993), rate: 1)!, 1, accuracy: 0.000001)
    expectEqual(timeline.handoffWait(at: time(44.372993), rate: 2)!, 0.95, accuracy: 0.000001)
    expectTrue(timeline.handoffWait(at: time(46.36), rate: 1) == nil)
    timeline.continues = false
    expectTrue(timeline.handoffWait(at: time(44), rate: 1) == nil)
  }

  func testBufferResumeDoesNotRewindPresentationClock() {
    var timeline = PictureInPictureTimeline()
    timeline.begin(position: .zero, duration: time(60), continues: true, continuingAt: time(90))
    timeline.align(position: time(12), clock: time(102.47))
    expectEqual(timeline.time(for: time(12)).seconds, 102.47, accuracy: 0.000001)
    expectEqual(timeline.time(for: time(22)).seconds, 112.47, accuracy: 0.000001)
  }
}

@main
struct RunPictureInPictureTimelineTests {
  static func main() {
    let tests = PictureInPictureTimelineTests()
    tests.testQueuedEpisodesKeepPresentationTimeContinuous()
    tests.testHandoffDoesNotReachSystemEOF()
    tests.testLastEpisodeAndSleepHaveFiniteEnd()
    tests.testSeeksStayEpisodeRelativeAfterMultipleTransitions()
    tests.testDurationCorrectionAndNewSession()
    tests.testShortHandoffHasBoundedRunningClock()
    tests.testBufferResumeDoesNotRewindPresentationClock()
    print("7 native PiP timeline tests passed")
  }
}

private func expectEqual(_ actual: Double, _ expected: Double, accuracy: Double,
                         file: StaticString = #file, line: UInt = #line) {
  precondition(abs(actual - expected) <= accuracy, "Expected \(expected), got \(actual)", file: file, line: line)
}

private func expectTrue(_ value: Bool, file: StaticString = #file, line: UInt = #line) {
  precondition(value, file: file, line: line)
}

private func expectFalse(_ value: Bool, file: StaticString = #file, line: UInt = #line) {
  precondition(!value, file: file, line: line)
}

private func expectLessThan(_ actual: Double, _ limit: Double,
                            file: StaticString = #file, line: UInt = #line) {
  precondition(actual < limit, "Expected \(actual) < \(limit)", file: file, line: line)
}
