#include "flutter_window.h"

#include <dwmapi.h>
#include <objbase.h>
#include <shlobj.h>
#include <shobjidl.h>

#include <cstring>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"
#include "utils.h"

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

#ifndef DWMWA_CAPTION_COLOR
#define DWMWA_CAPTION_COLOR 35
#endif

#ifndef DWMWA_TEXT_COLOR
#define DWMWA_TEXT_COLOR 36
#endif

namespace {
constexpr UINT kTrayCallbackMsg = WM_APP + 101;
constexpr UINT kTrayMenuRestore = 40001;
constexpr UINT kTrayMenuQuit = 40002;

template <typename T>
class ComPtr {
 public:
  ComPtr() = default;
  ~ComPtr() { Reset(); }

  ComPtr(const ComPtr&) = delete;
  ComPtr& operator=(const ComPtr&) = delete;

  T** Put() {
    Reset();
    return &ptr_;
  }

  T* Get() const { return ptr_; }
  T* operator->() const { return ptr_; }
  explicit operator bool() const { return ptr_ != nullptr; }

  void Reset() {
    if (ptr_ != nullptr) {
      ptr_->Release();
      ptr_ = nullptr;
    }
  }

 private:
  T* ptr_ = nullptr;
};

COLORREF RgbToColorRef(uint32_t rgb) {
  const BYTE r = static_cast<BYTE>((rgb >> 16) & 0xFF);
  const BYTE g = static_cast<BYTE>((rgb >> 8) & 0xFF);
  const BYTE b = static_cast<BYTE>(rgb & 0xFF);
  return RGB(r, g, b);
}

int64_t ReadIntArg(const flutter::EncodableMap* args, const char* key,
                   int64_t fallback) {
  if (!args) return fallback;
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return fallback;
  if (const auto* v32 = std::get_if<int32_t>(&it->second)) {
    return static_cast<int64_t>(*v32);
  }
  if (const auto* v64 = std::get_if<int64_t>(&it->second)) {
    return *v64;
  }
  return fallback;
}

bool ReadBoolArg(const flutter::EncodableMap* args, const char* key,
                 bool fallback) {
  if (!args) return fallback;
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return fallback;
  if (const auto* b = std::get_if<bool>(&it->second)) {
    return *b;
  }
  return fallback;
}

std::string ReadStringArg(const flutter::EncodableMap* args, const char* key) {
  if (!args) return "";
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return "";
  if (const auto* s = std::get_if<std::string>(&it->second)) {
    return *s;
  }
  return "";
}

std::string TrimWhitespace(const std::string& raw) {
  const size_t first = raw.find_first_not_of(" \t\r\n");
  if (first == std::string::npos) return "";
  const size_t last = raw.find_last_not_of(" \t\r\n");
  return raw.substr(first, last - first + 1);
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return L"";
  const int needed = MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (needed <= 0) return L"";
  std::wstring wide(static_cast<size_t>(needed), L'\0');
  const int written = MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), wide.data(),
      needed);
  if (written <= 0) return L"";
  return wide;
}

std::optional<std::string> ReadShellItemPath(IShellItem* item) {
  if (!item) return std::nullopt;
  PWSTR raw_path = nullptr;
  if (FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &raw_path)) || !raw_path) {
    return std::nullopt;
  }
  std::string utf8 = Utf8FromUtf16(raw_path);
  CoTaskMemFree(raw_path);
  return utf8;
}

