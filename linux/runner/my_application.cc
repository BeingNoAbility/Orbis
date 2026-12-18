#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <gio/gio.h>
#include <unistd.h>

#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr char kSniObjectPath[] = "/StatusNotifierItem";
constexpr char kMenuObjectPath[] = "/MenuBar";
constexpr char kWatcherBusName[] = "org.kde.StatusNotifierWatcher";
constexpr char kWatcherObjectPath[] = "/StatusNotifierWatcher";
constexpr char kWatcherInterface[] = "org.kde.StatusNotifierWatcher";

const gchar kSniIntrospectionXml[] =
    "<node>"
    "  <interface name='org.kde.StatusNotifierItem'>"
    "    <property name='Category' type='s' access='read'/>"
    "    <property name='Id' type='s' access='read'/>"
    "    <property name='Title' type='s' access='read'/>"
    "    <property name='Status' type='s' access='read'/>"
    "    <property name='WindowId' type='u' access='read'/>"
    "    <property name='IconName' type='s' access='read'/>"
    "    <property name='IconPixmap' type='a(iiay)' access='read'/>"
    "    <property name='OverlayIconName' type='s' access='read'/>"
    "    <property name='AttentionIconName' type='s' access='read'/>"
    "    <property name='ItemIsMenu' type='b' access='read'/>"
    "    <property name='Menu' type='o' access='read'/>"
    "    <property name='ToolTip' type='(sa(iiay)ss)' access='read'/>"
    "    <method name='Activate'>"
    "      <arg name='x' type='i' direction='in'/>"
    "      <arg name='y' type='i' direction='in'/>"
    "    </method>"
    "    <method name='SecondaryActivate'>"
    "      <arg name='x' type='i' direction='in'/>"
    "      <arg name='y' type='i' direction='in'/>"
    "    </method>"
    "    <method name='ContextMenu'>"
    "      <arg name='x' type='i' direction='in'/>"
    "      <arg name='y' type='i' direction='in'/>"
    "    </method>"
    "    <method name='Scroll'>"
    "      <arg name='delta' type='i' direction='in'/>"
    "      <arg name='orientation' type='s' direction='in'/>"
    "    </method>"
    "    <signal name='NewTitle'/>"
    "    <signal name='NewIcon'/>"
    "    <signal name='NewStatus'>"
    "      <arg name='status' type='s'/>"
    "    </signal>"
    "  </interface>"
    "</node>";

const gchar kMenuIntrospectionXml[] =
    "<node>"
    "  <interface name='com.canonical.dbusmenu'>"
    "    <property name='Version' type='u' access='read'/>"
    "    <property name='Status' type='s' access='read'/>"
    "    <method name='GetLayout'>"
    "      <arg name='parentId' type='i' direction='in'/>"
    "      <arg name='recursionDepth' type='i' direction='in'/>"
    "      <arg name='propertyNames' type='as' direction='in'/>"
    "      <arg name='revision' type='u' direction='out'/>"
    "      <arg name='layout' type='(ia{sv}av)' direction='out'/>"
    "    </method>"
    "    <method name='GetGroupProperties'>"
    "      <arg name='ids' type='ai' direction='in'/>"
    "      <arg name='propertyNames' type='as' direction='in'/>"
    "      <arg name='properties' type='a(ia{sv})' direction='out'/>"
    "    </method>"
    "    <method name='GetProperty'>"
    "      <arg name='id' type='i' direction='in'/>"
    "      <arg name='name' type='s' direction='in'/>"
    "      <arg name='value' type='v' direction='out'/>"
    "    </method>"
    "    <method name='Event'>"
    "      <arg name='id' type='i' direction='in'/>"
    "      <arg name='eventId' type='s' direction='in'/>"
    "      <arg name='data' type='v' direction='in'/>"
    "      <arg name='timestamp' type='u' direction='in'/>"
    "    </method>"
    "    <method name='EventGroup'>"
    "      <arg name='events' type='a(isvu)' direction='in'/>"
    "      <arg name='idErrors' type='ai' direction='out'/>"
    "    </method>"
    "    <method name='AboutToShow'>"
    "      <arg name='id' type='i' direction='in'/>"
    "      <arg name='needUpdate' type='b' direction='out'/>"
    "    </method>"
    "    <method name='AboutToShowGroup'>"
    "      <arg name='ids' type='ai' direction='in'/>"
    "      <arg name='updatesNeeded' type='ai' direction='out'/>"
    "      <arg name='idErrors' type='ai' direction='out'/>"
    "    </method>"
    "  </interface>"
    "</node>";

