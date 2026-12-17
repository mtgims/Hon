import Flutter
import UIKit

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

/// Exports (lib/platform/save_file.dart) on hon/files: "save" writes the bytes to a temporary file
/// and offers it in the system's export sheet, so the user picks where it goes instead of it
/// landing among their downloads. Answers the folder and name, or nil when cancelled.
class HonFiles: NSObject, FlutterPlugin, UIDocumentPickerDelegate {
  private var waiting: FlutterResult?
  private var file: URL?

  static func register(with registrar: FlutterPluginRegistrar) {
    let files = HonFiles()
    registrar.addMethodCallDelegate(files, channel: FlutterMethodChannel(name: "hon/files", binaryMessenger: registrar.messenger()))
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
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
