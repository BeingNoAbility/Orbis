#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <cstdint>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "os_shell_drop_trash.h"
#include "win32_window.h"

// A window that hosts the Flutter view plus native Windows DWM title bar,
// system-tray & fullscreen controls.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void SetupWindowChannel();
  void AddTrayIcon();
  void RemoveTrayIcon();
  void ShowTrayContextMenu();
  void RestoreFromTray();
  void SetTrayLabels(const std::string& show_label,
                     const std::string& quit_label);
  void SetFullscreen(bool enabled);
  void SetTitleBarAppearance(bool is_dark, uint32_t caption_rgb,
                             uint32_t text_rgb);
  bool OpenWithNativeApp(const std::string& path);
  bool RevealInFileManager(const std::string& path);
  std::optional<std::string> PickSaveFile(
      const std::string& suggested_name, const std::string& title,
      const std::string& initial_directory = "");
  std::vector<std::string> PickOpenFiles(const std::string& title,
                                         bool allow_multiple);
  std::optional<std::string> PickDirectory(
      const std::string& title, const std::string& initial_directory = "");

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;
  WindowsExternalDropController external_drop_controller_;

  bool close_to_tray_ = false;
  bool tray_icon_added_ = false;
  bool is_fullscreen_ = false;
  UINT taskbar_created_msg_ = 0;
  std::wstring tray_show_label_ = L"Open Orbis";
  std::wstring tray_quit_label_ = L"Quit Orbis";
  NOTIFYICONDATAW tray_data_{};
  WINDOWPLACEMENT saved_placement_{sizeof(WINDOWPLACEMENT)};
  LONG saved_style_ = 0;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