std::string resolve_brand_logo_path() {
  char buf[4096];
  ssize_t len = readlink("/proc/self/exe", buf, sizeof(buf) - 1);
  if (len <= 0) return {};
  buf[len] = '\0';
  std::string exe_path(buf);
  std::size_t slash = exe_path.find_last_of('/');
  if (slash == std::string::npos) return {};
  std::string dir = exe_path.substr(0, slash);
  std::string candidate =
      dir + "/data/flutter_assets/assets/branding/orbis_logo.png";
  if (g_file_test(candidate.c_str(), G_FILE_TEST_IS_REGULAR)) {
    return candidate;
  }
  return {};
}

// Scales a cached Orbis GdkPixbuf (or falls back to loading from disk) to 24x24
// and converts RGBA -> network-order ARGB32 expected by StatusNotifierItem's IconPixmap.
bool build_tray_argb_from_pixbuf(GdkPixbuf* source_pixbuf, int* out_w, int* out_h,
                                 std::vector<uint8_t>* out_argb) {
  g_autoptr(GdkPixbuf) pixbuf = nullptr;
  if (source_pixbuf != nullptr) {
    pixbuf = gdk_pixbuf_scale_simple(source_pixbuf, 24, 24, GDK_INTERP_BILINEAR);
  } else {
    std::string logo_path = resolve_brand_logo_path();
    if (logo_path.empty()) return false;
    g_autoptr(GError) err = nullptr;
    pixbuf = gdk_pixbuf_new_from_file_at_scale(logo_path.c_str(), 24, 24, TRUE,
                                               &err);
  }
  if (pixbuf == nullptr) return false;
  g_autoptr(GdkPixbuf) rgba =
      gdk_pixbuf_get_has_alpha(pixbuf)
          ? GDK_PIXBUF(g_object_ref(pixbuf))
          : gdk_pixbuf_add_alpha(pixbuf, FALSE, 0, 0, 0);
  if (rgba == nullptr) return false;

  int w = gdk_pixbuf_get_width(rgba);
  int h = gdk_pixbuf_get_height(rgba);
  int stride = gdk_pixbuf_get_rowstride(rgba);
  const guchar* pixels = gdk_pixbuf_get_pixels(rgba);
  if (w <= 0 || h <= 0 || pixels == nullptr) return false;

  out_argb->resize(static_cast<std::size_t>(w) * static_cast<std::size_t>(h) *
                   4);
  for (int y = 0; y < h; ++y) {
    const guchar* row = pixels + y * stride;
    for (int x = 0; x < w; ++x) {
      std::size_t dst =
          (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) +
           static_cast<std::size_t>(x)) *
          4;
      (*out_argb)[dst + 0] = row[x * 4 + 3];  // A
      (*out_argb)[dst + 1] = row[x * 4 + 0];  // R
      (*out_argb)[dst + 2] = row[x * 4 + 1];  // G
      (*out_argb)[dst + 3] = row[x * 4 + 2];  // B
    }
  }
  *out_w = w;
  *out_h = h;
  return true;
}

GVariant* build_icon_pixmap_variant(int w, int h,
                                    const std::vector<uint8_t>& argb) {
  GVariantBuilder arr;
  g_variant_builder_init(&arr, G_VARIANT_TYPE("a(iiay)"));
  if (w > 0 && h > 0 && !argb.empty()) {
    GVariant* bytes = g_variant_new_fixed_array(
        G_VARIANT_TYPE_BYTE, argb.data(), argb.size(), 1);
    g_variant_builder_add(&arr, "(ii@ay)", w, h, bytes);
  }
  return g_variant_builder_end(&arr);
}

GVariant* build_menu_item_props(gint32 id) {
  GVariantBuilder props;
  g_variant_builder_init(&props, G_VARIANT_TYPE("a{sv}"));
  if (id == 0) {
    g_variant_builder_add(&props, "{sv}", "children-display",
                          g_variant_new_string("submenu"));
  } else if (id == 1) {
    g_variant_builder_add(&props, "{sv}", "label",
                          g_variant_new_string("显示 Orbis / Show Orbis"));
    g_variant_builder_add(&props, "{sv}", "enabled",
                          g_variant_new_boolean(TRUE));
    g_variant_builder_add(&props, "{sv}", "visible",
                          g_variant_new_boolean(TRUE));
  } else if (id == 2) {
    g_variant_builder_add(&props, "{sv}", "type",
                          g_variant_new_string("separator"));
    g_variant_builder_add(&props, "{sv}", "visible",
                          g_variant_new_boolean(TRUE));
  } else if (id == 3) {
    g_variant_builder_add(&props, "{sv}", "label",
                          g_variant_new_string("退出 Orbis / Quit Orbis"));
    g_variant_builder_add(&props, "{sv}", "enabled",
                          g_variant_new_boolean(TRUE));
    g_variant_builder_add(&props, "{sv}", "visible",
                          g_variant_new_boolean(TRUE));
  }
  return g_variant_builder_end(&props);
}

