#ifndef FLUTTER_TRAY_SNI_H_
#define FLUTTER_TRAY_SNI_H_

#include <gdk-pixbuf/gdk-pixbuf.h>
#include <gio/gio.h>

#include <cstdint>
#include <string>
#include <vector>

struct TraySniCallbacks {
  void (*on_restore)(gpointer user_data);
  void (*on_quit)(gpointer user_data);
  gpointer user_data;
};

// Manages the Linux D-Bus StatusNotifierItem (`org.kde.StatusNotifierItem`) and
// `com.canonical.dbusmenu` system-tray icon lifecycle without blocking GTK.
class TraySniController {
 public:
  TraySniController(GObject* owner, TraySniCallbacks callbacks);
  ~TraySniController();

  TraySniController(const TraySniController&) = delete;
  TraySniController& operator=(const TraySniController&) = delete;

  // Resolves the bundled Orbis PNG logo relative to `/proc/self/exe`.
  static std::string ResolveBrandLogoPath();

  // Enables or disables close-to-tray registration.
  void SetEnabled(bool enabled, GdkPixbuf* source_pixbuf);

  // Updates localized tray context-menu labels and notifies active watchers.
  void SetLabels(const std::string& show_label, const std::string& quit_label);

  // Ensures SNI & dbusmenu objects are exported on the session D-Bus.
  void EnsureRegistered(GdkPixbuf* source_pixbuf);

  // Cancels pending async bus work and unregisters exported D-Bus objects.
  void Unregister();

  // Returns true when an external StatusNotifierWatcher is active and our
  // StatusNotifierItem is exported on the session bus.
  bool IsWatcherReady() const { return watcher_present_ && sni_reg_id_ != 0; }

 private:
  struct AsyncToken {
    TraySniController* controller;
    GObject* owner;
  };

  void PrepareIconArgb(GdkPixbuf* source_pixbuf);
  void RegisterObjectsOnBus();
  void RegisterWithWatcher();
  void EmitMenuLayoutUpdated();

  GVariant* BuildMenuItemProps(gint32 id) const;
  GVariant* BuildMenuItemPropertyValue(gint32 id, const gchar* name) const;
  GVariant* BuildMenuLayout(gint32 parent_id) const;
  void HandleMenuEvent(gint32 id, const gchar* event_id);

  static void OnSessionBusReady(GObject* source_object, GAsyncResult* res,
                                gpointer user_data);
  static void OnNameHasOwnerReady(GObject* source_object, GAsyncResult* res,
                                  gpointer user_data);
  static void OnWatcherAppeared(GDBusConnection* connection, const gchar* name,
                                const gchar* name_owner, gpointer user_data);
  static void OnWatcherVanished(GDBusConnection* connection, const gchar* name,
                                gpointer user_data);
  static void SniMethodCallCb(GDBusConnection* connection, const gchar* sender,
                              const gchar* object_path,
                              const gchar* interface_name,
                              const gchar* method_name, GVariant* parameters,
                              GDBusMethodInvocation* invocation,
                              gpointer user_data);
  static GVariant* SniGetPropertyCb(GDBusConnection* connection,
                                    const gchar* sender,
                                    const gchar* object_path,
                                    const gchar* interface_name,
                                    const gchar* property_name, GError** error,
                                    gpointer user_data);
  static void MenuMethodCallCb(GDBusConnection* connection, const gchar* sender,
                               const gchar* object_path,
                               const gchar* interface_name,
                               const gchar* method_name, GVariant* parameters,
                               GDBusMethodInvocation* invocation,
                               gpointer user_data);
  static GVariant* MenuGetPropertyCb(GDBusConnection* connection,
                                     const gchar* sender,
                                     const gchar* object_path,
                                     const gchar* interface_name,
                                     const gchar* property_name, GError** error,
                                     gpointer user_data);

  GObject* owner_;  // Non-owning; ref'd for in-flight async D-Bus calls.
  TraySniCallbacks callbacks_;

  bool enabled_ = false;
  bool bus_connecting_ = false;
  bool watcher_present_ = false;
  bool icon_prepared_ = false;

  GCancellable* cancellable_ = nullptr;
  GDBusConnection* dbus_conn_ = nullptr;
  GDBusNodeInfo* sni_node_info_ = nullptr;
  GDBusNodeInfo* menu_node_info_ = nullptr;
  guint sni_reg_id_ = 0;
  guint menu_reg_id_ = 0;
  guint watcher_watch_id_ = 0;

  int tray_icon_w_ = 0;
  int tray_icon_h_ = 0;
  std::vector<uint8_t> tray_icon_argb_;

  std::string show_label_ = "Open Orbis";
  std::string quit_label_ = "Quit Orbis";
  guint32 menu_revision_ = 1;
};

#endif  // FLUTTER_TRAY_SNI_H_
