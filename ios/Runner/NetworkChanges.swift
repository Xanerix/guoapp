import Foundation
import Network
#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif

final class NetworkChanges: NSObject {
  private let monitor = NWPathMonitor()
  private var previousPath: NWPath?
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "duanju/network_changes", binaryMessenger: messenger)
    super.init()
    monitor.pathUpdateHandler = { [weak self] path in
      guard let self else { return }
      let previous = self.previousPath
      self.previousPath = path
      guard let previous, previous != path else { return }
      self.channel.invokeMethod("changed", arguments: nil)
    }
    monitor.start(queue: .main)
  }

  deinit {
    monitor.cancel()
  }
}
