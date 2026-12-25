#ifndef RUNNER_OS_SHELL_DROP_TRASH_H_
#define RUNNER_OS_SHELL_DROP_TRASH_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <string>
#include <vector>

struct TrashOperationResult {
  bool ok = false;
  std::string error_code;
  std::string error_message;
};

// Moves all specified local paths to the Windows Recycle Bin strictly
// fail-closed via IFileOperation + FOFX_RECYCLEONDELETE. Never silently
// permanently deletes files on volumes lacking a Recycle Bin.
TrashOperationResult MovePathsToRecycleBin(
    const std::vector<std::string>& paths);

// Validates `args` (`{"paths": List<String>}`) and executes
// MovePathsToRecycleBin.
TrashOperationResult HandleMoveToTrashArgs(const flutter::EncodableMap* args);

// Converts a Win32 filesystem path (drive or UNC, with or without `\\?\`)
// to a UTF-8 percent-encoded RFC 8089 `file://` URI string.
std::string WindowsPathToFileUri(const std::string& utf8_path);

// Manages COM IDropTarget registration and UIPI filters for OS External
// Drag-In on a Flutter Windows view HWND.
class WindowsExternalDropController {
 public:
  WindowsExternalDropController();
  ~WindowsExternalDropController();

  WindowsExternalDropController(const WindowsExternalDropController&) = delete;
  WindowsExternalDropController& operator=(
      const WindowsExternalDropController&) = delete;

  bool Attach(HWND top_level_hwnd, HWND flutter_view_hwnd,
              flutter::MethodChannel<flutter::EncodableValue>* channel);
  void Detach();

 private:
  class DropTargetImpl;
  HWND registered_hwnd_ = nullptr;
  DropTargetImpl* drop_target_ = nullptr;
};

#endif  // RUNNER_OS_SHELL_DROP_TRASH_H_
