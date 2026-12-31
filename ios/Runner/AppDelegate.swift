import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "HonLinks") {
      HonLinks.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "HonFiles") {
      HonFiles.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "HonBattery") {
      HonBattery.register(with: registrar)
    }
  }
}

/// hon:// links (lib/core/links.dart) to Dart on hon/links: "open" while running, and the one
/// Hon was started with kept for "initial".
class HonLinks: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private let channel: FlutterMethodChannel
  private var first: String?

  init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let links = HonLinks(channel: FlutterMethodChannel(name: "hon/links", binaryMessenger: registrar.messenger()))
    registrar.addMethodCallDelegate(links, channel: links.channel)
    registrar.addSceneDelegate(links)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "initial" else { return result(FlutterMethodNotImplemented) }
    result(first)
    first = nil
  }

  private static func link(_ contexts: Set<UIOpenURLContext>?) -> String? {
    contexts?.map(\.url).first { $0.scheme == "hon" }?.absoluteString
  }

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions?) -> Bool {
    guard let l = HonLinks.link(connectionOptions?.urlContexts) else { return false }
    first = l
    return true
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    guard let l = HonLinks.link(URLContexts) else { return false }
    channel.invokeMethod("open", arguments: l)
    return true
  }
}

/// How full the battery is (lib/platform/battery.dart), when it changes and only while asked for.
class HonBattery: NSObject, FlutterPlugin, FlutterStreamHandler {
  private var heard: [NSObjectProtocol] = []

  static func register(with registrar: FlutterPluginRegistrar) {
    FlutterEventChannel(name: "hon/battery", binaryMessenger: registrar.messenger()).setStreamHandler(HonBattery())
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    let device = UIDevice.current
    device.isBatteryMonitoringEnabled = true
    let tell = {
      // Below zero where there is none to ask, as in the simulator.
      guard device.batteryLevel >= 0 else { return }
      events([Int((device.batteryLevel * 100).rounded()), device.batteryState == .charging || device.batteryState == .full])
    }
    heard = [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification].map {
      NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { _ in tell() }
    }
    tell()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    heard.forEach(NotificationCenter.default.removeObserver)
    heard = []
    UIDevice.current.isBatteryMonitoringEnabled = false
    return nil
  }
}

/// Exports (lib/platform/save_file.dart) on hon/files: "save" writes the bytes to a temporary file
/// and offers it in the system's export sheet, so the user picks where it goes instead of it
/// landing among their downloads. Answers the folder and name, or nil when cancelled.
class HonFiles: NSObject, FlutterPlugin, UIDocumentPickerDelegate {
  private var waiting: FlutterResult?
  private var file: URL?

  private var picking: HonPick?

  static func register(with registrar: FlutterPluginRegistrar) {
    let files = HonFiles()
    let channel = FlutterMethodChannel(name: "hon/files", binaryMessenger: registrar.messenger())
    files.channel = channel
    registrar.addMethodCallDelegate(files, channel: channel)
  }

  private var channel: FlutterMethodChannel?

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "stopPick" {
      picking?.stop()
      return result(nil)
    }
    if call.method == "pick" {
      guard let top = HonFiles.topController(), let args = call.arguments as? [String: Any], let pick = HonPick(args, channel: channel, answer: result) else {
        return result(FlutterError(code: "unavailable", message: "No window to show the picker in", details: nil))
      }
      picking?.stop()
      picking = pick
      return top.present(pick.picker(), animated: true)
    }
    if call.method == "share" { return share(call, result: result) }
    guard call.method == "save", let args = call.arguments as? [String: Any], let name = args["name"] as? String,
      let bytes = args["bytes"] as? FlutterStandardTypedData
    else { return result(FlutterMethodNotImplemented) }
    guard let top = HonFiles.topController() else {
      return result(FlutterError(code: "unavailable", message: "No window to show the export sheet in", details: nil))
    }
    finish(nil)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let url = dir.appendingPathComponent((name as NSString).lastPathComponent)
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try bytes.data.write(to: url)
    } catch {
      return result(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
    }
    waiting = result
    file = url
    let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    picker.delegate = self
    top.present(picker, animated: true)
  }

  /// Offers the bytes, as a file, in the system's share sheet.
  private func share(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let top = HonFiles.topController(), let args = call.arguments as? [String: Any], let name = args["name"] as? String,
      let bytes = args["bytes"] as? FlutterStandardTypedData
    else { return result(FlutterError(code: "unavailable", message: "No window to show the share sheet in", details: nil)) }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let url = dir.appendingPathComponent((name as NSString).lastPathComponent)
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try bytes.data.write(to: url)
    } catch {
      return result(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
    }
    let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: dir) }
    // An iPad shows it as a popover, which needs a place to point at.
    if let popover = sheet.popoverPresentationController {
      popover.sourceView = top.view
      popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
      popover.permittedArrowDirections = []
    }
    top.present(sheet, animated: true) { result(nil) }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let to = urls.first else { return finish(nil) }
    finish("\(to.deletingLastPathComponent().lastPathComponent)/\(to.lastPathComponent)")
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish(nil)
  }

  private func finish(_ answer: String?) {
    if let f = file { try? FileManager.default.removeItem(at: f.deletingLastPathComponent()) }
    file = nil
    waiting?(answer)
    waiting = nil
  }

  private static func topController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
    var top = window?.rootViewController
    while let shown = top?.presentedViewController { top = shown }
    return top
  }
}

