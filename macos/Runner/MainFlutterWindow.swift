import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var windowChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    setupWindowChannel(controller: flutterViewController)

    super.awakeFromNib()
  }

  private func setupWindowChannel(controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "com.orbis.orbis/window_control",
      binaryMessenger: controller.engine.binaryMessenger
    )
    self.windowChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "setFullscreen":
        let enabled = args?["enabled"] as? Bool ?? false
        let isCurrentlyFull = self.styleMask.contains(.fullScreen)
        if enabled != isCurrentlyFull {
          self.toggleFullScreen(nil)
        }
        result(nil)
      case "openWithNativeApp":
        guard let path = args?["path"] as? String, !path.isEmpty else {
          result(false)
          return
        }
        result(NSWorkspace.shared.open(URL(fileURLWithPath: path)))
      case "revealInFileManager":
        guard let path = args?["path"] as? String, !path.isEmpty else {
          result(false)
          return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        result(true)
      case "pickSaveFile":
        let panel = NSSavePanel()
        if let title = args?["title"] as? String, !title.isEmpty {
          panel.title = title
        }
        if let suggested = args?["suggestedName"] as? String, !suggested.isEmpty {
          panel.nameFieldStringValue = suggested
        }
        panel.canCreateDirectories = true
        let response = panel.runModal()
        result(response == .OK ? panel.url?.path : nil)
      case "pickOpenFiles":
        let panel = NSOpenPanel()
        if let title = args?["title"] as? String, !title.isEmpty {
          panel.title = title
        }
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = args?["allowMultiple"] as? Bool ?? true
        let response = panel.runModal()
        result(response == .OK ? panel.urls.map { $0.path } : [String]())
      case "pickDirectory":
        let panel = NSOpenPanel()
        if let title = args?["title"] as? String, !title.isEmpty {
          panel.title = title
        }
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let response = panel.runModal()
        result(response == .OK ? panel.url?.path : nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
