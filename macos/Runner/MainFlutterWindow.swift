import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.contentMinSize = NSSize(width: 640, height: 480)
    // Kept and restored by macOS under this name.
    self.setFrameAutosaveName("Hon")

    RegisterGeneratedPlugins(registry: flutterViewController)
    HonLinks.attach(flutterViewController.engine.binaryMessenger)
    HonMotion.attach(flutterViewController.engine.binaryMessenger)
    HonBattery.attach(flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}
