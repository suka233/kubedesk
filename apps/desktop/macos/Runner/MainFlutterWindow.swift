import Cocoa
import FlutterMacOS

class MainFlutterWindow: AppFileWindow {
  override func awakeFromNib() {
    // One engine for all windows (see WindowManager.prepareEngine).
    let engine = WindowManager.shared.prepareEngine()
    let flutterViewController = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    let windowFrame = self.frame
    // An explicit URL launch can keep this view off screen.
    self.isRestorable = false
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: engine)
    WindowManager.shared.attachMain(window: self, controller: flutterViewController)

    super.awakeFromNib()
  }
}