GVariant* build_menu_layout(gint32 parent_id) {
  GVariantBuilder children;
  g_variant_builder_init(&children, G_VARIANT_TYPE("av"));
  if (parent_id == 0) {
    for (gint32 cid : {1, 2, 3}) {
      GVariantBuilder empty_children;
      g_variant_builder_init(&empty_children, G_VARIANT_TYPE("av"));
      GVariant* child_tuple = g_variant_new(
          "(i@a{sv}@av)", cid, build_menu_item_props(cid),
          g_variant_builder_end(&empty_children));
      g_variant_builder_add(&children, "v", child_tuple);
    }
  }
  return g_variant_new("(i@a{sv}@av)", parent_id,
                       build_menu_item_props(parent_id),
                       g_variant_builder_end(&children));
}

}  // namespace

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* main_window;
  FlMethodChannel* window_channel;
  gboolean close_to_tray;
  gboolean quitting_from_tray;
  gboolean bus_connecting;
  GCancellable* tray_cancellable;
  GDBusConnection* dbus_conn;
  GDBusNodeInfo* sni_node_info;
  GDBusNodeInfo* menu_node_info;
  guint sni_reg_id;
  guint menu_reg_id;
  guint watcher_watch_id;
  gboolean watcher_present;
  GdkPixbuf* window_icon_pixbuf;
  int tray_icon_w;
  int tray_icon_h;
  std::vector<uint8_t>* tray_icon_argb;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void restore_main_window(MyApplication* self) {
  if (self->main_window == nullptr) return;
  gtk_widget_show(GTK_WIDGET(self->main_window));
  gtk_window_deiconify(self->main_window);
  gtk_window_present(self->main_window);
}

static void unregister_tray(MyApplication* self);

static void quit_from_tray(MyApplication* self) {
  self->quitting_from_tray = TRUE;
  self->close_to_tray = FALSE;
  unregister_tray(self);
  if (self->main_window != nullptr) {
    gtk_widget_destroy(GTK_WIDGET(self->main_window));
    self->main_window = nullptr;
  }
  g_application_quit(G_APPLICATION(self));
}

static void register_with_sni_watcher(MyApplication* self) {
  if (self->dbus_conn == nullptr || self->sni_reg_id == 0) return;
  g_dbus_connection_call(
      self->dbus_conn, kWatcherBusName, kWatcherObjectPath, kWatcherInterface,
      "RegisterStatusNotifierItem", g_variant_new("(s)", kSniObjectPath),
      nullptr, G_DBUS_CALL_FLAGS_NONE, 2000, nullptr, nullptr, nullptr);
}

static void on_watcher_appeared(GDBusConnection* connection, const gchar* name,
                                const gchar* name_owner, gpointer user_data) {
  (void)connection;
  (void)name;
  (void)name_owner;
  MyApplication* self = MY_APPLICATION(user_data);
  self->watcher_present = TRUE;
  if (self->close_to_tray) {
    register_with_sni_watcher(self);
  }
}

static void on_watcher_vanished(GDBusConnection* connection, const gchar* name,
                                gpointer user_data) {
  (void)connection;
  (void)name;
  MyApplication* self = MY_APPLICATION(user_data);
  self->watcher_present = FALSE;
}

static void sni_method_call_cb(GDBusConnection* connection, const gchar* sender,
                               const gchar* object_path,
                               const gchar* interface_name,
                               const gchar* method_name, GVariant* parameters,
                               GDBusMethodInvocation* invocation,
                               gpointer user_data) {
  (void)connection;
  (void)sender;
  (void)object_path;
  (void)interface_name;
  (void)parameters;
  MyApplication* self = MY_APPLICATION(user_data);
  if (g_strcmp0(method_name, "Activate") == 0 ||
      g_strcmp0(method_name, "SecondaryActivate") == 0) {
    restore_main_window(self);
  }
  g_dbus_method_invocation_return_value(invocation, nullptr);
}

