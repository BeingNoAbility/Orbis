#include "os_shell_drop_trash.h"

#include <gio/gio.h>

#include <string>
#include <vector>

namespace {

void DisconnectSignalIfConnected(GtkWidget* widget, gulong& signal_id) {
  if (signal_id != 0) {
    if (widget != nullptr && g_signal_handler_is_connected(widget, signal_id)) {
      g_signal_handler_disconnect(widget, signal_id);
    }
    signal_id = 0;
  }
}

}  // namespace

FlMethodResponse* HandleMoveToTrash(FlValue* args) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "INVALID_ARGS",
        "moveToTrash requires a map containing a non-empty paths list.",
        nullptr));
  }

  FlValue* paths_val = fl_value_lookup_string(args, "paths");
  if (paths_val == nullptr ||
      fl_value_get_type(paths_val) != FL_VALUE_TYPE_LIST) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "INVALID_ARGS",
        "moveToTrash requires a non-empty list of valid file paths.", nullptr));
  }

  const size_t count = fl_value_get_length(paths_val);
  if (count == 0) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "INVALID_ARGS",
        "moveToTrash requires a non-empty list of valid file paths.", nullptr));
  }

  std::vector<std::string> paths;
  paths.reserve(count);
  for (size_t i = 0; i < count; ++i) {
    FlValue* item = fl_value_get_list_value(paths_val, i);
    if (item == nullptr || fl_value_get_type(item) != FL_VALUE_TYPE_STRING) {
      return FL_METHOD_RESPONSE(fl_method_error_response_new(
          "INVALID_ARGS", "moveToTrash paths must all be non-empty strings.",
          nullptr));
    }
    const gchar* raw = fl_value_get_string(item);
    if (raw == nullptr || raw[0] == '\0') {
      return FL_METHOD_RESPONSE(fl_method_error_response_new(
          "INVALID_ARGS", "moveToTrash paths must all be non-empty strings.",
          nullptr));
    }
    paths.emplace_back(raw);
  }

  for (const std::string& path : paths) {
    g_autoptr(GFile) file = g_file_new_for_path(path.c_str());
    g_autoptr(GError) err = nullptr;
    if (!g_file_trash(file, nullptr, &err)) {
      const gchar* message =
          (err != nullptr && err->message != nullptr && err->message[0] != '\0')
              ? err->message
              : "Failed to move item to Trash.";
      if (err != nullptr &&
          g_error_matches(err, G_IO_ERROR, G_IO_ERROR_NOT_SUPPORTED)) {
        return FL_METHOD_RESPONSE(
            fl_method_error_response_new("TRASH_UNAVAILABLE", message, nullptr));
      }
      return FL_METHOD_RESPONSE(
          fl_method_error_response_new("TRASH_FAILED", message, nullptr));
    }
  }

  return FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
}

LinuxExternalDropTarget::~LinuxExternalDropTarget() { Detach(); }

void LinuxExternalDropTarget::Attach(GtkWidget* widget,
                                     FlMethodChannel* channel) {
  Detach();
  if (widget == nullptr || channel == nullptr) {
    return;
  }

  widget_ = widget;
  channel_ = FL_METHOD_CHANNEL(g_object_ref(channel));
  drag_active_ = false;
  drop_pending_ = false;
  last_x_ = 0.0;
  last_y_ = 0.0;

  gchar uri_list_mime[] = "text/uri-list";
  const GtkTargetEntry drop_targets[] = {
      {uri_list_mime, 0, 0},
  };
  gtk_drag_dest_set(widget_, static_cast<GtkDestDefaults>(0), drop_targets,
                    G_N_ELEMENTS(drop_targets), GDK_ACTION_COPY);

  motion_signal_id_ =
      g_signal_connect(widget_, "drag-motion", G_CALLBACK(OnDragMotion), this);
  leave_signal_id_ =
      g_signal_connect(widget_, "drag-leave", G_CALLBACK(OnDragLeave), this);
  drop_signal_id_ =
      g_signal_connect(widget_, "drag-drop", G_CALLBACK(OnDragDrop), this);
  data_received_signal_id_ = g_signal_connect(
      widget_, "drag-data-received", G_CALLBACK(OnDragDataReceived), this);
  destroy_signal_id_ =
      g_signal_connect(widget_, "destroy", G_CALLBACK(OnWidgetDestroy), this);
}

void LinuxExternalDropTarget::Detach() {
  if (widget_ != nullptr) {
    DisconnectSignalIfConnected(widget_, motion_signal_id_);
    DisconnectSignalIfConnected(widget_, leave_signal_id_);
    DisconnectSignalIfConnected(widget_, drop_signal_id_);
    DisconnectSignalIfConnected(widget_, data_received_signal_id_);
    DisconnectSignalIfConnected(widget_, destroy_signal_id_);
    gtk_drag_dest_unset(widget_);
    widget_ = nullptr;
  } else {
    motion_signal_id_ = 0;
    leave_signal_id_ = 0;
    drop_signal_id_ = 0;
    data_received_signal_id_ = 0;
    destroy_signal_id_ = 0;
  }
  drag_active_ = false;
  drop_pending_ = false;
  g_clear_object(&channel_);
}

