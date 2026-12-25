#ifndef FLUTTER_NATIVE_DIALOGS_H_
#define FLUTTER_NATIVE_DIALOGS_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include <vector>

// Tracks active `GtkFileChooserNative` dialogs so pending method-channel calls
// and native dialogs are cleaned up deterministically on app shutdown/dispose.
class NativeDialogManager {
 public:
  NativeDialogManager() = default;
  ~NativeDialogManager();

  NativeDialogManager(const NativeDialogManager&) = delete;
  NativeDialogManager& operator=(const NativeDialogManager&) = delete;

  void ShowChooser(GtkWindow* parent, FlMethodCall* method_call,
                   GtkFileChooserAction action, const gchar* title,
                   const gchar* suggested_name, gboolean multiple,
                   const gchar* initial_directory = nullptr);

  void CancelAll();

 private:
  struct DialogContext {
    NativeDialogManager* manager;
    GtkNativeDialog* dialog;
    FlMethodCall* method_call;
    gboolean multiple;
    gulong signal_id;
  };

  void RemoveContext(DialogContext* ctx);
  static void OnChooserResponse(GtkNativeDialog* dialog, gint response_id,
                                gpointer user_data);

  std::vector<DialogContext*> active_dialogs_;
};

#endif  // FLUTTER_NATIVE_DIALOGS_H_