static GVariant* sni_get_property_cb(GDBusConnection* connection,
                                     const gchar* sender,
                                     const gchar* object_path,
                                     const gchar* interface_name,
                                     const gchar* property_name, GError** error,
                                     gpointer user_data) {
  (void)connection;
  (void)sender;
  (void)object_path;
  (void)interface_name;
  (void)error;
  MyApplication* self = MY_APPLICATION(user_data);
  if (g_strcmp0(property_name, "Category") == 0) {
    return g_variant_new_string("ApplicationStatus");
  }
  if (g_strcmp0(property_name, "Id") == 0) {
    return g_variant_new_string("com.orbis.orbis");
  }
  if (g_strcmp0(property_name, "Title") == 0) {
    return g_variant_new_string("Orbis");
  }
  if (g_strcmp0(property_name, "Status") == 0) {
    return g_variant_new_string("Active");
  }
  if (g_strcmp0(property_name, "WindowId") == 0) {
    return g_variant_new_uint32(0);
  }
  if (g_strcmp0(property_name, "IconName") == 0) {
    return g_variant_new_string(
        (self->tray_icon_argb != nullptr && !self->tray_icon_argb->empty())
            ? ""
            : "folder-remote");
  }
  if (g_strcmp0(property_name, "IconPixmap") == 0) {
    static const std::vector<uint8_t> kEmpty;
    return build_icon_pixmap_variant(
        self->tray_icon_w, self->tray_icon_h,
        self->tray_icon_argb != nullptr ? *self->tray_icon_argb : kEmpty);
  }
  if (g_strcmp0(property_name, "OverlayIconName") == 0 ||
      g_strcmp0(property_name, "AttentionIconName") == 0) {
    return g_variant_new_string("");
  }
  if (g_strcmp0(property_name, "ItemIsMenu") == 0) {
    return g_variant_new_boolean(FALSE);
  }
  if (g_strcmp0(property_name, "Menu") == 0) {
    return g_variant_new_object_path(kMenuObjectPath);
  }
  if (g_strcmp0(property_name, "ToolTip") == 0) {
    GVariantBuilder empty_icon;
    g_variant_builder_init(&empty_icon, G_VARIANT_TYPE("a(iiay)"));
    return g_variant_new("(s@a(iiay)ss)", "",
                         g_variant_builder_end(&empty_icon), "Orbis",
                         "OpenList & WebDAV");
  }
  return nullptr;
}

static void handle_menu_event(MyApplication* self, gint32 id,
                              const gchar* event_id) {
  if (g_strcmp0(event_id, "clicked") != 0) return;
  if (id == 1) {
    restore_main_window(self);
  } else if (id == 3) {
    quit_from_tray(self);
  }
}

