import Cocoa
import FlutterMacOS
import IOKit.ps

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    for u in urls where u.scheme == "hon" { HonLinks.open(u.absoluteString) }
  }
}

/// hon:// links (lib/core/links.dart) to Dart on hon/links. One that arrives before Dart asks for
/// "initial" (Hon started by it) waits for that call.
enum HonLinks {
  private static var channel: FlutterMethodChannel?
  private static var waiting: String?
  private static var asked = false

  static func attach(_ messenger: FlutterBinaryMessenger) {
    let c = FlutterMethodChannel(name: "hon/links", binaryMessenger: messenger)
    c.setMethodCallHandler { call, result in
      guard call.method == "initial" else { return result(FlutterMethodNotImplemented) }
      asked = true
      result(waiting)
      waiting = nil
    }
    channel = c
  }

  static func open(_ link: String) {
    if asked, let c = channel { c.invokeMethod("open", arguments: link) } else { waiting = link }
  }
}

/// Reduce motion to Dart on hon/motion (lib/platform/motion.dart): "reduced" answers it, "changed"
/// tells when it changes.
enum HonMotion {
  private static var observer: NSObjectProtocol?

  static func attach(_ messenger: FlutterBinaryMessenger) {
    let c = FlutterMethodChannel(name: "hon/motion", binaryMessenger: messenger)
    c.setMethodCallHandler { call, result in
      guard call.method == "reduced" else { return result(FlutterMethodNotImplemented) }
      result(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
    ) { _ in
      c.invokeMethod("changed", arguments: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
  }
}

/// How full the battery is (lib/platform/battery.dart), when it changes and only while asked for.
/// Nothing on a Mac without one.
class HonBattery: NSObject, FlutterStreamHandler {
  private var events: FlutterEventSink?
  private var source: CFRunLoopSource?

  static func attach(_ messenger: FlutterBinaryMessenger) {
    FlutterEventChannel(name: "hon/battery", binaryMessenger: messenger).setStreamHandler(HonBattery())
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.events = events
    let me = Unmanaged.passUnretained(self).toOpaque()
    source = IOPSNotificationCreateRunLoopSource({ me in
      guard let me = me else { return }
      Unmanaged<HonBattery>.fromOpaque(me).takeUnretainedValue().tell()
    }, me)?.takeRetainedValue()
    if let source = source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
    tell()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    if let source = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
    source = nil
    events = nil
    return nil
  }

  private func tell() {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    let all = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
    for one in all {
      guard let d = IOPSGetPowerSourceDescription(info, one)?.takeUnretainedValue() as? [String: Any],
        d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
        let now = d[kIOPSCurrentCapacityKey] as? Int, let full = d[kIOPSMaxCapacityKey] as? Int, full > 0
      else { continue }
      events?([now * 100 / full, d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue])
      return
    }
  }
}
