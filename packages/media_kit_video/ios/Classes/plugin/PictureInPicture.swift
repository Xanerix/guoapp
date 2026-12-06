import AVKit
import Flutter
import UIKit

@available(iOS 15.0, *)
final class PictureInPicture: NSObject, AVPictureInPictureControllerDelegate,
    AVPictureInPictureSampleBufferPlaybackDelegate {
  struct Playback {
    let handle: Int64
    let generation: Int64
    let acceptingFrames: Bool
    let opened: Bool
    let failed: Bool
    let playing: Bool
    let autoEnter: Bool
    let continues: Bool
    let position: CMTime
    let duration: CMTime
    let rate: Double

    init?(_ arguments: [String: Any]?) {
      guard let arguments,
            let handle = arguments["handle"] as? NSNumber,
            let generation = arguments["generation"] as? NSNumber else { return nil }
      self.handle = handle.int64Value
      self.generation = generation.int64Value
      acceptingFrames = arguments["acceptingFrames"] as? Bool ?? false
      opened = arguments["opened"] as? Bool ?? false
      failed = arguments["failed"] as? Bool ?? false
      playing = arguments["playing"] as? Bool ?? false
      autoEnter = arguments["autoEnter"] as? Bool ?? false
      continues = arguments["continues"] as? Bool ?? false
      position = CMTime(value: arguments["position"] as? Int64 ?? 0, timescale: 1_000_000)
      duration = CMTime(value: arguments["duration"] as? Int64 ?? 0, timescale: 1_000_000)
      let rate = arguments["rate"] as? Double ?? 0
      self.rate = rate.isFinite && rate > 0 ? rate : 0
    }
  }

  private let channel: FlutterMethodChannel
  private let layer = AVSampleBufferDisplayLayer()
  private let clock: CMClock
  private let timebase: CMTimebase?
  private lazy var controller = AVPictureInPictureController(contentSource: .init(
    sampleBufferDisplayLayer: layer,
    playbackDelegate: self
  ))
  private var pool: CVPixelBufferPool?
  private var dimensions: CGSize = .zero
  private var playback: Playback?
  private var generation: Int64?
  private var timeline = PictureInPictureTimeline()
  private var pendingFrame: CVPixelBuffer?
  private var seek: (id: UUID, completion: () -> Void, timeout: DispatchWorkItem)?
  private var playing = false
  private var reportedPlaying: Bool?
  private var reportedRange = CMTimeRange.invalid
  private var clockHandoff: DispatchWorkItem?
  private var clockHandoffExpired = false
  private var clockRate: Double = 1
  private var starting = false
  private var possibleObservation: NSKeyValueObservation?

  var selectedHandle: Int64? { playback?.handle }
  private var presenting: Bool { starting || controller.isPictureInPictureActive }
  private var hasTimeline: Bool {
    guard let playback else { return false }
    return generation == playback.generation && timeline.valid && !playback.failed
  }
  var possible: Bool { hasTimeline && controller.isPictureInPicturePossible }

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    let clock = CMClockGetHostTimeClock()
    self.clock = clock
    var timebase: CMTimebase?
    CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: clock,
                                    timebaseOut: &timebase)
    self.timebase = timebase
    super.init()
    layer.videoGravity = .resizeAspect
    layer.controlTimebase = timebase
    controller.delegate = self
    controller.requiresLinearPlayback = false
    possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) {
      [weak self] _, _ in
      DispatchQueue.main.async { self?.publishAvailability() }
    }
  }

  func update(_ next: Playback?) -> Bool {
    let previous = playback
    playback = next
    guard let next else {
      finishSeek()
      setAutoEnter(false)
      if previous != nil { resetTimeline() }
      if controller.isPictureInPictureActive {
        controller.stopPictureInPicture()
      } else if !starting {
        layer.removeFromSuperlayer()
      }
      return false
    }

    if previous == nil {
      let session = AVAudioSession.sharedInstance()
      try? session.setCategory(.playback, mode: .moviePlayback)
      try? session.setActive(true)
    }
    attachLayer()
    if previous?.generation != next.generation || previous?.handle != next.handle {
      trace("handoff generation=\(next.generation) position=\(next.position.seconds) duration=\(next.duration.seconds) rate=\(next.rate) continues=\(next.continues) active=\(presenting)")
      pendingFrame = nil
      generation = nil
      finishSeek()
      if presenting, let timebase, timeline.valid {
        // Preserve both the displayed image and its timestamp until the first
        // frame of the new item establishes the episode-to-clock mapping.
        if !next.playing || !bridgeClockHandoff() {
          cancelClockHandoff(resetExpired: !next.playing)
          CMTimebaseSetRate(timebase, rate: 0)
        }
      } else {
        resetTimeline()
      }
    }
    if !presenting { setAutoEnter(next.autoEnter) }

    if next.failed {
      cancelClockHandoff()
      pendingFrame = nil
      finishSeek()
      if let timebase { CMTimebaseSetRate(timebase, rate: 0) }
      if playing {
        playing = false
        invalidatePlaybackStateIfNeeded()
      }
    } else if hasTimeline {
      if next.opened {
        if next.duration > .zero { timeline.duration = next.duration }
        timeline.continues = next.continues
        if seek == nil {
          syncClock(to: next.position, rate: next.rate,
                    bridge: next.playing && next.continues)
        }
      } else if let timebase {
        // Loading updates use zero position/duration. They must not rewind
        // the last committed timeline before the new playlist identity arrives.
        if !next.playing || !bridgeClockHandoff() {
          cancelClockHandoff(resetExpired: !next.playing)
          CMTimebaseSetRate(timebase, rate: 0)
        }
      }
      playing = next.playing
      invalidatePlaybackStateIfNeeded()
    } else if let pendingFrame {
      commitTimeline(next, frame: pendingFrame)
    }
    if presenting, !hasTimeline, !next.failed,
       previous?.generation == next.generation, previous?.playing != next.playing {
      playing = next.playing
      invalidatePlaybackStateIfNeeded()
    }
    // Standby playback is paused for preloading, but its play intent is true
    // during autoplay. Reuse its decoded frame without waiting for play().
    let canSeed = previous == nil || previous?.handle != next.handle
    return canSeed && next.opened && !hasTimeline
  }

  private func resetTimeline() {
    cancelClockHandoff()
    pendingFrame = nil
    generation = nil
    timeline = PictureInPictureTimeline()
    playing = false
    if let timebase { CMTimebaseSetRate(timebase, rate: 0) }
    layer.flushAndRemoveImage()
    invalidatePlaybackStateIfNeeded()
    publishAvailability()
  }

  private func setAutoEnter(_ enabled: Bool) {
    if controller.canStartPictureInPictureAutomaticallyFromInline != enabled {
      controller.canStartPictureInPictureAutomaticallyFromInline = enabled
    }
  }

  private func invalidatePlaybackStateIfNeeded() {
    let range = timeline.range
    let sameRange = CMTimeRangeEqual(range, reportedRange)
      || (!range.isValid && !reportedRange.isValid)
    guard reportedPlaying != playing || !sameRange else { return }
    reportedPlaying = playing
    reportedRange = range
    trace("state playing=\(playing) range=\(range.start.seconds)...\(range.end.seconds)")
    controller.invalidatePlaybackState()
  }

  private func trace(_ message: String) {
    channel.invokeMethod("pictureInPictureDiagnostic", arguments: message)
  }

  private func anchorClock(at position: CMTime, rate: Double) {
    guard let timebase else { return }
    if rate > 0 { clockRate = rate }
    CMTimebaseSetRateAndAnchorTime(timebase, rate: rate, anchorTime: timeline.time(for: position),
                                  immediateSourceTime: CMClockGetTime(clock))
  }

  private func bridgeClockHandoff() -> Bool {
    guard presenting, !clockHandoffExpired, let timebase,
          let wait = timeline.handoffWait(at: CMTimebaseGetTime(timebase), rate: clockRate) else {
      return false
    }
    if clockHandoff == nil {
      let timeout = DispatchWorkItem { [weak self] in
        guard let self, let timebase = self.timebase else { return }
        self.clockHandoff = nil
        self.clockHandoffExpired = true
        CMTimebaseSetRate(timebase, rate: 0)
        self.trace("clock-handoff expired clock=\(CMTimebaseGetTime(timebase).seconds)")
      }
      clockHandoff = timeout
      CMTimebaseSetRate(timebase, rate: clockRate)
      trace("clock-handoff begin clock=\(CMTimebaseGetTime(timebase).seconds) rate=\(clockRate) wait=\(wait)")
      DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: timeout)
    }
    return true
  }

  private func cancelClockHandoff(resetExpired: Bool = true) {
    clockHandoff?.cancel()
    clockHandoff = nil
    if resetExpired { clockHandoffExpired = false }
  }

  private func syncClock(to position: CMTime, rate: Double, bridge: Bool = false) {
    guard let timebase else { return }
    if rate == 0, bridge, bridgeClockHandoff() { return }
    if rate > 0, clockHandoff != nil || clockHandoffExpired {
      // Buffering held the image, not the presentation clock. Move the media
      // mapping forward instead of rewinding the display layer on resume.
      timeline.align(position: position, clock: CMTimebaseGetTime(timebase))
      trace("clock-handoff resume clock=\(CMTimebaseGetTime(timebase).seconds)")
    }
    // Do not restart the grace period on every zero-rate buffering update.
    if rate > 0 || !bridge { cancelClockHandoff() }
    let drift = abs(CMTimeSubtract(CMTimebaseGetTime(timebase), timeline.time(for: position)).seconds)
    if CMTimebaseGetRate(timebase) != rate || drift > 0.25 {
      anchorClock(at: position, rate: rate)
    }
  }

  private func commitTimeline(_ next: Playback, frame: CVPixelBuffer) {
    guard next.opened, next.duration > .zero, let timebase else { return }
    var nextTimeline = timeline
    let continuous = presenting && timeline.valid
    nextTimeline.begin(position: next.position, duration: next.duration, continues: next.continues,
                       continuingAt: continuous ? CMTimebaseGetTime(timebase) : nil)
    guard let sample = makeSample(frame, at: nextTimeline.time(for: next.position)) else { return }
    // Continuous PTS lets the next episode join the existing rendering queue.
    // Flushing here would discard its preroll and expose a new playback start.
    guard layer.isReadyForMoreMediaData else { return }
    pendingFrame = nil
    generation = next.generation
    timeline = nextTimeline
    playing = next.playing
    let bridging = clockHandoff != nil && next.playing && next.rate == 0
    if !bridging { cancelClockHandoff(resetExpired: next.rate > 0 || !next.playing) }
    anchorClock(at: next.position, rate: bridging ? clockRate : next.rate)
    layer.enqueue(sample)
    trace("first-frame generation=\(next.generation) continuous=\(continuous) position=\(next.position.seconds) pts=\(timeline.time(for: next.position).seconds) rate=\(next.rate) clock_rate=\(CMTimebaseGetRate(timebase))")
    invalidatePlaybackStateIfNeeded()
    publishAvailability()
  }

  private func attachLayer() {
    guard let window = UIApplication.shared.connectedScenes
      .compactMap({ $0 as? UIWindowScene })
      .flatMap({ $0.windows })
      .first(where: { $0.isKeyWindow }),
      let root = window.rootViewController?.view,
      let parent = root.layer.superlayer else { return }
    if layer.superlayer !== parent {
      parent.insertSublayer(layer, below: root.layer)
    }
    layer.frame = root.layer.frame
  }

  func start() -> Bool {
    guard possible else { return false }
    starting = true
    controller.startPictureInPicture()
    return true
  }

  func stop() {
    if controller.isPictureInPictureActive { controller.stopPictureInPicture() }
  }

  private func publishAvailability() {
    channel.invokeMethod("pictureInPicturePossible", arguments: possible)
  }

  func needsFrame(handle: Int64) -> Bool {
    guard let playback, playback.handle == handle, playback.acceptingFrames,
          !playback.failed else { return false }
    return !hasTimeline || presenting
  }

  func enqueue(
    _ source: CVPixelBuffer, handle: Int64, refresh: Bool = false, decodedFrame: Bool = false
  ) {
    guard let playback, playback.handle == handle,
          refresh ? hasTimeline : needsFrame(handle: handle) else { return }
    if layer.superlayer == nil { attachLayer() }
    if layer.status == .failed { layer.flush() }
    guard !hasTimeline || layer.isReadyForMoreMediaData,
          let buffer = decodedFrame ? source : copyFrame(source) else { return }
    if !decodedFrame {
      CVBufferSetAttachment(buffer, kCVImageBufferAlphaChannelIsOpaque, kCFBooleanTrue, .shouldPropagate)
    }
    if !hasTimeline {
      pendingFrame = buffer
      commitTimeline(playback, frame: buffer)
    } else if let timebase, let sample = makeSample(buffer, at: CMTimebaseGetTime(timebase)) {
      layer.enqueue(sample)
    }
  }

  private func makeSample(_ buffer: CVPixelBuffer, at position: CMTime) -> CMSampleBuffer? {
    var format: CMVideoFormatDescription?
    guard CMVideoFormatDescriptionCreateForImageBuffer(
      allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format
    ) == noErr, let format else { return nil }
    var timing = CMSampleTimingInfo(
      duration: .invalid,
      presentationTimeStamp: position,
      decodeTimeStamp: .invalid
    )
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreateReadyWithImageBuffer(
      allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
      sampleTiming: &timing, sampleBufferOut: &sample
    ) == noErr, let sample else { return nil }
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
       let entry = CFArrayGetValueAtIndex(attachments, 0) {
      let dictionary = unsafeBitCast(entry, to: CFMutableDictionary.self)
      CFDictionarySetValue(
        dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
        Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
      )
    }
    return sample
  }

  // AVKit may retain a sample after mpv has recycled its render buffer.
  private func copyFrame(_ source: CVPixelBuffer) -> CVPixelBuffer? {
    let width = CVPixelBufferGetWidth(source)
    let height = CVPixelBufferGetHeight(source)
    let size = CGSize(width: width, height: height)
    if dimensions != size {
      dimensions = size
      pool = nil
    }
    if pool == nil {
      let attributes: [String: Any] = [
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
      ]
      CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
    }
    guard let pool else { return nil }
    let limits = [kCVPixelBufferPoolAllocationThresholdKey as String: 8] as CFDictionary
    var destination: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
      kCFAllocatorDefault, pool, limits, &destination
    ) == kCVReturnSuccess, let destination else { return nil }
    guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
    guard CVPixelBufferLockBaseAddress(destination, []) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(destination, []) }
    guard let from = CVPixelBufferGetBaseAddress(source),
          let to = CVPixelBufferGetBaseAddress(destination) else { return nil }
    let sourceStride = CVPixelBufferGetBytesPerRow(source)
    let targetStride = CVPixelBufferGetBytesPerRow(destination)
    for row in 0..<height {
      let input = from.advanced(by: row * sourceStride)
      let output = to.advanced(by: row * targetStride)
      memcpy(output, input, width * 4)
    }
    return destination
  }

  func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
    starting = true
    channel.invokeMethod("pictureInPicturePending", arguments: nil)
  }

  func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
    trace("started")
    starting = false
    if selectedHandle == nil {
      controller.stopPictureInPicture()
      return
    }
    channel.invokeMethod("pictureInPictureChanged", arguments: ["active": true])
  }

  func pictureInPictureController(
    _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error
  ) {
    finish()
  }

  func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
    trace("stopped")
    finish()
  }

  private func finish() {
    starting = false
    cancelClockHandoff()
    finishSeek()
    setAutoEnter(playback?.autoEnter ?? false)
    if selectedHandle == nil { layer.removeFromSuperlayer() }
    publishAvailability()
    channel.invokeMethod("pictureInPictureChanged", arguments: ["active": false])
  }

  func pictureInPictureController(
    _ controller: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void
  ) {
    completion(selectedHandle != nil)
  }

  func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
    trace("system setPlaying=\(playing)")
    channel.invokeMethod("pictureInPictureAction", arguments: ["action": playing ? "play" : "pause"])
  }

  func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
    !playing
  }

  func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
    timeline.range
  }

  func pictureInPictureController(
    _ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions
  ) {}

  func pictureInPictureController(
    _ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
    completion completionHandler: @escaping () -> Void
  ) {
    guard let playback, hasTimeline, seek == nil, skipInterval.isNumeric else {
      completionHandler()
      return
    }
    let id = UUID()
    cancelClockHandoff()
    let timeout = DispatchWorkItem { [weak self] in self?.finishSeek(id: id) }
    seek = (id, completionHandler, timeout)
    if let timebase { CMTimebaseSetRate(timebase, rate: 0) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: timeout)
    channel.invokeMethod("pictureInPictureSeek", arguments: [
      "generation": playback.generation,
      "offset": CMTimeConvertScale(skipInterval, timescale: 1_000_000, method: .default).value,
    ]) { [weak self] result in
      self?.finishSeek(id: id, position: (result as? NSNumber)?.int64Value)
    }
  }

  private func finishSeek(id: UUID? = nil, position: Int64? = nil) {
    guard let seek, id == nil || seek.id == id else { return }
    self.seek = nil
    seek.timeout.cancel()
    if let playback, hasTimeline {
      let time = position.map { CMTime(value: $0, timescale: 1_000_000) } ?? playback.position
      anchorClock(at: time, rate: playback.rate)
    }
    seek.completion()
  }
}
