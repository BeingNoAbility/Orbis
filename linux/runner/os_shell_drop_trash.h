#ifndef FLUTTER_OS_SHELL_DROP_TRASH_H_
#define FLUTTER_OS_SHELL_DROP_TRASH_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Handles the `moveToTrash` method call (`{"paths": List<String>}`) on Linux
// using GIO `g_file_trash`. Strictly fail-closed: maps
// `G_IO_ERROR_NOT_SUPPORTED` to `TRASH_UNAVAILABLE` and never permanently
// deletes files.
FlMethodResponse* HandleMoveToTrash(FlValue* args);

// Attaches GTK3 `text/uri-list` drag-and-drop destination handlers to the
// Flutter view widget and forwards logical coordinates + raw URI lists over the
// `com.orbis.orbis/window_control` MethodChannel.
class LinuxExternalDropTarget {
 public:
  LinuxExternalDropTarget() = default;
  ~LinuxExternalDropTarget();

  LinuxExternalDropTarget(const LinuxExternalDropTarget&) = delete;
  LinuxExternalDropTarget& operator=(const LinuxExternalDropTarget&) = delete;

  void Attach(GtkWidget* widget, FlMethodChannel* channel);
  void Detach();

 private:
  void EmitDragPoint(const gchar* method, double x, double y);
  void EmitDragLeave();
  void EmitDrop(double x, double y, gchar** uris);

  static gboolean OnDragMotion(GtkWidget* widget, GdkDragContext* context,
                               gint x, gint y, guint time, gpointer user_data);
  static void OnDragLeave(GtkWidget* widget, GdkDragContext* context,
                          guint time, gpointer user_data);
  static gboolean OnDragDrop(GtkWidget* widget, GdkDragContext* context, gint x,
                             gint y, guint time, gpointer user_data);
  static void OnDragDataReceived(GtkWidget* widget, GdkDragContext* context,
                                 gint x, gint y,
                                 GtkSelectionData* selection_data, guint info,
                                 guint time, gpointer user_data);
  static void OnWidgetDestroy(GtkWidget* widget, gpointer user_data);

  GtkWidget* widget_ = nullptr;
  FlMethodChannel* channel_ = nullptr;
  bool drag_active_ = false;
  bool drop_pending_ = false;
  double last_x_ = 0.0;
  double last_y_ = 0.0;
  gulong motion_signal_id_ = 0;
  gulong leave_signal_id_ = 0;
  gulong drop_signal_id_ = 0;
  gulong data_received_signal_id_ = 0;
  gulong destroy_signal_id_ = 0;
};

#endif  // FLUTTER_OS_SHELL_DROP_TRASH_H_