/// The user's own comics (lib/platform/pick_files.dart): what Hon can use of the picked files or
/// folder is copied into its cache, since iOS lets Hon read them only while they're being picked.
class HonPick: NSObject, UIDocumentPickerDelegate {
  private let folder: Bool
  private let to: URL
  private let take: Set<String>, names: Set<String>, report: Set<String>
  private let channel: FlutterMethodChannel?
  private var answer: FlutterResult?
  private let lock = NSLock()
  private var stopped = false
  private var paths: [String] = [], skipped: [String] = []
  private var bytes = 0

  init?(_ args: [String: Any], channel: FlutterMethodChannel?, answer: @escaping FlutterResult) {
    guard let to = args["to"] as? String, let take = args["take"] as? [String], let names = args["names"] as? [String],
      let report = args["report"] as? [String]
    else { return nil }
    folder = args["folder"] as? Bool ?? false
    self.to = URL(fileURLWithPath: to, isDirectory: true)
    self.take = Set(take)
    self.names = Set(names)
    self.report = Set(report)
    self.channel = channel
    self.answer = answer
  }

  func picker() -> UIDocumentPickerViewController {
    let p = UIDocumentPickerViewController(forOpeningContentTypes: folder ? [.folder] : [.item], asCopy: false)
    p.allowsMultipleSelection = !folder
    p.delegate = self
    return p
  }

  func stop() {
    lock.lock()
    stopped = true
    lock.unlock()
    finish(nil)
  }

  private var isStopped: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stopped
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    channel?.invokeMethod("copied", arguments: 0)
    DispatchQueue.global(qos: .userInitiated).async {
      var failure: Error?
      for url in urls where failure == nil {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
          let name = url.lastPathComponent
          if self.folder {
            let home = self.free(self.to, name)
            try self.tree(url, home, 0)
            self.paths.append(home.path)
          } else if self.wanted(name) {
            let file = self.free(self.to, name)
            try self.copy(url, file)
            self.paths.append(file.path)
          } else {
            self.skipped.append(name)
          }
        } catch { failure = error }
      }
      DispatchQueue.main.async {
        if let e = failure {
          self.finish(FlutterError(code: "failed", message: e.localizedDescription, details: nil))
        } else {
          self.finish(["paths": self.paths, "skipped": self.skipped])
        }
      }
    }
  }

  private func finish(_ value: Any?) {
    answer?(value)
    answer = nil
  }

  private func wanted(_ name: String) -> Bool {
    take.contains((name as NSString).pathExtension.lowercased()) || names.contains(name.lowercased())
  }

  private func free(_ dir: URL, _ name: String) -> URL {
    let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
    var url = dir.appendingPathComponent(name), n = 2
    while FileManager.default.fileExists(atPath: url.path) {
      url = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
      n += 1
    }
    return url
  }

  private func tree(_ from: URL, _ home: URL, _ depth: Int) throws {
    if depth > 8 { return }
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    for child in try FileManager.default.contentsOfDirectory(at: from, includingPropertiesForKeys: [.isDirectoryKey]) {
      if isStopped { throw CancellationError() }
      let name = child.lastPathComponent
      if (try child.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true {
        if !name.hasPrefix(".") { try tree(child, free(home, name), depth + 1) }
      } else if wanted(name) {
        try copy(child, free(home, name))
      } else if report.contains((name as NSString).pathExtension.lowercased()) {
        skipped.append(name)
      }
    }
  }

  /// Through a coordinator, which fetches a file that is only in iCloud.
  private func copy(_ from: URL, _ file: URL) throws {
    if isStopped { throw CancellationError() }
    var failure: NSError?, inside: Error?
    NSFileCoordinator().coordinate(readingItemAt: from, options: .withoutChanges, error: &failure) { url in
      do { try FileManager.default.copyItem(at: url, to: file) } catch { inside = error }
    }
    if let e = failure ?? inside { throw e }
    bytes += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    let now = bytes
    DispatchQueue.main.async { if !self.isStopped { self.channel?.invokeMethod("copied", arguments: now) } }
  }
}
