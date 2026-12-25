import Cocoa
import FlutterMacOS

enum DesktopTrashError: Error, Equatable {
  case invalidArgs(String)
  case unavailable(String)
  case failed(String)

  var code: String {
    switch self {
    case .invalidArgs:
      return "INVALID_ARGS"
    case .unavailable:
      return "TRASH_UNAVAILABLE"
    case .failed:
      return "TRASH_FAILED"
    }
  }

  var message: String {
    switch self {
    case .invalidArgs(let msg), .unavailable(let msg), .failed(let msg):
      return msg
    }
  }

  var flutterError: FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }
}

enum DesktopDropAndTrashHelpers {
  static func validateTrashPaths(from args: [String: Any]?) -> Result<[String], DesktopTrashError> {
    guard let rawList = args?["paths"] as? [Any], !rawList.isEmpty else {
      return .failure(
        .invalidArgs("moveToTrash requires a non-empty list of valid file paths.")
      )
    }

    var paths: [String] = []
    paths.reserveCapacity(rawList.count)
    for item in rawList {
      guard let path = item as? String, !path.isEmpty, !path.contains("\0") else {
        return .failure(
          .invalidArgs("moveToTrash paths must all be non-empty strings.")
        )
      }
      paths.append(path)
    }
    return .success(paths)
  }

  static func isTrashUnavailableNSError(_ nsError: NSError, depth: Int = 0) -> Bool {
    if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFeatureUnsupportedError {
      return true
    }
    if nsError.domain == NSPOSIXErrorDomain
      && (nsError.code == Int(ENOTSUP) || nsError.code == Int(EXDEV))
    {
      return true
    }
    if depth < 3, let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
      return isTrashUnavailableNSError(underlying, depth: depth + 1)
    }
    return false
  }

  static func classifyTrashError(_ error: Error) -> DesktopTrashError {
    let nsError = error as NSError
    let description =
      nsError.localizedDescription.isEmpty
      ? "Failed to move item to Trash."
      : nsError.localizedDescription
    if isTrashUnavailableNSError(nsError) {
      return .unavailable(description)
    }
    return .failed(description)
  }

  static func movePathsToTrash(
    _ paths: [String],
    trashItem: (URL) throws -> Void = { url in
      try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
  ) -> Result<Void, DesktopTrashError> {
    guard !paths.isEmpty else {
      return .failure(
        .invalidArgs("moveToTrash requires a non-empty list of valid file paths.")
      )
    }
    for path in paths {
      guard !path.isEmpty, !path.contains("\0") else {
        return .failure(
          .invalidArgs("moveToTrash paths must all be non-empty strings.")
        )
      }
    }
    for path in paths {
      let url = URL(fileURLWithPath: path)
      do {
        try trashItem(url)
      } catch {
        return .failure(classifyTrashError(error))
      }
    }
    return .success(())
  }

  static func handleMoveToTrash(
    args: [String: Any]?,
    trashItem: (URL) throws -> Void = { url in
      try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
  ) -> Result<Void, DesktopTrashError> {
    switch validateTrashPaths(from: args) {
    case .failure(let error):
      return .failure(error)
    case .success(let paths):
      return movePathsToTrash(paths, trashItem: trashItem)
    }
  }

  static func convertToFlutterLogicalPoint(
    viewPoint: NSPoint,
    viewBounds: NSRect,
    isFlipped: Bool
  ) -> CGPoint {
    let logicalY = isFlipped ? viewPoint.y : (viewBounds.height - viewPoint.y)
    return CGPoint(x: viewPoint.x, y: logicalY)
  }

  static func extractFileURIStrings(from urls: [URL]) -> [String] {
    urls.compactMap { url in
      guard url.isFileURL else { return nil }
      let resolved = (url as NSURL).filePathURL ?? url
      return resolved.absoluteString
    }
  }

  static func hasFileURLs(in pasteboard: NSPasteboard) -> Bool {
    pasteboard.canReadObject(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    )
  }

  static func extractFileURIStrings(from pasteboard: NSPasteboard) -> [String] {
    guard
      let urls = pasteboard.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]
      ) as? [URL]
    else {
      return []
    }
    return extractFileURIStrings(from: urls)
  }
}

@MainActor
final class DesktopWindowDropDelegate: NSObject, NSWindowDelegate, NSDraggingDestination {
  private weak var window: MainFlutterWindow?
  private var windowChannel: FlutterMethodChannel?
  private var isDragActive: Bool = false

  init(window: MainFlutterWindow) {
    self.window = window
    super.init()
  }

  func attachChannel(_ channel: FlutterMethodChannel) {
    self.windowChannel = channel
  }

  func detachChannel() {
    self.isDragActive = false
    self.windowChannel = nil
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    return window?.handleWindowShouldClose(sender) ?? true
  }

  private func flutterLogicalPoint(for sender: NSDraggingInfo) -> CGPoint {
    guard let contentView = window?.contentView else {
      return CGPoint(x: sender.draggingLocation.x, y: sender.draggingLocation.y)
    }
    let viewPoint = contentView.convert(sender.draggingLocation, from: nil)
    return DesktopDropAndTrashHelpers.convertToFlutterLogicalPoint(
      viewPoint: viewPoint,
      viewBounds: contentView.bounds,
      isFlipped: contentView.isFlipped
    )
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard DesktopDropAndTrashHelpers.hasFileURLs(in: sender.draggingPasteboard) else {
      isDragActive = false
      return []
    }
    isDragActive = true
    let point = flutterLogicalPoint(for: sender)
    windowChannel?.invokeMethod(
      "onExternalDragEnter",
      arguments: ["x": Double(point.x), "y": Double(point.y)]
    )
    return .copy
  }

  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    if !isDragActive {
      return draggingEntered(sender)
    }
    let point = flutterLogicalPoint(for: sender)
    windowChannel?.invokeMethod(
      "onExternalDragUpdate",
      arguments: ["x": Double(point.x), "y": Double(point.y)]
    )
    return .copy
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    if isDragActive {
      isDragActive = false
      windowChannel?.invokeMethod("onExternalDragLeave", arguments: nil)
    }
  }

  func wantsPeriodicDraggingUpdates() -> Bool {
    return false
  }

  func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    return isDragActive || DesktopDropAndTrashHelpers.hasFileURLs(in: sender.draggingPasteboard)
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let wasActive = isDragActive
    isDragActive = false
    let uris = DesktopDropAndTrashHelpers.extractFileURIStrings(from: sender.draggingPasteboard)
    guard !uris.isEmpty else {
      if wasActive {
        windowChannel?.invokeMethod("onExternalDragLeave", arguments: nil)
      }
      return false
    }
    let point = flutterLogicalPoint(for: sender)
    windowChannel?.invokeMethod(
      "onExternalDrop",
      arguments: [
        "x": Double(point.x),
        "y": Double(point.y),
        "uris": uris,
      ]
    )
    return true
  }
}