static void menu_method_call_cb(GDBusConnection* connection,
                                const gchar* sender, const gchar* object_path,
                                const gchar* interface_name,
                                const gchar* method_name, GVariant* parameters,
                                GDBusMethodInvocation* invocation,
                                gpointer user_data) {
  (void)connection;
  (void)sender;
  (void)object_path;
  (void)interface_name;
  MyApplication* self = MY_APPLICATION(user_data);

  if (g_strcmp0(method_name, "GetLayout") == 0) {
    gint32 parent_id = 0;
    gint32 recursion_depth = 0;
    g_variant_get(parameters, "(ii@as)", &parent_id, &recursion_depth, nullptr);
    (void)recursion_depth;
    g_dbus_method_invocation_return_value(
        invocation,
        g_variant_new("(u@(ia{sv}av))", 1u, build_menu_layout(parent_id)));
    return;
  }
  if (g_strcmp0(method_name, "GetGroupProperties") == 0) {
    GVariantIter* ids_iter = nullptr;
    g_variant_get(parameters, "(ai@as)", &ids_iter, nullptr);
    GVariantBuilder out;
    g_variant_builder_init(&out, G_VARIANT_TYPE("a(ia{sv})"));
    if (ids_iter != nullptr) {
      gint32 id = 0;
      while (g_variant_iter_next(ids_iter, "i", &id)) {
        g_variant_builder_add(&out, "(i@a{sv})", id, build_menu_item_props(id));
      }
      g_variant_iter_free(ids_iter);
    }
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(@a(ia{sv}))", g_variant_builder_end(&out)));
    return;
  }
  if (g_strcmp0(method_name, "GetProperty") == 0) {
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(v)", g_variant_new_string("")));
    return;
  }
  if (g_strcmp0(method_name, "Event") == 0) {
    gint32 id = 0;
    const gchar* event_id = nullptr;
    guint32 timestamp = 0;
    g_variant_get(parameters, "(i&svu)", &id, &event_id, nullptr, &timestamp);
    (void)timestamp;
    handle_menu_event(self, id, event_id);
    g_dbus_method_invocation_return_value(invocation, nullptr);
    return;
  }
  if (g_strcmp0(method_name, "EventGroup") == 0) {
    GVariantIter* ev_iter = nullptr;
    g_variant_get(parameters, "(a(isvu))", &ev_iter);
    if (ev_iter != nullptr) {
      gint32 id = 0;
      const gchar* event_id = nullptr;
      GVariant* data = nullptr;
      guint32 timestamp = 0;
      while (g_variant_iter_next(ev_iter, "(i&svu)", &id, &event_id, &data,
                                 &timestamp)) {
        (void)timestamp;
        if (data != nullptr) g_variant_unref(data);
        handle_menu_event(self, id, event_id);
      }
      g_variant_iter_free(ev_iter);
    }
    GVariantBuilder errs;
    g_variant_builder_init(&errs, G_VARIANT_TYPE("ai"));
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(@ai)", g_variant_builder_end(&errs)));
    return;
  }
  if (g_strcmp0(method_name, "AboutToShow") == 0) {
    g_dbus_method_invocation_return_value(invocation,
                                          g_variant_new("(b)", FALSE));
    return;
  }
  if (g_strcmp0(method_name, "AboutToShowGroup") == 0) {
    GVariantBuilder updates;
    g_variant_builder_init(&updates, G_VARIANT_TYPE("ai"));
    GVariantBuilder errs;
    g_variant_builder_init(&errs, G_VARIANT_TYPE("ai"));
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(@ai@ai)", g_variant_builder_end(&updates),
                                  g_variant_builder_end(&errs)));
    return;
  }
  g_dbus_method_invocation_return_value(invocation, nullptr);
}

static GVariant* menu_get_property_cb(GDBusConnection* connection,
                                      const gchar* sender,
                                      const gchar* object_path,
                                      const gchar* interface_name,
                                      const gchar* property_name,
                                      GError** error, gpointer user_data) {
  (void)connection;
  (void)sender;
  (void)object_path;
  (void)interface_name;
  (void)error;
  (void)user_data;
  if (g_strcmp0(property_name, "Version") == 0) {
    return g_variant_new_uint32(3);
  }
  if (g_strcmp0(property_name, "Status") == 0) {
    return g_variant_new_string("normal");
  }
  return nullptr;
}

static const GDBusInterfaceVTable kSniVTable = {
    sni_method_call_cb,
    sni_get_property_cb,
    nullptr,
    {0},
};

static const GDBusInterfaceVTable kMenuVTable = {
    menu_method_call_cb,
    menu_get_property_cb,
    nullptr,
    {0},
};

static void register_tray_objects_on_bus(MyApplication* self);

static void on_name_has_owner_ready(GObject* source_object, GAsyncResult* res,
                                    gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(GError) err = nullptr;
  g_autoptr(GVariant) has_owner = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source_object), res, &err);
  if (has_owner != nullptr && self->close_to_tray && self->sni_reg_id != 0) {
    gboolean owned = FALSE;
    g_variant_get(has_owner, "(b)", &owned);
    self->watcher_present = owned;
    if (owned) {
      register_with_sni_watcher(self);
    }
  }
  g_object_unref(self);
}

static void on_session_bus_ready(GObject* source_object, GAsyncResult* res,
                                 gpointer user_data) {
  (void)source_object;
  MyApplication* self = MY_APPLICATION(user_data);
  self->bus_connecting = FALSE;
  g_autoptr(GError) err = nullptr;
  GDBusConnection* conn = g_bus_get_finish(res, &err);
  if (conn != nullptr) {
    g_clear_object(&self->dbus_conn);
    self->dbus_conn = conn;
    if (self->close_to_tray) {
      register_tray_objects_on_bus(self);
    }
  }
  g_object_unref(self);
}

