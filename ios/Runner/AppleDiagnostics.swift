import Darwin
import Foundation
import Metal
import MetricKit
#if os(iOS)
import Flutter
import UIKit
import os
#else
import FlutterMacOS
#endif

private func milliseconds(_ date: Date) -> Int64 {
  Int64(date.timeIntervalSince1970 * 1000)
}

final class AppleDiagnostics: NSObject, MXMetricManagerSubscriber {
  private static var current: AppleDiagnostics?
  private let channel: FlutterMethodChannel
  private let since: Int64
  private let pressure = DispatchSource.makeMemoryPressureSource(
    eventMask: [.warning, .critical], queue: .main)
  private var warning: NSObjectProtocol?
  private lazy var gpu = MTLCreateSystemDefaultDevice()

  static func handle(_ call: FlutterMethodCall, result: FlutterResult, channel: FlutterMethodChannel) -> Bool {
    switch call.method {
    case "diagnosticPing":
      result(true)
    case "getDiagnosticEnvironment":
      result(current?.environment() ?? [:])
    case "getDiagnosticResources":
      result(current?.resources() ?? [:])
    case "configureDiagnostics":
      result(configure(call.arguments as? [String: Any] ?? [:], channel: channel))
    default:
      return false
    }
    return true
  }

  private static func configure(_ args: [String: Any], channel: FlutterMethodChannel) -> Bool {
    current?.stop()
    current = nil
    let files = FileManager.default
    guard let path = args["directory"] as? String, path.hasPrefix("/"), !path.utf8.contains(0),
          let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    else { return false }
    let requested = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    let directory = requested.deletingLastPathComponent().resolvingSymlinksInPath()
      .appendingPathComponent(requested.lastPathComponent, isDirectory: true)
    #if os(macOS)
    guard let identifier = Bundle.main.bundleIdentifier else { return false }
    let root = support.resolvingSymlinksInPath().appendingPathComponent(identifier, isDirectory: true)
    #else
    let root = support.resolvingSymlinksInPath()
    #endif
    guard directory.path.hasPrefix(root.path + "/"),
          directory.resolvingSymlinksInPath().path == directory.path else { return false }
    let marker = directory.appendingPathComponent(".apple-metrics-since")
    let clear = args["clear"] as? Bool == true
    let enabled = args["enabled"] as? Bool == true
    do {
      if clear || !enabled {
        guard unlink(marker.path) == 0 || errno == ENOENT else { return false }
      }
      if clear && files.fileExists(atPath: directory.path) {
        for name in try files.contentsOfDirectory(atPath: directory.path) {
          guard name.range(of: #"^native-[0-9]{1,20}\.json\z"#, options: .regularExpression) != nil else { continue }
          guard unlink(directory.appendingPathComponent(name).path) == 0 || errno == ENOENT else { return false }
        }
      }
      guard enabled else { return true }
      guard let run = args["run"] as? String, (1...20).contains(run.utf8.count),
            run.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
      try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
      let since: Int64
      if let text = try? String(contentsOf: marker, encoding: .utf8), let stamp = Int64(text), stamp > 0 {
        since = stamp
      } else {
        since = milliseconds(Date())
        try Data(String(since).utf8).write(to: marker, options: .atomic)
      }
      let session = AppleDiagnostics(channel: channel, since: since)
      current = session
      ExceptionReport.start(directory: directory, run: run)
      session.start()
      return true
    } catch {
      return false
    }
  }

  private init(channel: FlutterMethodChannel, since: Int64) {
    self.channel = channel
    self.since = since
    super.init()
  }

  private func start() {
    MXMetricManager.shared.add(self)
    pressure.setEventHandler { [weak self] in
      guard let self else { return }
      let level = self.pressure.data.contains(.critical) ? "critical" : "warning"
      self.send("apple.memory", Date(), "pressure=\(level)")
    }
    pressure.resume()
    #if os(iOS)
    warning = NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.send("apple.memory", Date(), "warning=application")
    }
    #endif
  }

  private func stop() {
    ExceptionReport.stop()
    pressure.cancel()
    if let warning { NotificationCenter.default.removeObserver(warning) }
    MXMetricManager.shared.remove(self)
  }

  private func send(_ kind: String, _ date: Date, _ detail: String) {
    guard Self.current === self else { return }
    channel.invokeMethod("diagnosticEvent", arguments: [
      "kind": kind, "time": milliseconds(date), "detail": detail,
    ])
  }

