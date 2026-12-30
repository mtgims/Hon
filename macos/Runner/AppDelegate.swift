import Cocoa
import FlutterMacOS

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