static void register_tray_objects_on_bus(MyApplication* self) {
  if (self->dbus_conn == nullptr || self->sni_reg_id != 0) return;

  g_autoptr(GError) err = nullptr;
  if (self->tray_icon_argb == nullptr) {
    self->tray_icon_argb = new std::vector<uint8_t>();
    build_tray_argb_from_pixbuf(self->window_icon_pixbuf, &self->tray_icon_w,
                                &self->tray_icon_h, self->tray_icon_argb);
  }
  if (self->sni_node_info == nullptr) {
    self->sni_node_info =
        g_dbus_node_info_new_for_xml(kSniIntrospectionXml, &err);
    if (self->sni_node_info == nullptr) return;
  }
  if (self->menu_node_info == nullptr) {
    self->menu_node_info =
        g_dbus_node_info_new_for_xml(kMenuIntrospectionXml, &err);
    if (self->menu_node_info == nullptr) return;
  }

  if (self->menu_reg_id == 0) {
    self->menu_reg_id = g_dbus_connection_register_object(
        self->dbus_conn, kMenuObjectPath, self->menu_node_info->interfaces[0],
        &kMenuVTable, self, nullptr, &err);
    if (self->menu_reg_id == 0) {
      g_clear_error(&err);
    }
  }

  self->sni_reg_id = g_dbus_connection_register_object(
      self->dbus_conn, kSniObjectPath, self->sni_node_info->interfaces[0],
      &kSniVTable, self, nullptr, &err);
  if (self->sni_reg_id == 0) {
    g_clear_error(&err);
    if (self->menu_reg_id != 0) {
      g_dbus_connection_unregister_object(self->dbus_conn, self->menu_reg_id);
      self->menu_reg_id = 0;
    }
    return;
  }

  if (self->watcher_watch_id == 0) {
    self->watcher_watch_id = g_bus_watch_name_on_connection(
        self->dbus_conn, kWatcherBusName, G_BUS_NAME_WATCHER_FLAGS_NONE,
        on_watcher_appeared, on_watcher_vanished, self, nullptr);
  }

  // Non-blocking D-Bus check so the GTK UI thread never stalls on NameHasOwner.
  g_dbus_connection_call(
      self->dbus_conn, "org.freedesktop.DBus", "/org/freedesktop/DBus",
      "org.freedesktop.DBus", "NameHasOwner",
      g_variant_new("(s)", kWatcherBusName), G_VARIANT_TYPE("(b)"),
      G_DBUS_CALL_FLAGS_NONE, 1500, self->tray_cancellable,
      on_name_has_owner_ready, g_object_ref(self));
}

static void ensure_tray_registered(MyApplication* self) {
  if (self->sni_reg_id != 0) return;
  if (self->dbus_conn != nullptr) {
    register_tray_objects_on_bus(self);
    return;
  }
  if (self->bus_connecting) return;
  self->bus_connecting = TRUE;
  if (self->tray_cancellable == nullptr) {
    self->tray_cancellable = g_cancellable_new();
  }
  g_bus_get(G_BUS_TYPE_SESSION, self->tray_cancellable, on_session_bus_ready,
            g_object_ref(self));
}

static void unregister_tray(MyApplication* self) {
  if (self->tray_cancellable != nullptr) {
    g_cancellable_cancel(self->tray_cancellable);
    g_clear_object(&self->tray_cancellable);
  }
  self->bus_connecting = FALSE;
  if (self->watcher_watch_id != 0) {
    g_bus_unwatch_name(self->watcher_watch_id);
    self->watcher_watch_id = 0;
  }
  if (self->dbus_conn != nullptr) {
    if (self->sni_reg_id != 0) {
      g_dbus_connection_unregister_object(self->dbus_conn, self->sni_reg_id);
      self->sni_reg_id = 0;
    }
    if (self->menu_reg_id != 0) {
      g_dbus_connection_unregister_object(self->dbus_conn, self->menu_reg_id);
      self->menu_reg_id = 0;
    }
  }
  self->watcher_present = FALSE;
}

struct GtkChooserContext {
  FlMethodCall* method_call;
  gboolean multiple;
};

