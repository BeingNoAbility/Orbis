import Cocoa
import FlutterMacOS

enum WindowControlHelpers {
  static let defaultTrayShowLabel = "Open Orbis"
  static let defaultTrayQuitLabel = "Quit Orbis"

  static func sanitizeTrayLabel(_ raw: String?, fallback: String) -> String {
    guard let raw = raw else { return fallback }
    let filtered = String(
      raw.unicodeScalars.filter { scalar in
        scalar.value >= 0x20 && scalar.value != 0x7F
      }
    )
    let trimmed = filtered.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? fallback : trimmed
  }

  static func expandTildePath(_ raw: String?) -> String? {
    guard let raw = raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return (trimmed as NSString).expandingTildeInPath
  }

  static func resolveInitialDirectoryURL(_ raw: String?) -> URL? {
    guard let expanded = expandTildePath(raw) else { return nil }
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir),
          isDir.boolValue else {
      return nil
    }
    return URL(fileURLWithPath: expanded, isDirectory: true)
  }
}

class MainFlutterWindow: NSWindow {
  private var windowChannel: FlutterMethodChannel?
  private var dropDelegate: DesktopWindowDropDelegate?
  private var closeToTray: Bool = false
  private var statusItem: NSStatusItem?
  private var trayShowLabel: String = WindowControlHelpers.defaultTrayShowLabel
  private var trayQuitLabel: String = WindowControlHelpers.defaultTrayQuitLabel
  private var trayShowMenuItem: NSMenuItem?
  private var trayQuitMenuItem: NSMenuItem?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    let dropDelegate = DesktopWindowDropDelegate(window: self)
    self.dropDelegate = dropDelegate
    self.delegate = dropDelegate
    self.registerForDraggedTypes([.fileURL])

    RegisterGeneratedPlugins(registry: flutterViewController)
    setupWindowChannel(controller: flutterViewController)