void ApplyInitialDirectory(IFileDialog* dialog,
                           const std::string& initial_directory) {
  if (!dialog || initial_directory.empty() ||
      initial_directory.find('\0') != std::string::npos ||
      initial_directory.find_first_not_of(" \t\r\n") == std::string::npos) {
    return;
  }
  std::wstring wdir = Utf8ToWide(initial_directory);
  if (wdir.empty()) return;
  for (wchar_t& ch : wdir) {
    if (ch == L'/') ch = L'\\';
  }
  // Canonicalize relative paths, `.`/`..` segments, and duplicate interior
  // separators so SHCreateItemFromParsingName succeeds on any valid Win32 path.
  const DWORD full_len = GetFullPathNameW(wdir.c_str(), 0, nullptr, nullptr);
  if (full_len == 0) return;
  std::wstring full(static_cast<size_t>(full_len), L'\0');
  const DWORD written =
      GetFullPathNameW(wdir.c_str(), full_len, full.data(), nullptr);
  if (written == 0 || written >= full_len) return;
  full.resize(static_cast<size_t>(written));
  const DWORD attrs = GetFileAttributesW(full.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES ||
      (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
    return;
  }
  ComPtr<IShellItem> folder;
  if (SUCCEEDED(SHCreateItemFromParsingName(full.c_str(), nullptr,
                                            IID_PPV_ARGS(folder.Put()))) &&
      folder) {
    dialog->SetFolder(folder.Get());
  }
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {
  external_drop_controller_.Detach();
  RemoveTrayIcon();
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  taskbar_created_msg_ = RegisterWindowMessageW(L"TaskbarCreated");

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  SetupWindowChannel();
  external_drop_controller_.Attach(
      GetHandle(), flutter_controller_->view()->GetNativeWindow(),
      window_channel_.get());

  flutter_controller_->engine()->SetNextFrameCallback([this]() {
    this->Show();
  });

  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetupWindowChannel() {
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.orbis.orbis/window_control",
          &flutter::StandardMethodCodec::GetInstance());

  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());

        if (call.method_name() == "setCloseToTray") {
          const bool enabled = ReadBoolArg(args, "enabled", false);
          close_to_tray_ = enabled;
          if (enabled) {
            AddTrayIcon();
          } else {
            RemoveTrayIcon();
          }
          result->Success();
        } else if (call.method_name() == "setTrayLabels") {
          const std::string show_label = ReadStringArg(args, "showLabel");
          const std::string quit_label = ReadStringArg(args, "quitLabel");
          SetTrayLabels(show_label, quit_label);
          result->Success();
        } else if (call.method_name() == "setFullscreen") {
          const bool enabled = ReadBoolArg(args, "enabled", false);
          SetFullscreen(enabled);
          result->Success();
        } else if (call.method_name() == "setTitleBarAppearance") {
          const bool is_dark = ReadBoolArg(args, "isDark", false);
          const uint32_t caption_rgb = static_cast<uint32_t>(
              ReadIntArg(args, "captionColorRgb", is_dark ? 0x151B28 : 0xF2F6FC));
          const uint32_t text_rgb = static_cast<uint32_t>(
              ReadIntArg(args, "textColorRgb", is_dark ? 0xF0F4FA : 0x161E2E));
          SetTitleBarAppearance(is_dark, caption_rgb, text_rgb);
          result->Success();
        } else if (call.method_name() == "openWithNativeApp") {
          const std::string path = ReadStringArg(args, "path");
          result->Success(flutter::EncodableValue(OpenWithNativeApp(path)));
        } else if (call.method_name() == "revealInFileManager") {
          const std::string path = ReadStringArg(args, "path");
          result->Success(flutter::EncodableValue(RevealInFileManager(path)));
        } else if (call.method_name() == "pickSaveFile") {
          const std::string name = ReadStringArg(args, "suggestedName");
          const std::string title = ReadStringArg(args, "title");
          const std::string initial_dir =
              ReadStringArg(args, "initialDirectory");
          auto chosen = PickSaveFile(name, title, initial_dir);
          if (chosen.has_value()) {
            result->Success(flutter::EncodableValue(*chosen));
          } else {
            result->Success();
          }
        } else if (call.method_name() == "pickOpenFiles") {
          const std::string title = ReadStringArg(args, "title");
          const bool allow_multiple = ReadBoolArg(args, "allowMultiple", true);
          const auto chosen = PickOpenFiles(title, allow_multiple);
          flutter::EncodableList list;
          list.reserve(chosen.size());
          for (const auto& path : chosen) {
            list.emplace_back(path);
          }
          result->Success(flutter::EncodableValue(list));
        } else if (call.method_name() == "pickDirectory") {
          const std::string title = ReadStringArg(args, "title");
          const std::string initial_dir =
              ReadStringArg(args, "initialDirectory");
          auto chosen = PickDirectory(title, initial_dir);
          if (chosen.has_value()) {
            result->Success(flutter::EncodableValue(*chosen));
          } else {
            result->Success();
          }
        } else if (call.method_name() == "moveToTrash") {
          const TrashOperationResult trash_result =
              HandleMoveToTrashArgs(args);
          if (trash_result.ok) {
            result->Success();
          } else {
            result->Error(trash_result.error_code, trash_result.error_message);
          }
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::SetTitleBarAppearance(bool is_dark, uint32_t caption_rgb,
                                          uint32_t text_rgb) {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  SetCustomTitleBarTheme(true);
  const BOOL dark_value = is_dark ? TRUE : FALSE;
  DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark_value,
                        sizeof(dark_value));
  const COLORREF caption_color = RgbToColorRef(caption_rgb);
  DwmSetWindowAttribute(hwnd, DWMWA_CAPTION_COLOR, &caption_color,
                        sizeof(caption_color));
  const COLORREF text_color = RgbToColorRef(text_rgb);
  DwmSetWindowAttribute(hwnd, DWMWA_TEXT_COLOR, &text_color,
                        sizeof(text_color));
}

void FlutterWindow::SetTrayLabels(const std::string& show_label,
                                  const std::string& quit_label) {
  const std::string trimmed_show = TrimWhitespace(show_label);
  const std::string trimmed_quit = TrimWhitespace(quit_label);
  std::wstring wshow = trimmed_show.empty() ? L"" : Utf8ToWide(trimmed_show);
  std::wstring wquit = trimmed_quit.empty() ? L"" : Utf8ToWide(trimmed_quit);
  tray_show_label_ = wshow.empty() ? L"Open Orbis" : std::move(wshow);
  tray_quit_label_ = wquit.empty() ? L"Quit Orbis" : std::move(wquit);
}

void FlutterWindow::AddTrayIcon() {
  if (tray_icon_added_) return;
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  tray_data_ = {};
  tray_data_.cbSize = sizeof(NOTIFYICONDATAW);
  tray_data_.hWnd = hwnd;
  tray_data_.uID = 1;
  tray_data_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  tray_data_.uCallbackMessage = kTrayCallbackMsg;
  tray_data_.hIcon =
      LoadIcon(GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON));
  wcscpy_s(tray_data_.szTip, L"Orbis");
  if (Shell_NotifyIconW(NIM_ADD, &tray_data_)) {
    tray_icon_added_ = true;
  }
}

void FlutterWindow::RemoveTrayIcon() {
  if (!tray_icon_added_) return;
  Shell_NotifyIconW(NIM_DELETE, &tray_data_);
  tray_icon_added_ = false;
}

void FlutterWindow::RestoreFromTray() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  ShowWindow(hwnd, SW_SHOW);
  ShowWindow(hwnd, SW_RESTORE);
  SetForegroundWindow(hwnd);
}

