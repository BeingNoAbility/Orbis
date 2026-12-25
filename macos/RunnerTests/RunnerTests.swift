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
}
