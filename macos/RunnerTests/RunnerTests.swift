import Cocoa
import Foundation
import Testing
@testable import orbis

struct RunnerTests {
  @Test func sanitizeTrayLabelTrimsAndFallsBackOnBlankOrControlInput() {
    #expect(
      WindowControlHelpers.sanitizeTrayLabel(nil, fallback: "Open Orbis") == "Open Orbis"
    )
    #expect(
      WindowControlHelpers.sanitizeTrayLabel("   \t\n  ", fallback: "Quit Orbis") == "Quit Orbis"
    )
    #expect(
      WindowControlHelpers.sanitizeTrayLabel("\u{0000}\u{001F}\u{007F}", fallback: "Open Orbis")
        == "Open Orbis"
    )
    #expect(
      WindowControlHelpers.sanitizeTrayLabel("  Show\u{0007} Orbis \n", fallback: "Open Orbis")
        == "Show Orbis"
    )
  }

  @Test func sanitizeTrayLabelPreservesLocalizedUnicodeText() {
    #expect(
      WindowControlHelpers.sanitizeTrayLabel("  显示 Orbis  ", fallback: "Open Orbis")
        == "显示 Orbis"
    )
    #expect(
      WindowControlHelpers.sanitizeTrayLabel("退出 Orbis", fallback: "Quit Orbis")
        == "退出 Orbis"
    )
  }

  @Test func expandTildePathHandlesHomeRelativeAndBlankInputs() {
    #expect(WindowControlHelpers.expandTildePath(nil) == nil)
    #expect(WindowControlHelpers.expandTildePath("   ") == nil)

    let expandedHome = WindowControlHelpers.expandTildePath("~")
    #expect(expandedHome == NSHomeDirectory())

    let expandedSubdir = WindowControlHelpers.expandTildePath("  ~/Downloads  ")
    #expect(expandedSubdir == (NSHomeDirectory() as NSString).appendingPathComponent("Downloads"))

    let absolute = WindowControlHelpers.expandTildePath("/tmp/orbis")
    #expect(absolute == "/tmp/orbis")
  }

  @Test func resolveInitialDirectoryURLValidatesExistingDirectoryOnly() throws {
    let fm = FileManager.default
    let tempDir = fm.temporaryDirectory.appendingPathComponent(
      "orbis_runner_tests_\(UUID().uuidString)",
      isDirectory: true
    )
    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempDir) }

    let fileURL = tempDir.appendingPathComponent("sample.txt")
    try Data("hello".utf8).write(to: fileURL)

    let resolvedDir = WindowControlHelpers.resolveInitialDirectoryURL(tempDir.path)
    #expect(resolvedDir?.standardizedFileURL == tempDir.standardizedFileURL)
    #expect(WindowControlHelpers.resolveInitialDirectoryURL(fileURL.path) == nil)
    #expect(
      WindowControlHelpers.resolveInitialDirectoryURL(
        tempDir.appendingPathComponent("does_not_exist").path
      ) == nil
    )
    #expect(WindowControlHelpers.resolveInitialDirectoryURL("   ") == nil)
  }

  @Test func validateTrashPathsRejectsInvalidInputsAndAcceptsValidPaths() {
    if case .failure(let err) = DesktopDropAndTrashHelpers.validateTrashPaths(from: nil) {
      #expect(err.code == "INVALID_ARGS")
    } else {
      Issue.record("Expected nil args to fail with INVALID_ARGS")
    }

    if case .failure(let err) = DesktopDropAndTrashHelpers.validateTrashPaths(
      from: ["paths": [String]()]
    ) {
      #expect(err.code == "INVALID_ARGS")
    } else {
      Issue.record("Expected empty paths list to fail with INVALID_ARGS")
    }

    if case .failure(let err) = DesktopDropAndTrashHelpers.validateTrashPaths(
      from: ["paths": ["/tmp/ok.txt", ""]]
    ) {
      #expect(err.code == "INVALID_ARGS")
    } else {
      Issue.record("Expected blank path element to fail with INVALID_ARGS")
    }

    if case .failure(let err) = DesktopDropAndTrashHelpers.validateTrashPaths(
      from: ["paths": ["/tmp/bad\0name"]]
    ) {
      #expect(err.code == "INVALID_ARGS")
    } else {
      Issue.record("Expected NUL path element to fail with INVALID_ARGS")
    }

    if case .success(let paths) = DesktopDropAndTrashHelpers.validateTrashPaths(
      from: ["paths": ["/tmp/one.txt", "/tmp/two.mp4"]]
    ) {
      #expect(paths == ["/tmp/one.txt", "/tmp/two.mp4"])
    } else {
      Issue.record("Expected valid paths list to succeed")
    }
  }

  @Test func classifyTrashErrorMapsUnsupportedVolumesToTrashUnavailable() {
    let unsupported = NSError(
      domain: NSCocoaErrorDomain,
      code: NSFeatureUnsupportedError,
      userInfo: [NSLocalizedDescriptionKey: "Volume does not support Trash"]
    )
    let classifiedUnsupported = DesktopDropAndTrashHelpers.classifyTrashError(unsupported)
    #expect(classifiedUnsupported.code == "TRASH_UNAVAILABLE")

    let posixUnderlying = NSError(
      domain: NSPOSIXErrorDomain,
      code: Int(ENOTSUP),
      userInfo: nil
    )
    let wrapped = NSError(
      domain: NSCocoaErrorDomain,
      code: NSFileWriteUnknownError,
      userInfo: [NSUnderlyingErrorKey: posixUnderlying]
    )
    #expect(DesktopDropAndTrashHelpers.classifyTrashError(wrapped).code == "TRASH_UNAVAILABLE")

    let missing = NSError(
      domain: NSCocoaErrorDomain,
      code: NSFileNoSuchFileError,
      userInfo: [NSLocalizedDescriptionKey: "No such file"]
    )
    #expect(DesktopDropAndTrashHelpers.classifyTrashError(missing).code == "TRASH_FAILED")
  }

  @Test func handleMoveToTrashPropagatesSuccessAndFailClosedErrors() {
    var trashedPaths: [String] = []
    let okResult = DesktopDropAndTrashHelpers.handleMoveToTrash(
      args: ["paths": ["/tmp/a.txt", "/tmp/b.txt"]],
      trashItem: { url in
        trashedPaths.append(url.path)
      }
    )
    if case .failure(let err) = okResult {
      Issue.record("Expected trash handler to succeed, got \(err.code)")
    }
    #expect(trashedPaths == ["/tmp/a.txt", "/tmp/b.txt"])

    let unavailableResult = DesktopDropAndTrashHelpers.handleMoveToTrash(
      args: ["paths": ["/Volumes/USB/file.bin"]],
      trashItem: { _ in
        throw NSError(
          domain: NSCocoaErrorDomain,
          code: NSFeatureUnsupportedError,
          userInfo: [NSLocalizedDescriptionKey: "Trash unavailable on volume"]
        )
      }
    )
    if case .failure(let err) = unavailableResult {
      #expect(err.code == "TRASH_UNAVAILABLE")
      #expect(err.flutterError.code == "TRASH_UNAVAILABLE")
    } else {
      Issue.record("Expected TRASH_UNAVAILABLE failure")
    }
  }

  @Test func convertToFlutterLogicalPointFlipsUnflippedAppKitCoordinates() {
    let bounds = NSRect(x: 0, y: 0, width: 1280, height: 720)
    let unflipped = DesktopDropAndTrashHelpers.convertToFlutterLogicalPoint(
      viewPoint: NSPoint(x: 320, y: 600),
      viewBounds: bounds,
      isFlipped: false
    )
    #expect(unflipped.x == 320)
    #expect(unflipped.y == 120)

    let flipped = DesktopDropAndTrashHelpers.convertToFlutterLogicalPoint(
      viewPoint: NSPoint(x: 320, y: 600),
      viewBounds: bounds,
      isFlipped: true
    )
    #expect(flipped.x == 320)
    #expect(flipped.y == 600)
  }

  @Test func extractFileURIStringsFiltersNonFileURLsAndPreservesEncoding() {
    let localFile = URL(fileURLWithPath: "/tmp/My Video 电影.mp4")
    let remoteURL = URL(string: "https://example.com/file.mp4")!
    let smbURL = URL(string: "smb://nas.local/share/movie.mkv")!

    let uris = DesktopDropAndTrashHelpers.extractFileURIStrings(
      from: [localFile, remoteURL, smbURL]
    )
    #expect(uris.count == 1)
    #expect(uris[0].hasPrefix("file:///tmp/My%20Video%20"))
    #expect(uris[0].hasSuffix(".mp4"))
  }
}