void FlutterWindow::ShowTrayContextMenu() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  POINT pt{};
  GetCursorPos(&pt);
  HMENU menu = CreatePopupMenu();
  if (!menu) return;
  AppendMenuW(menu, MF_STRING, kTrayMenuRestore, tray_show_label_.c_str());
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kTrayMenuQuit, tray_quit_label_.c_str());
  SetForegroundWindow(hwnd);
  TrackPopupMenu(menu, TPM_BOTTOMALIGN | TPM_LEFTALIGN, pt.x, pt.y, 0, hwnd,
                 nullptr);
  PostMessage(hwnd, WM_NULL, 0, 0);
  DestroyMenu(menu);
}

bool FlutterWindow::OpenWithNativeApp(const std::string& path) {
  if (path.empty() || path.find('\0') != std::string::npos) return false;
  const std::wstring wpath = Utf8ToWide(path);
  if (wpath.empty()) return false;
  if (GetFileAttributesW(wpath.c_str()) == INVALID_FILE_ATTRIBUTES) {
    return false;
  }
  const HINSTANCE res = ShellExecuteW(GetHandle(), L"open", wpath.c_str(),
                                      nullptr, nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(res) > 32;
}

bool FlutterWindow::RevealInFileManager(const std::string& path) {
  if (path.empty() || path.find('\0') != std::string::npos) return false;
  const std::wstring wpath = Utf8ToWide(path);
  if (wpath.empty()) return false;
  if (GetFileAttributesW(wpath.c_str()) == INVALID_FILE_ATTRIBUTES) {
    return false;
  }
  PIDLIST_ABSOLUTE pidl = ILCreateFromPathW(wpath.c_str());
  if (pidl != nullptr) {
    const HRESULT hr = SHOpenFolderAndSelectItems(pidl, 0, nullptr, 0);
    ILFree(pidl);
    if (SUCCEEDED(hr)) return true;
  }
  const HINSTANCE res = ShellExecuteW(GetHandle(), L"open", wpath.c_str(),
                                      nullptr, nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(res) > 32;
}

std::optional<std::string> FlutterWindow::PickSaveFile(
    const std::string& suggested_name, const std::string& title,
    const std::string& initial_directory) {
  ComPtr<IFileSaveDialog> dialog;
  const HRESULT hr = CoCreateInstance(CLSID_FileSaveDialog, nullptr,
                                      CLSCTX_INPROC_SERVER,
                                      IID_PPV_ARGS(dialog.Put()));
  if (FAILED(hr) || !dialog) return std::nullopt;

  if (!title.empty()) {
    const std::wstring wtitle = Utf8ToWide(title);
    dialog->SetTitle(wtitle.c_str());
  }
  ApplyInitialDirectory(dialog.Get(), initial_directory);
  if (!suggested_name.empty()) {
    const std::wstring wname = Utf8ToWide(suggested_name);
    dialog->SetFileName(wname.c_str());
  }
  std::optional<std::string> result;
  if (SUCCEEDED(dialog->Show(GetHandle()))) {
    ComPtr<IShellItem> item;
    if (SUCCEEDED(dialog->GetResult(item.Put())) && item) {
      result = ReadShellItemPath(item.Get());
    }
  }
  return result;
}

std::vector<std::string> FlutterWindow::PickOpenFiles(const std::string& title,
                                                      bool allow_multiple) {
  std::vector<std::string> results;
  ComPtr<IFileOpenDialog> dialog;
  const HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                      CLSCTX_INPROC_SERVER,
                                      IID_PPV_ARGS(dialog.Put()));
  if (FAILED(hr) || !dialog) return results;

  DWORD options = 0;
  if (SUCCEEDED(dialog->GetOptions(&options))) {
    DWORD next = options | FOS_FORCEFILESYSTEM | FOS_FILEMUSTEXIST;
    if (allow_multiple) {
      next |= FOS_ALLOWMULTISELECT;
    }
    dialog->SetOptions(next);
  }
  if (!title.empty()) {
    const std::wstring wtitle = Utf8ToWide(title);
    dialog->SetTitle(wtitle.c_str());
  }
  if (SUCCEEDED(dialog->Show(GetHandle()))) {
    ComPtr<IShellItemArray> items;
    if (SUCCEEDED(dialog->GetResults(items.Put())) && items) {
      DWORD count = 0;
      if (SUCCEEDED(items->GetCount(&count))) {
        results.reserve(count);
        for (DWORD i = 0; i < count; ++i) {
          ComPtr<IShellItem> item;
          if (SUCCEEDED(items->GetItemAt(i, item.Put())) && item) {
            if (auto path = ReadShellItemPath(item.Get()); path.has_value()) {
              results.push_back(std::move(*path));
            }
          }
        }
      }
    }
  }
  return results;
}

std::optional<std::string> FlutterWindow::PickDirectory(
    const std::string& title, const std::string& initial_directory) {
  ComPtr<IFileOpenDialog> dialog;
  const HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                      CLSCTX_INPROC_SERVER,
                                      IID_PPV_ARGS(dialog.Put()));
  if (FAILED(hr) || !dialog) return std::nullopt;

  DWORD options = 0;
  if (SUCCEEDED(dialog->GetOptions(&options))) {
    dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM);
  }
  if (!title.empty()) {
    const std::wstring wtitle = Utf8ToWide(title);
    dialog->SetTitle(wtitle.c_str());
  }
  ApplyInitialDirectory(dialog.Get(), initial_directory);
  std::optional<std::string> result;
  if (SUCCEEDED(dialog->Show(GetHandle()))) {
    ComPtr<IShellItem> item;
    if (SUCCEEDED(dialog->GetResult(item.Put())) && item) {
      result = ReadShellItemPath(item.Get());
    }
  }
  return result;
}