  func didReceive(_ payloads: [MXDiagnosticPayload]) {
    for payload in payloads where milliseconds(payload.timeStampBegin) >= since {
      let time = payload.timeStampEnd
      let crashes = payload.crashDiagnostics?.count ?? 0
      let hangs = payload.hangDiagnostics?.count ?? 0
      DispatchQueue.main.async { [weak self] in
        if crashes > 0 { self?.send("apple.crash", time, "count=\(crashes)") }
        if hangs > 0 { self?.send("apple.hang", time, "count=\(hangs)") }
      }
    }
  }

  private func hardware(_ key: String) -> String? {
    var bytes = [CChar](repeating: 0, count: 160)
    var length = bytes.count
    guard sysctlbyname(key, &bytes, &length, nil, 0) == 0, length > 1, bytes[length - 1] == 0
    else { return nil }
    return String(cString: bytes)
  }

  private func environment() -> [String: Any] {
    let process = ProcessInfo.processInfo
    let version = process.operatingSystemVersion
    var values: [String: Any] = [
      "osVersion": "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
      "totalMemoryKB": Int(process.physicalMemory / 1024),
    ]
    #if os(iOS)
    values["model"] = hardware("hw.machine")
    #else
    values["model"] = hardware("hw.model")
    #endif
    #if arch(arm64)
    values["cpu"] = hardware("machdep.cpu.brand_string") ?? "arm64"
    #elseif arch(x86_64)
    values["cpu"] = hardware("machdep.cpu.brand_string") ?? "x86_64"
    #endif
    values["gpu"] = gpu?.name
    return values
  }

  private func resources() -> [String: Int] {
    var values: [String: Int] = [:]
    var info = mach_task_basic_info()
    var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
    let status = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &size)
      }
    }
    if status == KERN_SUCCESS { values["rssKB"] = Int(info.resident_size / 1024) }
    var list: thread_act_array_t?
    var count: mach_msg_type_number_t = 0
    if task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list {
      values["threads"] = Int(count)
      for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
      vm_deallocate(mach_task_self_, vm_address_t(bitPattern: list),
                    vm_size_t(count) * vm_size_t(MemoryLayout<thread_act_t>.stride))
    }
    #if os(iOS) && !targetEnvironment(simulator)
    values["availableMemoryKB"] = Int(os_proc_available_memory() / 1024)
    #elseif os(macOS)
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    var stats = vm_statistics64()
    var length = mach_msg_type_number_t(MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.stride)
    let result = withUnsafeMutablePointer(to: &stats) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(length)) {
        host_statistics64(host, HOST_VM_INFO64, $0, &length)
      }
    }
    if result == KERN_SUCCESS {
      values["availableMemoryKB"] = (Int(stats.free_count) + Int(stats.inactive_count)) * Int(vm_kernel_page_size) / 1024
    }
    #endif
    if let gpu { values["gpuMemoryKB"] = gpu.currentAllocatedSize / 1024 }
    return values
  }
}

private enum ExceptionReport {
  private typealias Handler = @convention(c) (NSException) -> Void
  private static let lock = NSRecursiveLock()
  private static var target: (file: URL, run: String)?
  private static var previous: Handler?
  private static var installed = false
  private static let handler: Handler = { exception in
    let next = ExceptionReport.record(exception)
    next?(exception)
  }

  static func start(directory: URL, run: String) {
    lock.lock()
    defer { lock.unlock() }
    target = (directory.appendingPathComponent("native-\(run).json"), run)
    if !installed {
      previous = NSGetUncaughtExceptionHandler()
      NSSetUncaughtExceptionHandler(handler)
      installed = true
    }
  }

  static func stop() {
    lock.lock()
    defer { lock.unlock() }
    target = nil
    if let active = NSGetUncaughtExceptionHandler(),
       unsafeBitCast(active, to: UInt.self) == unsafeBitCast(handler, to: UInt.self) {
      NSSetUncaughtExceptionHandler(previous)
      installed = false
    }
  }

  private static func record(_ exception: NSException) -> Handler? {
    lock.lock()
    defer { lock.unlock() }
    guard let target else { return previous }
    self.target = nil
    let detail: String
    switch exception.name.rawValue {
    case "NSInvalidArgumentException", "NSRangeException", "NSInternalInconsistencyException",
         "NSMallocException", "NSGenericException", "NSUnknownKeyException":
      detail = exception.name.rawValue
    default:
      detail = "NSException"
    }
    let report: [String: Any] = ["run": target.run, "time": milliseconds(Date()),
                                 "kind": "apple.exception", "detail": detail]
    if let data = try? JSONSerialization.data(withJSONObject: report) {
      try? data.write(to: target.file, options: .atomic)
    }
    return previous
  }
}