void LinuxExternalDropTarget::EmitDragPoint(const gchar* method, double x,
                                            double y) {
  if (channel_ == nullptr) {
    return;
  }
  g_autoptr(FlValue) payload = fl_value_new_map();
  fl_value_set_string_take(payload, "x", fl_value_new_float(x));
  fl_value_set_string_take(payload, "y", fl_value_new_float(y));
  fl_method_channel_invoke_method(channel_, method, payload, nullptr, nullptr,
                                  nullptr);
}

void LinuxExternalDropTarget::EmitDragLeave() {
  if (channel_ == nullptr) {
    return;
  }
  fl_method_channel_invoke_method(channel_, "onExternalDragLeave", nullptr,
                                  nullptr, nullptr, nullptr);
}

void LinuxExternalDropTarget::EmitDrop(double x, double y, gchar** uris) {
  if (channel_ == nullptr || uris == nullptr) {
    return;
  }
  g_autoptr(FlValue) uri_list = fl_value_new_list();
  for (gchar** it = uris; *it != nullptr; ++it) {
    if ((*it)[0] != '\0') {
      fl_value_append_take(uri_list, fl_value_new_string(*it));
    }
  }
  if (fl_value_get_length(uri_list) == 0) {
    return;
  }

  g_autoptr(FlValue) payload = fl_value_new_map();
  fl_value_set_string_take(payload, "x", fl_value_new_float(x));
  fl_value_set_string_take(payload, "y", fl_value_new_float(y));
  fl_value_set_string_take(payload, "uris", fl_value_ref(uri_list));
  fl_method_channel_invoke_method(channel_, "onExternalDrop", payload, nullptr,
                                  nullptr, nullptr);
}

gboolean LinuxExternalDropTarget::OnDragMotion(GtkWidget* widget,
                                               GdkDragContext* context, gint x,
                                               gint y, guint time,
                                               gpointer user_data) {
  auto* self = static_cast<LinuxExternalDropTarget*>(user_data);
  GdkAtom target = gtk_drag_dest_find_target(widget, context, nullptr);
  if (target == GDK_NONE) {
    gdk_drag_status(context, static_cast<GdkDragAction>(0), time);
    return FALSE;
  }

  gdk_drag_status(context, GDK_ACTION_COPY, time);
  self->last_x_ = static_cast<double>(x);
  self->last_y_ = static_cast<double>(y);
  if (!self->drag_active_) {
    self->drag_active_ = true;
    self->EmitDragPoint("onExternalDragEnter", self->last_x_, self->last_y_);
  } else {
    self->EmitDragPoint("onExternalDragUpdate", self->last_x_, self->last_y_);
  }
  return TRUE;
}

void LinuxExternalDropTarget::OnDragLeave(GtkWidget* /*widget*/,
                                          GdkDragContext* /*context*/,
                                          guint /*time*/, gpointer user_data) {
  auto* self = static_cast<LinuxExternalDropTarget*>(user_data);
  if (self->drag_active_) {
    self->drag_active_ = false;
    self->EmitDragLeave();
  }
}

gboolean LinuxExternalDropTarget::OnDragDrop(GtkWidget* widget,
                                             GdkDragContext* context, gint x,
                                             gint y, guint time,
                                             gpointer user_data) {
  auto* self = static_cast<LinuxExternalDropTarget*>(user_data);
  GdkAtom target = gtk_drag_dest_find_target(widget, context, nullptr);
  if (target == GDK_NONE) {
    return FALSE;
  }

  self->last_x_ = static_cast<double>(x);
  self->last_y_ = static_cast<double>(y);
  self->drop_pending_ = true;
  gtk_drag_get_data(widget, context, target, time);
  return TRUE;
}

void LinuxExternalDropTarget::OnDragDataReceived(
    GtkWidget* /*widget*/, GdkDragContext* context, gint x, gint y,
    GtkSelectionData* selection_data, guint /*info*/, guint time,
    gpointer user_data) {
  auto* self = static_cast<LinuxExternalDropTarget*>(user_data);
  if (!self->drop_pending_) {
    return;
  }
  self->drop_pending_ = false;
  self->drag_active_ = false;

  gboolean success = FALSE;
  if (selection_data != nullptr &&
      gtk_selection_data_get_length(selection_data) > 0) {
    gchar** uris = gtk_selection_data_get_uris(selection_data);
    if (uris != nullptr && uris[0] != nullptr) {
      const double drop_x =
          (x != 0 || y != 0) ? static_cast<double>(x) : self->last_x_;
      const double drop_y =
          (x != 0 || y != 0) ? static_cast<double>(y) : self->last_y_;
      self->EmitDrop(drop_x, drop_y, uris);
      success = TRUE;
    }
    g_strfreev(uris);
  }
  gtk_drag_finish(context, success, FALSE, time);
}

void LinuxExternalDropTarget::OnWidgetDestroy(GtkWidget* widget,
                                              gpointer user_data) {
  auto* self = static_cast<LinuxExternalDropTarget*>(user_data);
  if (self->widget_ == widget) {
    self->widget_ = nullptr;
    self->motion_signal_id_ = 0;
    self->leave_signal_id_ = 0;
    self->drop_signal_id_ = 0;
    self->data_received_signal_id_ = 0;
    self->destroy_signal_id_ = 0;
    self->drag_active_ = false;
    self->drop_pending_ = false;
    g_clear_object(&self->channel_);
  }
}