void FlutterWindow::SetFullscreen(bool enabled) {
  HWND hwnd = GetHandle();
  if (!hwnd || is_fullscreen_ == enabled) return;
  if (enabled) {
    const LONG prev_style = GetWindowLong(hwnd, GWL_STYLE);
    WINDOWPLACEMENT prev_placement{sizeof(WINDOWPLACEMENT)};
    MONITORINFO mi{sizeof(MONITORINFO)};
    if (GetWindowPlacement(hwnd, &prev_placement) &&
        GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTOPRIMARY),
                       &mi)) {
      saved_style_ = prev_style;
      saved_placement_ = prev_placement;
      SetWindowLong(hwnd, GWL_STYLE, saved_style_ & ~WS_OVERLAPPEDWINDOW);
      SetWindowPos(hwnd, HWND_TOP, mi.rcMonitor.left, mi.rcMonitor.top,
                   mi.rcMonitor.right - mi.rcMonitor.left,
                   mi.rcMonitor.bottom - mi.rcMonitor.top,
                   SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
      is_fullscreen_ = true;
    }
  } else {
    SetWindowLong(hwnd, GWL_STYLE, saved_style_);
    SetWindowPlacement(hwnd, &saved_placement_);
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                     SWP_FRAMECHANGED);
    is_fullscreen_ = false;
  }
}

