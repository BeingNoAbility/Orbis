import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private var windowChannel: FlutterMethodChannel?
  private var closeToTray: Bool = false
  private var statusItem: NSStatusItem?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.delegate = self

    RegisterGeneratedPlugins(registry: flutterViewController)
    setupWindowChannel(controller: flutterViewController)

    super.awakeFromNib()
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if closeToTray {
      ensureStatusItem()
      sender.orderOut(nil)
      return false
    }
    return true
  }

  private func ensureStatusItem() {
    if statusItem != nil { return }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = item.button {
      if let icon = NSApp.applicationIconImage?.copy() as? NSImage {
        icon.size = NSSize(width: 18, height: 18)
        button.image = icon
      } else {
        button.title = "O"
      }
      button.toolTip = "Orbis"
    }
    let menu = NSMenu()
    let showItem = NSMenuItem(
      title: "显示 Orbis / Show Orbis",
      action: #selector(handleTrayShow),
      keyEquivalent: ""
    )
    showItem.target = self
    menu.addItem(showItem)
    menu.addItem(NSMenuItem.separator())
    let quitItem = NSMenuItem(
      title: "退出 Orbis / Quit Orbis",
      action: #selector(handleTrayQuit),
      keyEquivalent: "q"
    )
    quitItem.target = self
    menu.addItem(quitItem)
    item.menu = menu
    statusItem = item
  }

  private func removeStatusItem() {
    if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
    }
  }

  deinit {
    windowChannel?.setMethodCallHandler(nil)
    removeStatusItem()
  }

  func restoreFromTray() {
    self.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  @objc private func handleTrayShow() {
    restoreFromTray()
  }

  @objc private func handleTrayQuit() {
    closeToTray = false
    removeStatusItem()
    NSApp.terminate(nil)
  }

  private func applyInitialDirectory(_ args: [String: Any]?, to panel: NSSavePanel) {
    guard let rawDir = args?["initialDirectory"] as? String, !rawDir.isEmpty else { return }
    let dir = (rawDir as NSString).expandingTildeInPath
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue {
      panel.directoryURL = URL(fileURLWithPath: dir, isDirectory: true)
    }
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
      case "setCloseToTray":
        let enabled = args?["enabled"] as? Bool ?? false
        self.closeToTray = enabled
        if enabled {
          self.ensureStatusItem()
        } else {
          self.removeStatusItem()
        }
        result(nil)
      case "setTitleBarAppearance":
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
        self.applyInitialDirectory(args, to: panel)
        if let suggested = args?["suggestedName"] as? String, !suggested.isEmpty {
          panel.nameFieldStringValue = suggested
        }
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: self) { response in
          result(response == .OK ? panel.url?.path : nil)
        }
      case "pickOpenFiles":
        let panel = NSOpenPanel()
        if let title = args?["title"] as? String, !title.isEmpty {
          panel.title = title
        }
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = args?["allowMultiple"] as? Bool ?? true
        panel.beginSheetModal(for: self) { response in
          result(response == .OK ? panel.urls.map { $0.path } : [String]())
        }
      case "pickDirectory":
        let panel = NSOpenPanel()
        if let title = args?["title"] as? String, !title.isEmpty {
          panel.title = title
        }
        self.applyInitialDirectory(args, to: panel)
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: self) { response in
          result(response == .OK ? panel.url?.path : nil)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