static void on_gtk_chooser_response(GtkNativeDialog* dialog, gint response_id,
                                    gpointer user_data) {
  auto* ctx = static_cast<GtkChooserContext*>(user_data);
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

static void show_native_gtk_chooser(MyApplication* self,
                                    FlMethodCall* method_call,
                                    GtkFileChooserAction action,
                                    const gchar* title,
                                    const gchar* suggested_name,
                                    gboolean multiple,
                                    const gchar* initial_directory = nullptr) {
  GtkFileChooserNative* native = gtk_file_chooser_native_new(
      title != nullptr ? title : "Orbis", self->main_window, action, nullptr,
      nullptr);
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
  auto* ctx = new GtkChooserContext{
      FL_METHOD_CALL(g_object_ref(method_call)),
      multiple,
  };
  g_signal_connect(native, "response", G_CALLBACK(on_gtk_chooser_response),
                   ctx);
  gtk_native_dialog_show(GTK_NATIVE_DIALOG(native));
}

static gboolean on_window_delete_event(GtkWidget* widget, GdkEvent* event,
                                       gpointer user_data) {
  (void)event;
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->close_to_tray && !self->quitting_from_tray) {
    ensure_tray_registered(self);
    if (self->watcher_present && self->sni_reg_id != 0) {
      gtk_widget_hide(widget);
    } else {
      // Safe fallback on minimal WMs without a StatusNotifierWatcher so the
      // window stays reachable in the taskbar/dock.
      gtk_window_iconify(GTK_WINDOW(widget));
    }
    return TRUE;
  }
  return FALSE;
}