void FlutterWindow::OnDestroy() {
  external_drop_controller_.Detach();
  RemoveTrayIcon();
  if (window_channel_) {
    window_channel_->SetMethodCallHandler(nullptr);
    window_channel_ = nullptr;
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (taskbar_created_msg_ != 0 && message == taskbar_created_msg_) {
    if (close_to_tray_) {
      tray_icon_added_ = false;
      AddTrayIcon();
    }
    return 0;
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
    case WM_CLOSE:
      if (close_to_tray_) {
        AddTrayIcon();
        if (tray_icon_added_) {
          ShowWindow(hwnd, SW_HIDE);
        } else {
          ShowWindow(hwnd, SW_MINIMIZE);
        }
        return 0;
      }
      break;
    case kTrayCallbackMsg:
      if (LOWORD(lparam) == WM_LBUTTONUP ||
          LOWORD(lparam) == WM_LBUTTONDBLCLK) {
        RestoreFromTray();
      } else if (LOWORD(lparam) == WM_RBUTTONUP ||
                 LOWORD(lparam) == WM_CONTEXTMENU) {
        ShowTrayContextMenu();
      }
      return 0;
    case WM_COMMAND:
      if (LOWORD(wparam) == kTrayMenuRestore) {
        RestoreFromTray();
        return 0;
      } else if (LOWORD(wparam) == kTrayMenuQuit) {
        close_to_tray_ = false;
        RemoveTrayIcon();
        DestroyWindow(hwnd);
        return 0;
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
