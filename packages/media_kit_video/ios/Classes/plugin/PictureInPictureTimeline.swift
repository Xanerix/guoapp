import CoreMedia

/// Maps episode-relative playback into the display layer's continuous clock.
/// AVKit must not see a backwards timestamp or reach EOF between queued items.
struct PictureInPictureTimeline {
  private(set) var origin = CMTime.zero
  var duration = CMTime.invalid
  var continues = false

  var valid: Bool { duration.isNumeric && duration > .zero }

  var range: CMTimeRange {
    guard valid else { return .invalid }
    // The clock stops at the actual media end while the next item opens.
    // Keep that frozen frame inside the playable range during the handoff.
    let handoff = continues ? CMTime(seconds: 2, preferredTimescale: 1_000_000) : .zero
    return CMTimeRange(start: origin, duration: CMTimeAdd(duration, handoff))
  }

  mutating func begin(position: CMTime, duration: CMTime, continues: Bool,
                      continuingAt clock: CMTime?) {
    self.duration = duration
    self.continues = continues
    if let clock, clock.isNumeric {
      origin = CMTimeSubtract(clock, clamped(position))
    } else {
      origin = .zero
    }
  }

  func time(for position: CMTime) -> CMTime {
    CMTimeAdd(origin, clamped(position))
  }

  mutating func align(position: CMTime, clock: CMTime) {
    origin = CMTimeSubtract(clock, clamped(position))
  }

  func handoffWait(at clock: CMTime, rate: Double) -> Double? {
    guard valid, continues, clock.isNumeric, rate.isFinite, rate > 0 else { return nil }
    let available = CMTimeSubtract(range.end, clock).seconds / rate - 0.05
    return available > 0.05 ? min(1, available) : nil
  }

  private func clamped(_ position: CMTime) -> CMTime {
    guard valid, position.isNumeric else { return .zero }
    let last = CMTimeSubtract(duration, CMTime(value: 1, timescale: 1_000_000))
    return CMTimeMaximum(.zero, CMTimeMinimum(position, last))
  }
}
