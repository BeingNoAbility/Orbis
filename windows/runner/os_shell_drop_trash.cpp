#include "os_shell_drop_trash.h"

#include <flutter_windows.h>
#include <ole2.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>

#include <atomic>
#include <cstdio>
#include <memory>
#include <string>
#include <utility>
#include <variant>
#include <vector>

#include "utils.h"

#ifndef FOFX_RECYCLEONDELETE
#define FOFX_RECYCLEONDELETE 0x00080000
#endif

#ifndef FOFX_EARLYFAILURE
#define FOFX_EARLYFAILURE 0x00100000
#endif

#ifndef FOFX_ADDUNDORECORD
#define FOFX_ADDUNDORECORD 0x20000000
#endif

namespace {

constexpr UINT kWmCopyGlobalData = 0x0049;

// Copy Engine Recycle Bin HRESULT codes (sherrors.h, FACILITY_SHELL 0x27).
constexpr HRESULT kCopyEngineRecycleForceNuke =
    static_cast<HRESULT>(0x80270036L);
constexpr HRESULT kCopyEngineRecycleSizeTooBig =
    static_cast<HRESULT>(0x80270037L);
constexpr HRESULT kCopyEngineRecyclePathTooLong =
    static_cast<HRESULT>(0x80270038L);
constexpr HRESULT kCopyEngineRecycleBinCorrupted =
    static_cast<HRESULT>(0x80270039L);
constexpr HRESULT kCopyEngineRecycleBinNotFound =
    static_cast<HRESULT>(0x8027003AL);

template <typename T>
class ComPtr {
 public:
  ComPtr() = default;
  ~ComPtr() { Reset(); }

  ComPtr(const ComPtr&) = delete;
  ComPtr& operator=(const ComPtr&) = delete;

  ComPtr(ComPtr&& other) noexcept : ptr_(other.ptr_) { other.ptr_ = nullptr; }

  ComPtr& operator=(ComPtr&& other) noexcept {
    if (this != &other) {
      Reset();
      ptr_ = other.ptr_;
      other.ptr_ = nullptr;
    }
    return *this;
  }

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

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return L"";
  }
  const int needed = ::MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (needed <= 0) {
    return L"";
  }
  std::wstring wide(static_cast<size_t>(needed), L'\0');
  const int written = ::MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), wide.data(),
      needed);
  if (written <= 0) {
    return L"";
  }
  return wide;
}

std::wstring NormalizeWin32Path(const std::string& utf8_path) {
  std::wstring wide = Utf8ToWide(utf8_path);
  if (wide.empty()) {
    return L"";
  }
  for (wchar_t& ch : wide) {
    if (ch == L'/') {
      ch = L'\\';
    }
  }
  const DWORD full_len = ::GetFullPathNameW(wide.c_str(), 0, nullptr, nullptr);
  if (full_len == 0) {
    return wide;
  }
  std::wstring full(static_cast<size_t>(full_len), L'\0');
  const DWORD written =
      ::GetFullPathNameW(wide.c_str(), full_len, full.data(), nullptr);
  if (written == 0 || written >= full_len) {
    return wide;
  }
  full.resize(static_cast<size_t>(written));
  return full;
}

bool IsTrashUnavailableHResult(HRESULT hr) {
  return hr == kCopyEngineRecycleForceNuke ||
         hr == kCopyEngineRecycleSizeTooBig ||
         hr == kCopyEngineRecyclePathTooLong ||
         hr == kCopyEngineRecycleBinCorrupted ||
         hr == kCopyEngineRecycleBinNotFound || hr == E_NOTIMPL ||
         hr == HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED);
}

std::string FormatHResultMessage(const char* prefix, HRESULT hr) {
  char buf[160];
  std::snprintf(buf, sizeof(buf), "%s (HRESULT 0x%08lX).", prefix,
                static_cast<unsigned long>(hr));
  return std::string(buf);
}