static void window_control_method_call_cb(FlMethodChannel* channel,
                                          FlMethodCall* method_call,
                                          gpointer user_data) {
  (void)channel;
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (g_strcmp0(method, "setFullscreen") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    gboolean enabled = FALSE;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* val = fl_value_lookup_string(args, "enabled");
      if (val != nullptr && fl_value_get_type(val) == FL_VALUE_TYPE_BOOL) {
        enabled = fl_value_get_bool(val);
      }
    }
    if (self->main_window != nullptr) {
      if (enabled) {
        gtk_window_fullscreen(self->main_window);
      } else {
        gtk_window_unfullscreen(self->main_window);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "setCloseToTray") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    gboolean enabled = FALSE;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* val = fl_value_lookup_string(args, "enabled");
      if (val != nullptr && fl_value_get_type(val) == FL_VALUE_TYPE_BOOL) {
        enabled = fl_value_get_bool(val);
      }
    }
    self->close_to_tray = enabled;
    if (enabled) {
      ensure_tray_registered(self);
    } else {
      unregister_tray(self);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "setTitleBarAppearance") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    gboolean is_dark = FALSE;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* val = fl_value_lookup_string(args, "isDark");
      if (val != nullptr && fl_value_get_type(val) == FL_VALUE_TYPE_BOOL) {
        is_dark = fl_value_get_bool(val);
      }
    }
    GtkSettings* settings = gtk_settings_get_default();
    if (settings != nullptr) {
      g_object_set(settings, "gtk-application-prefer-dark-theme", is_dark,
                   nullptr);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "isSecretServiceAvailable") == 0) {
    // Probe org.freedesktop.secrets on the session D-Bus without invoking libsecret
    // directly so hosts lacking gnome-keyring/kwallet never crash during site save.
    gboolean available = FALSE;
    const gchar* bus_addr = g_getenv("DBUS_SESSION_BUS_ADDRESS");
    if (bus_addr != nullptr && bus_addr[0] != '\0') {
      g_autoptr(GError) bus_err = nullptr;
      g_autoptr(GDBusConnection) conn =
          g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &bus_err);
      if (conn != nullptr && bus_err == nullptr) {
        g_autoptr(GError) call_err = nullptr;
        g_autoptr(GVariant) res = g_dbus_connection_call_sync(
            conn, "org.freedesktop.DBus", "/org/freedesktop/DBus",
            "org.freedesktop.DBus", "NameHasOwner",
            g_variant_new("(s)", "org.freedesktop.secrets"),
            G_VARIANT_TYPE("(b)"), G_DBUS_CALL_FLAGS_NONE, 800, nullptr,
            &call_err);
        if (res != nullptr && call_err == nullptr) {
          g_variant_get(res, "(b)", &available);
        }
      }
    }
    g_autoptr(FlValue) out = fl_value_new_bool(available);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(out));
  } else if (g_strcmp0(method, "pickSaveFile") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    const gchar* title = nullptr;
    const gchar* suggested = nullptr;
    const gchar* initial_dir = nullptr;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* t = fl_value_lookup_string(args, "title");
      if (t != nullptr && fl_value_get_type(t) == FL_VALUE_TYPE_STRING) {
        title = fl_value_get_string(t);
      }
      FlValue* s = fl_value_lookup_string(args, "suggestedName");
      if (s != nullptr && fl_value_get_type(s) == FL_VALUE_TYPE_STRING) {
        suggested = fl_value_get_string(s);
      }
      FlValue* d = fl_value_lookup_string(args, "initialDirectory");
      if (d != nullptr && fl_value_get_type(d) == FL_VALUE_TYPE_STRING) {
        initial_dir = fl_value_get_string(d);
      }
    }
    show_native_gtk_chooser(self, method_call, GTK_FILE_CHOOSER_ACTION_SAVE,
                            title, suggested, FALSE, initial_dir);
    return;
  } else if (g_strcmp0(method, "pickOpenFiles") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    const gchar* title = nullptr;
    gboolean allow_multiple = TRUE;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* t = fl_value_lookup_string(args, "title");
      if (t != nullptr && fl_value_get_type(t) == FL_VALUE_TYPE_STRING) {
        title = fl_value_get_string(t);
      }
      FlValue* m = fl_value_lookup_string(args, "allowMultiple");
      if (m != nullptr && fl_value_get_type(m) == FL_VALUE_TYPE_BOOL) {
        allow_multiple = fl_value_get_bool(m);
      }
    }
    show_native_gtk_chooser(self, method_call, GTK_FILE_CHOOSER_ACTION_OPEN,
                            title, nullptr, allow_multiple);
    return;
  } else if (g_strcmp0(method, "pickDirectory") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    const gchar* title = nullptr;
    const gchar* initial_dir = nullptr;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* t = fl_value_lookup_string(args, "title");
      if (t != nullptr && fl_value_get_type(t) == FL_VALUE_TYPE_STRING) {
        title = fl_value_get_string(t);
      }
      FlValue* d = fl_value_lookup_string(args, "initialDirectory");
      if (d != nullptr && fl_value_get_type(d) == FL_VALUE_TYPE_STRING) {
        initial_dir = fl_value_get_string(d);
      }
    }
    show_native_gtk_chooser(self, method_call,
                            GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER, title,
                            nullptr, FALSE, initial_dir);
    return;
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  g_autoptr(GError) error = nullptr;
  fl_method_call_respond(method_call, response, &error);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  (void)self;
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->main_window != nullptr) {
    restore_main_window(self);
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->main_window = window;
  gtk_window_set_default_size(window, 1280, 720);
  gtk_window_set_title(window, "Orbis");

  std::string logo_path = resolve_brand_logo_path();
  if (!logo_path.empty()) {
    g_autoptr(GError) icon_err = nullptr;
    // Decode PNG once at 128x128 for the window icon and reuse in-memory for the 24x24 tray icon.
    g_clear_object(&self->window_icon_pixbuf);
    self->window_icon_pixbuf = gdk_pixbuf_new_from_file_at_scale(
        logo_path.c_str(), 128, 128, TRUE, &icon_err);
    if (self->window_icon_pixbuf != nullptr) {
      gtk_window_set_icon(window, self->window_icon_pixbuf);
    }
  }

  g_signal_connect(window, "delete-event", G_CALLBACK(on_window_delete_event),
                   self);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, "#141923");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlEngine* engine = fl_view_get_engine(view);
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(engine),
      "com.orbis.orbis/window_control",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->window_channel, window_control_method_call_cb, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  unregister_tray(self);
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  unregister_tray(self);
  if (self->window_channel != nullptr) {
    fl_method_channel_set_method_call_handler(self->window_channel, nullptr,
                                              nullptr, nullptr);
  }
  g_clear_object(&self->window_channel);
  g_clear_object(&self->dbus_conn);
  g_clear_object(&self->window_icon_pixbuf);
  g_clear_pointer(&self->sni_node_info, g_dbus_node_info_unref);
  g_clear_pointer(&self->menu_node_info, g_dbus_node_info_unref);
  delete self->tray_icon_argb;
  self->tray_icon_argb = nullptr;
  self->main_window = nullptr;
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  self->close_to_tray = FALSE;
  self->quitting_from_tray = FALSE;
  self->bus_connecting = FALSE;
  self->tray_cancellable = nullptr;
  self->dbus_conn = nullptr;
  self->window_icon_pixbuf = nullptr;
  self->sni_node_info = nullptr;
  self->menu_node_info = nullptr;
  self->sni_reg_id = 0;
  self->menu_reg_id = 0;
  self->watcher_watch_id = 0;
  self->watcher_present = FALSE;
  self->tray_icon_w = 0;
  self->tray_icon_h = 0;
  self->tray_icon_argb = nullptr;
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
