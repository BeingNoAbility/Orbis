#include "native_dialogs.h"

#include <algorithm>

NativeDialogManager::~NativeDialogManager() { CancelAll(); }

void NativeDialogManager::RemoveContext(DialogContext* ctx) {
  auto it = std::find(active_dialogs_.begin(), active_dialogs_.end(), ctx);
  if (it != active_dialogs_.end()) {
    active_dialogs_.erase(it);
  }
}

void NativeDialogManager::OnChooserResponse(GtkNativeDialog* dialog,
                                            gint response_id,
                                            gpointer user_data) {
  auto* ctx = static_cast<DialogContext*>(user_data);
  if (ctx->manager != nullptr) {
    ctx->manager->RemoveContext(ctx);
  }

  g_autoptr(FlMethodResponse) response = nullptr;
  if (ctx->multiple) {
    g_autoptr(FlValue) list = fl_value_new_list();
    if (response_id == GTK_RESPONSE_ACCEPT) {
      GSList* files = gtk_file_chooser_get_filenames(GTK_FILE_CHOOSER(dialog));
      for (GSList* it = files; it != nullptr; it = it->next) {
        if (it->data != nullptr) {
          fl_value_append_take(
              list, fl_value_new_string(static_cast<const gchar*>(it->data)));
          g_free(it->data);
        }
      }
      g_slist_free(files);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(list));
  } else {
    g_autoptr(FlValue) val = nullptr;
    if (response_id == GTK_RESPONSE_ACCEPT) {
      g_autofree gchar* filename =
          gtk_file_chooser_get_filename(GTK_FILE_CHOOSER(dialog));
      if (filename != nullptr) {
        val = fl_value_new_string(filename);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(val));
  }

  g_autoptr(GError) error = nullptr;
  fl_method_call_respond(ctx->method_call, response, &error);
  g_object_unref(ctx->method_call);
  delete ctx;
  g_object_unref(dialog);
}

void NativeDialogManager::ShowChooser(GtkWindow* parent,
                                      FlMethodCall* method_call,
                                      GtkFileChooserAction action,
                                      const gchar* title,
                                      const gchar* suggested_name,
                                      gboolean multiple,
                                      const gchar* initial_directory) {
  GtkFileChooserNative* native = gtk_file_chooser_native_new(
      title != nullptr ? title : "Orbis", parent, action, nullptr, nullptr);
  if (initial_directory != nullptr && initial_directory[0] != '\0' &&
      g_file_test(initial_directory, G_FILE_TEST_IS_DIR)) {
    gtk_file_chooser_set_current_folder(GTK_FILE_CHOOSER(native),
                                        initial_directory);
  }
  if (action == GTK_FILE_CHOOSER_ACTION_SAVE && suggested_name != nullptr &&
      suggested_name[0] != '\0') {
    gtk_file_chooser_set_current_name(GTK_FILE_CHOOSER(native), suggested_name);
    gtk_file_chooser_set_do_overwrite_confirmation(GTK_FILE_CHOOSER(native),
                                                   TRUE);
  }
  if (multiple) {
    gtk_file_chooser_set_select_multiple(GTK_FILE_CHOOSER(native), TRUE);
  }

  GtkNativeDialog* base_dialog = GTK_NATIVE_DIALOG(native);
  auto* ctx = new DialogContext{
      this,
      base_dialog,
      FL_METHOD_CALL(g_object_ref(method_call)),
      multiple,
      0,
  };
  ctx->signal_id = g_signal_connect(
      base_dialog, "response", G_CALLBACK(OnChooserResponse), ctx);
  active_dialogs_.push_back(ctx);
  gtk_native_dialog_show(base_dialog);
}

void NativeDialogManager::CancelAll() {
  std::vector<DialogContext*> pending;
  pending.swap(active_dialogs_);
  for (DialogContext* ctx : pending) {
    if (ctx->signal_id != 0 &&
        g_signal_handler_is_connected(ctx->dialog, ctx->signal_id)) {
      g_signal_handler_disconnect(ctx->dialog, ctx->signal_id);
    }
    gtk_native_dialog_hide(ctx->dialog);

    g_autoptr(FlMethodResponse) response = nullptr;
    if (ctx->multiple) {
      g_autoptr(FlValue) empty = fl_value_new_list();
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(empty));
    } else {
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    }
    g_autoptr(GError) error = nullptr;
    fl_method_call_respond(ctx->method_call, response, &error);

    g_object_unref(ctx->method_call);
    g_object_unref(ctx->dialog);
    delete ctx;
  }
}