bool IsAsciiAlpha(char ch) {
  return (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z');
}

bool IsUriUnreserved(unsigned char byte) {
  return (byte >= 'A' && byte <= 'Z') || (byte >= 'a' && byte <= 'z') ||
         (byte >= '0' && byte <= '9') || byte == '-' || byte == '.' ||
         byte == '_' || byte == '~';
}

std::string PercentEncodeUriSegment(const std::string& input,
                                    bool allow_slash) {
  static constexpr char kHexDigits[] = "0123456789ABCDEF";
  std::string out;
  out.reserve(input.size() + 16);
  for (char raw_ch : input) {
    const unsigned char byte = static_cast<unsigned char>(raw_ch);
    if (IsUriUnreserved(byte) || (allow_slash && byte == '/')) {
      out.push_back(raw_ch);
    } else {
      out.push_back('%');
      out.push_back(kHexDigits[(byte >> 4) & 0x0F]);
      out.push_back(kHexDigits[byte & 0x0F]);
    }
  }
  return out;
}

void EnableDropUipiFilter(HWND hwnd) {
  if (hwnd == nullptr) {
    return;
  }
  ::ChangeWindowMessageFilterEx(hwnd, WM_DROPFILES, MSGFLT_ALLOW, nullptr);
  ::ChangeWindowMessageFilterEx(hwnd, WM_COPYDATA, MSGFLT_ALLOW, nullptr);
  ::ChangeWindowMessageFilterEx(hwnd, kWmCopyGlobalData, MSGFLT_ALLOW, nullptr);
}

DWORD ChooseDropEffect(DWORD allowed_effects) {
  if ((allowed_effects & DROPEFFECT_COPY) != 0) {
    return DROPEFFECT_COPY;
  }
  if ((allowed_effects & DROPEFFECT_LINK) != 0) {
    return DROPEFFECT_LINK;
  }
  if ((allowed_effects & DROPEFFECT_MOVE) != 0) {
    return DROPEFFECT_MOVE;
  }
  return DROPEFFECT_NONE;
}

class TrashProgressSink final : public IFileOperationProgressSink {
 public:
  TrashProgressSink() = default;
  ~TrashProgressSink() = default;

  HRESULT first_delete_error() const { return first_delete_error_; }

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void** ppv_object) override {
    if (ppv_object == nullptr) {
      return E_POINTER;
    }
    if (IsEqualIID(riid, IID_IUnknown) ||
        IsEqualIID(riid, IID_IFileOperationProgressSink)) {
      *ppv_object = static_cast<IFileOperationProgressSink*>(this);
      AddRef();
      return S_OK;
    }
    *ppv_object = nullptr;
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override { return ++ref_count_; }

  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG next = --ref_count_;
    if (next == 0) {
      delete this;
    }
    return next;
  }

  HRESULT STDMETHODCALLTYPE StartOperations() override { return S_OK; }

  HRESULT STDMETHODCALLTYPE FinishOperations(HRESULT /*hrResult*/) override {
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE PreRenameItem(DWORD /*dwFlags*/,
                                          IShellItem* /*psiItem*/,
                                          LPCWSTR /*pszNewName*/) override {
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE
  PostRenameItem(DWORD /*dwFlags*/, IShellItem* /*psiItem*/,
                 LPCWSTR /*pszNewName*/, HRESULT /*hrRename*/,
                 IShellItem* /*psiNewlyCreated*/) override {
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE
  PreMoveItem(DWORD /*dwFlags*/, IShellItem* /*psiItem*/,
              IShellItem* /*psiDestinationFolder*/,
              LPCWSTR /*pszNewName*/) override {
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE PostMoveItem(
      DWORD /*dwFlags*/, IShellItem* /*psiItem*/,
      IShellItem* /*psiDestinationFolder*/, LPCWSTR /*pszNewName*/,
      HRESULT /*hrMove*/, IShellItem* /*psiNewlyCreated*/) override {
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE
  PreCopyItem(DWORD /*dwFlags*/, IShellItem* /*psiItem*/,
              IShellItem* /*psiDestinationFolder*/,
              LPCWSTR /*pszNewName*/) override {
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE PostCopyItem(
      DWORD /*dwFlags*/, IShellItem* /*psiItem*/,
      IShellItem* /*psiDestinationFolder*/, LPCWSTR /*pszNewName*/,
      HRESULT /*hrCopy*/, IShellItem* /*psiNewlyCreated*/) override {
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE PreDeleteItem(DWORD /*dwFlags*/,
                                          IShellItem* /*psiItem*/) override {
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE
  PostDeleteItem(DWORD /*dwFlags*/, IShellItem* /*psiItem*/, HRESULT hrDelete,
                 IShellItem* /*psiNewlyCreated*/) override {
    if (FAILED(hrDelete) && SUCCEEDED(first_delete_error_)) {
      first_delete_error_ = hrDelete;
    }
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE PreNewItem(DWORD /*dwFlags*/,
                                       IShellItem* /*psiDestinationFolder*/,
                                       LPCWSTR /*pszNewName*/) override {
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE PostNewItem(
      DWORD /*dwFlags*/, IShellItem* /*psiDestinationFolder*/,
      LPCWSTR /*pszNewName*/, LPCWSTR /*pszTemplateName*/,
      DWORD /*dwFileAttributes*/, HRESULT /*hrNew*/,
      IShellItem* /*psiNewItem*/) override {
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE UpdateProgress(UINT /*iWorkTotal*/,
                                           UINT /*iWorkSoFar*/) override {
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE ResetTimer() override { return S_OK; }
  HRESULT STDMETHODCALLTYPE PauseTimer() override { return S_OK; }
  HRESULT STDMETHODCALLTYPE ResumeTimer() override { return S_OK; }

 private:
  std::atomic<ULONG> ref_count_{1};
  HRESULT first_delete_error_ = S_OK;
};

}  // namespace

std::string WindowsPathToFileUri(const std::string& utf8_path) {
  if (utf8_path.empty()) {
    return "";
  }
  std::string normalized = utf8_path;
  for (char& ch : normalized) {
    if (ch == '\\') {
      ch = '/';
    }
  }

  // Strip Win32 extended-length path prefixes (`\\?\UNC\...` or `\\?\C:\...`).
  if (normalized.size() >= 8 && normalized.compare(0, 8, "//?/UNC/") == 0) {
    normalized = "//" + normalized.substr(8);
  } else if (normalized.size() >= 4 && normalized.compare(0, 4, "//?/") == 0) {
    normalized = normalized.substr(4);
  }

  // UNC path: `//server/share/path` -> `file://server/share/path`
  if (normalized.size() >= 2 && normalized[0] == '/' && normalized[1] == '/') {
    const std::string without_prefix = normalized.substr(2);
    const size_t slash_pos = without_prefix.find('/');
    if (slash_pos == std::string::npos) {
      return "file://" + PercentEncodeUriSegment(without_prefix, false);
    }
    const std::string host = without_prefix.substr(0, slash_pos);
    const std::string rest = without_prefix.substr(slash_pos);
    return "file://" + PercentEncodeUriSegment(host, false) +
           PercentEncodeUriSegment(rest, true);
  }

  // Drive path: `C:/Users/...` -> `file:///C:/Users/...`
  if (normalized.size() >= 2 && IsAsciiAlpha(normalized[0]) &&
      normalized[1] == ':') {
    std::string uri = "file:///";
    uri.push_back(normalized[0]);
    uri.push_back(':');
    uri += PercentEncodeUriSegment(normalized.substr(2), true);
    return uri;
  }

  if (normalized[0] == '/') {
    return "file://" + PercentEncodeUriSegment(normalized, true);
  }
  return "file:///" + PercentEncodeUriSegment(normalized, true);
}

TrashOperationResult MovePathsToRecycleBin(
    const std::vector<std::string>& paths) {
  if (paths.empty()) {
    return {false, "INVALID_ARGS",
            "moveToTrash requires a non-empty list of valid file paths."};
  }

  std::vector<ComPtr<IShellItem>> shell_items;
  shell_items.reserve(paths.size());
  for (const std::string& path : paths) {
    if (path.empty() || path.find('\0') != std::string::npos) {
      return {false, "INVALID_ARGS",
              "moveToTrash paths must all be non-empty strings."};
    }
    const std::wstring wpath = NormalizeWin32Path(path);
    if (wpath.empty()) {
      return {false, "INVALID_ARGS", "Failed to decode file path as UTF-8."};
    }
    ComPtr<IShellItem> item;
    const HRESULT item_hr = ::SHCreateItemFromParsingName(
        wpath.c_str(), nullptr, IID_PPV_ARGS(item.Put()));
    if (FAILED(item_hr) || !item) {
      return {false, "TRASH_FAILED",
              FormatHResultMessage("Failed to resolve item for Recycle Bin",
                                   item_hr)};
    }
    shell_items.push_back(std::move(item));
  }

  ComPtr<IFileOperation> file_op;
  const HRESULT create_hr = ::CoCreateInstance(
      CLSID_FileOperation, nullptr, CLSCTX_ALL, IID_PPV_ARGS(file_op.Put()));
  if (FAILED(create_hr) || !file_op) {
    return {false, "TRASH_FAILED",
            FormatHResultMessage("Failed to initialize Windows FileOperation",
                                 create_hr)};
  }

  // Strictly require Recycle Bin deletion (`FOFX_RECYCLEONDELETE`); never fall
  // back to permanent deletion if the volume lacks a Recycle Bin.
  const DWORD flags = FOF_ALLOWUNDO | FOFX_ADDUNDORECORD |
                      FOFX_RECYCLEONDELETE | FOF_NOCONFIRMATION | FOF_SILENT |
                      FOF_NOERRORUI | FOFX_EARLYFAILURE;
  const HRESULT flags_hr = file_op->SetOperationFlags(flags);
  if (FAILED(flags_hr)) {
    return {false, "TRASH_FAILED",
            FormatHResultMessage("Failed to configure Recycle Bin flags",
                                 flags_hr)};
  }

  auto* sink_raw = new TrashProgressSink();
  ComPtr<TrashProgressSink> sink;
  *sink.Put() = sink_raw;

  DWORD advise_cookie = 0;
  const bool advised = SUCCEEDED(file_op->Advise(sink.Get(), &advise_cookie));

  for (const auto& item : shell_items) {
    const HRESULT queue_hr = file_op->DeleteItem(item.Get(), nullptr);
    if (FAILED(queue_hr)) {
      if (advised) {
        file_op->Unadvise(advise_cookie);
      }
      return {false, "TRASH_FAILED",
              FormatHResultMessage("Failed to queue item for Recycle Bin",
                                   queue_hr)};
    }
  }

  const HRESULT perform_hr = file_op->PerformOperations();
  if (advised) {
    file_op->Unadvise(advise_cookie);
  }

  BOOL aborted = FALSE;
  file_op->GetAnyOperationsAborted(&aborted);

  const HRESULT effective_hr = FAILED(sink->first_delete_error())
                                   ? sink->first_delete_error()
                                   : perform_hr;
  if (FAILED(effective_hr)) {
    if (IsTrashUnavailableHResult(effective_hr)) {
      return {false, "TRASH_UNAVAILABLE",
              FormatHResultMessage(
                  "Recycle Bin is unavailable for this location",
                  effective_hr)};
    }
    return {false, "TRASH_FAILED",
            FormatHResultMessage("Failed to move item to Recycle Bin",
                                 effective_hr)};
  }
  if (aborted != FALSE) {
    return {false, "TRASH_FAILED", "Recycle Bin operation was aborted."};
  }

  return {true, "", ""};
}

TrashOperationResult HandleMoveToTrashArgs(const flutter::EncodableMap* args) {
  if (args == nullptr) {
    return {false, "INVALID_ARGS",
            "moveToTrash requires a map containing a non-empty paths list."};
  }
  const auto it = args->find(flutter::EncodableValue("paths"));
  if (it == args->end()) {
    return {false, "INVALID_ARGS",
            "moveToTrash requires a non-empty list of valid file paths."};
  }
  const auto* list = std::get_if<flutter::EncodableList>(&it->second);
  if (list == nullptr || list->empty()) {
    return {false, "INVALID_ARGS",
            "moveToTrash requires a non-empty list of valid file paths."};
  }

  std::vector<std::string> paths;
  paths.reserve(list->size());
  for (const flutter::EncodableValue& entry : *list) {
    const auto* path = std::get_if<std::string>(&entry);
    if (path == nullptr || path->empty() ||
        path->find('\0') != std::string::npos) {
      return {false, "INVALID_ARGS",
              "moveToTrash paths must all be non-empty strings."};
    }
    paths.push_back(*path);
  }
  return MovePathsToRecycleBin(paths);
}

class WindowsExternalDropController::DropTargetImpl final : public IDropTarget {
 public:
  DropTargetImpl(HWND hwnd,
                 flutter::MethodChannel<flutter::EncodableValue>* channel)
      : hwnd_(hwnd), channel_(channel) {}

  void Detach() {
    hwnd_ = nullptr;
    channel_ = nullptr;
    has_supported_files_ = false;
  }

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void** ppv_object) override {
    if (ppv_object == nullptr) {
      return E_POINTER;
    }
    if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, IID_IDropTarget)) {
      *ppv_object = static_cast<IDropTarget*>(this);
      AddRef();
      return S_OK;
    }
    *ppv_object = nullptr;
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override { return ++ref_count_; }

  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG next = --ref_count_;
    if (next == 0) {
      delete this;
    }
    return next;
  }

  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* pDataObj,
                                      DWORD /*grfKeyState*/, POINTL pt,
                                      DWORD* pdwEffect) override {
    if (pdwEffect == nullptr) {
      return E_INVALIDARG;
    }
    if (hwnd_ == nullptr || channel_ == nullptr || pDataObj == nullptr) {
      has_supported_files_ = false;
      *pdwEffect = DROPEFFECT_NONE;
      return S_OK;
    }

    FORMATETC fmt{static_cast<CLIPFORMAT>(CF_HDROP), nullptr, DVASPECT_CONTENT,
                  -1, TYMED_HGLOBAL};
    has_supported_files_ = (pDataObj->QueryGetData(&fmt) == S_OK);
    if (!has_supported_files_) {
      *pdwEffect = DROPEFFECT_NONE;
      return S_OK;
    }

    *pdwEffect = ChooseDropEffect(*pdwEffect);
    double x = 0.0;
    double y = 0.0;
    ToLogicalClientPoint(pt, &x, &y);
    EmitDragPoint("onExternalDragEnter", x, y);
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE DragOver(DWORD /*grfKeyState*/, POINTL pt,
                                     DWORD* pdwEffect) override {
    if (pdwEffect == nullptr) {
      return E_INVALIDARG;
    }
    if (!has_supported_files_ || hwnd_ == nullptr || channel_ == nullptr) {
      *pdwEffect = DROPEFFECT_NONE;
      return S_OK;
    }

    *pdwEffect = ChooseDropEffect(*pdwEffect);
    double x = 0.0;
    double y = 0.0;
    ToLogicalClientPoint(pt, &x, &y);
    EmitDragPoint("onExternalDragUpdate", x, y);
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE DragLeave() override {
    if (has_supported_files_) {
      has_supported_files_ = false;
      EmitDragLeave();
    }
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE Drop(IDataObject* pDataObj, DWORD /*grfKeyState*/,
                                 POINTL pt, DWORD* pdwEffect) override {
    if (pdwEffect == nullptr) {
      return E_INVALIDARG;
    }
    const bool was_supported = has_supported_files_;
    has_supported_files_ = false;
    if (!was_supported || hwnd_ == nullptr || channel_ == nullptr ||
        pDataObj == nullptr) {
      *pdwEffect = DROPEFFECT_NONE;
      return S_OK;
    }

    FORMATETC fmt{static_cast<CLIPFORMAT>(CF_HDROP), nullptr, DVASPECT_CONTENT,
                  -1, TYMED_HGLOBAL};
    STGMEDIUM stg{};
    if (FAILED(pDataObj->GetData(&fmt, &stg))) {
      EmitDragLeave();
      *pdwEffect = DROPEFFECT_NONE;
      return S_OK;
    }

    flutter::EncodableList uris;
    if (stg.tymed == TYMED_HGLOBAL && stg.hGlobal != nullptr) {
      auto hdrop = static_cast<HDROP>(stg.hGlobal);
      const UINT count = ::DragQueryFileW(hdrop, 0xFFFFFFFFU, nullptr, 0);
      uris.reserve(count);
      for (UINT i = 0; i < count; ++i) {
        const UINT len = ::DragQueryFileW(hdrop, i, nullptr, 0);
        if (len == 0) {
          continue;
        }
        std::wstring wpath(static_cast<size_t>(len) + 1, L'\0');
        const UINT copied = ::DragQueryFileW(hdrop, i, wpath.data(), len + 1);
        if (copied == 0) {
          continue;
        }
        wpath.resize(static_cast<size_t>(copied));
        const std::string utf8 = Utf8FromUtf16(wpath.c_str());
        const std::string uri = WindowsPathToFileUri(utf8);
        if (!uri.empty()) {
          uris.emplace_back(uri);
        }
      }
    }
    ::ReleaseStgMedium(&stg);

    if (uris.empty()) {
      EmitDragLeave();
      *pdwEffect = DROPEFFECT_NONE;
      return S_OK;
    }

    *pdwEffect = ChooseDropEffect(*pdwEffect);
    double x = 0.0;
    double y = 0.0;
    ToLogicalClientPoint(pt, &x, &y);
    EmitDrop(x, y, std::move(uris));
    return S_OK;
  }

 private:
  void ToLogicalClientPoint(POINTL screen_pt, double* out_x,
                            double* out_y) const {
    POINT client_pt{screen_pt.x, screen_pt.y};
    if (hwnd_ != nullptr) {
      ::ScreenToClient(hwnd_, &client_pt);
      const UINT dpi = FlutterDesktopGetDpiForHWND(hwnd_);
      const double scale = dpi > 0 ? (static_cast<double>(dpi) / 96.0) : 1.0;
      *out_x = static_cast<double>(client_pt.x) / scale;
      *out_y = static_cast<double>(client_pt.y) / scale;
    } else {
      *out_x = 0.0;
      *out_y = 0.0;
    }
  }

  void EmitDragPoint(const char* method, double x, double y) {
    if (channel_ == nullptr) {
      return;
    }
    flutter::EncodableMap payload;
    payload[flutter::EncodableValue("x")] = flutter::EncodableValue(x);
    payload[flutter::EncodableValue("y")] = flutter::EncodableValue(y);
    channel_->InvokeMethod(
        method, std::make_unique<flutter::EncodableValue>(std::move(payload)));
  }

  void EmitDragLeave() {
    if (channel_ == nullptr) {
      return;
    }
    channel_->InvokeMethod("onExternalDragLeave",
                           std::make_unique<flutter::EncodableValue>());
  }

  void EmitDrop(double x, double y, flutter::EncodableList uris) {
    if (channel_ == nullptr) {
      return;
    }
    flutter::EncodableMap payload;
    payload[flutter::EncodableValue("x")] = flutter::EncodableValue(x);
    payload[flutter::EncodableValue("y")] = flutter::EncodableValue(y);
    payload[flutter::EncodableValue("uris")] =
        flutter::EncodableValue(std::move(uris));
    channel_->InvokeMethod(
        "onExternalDrop",
        std::make_unique<flutter::EncodableValue>(std::move(payload)));
  }

  std::atomic<ULONG> ref_count_{1};
  HWND hwnd_ = nullptr;
  flutter::MethodChannel<flutter::EncodableValue>* channel_ = nullptr;
  bool has_supported_files_ = false;
};

WindowsExternalDropController::WindowsExternalDropController() = default;

WindowsExternalDropController::~WindowsExternalDropController() { Detach(); }

bool WindowsExternalDropController::Attach(
    HWND top_level_hwnd, HWND flutter_view_hwnd,
    flutter::MethodChannel<flutter::EncodableValue>* channel) {
  Detach();
  if (flutter_view_hwnd == nullptr || channel == nullptr) {
    return false;
  }

  EnableDropUipiFilter(top_level_hwnd);
  EnableDropUipiFilter(flutter_view_hwnd);

  auto* target = new DropTargetImpl(flutter_view_hwnd, channel);
  const HRESULT hr = ::RegisterDragDrop(flutter_view_hwnd, target);
  if (FAILED(hr)) {
    target->Detach();
    target->Release();
    return false;
  }

  registered_hwnd_ = flutter_view_hwnd;
  drop_target_ = target;
  return true;
}

void WindowsExternalDropController::Detach() {
  if (registered_hwnd_ != nullptr) {
    if (::IsWindow(registered_hwnd_)) {
      ::RevokeDragDrop(registered_hwnd_);
    }
    registered_hwnd_ = nullptr;
  }
  if (drop_target_ != nullptr) {
    drop_target_->Detach();
    drop_target_->Release();
    drop_target_ = nullptr;
  }
}
