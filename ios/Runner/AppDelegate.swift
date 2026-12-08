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