    super.awakeFromNib()
  }

  func handleWindowShouldClose(_ sender: NSWindow) -> Bool {
    if closeToTray {
      ensureStatusItem()
      sender.orderOut(nil)
      return false
    }
    return true
  }

  func teardownForTermination() {
    self.unregisterDraggedTypes()
    dropDelegate?.detachChannel()
    self.delegate = nil
    dropDelegate = nil
    windowChannel?.setMethodCallHandler(nil)
    windowChannel = nil
    removeStatusItem()
  }

  private func ensureStatusItem() {
    if statusItem != nil { return }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = item.button {
      if let icon = NSApplication.shared.applicationIconImage?.copy() as? NSImage {
        icon.size = NSSize(width: 18, height: 18)
        button.image = icon
      } else {
        button.title = "O"
      }
      button.toolTip = "Orbis"
    }
    let menu = NSMenu()
    let showItem = NSMenuItem(
      title: trayShowLabel,
      action: #selector(handleTrayShow),
      keyEquivalent: ""
    )
    showItem.target = self
    menu.addItem(showItem)
    menu.addItem(NSMenuItem.separator())
    let quitItem = NSMenuItem(
      title: trayQuitLabel,
      action: #selector(handleTrayQuit),
      keyEquivalent: "q"
    )
    quitItem.target = self
    menu.addItem(quitItem)
    item.menu = menu
    trayShowMenuItem = showItem
    trayQuitMenuItem = quitItem
    statusItem = item
  }

  private func updateTrayLabels(showLabel: String?, quitLabel: String?) {
    trayShowLabel = WindowControlHelpers.sanitizeTrayLabel(
      showLabel,
      fallback: WindowControlHelpers.defaultTrayShowLabel
    )
    trayQuitLabel = WindowControlHelpers.sanitizeTrayLabel(
      quitLabel,
      fallback: WindowControlHelpers.defaultTrayQuitLabel
    )
    trayShowMenuItem?.title = trayShowLabel
    trayQuitMenuItem?.title = trayQuitLabel
  }

  private func removeStatusItem() {
    trayShowMenuItem = nil
    trayQuitMenuItem = nil
    if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
    }
  }

  func restoreFromTray() {
    self.makeKeyAndOrderFront(nil)
    activateOrbisApplication()
  }

  @objc private func handleTrayShow() {
    restoreFromTray()
  }

  @objc private func handleTrayQuit() {
    closeToTray = false
    removeStatusItem()
    NSApplication.shared.terminate(nil)
  }

  private func applyInitialDirectory(_ args: [String: Any]?, to panel: NSSavePanel) {
    if let url = WindowControlHelpers.resolveInitialDirectoryURL(
      args?["initialDirectory"] as? String
    ) {
      panel.directoryURL = url
    }
  }

  private func presentPanel(
    _ panel: NSSavePanel,
    completion: @escaping (NSApplication.ModalResponse) -> Void
  ) {
    if self.isVisible {
      panel.beginSheetModal(for: self, completionHandler: completion)
    } else {
      panel.begin(completionHandler: completion)
    }
  }

  private func setupWindowChannel(controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "com.orbis.orbis/window_control",
      binaryMessenger: controller.engine.binaryMessenger
    )
    self.windowChannel = channel
    self.dropDelegate?.attachChannel(channel)
    channel.setMethodCallHandler { [weak self] call, result in
      let invokeOnMain: () -> Void = {
        MainActor.assumeIsolated {
          guard let self = self else {
            result(nil)
            return
          }
          self.handleWindowMethodCall(call, result: result)
        }
      }
      if Thread.isMainThread {
        invokeOnMain()
      } else {
        DispatchQueue.main.async(execute: invokeOnMain)
      }
    }
  }

  private func handleWindowMethodCall(
    _ call: FlutterMethodCall,
    result: @escaping FlutterResult
  ) {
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
    case "setTrayLabels":
      let showLabel = args?["showLabel"] as? String
      let quitLabel = args?["quitLabel"] as? String
      self.updateTrayLabels(showLabel: showLabel, quitLabel: quitLabel)
      result(nil)
    case "setTitleBarAppearance":
      let isDark = args?["isDark"] as? Bool ?? false
      self.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
      result(nil)
    case "openWithNativeApp":
      guard let path = args?["path"] as? String,
            !path.isEmpty,
            FileManager.default.fileExists(atPath: path) else {
        result(false)
        return
      }
      result(NSWorkspace.shared.open(URL(fileURLWithPath: path)))
    case "revealInFileManager":
      guard let path = args?["path"] as? String,
            !path.isEmpty,
            FileManager.default.fileExists(atPath: path) else {
        result(false)
        return
      }
      NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
      result(true)
    case "pickSaveFile":
      guard self.attachedSheet == nil else {
        result(nil)
        return
      }
      let panel = NSSavePanel()
      if let title = args?["title"] as? String, !title.isEmpty {
        panel.title = title
      }
      self.applyInitialDirectory(args, to: panel)
      if let suggested = args?["suggestedName"] as? String, !suggested.isEmpty {
        panel.nameFieldStringValue = suggested
      }
      panel.canCreateDirectories = true
      self.presentPanel(panel) { response in
        result(response == .OK ? panel.url?.path : nil)
      }
    case "pickOpenFiles":
      guard self.attachedSheet == nil else {
        result([String]())
        return
      }
      let panel = NSOpenPanel()
      if let title = args?["title"] as? String, !title.isEmpty {
        panel.title = title
      }
      panel.canChooseFiles = true
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = args?["allowMultiple"] as? Bool ?? true
      self.presentPanel(panel) { response in
        result(response == .OK ? panel.urls.map { $0.path } : [String]())
      }
    case "pickDirectory":
      guard self.attachedSheet == nil else {
        result(nil)
        return
      }
      let panel = NSOpenPanel()
      if let title = args?["title"] as? String, !title.isEmpty {
        panel.title = title
      }
      self.applyInitialDirectory(args, to: panel)
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.canCreateDirectories = true
      panel.allowsMultipleSelection = false
      self.presentPanel(panel) { response in
        result(response == .OK ? panel.url?.path : nil)
      }
    case "moveToTrash":
      switch DesktopDropAndTrashHelpers.handleMoveToTrash(args: args) {
      case .success:
        result(nil)
      case .failure(let error):
        result(error.flutterError)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
