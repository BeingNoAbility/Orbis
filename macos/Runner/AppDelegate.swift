import Cocoa
import FlutterMacOS

@MainActor
func activateOrbisApplication() {
  if #available(macOS 14.0, *) {
    NSApplication.shared.activate()
  } else {
    NSApplication.shared.activate(ignoringOtherApps: true)
  }
}

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    if !flag {
      if let main = mainFlutterWindow as? MainFlutterWindow {
        main.restoreFromTray()
      } else {
        mainFlutterWindow?.makeKeyAndOrderFront(nil)
        activateOrbisApplication()
      }
    }
    return true
  }

  override func applicationWillTerminate(_ notification: Notification) {
    if let main = mainFlutterWindow as? MainFlutterWindow {
      main.teardownForTermination()
    }
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
