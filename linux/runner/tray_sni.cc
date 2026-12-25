#include "tray_sni.h"

#include <unistd.h>

#include <cstddef>

namespace {

constexpr char kSniObjectPath[] = "/StatusNotifierItem";
constexpr char kMenuObjectPath[] = "/MenuBar";
constexpr char kMenuInterface[] = "com.canonical.dbusmenu";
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
    "    <signal name='LayoutUpdated'>"
    "      <arg name='revision' type='u'/>"
    "      <arg name='parent' type='i'/>"
    "    </signal>"
    "  </interface>"
    "</node>";

// Scales a cached Orbis GdkPixbuf (or falls back to loading from disk) to 24x24
// and converts RGBA -> network-order ARGB32 expected by StatusNotifierItem.
bool BuildTrayArgbFromPixbuf(GdkPixbuf* source_pixbuf, int* out_w, int* out_h,
                             std::vector<uint8_t>* out_argb) {
  g_autoptr(GdkPixbuf) pixbuf = nullptr;
  if (source_pixbuf != nullptr) {
    pixbuf = gdk_pixbuf_scale_simple(source_pixbuf, 24, 24, GDK_INTERP_BILINEAR);
  } else {
    const std::string logo_path = TraySniController::ResolveBrandLogoPath();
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

  const int w = gdk_pixbuf_get_width(rgba);
  const int h = gdk_pixbuf_get_height(rgba);
  const int stride = gdk_pixbuf_get_rowstride(rgba);
  const guchar* pixels = gdk_pixbuf_get_pixels(rgba);
  if (w <= 0 || h <= 0 || pixels == nullptr) return false;

  out_argb->resize(static_cast<std::size_t>(w) * static_cast<std::size_t>(h) *
                   4);
  for (int y = 0; y < h; ++y) {
    const guchar* row = pixels + y * stride;
    for (int x = 0; x < w; ++x) {
      const std::size_t dst =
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

GVariant* BuildIconPixmapVariant(int w, int h,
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

std::string TrimWhitespace(const std::string& raw) {
  const std::size_t first = raw.find_first_not_of(" \t\r\n");
  if (first == std::string::npos) return {};
  const std::size_t last = raw.find_last_not_of(" \t\r\n");
  return raw.substr(first, last - first + 1);
}

}  // namespace

std::string TraySniController::ResolveBrandLogoPath() {
  char buf[4096];
  const ssize_t len = readlink("/proc/self/exe", buf, sizeof(buf) - 1);
  if (len <= 0) return {};
  buf[len] = '\0';
  const std::string exe_path(buf);
  const std::size_t slash = exe_path.find_last_of('/');
  if (slash == std::string::npos) return {};
  const std::string dir = exe_path.substr(0, slash);
  const std::string candidate =
      dir + "/data/flutter_assets/assets/branding/orbis_logo.png";
  if (g_file_test(candidate.c_str(), G_FILE_TEST_IS_REGULAR)) {
    return candidate;
  }
  return {};
}

TraySniController::TraySniController(GObject* owner, TraySniCallbacks callbacks)
    : owner_(owner), callbacks_(callbacks) {}

TraySniController::~TraySniController() {
  Unregister();
  g_clear_object(&dbus_conn_);
  g_clear_pointer(&sni_node_info_, g_dbus_node_info_unref);
  g_clear_pointer(&menu_node_info_, g_dbus_node_info_unref);
}

void TraySniController::SetEnabled(bool enabled, GdkPixbuf* source_pixbuf) {
  enabled_ = enabled;
  if (enabled) {
    EnsureRegistered(source_pixbuf);
  } else {
    Unregister();
  }
}

void TraySniController::SetLabels(const std::string& show_label,
                                  const std::string& quit_label) {
  const std::string trimmed_show = TrimWhitespace(show_label);
  const std::string trimmed_quit = TrimWhitespace(quit_label);
  const std::string next_show =
      trimmed_show.empty() ? "Open Orbis" : trimmed_show;
  const std::string next_quit =
      trimmed_quit.empty() ? "Quit Orbis" : trimmed_quit;
  if (next_show == show_label_ && next_quit == quit_label_) return;
  show_label_ = next_show;
  quit_label_ = next_quit;
  ++menu_revision_;
  EmitMenuLayoutUpdated();
}

void TraySniController::PrepareIconArgb(GdkPixbuf* source_pixbuf) {
  if (icon_prepared_) return;
  icon_prepared_ = true;
  BuildTrayArgbFromPixbuf(source_pixbuf, &tray_icon_w_, &tray_icon_h_,
                          &tray_icon_argb_);
}

void TraySniController::EnsureRegistered(GdkPixbuf* source_pixbuf) {
  PrepareIconArgb(source_pixbuf);
  if (sni_reg_id_ != 0) return;
  if (dbus_conn_ != nullptr) {
    RegisterObjectsOnBus();
    return;
  }
  if (bus_connecting_) return;
  bus_connecting_ = true;
  if (cancellable_ == nullptr) {
    cancellable_ = g_cancellable_new();
  }
  auto* token = new AsyncToken{this, G_OBJECT(g_object_ref(owner_))};
  g_bus_get(G_BUS_TYPE_SESSION, cancellable_, OnSessionBusReady, token);
}

void TraySniController::Unregister() {
  enabled_ = false;
  if (cancellable_ != nullptr) {
    g_cancellable_cancel(cancellable_);
    g_clear_object(&cancellable_);
  }
  bus_connecting_ = false;
  if (watcher_watch_id_ != 0) {
    g_bus_unwatch_name(watcher_watch_id_);
    watcher_watch_id_ = 0;
  }
  if (dbus_conn_ != nullptr) {
    if (sni_reg_id_ != 0) {
      g_dbus_connection_unregister_object(dbus_conn_, sni_reg_id_);
      sni_reg_id_ = 0;
    }
    if (menu_reg_id_ != 0) {
      g_dbus_connection_unregister_object(dbus_conn_, menu_reg_id_);
      menu_reg_id_ = 0;
    }
  }
  watcher_present_ = false;
}

void TraySniController::RegisterWithWatcher() {
  if (dbus_conn_ == nullptr || sni_reg_id_ == 0) return;
  g_dbus_connection_call(
      dbus_conn_, kWatcherBusName, kWatcherObjectPath, kWatcherInterface,
      "RegisterStatusNotifierItem", g_variant_new("(s)", kSniObjectPath),
      nullptr, G_DBUS_CALL_FLAGS_NONE, 2000, cancellable_, nullptr, nullptr);
}

void TraySniController::EmitMenuLayoutUpdated() {
  if (dbus_conn_ == nullptr || menu_reg_id_ == 0) return;
  g_autoptr(GError) err = nullptr;
  g_dbus_connection_emit_signal(
      dbus_conn_, nullptr, kMenuObjectPath, kMenuInterface, "LayoutUpdated",
      g_variant_new("(ui)", menu_revision_, 0), &err);
}

void TraySniController::RegisterObjectsOnBus() {
  if (dbus_conn_ == nullptr || sni_reg_id_ != 0) return;

  static const GDBusInterfaceVTable kSniVTable = {
      SniMethodCallCb,
      SniGetPropertyCb,
      nullptr,
      {},
  };
  static const GDBusInterfaceVTable kMenuVTable = {
      MenuMethodCallCb,
      MenuGetPropertyCb,
      nullptr,
      {},
  };

  g_autoptr(GError) err = nullptr;
  if (sni_node_info_ == nullptr) {
    sni_node_info_ = g_dbus_node_info_new_for_xml(kSniIntrospectionXml, &err);
    if (sni_node_info_ == nullptr) return;
  }
  if (menu_node_info_ == nullptr) {
    menu_node_info_ = g_dbus_node_info_new_for_xml(kMenuIntrospectionXml, &err);
    if (menu_node_info_ == nullptr) return;
  }

  if (menu_reg_id_ == 0) {
    menu_reg_id_ = g_dbus_connection_register_object(
        dbus_conn_, kMenuObjectPath, menu_node_info_->interfaces[0],
        &kMenuVTable, this, nullptr, &err);
    if (menu_reg_id_ == 0) {
      g_clear_error(&err);
    }
  }

  sni_reg_id_ = g_dbus_connection_register_object(
      dbus_conn_, kSniObjectPath, sni_node_info_->interfaces[0], &kSniVTable,
      this, nullptr, &err);
  if (sni_reg_id_ == 0) {
    g_clear_error(&err);
    if (menu_reg_id_ != 0) {
      g_dbus_connection_unregister_object(dbus_conn_, menu_reg_id_);
      menu_reg_id_ = 0;
    }
    return;
  }

  if (watcher_watch_id_ == 0) {
    watcher_watch_id_ = g_bus_watch_name_on_connection(
        dbus_conn_, kWatcherBusName, G_BUS_NAME_WATCHER_FLAGS_NONE,
        OnWatcherAppeared, OnWatcherVanished, this, nullptr);
  }

  if (cancellable_ == nullptr) {
    cancellable_ = g_cancellable_new();
  }
  auto* token = new AsyncToken{this, G_OBJECT(g_object_ref(owner_))};
  g_dbus_connection_call(
      dbus_conn_, "org.freedesktop.DBus", "/org/freedesktop/DBus",
      "org.freedesktop.DBus", "NameHasOwner",
      g_variant_new("(s)", kWatcherBusName), G_VARIANT_TYPE("(b)"),
      G_DBUS_CALL_FLAGS_NONE, 1500, cancellable_, OnNameHasOwnerReady, token);
}

GVariant* TraySniController::BuildMenuItemProps(gint32 id) const {
  GVariantBuilder props;
  g_variant_builder_init(&props, G_VARIANT_TYPE("a{sv}"));
  if (id == 0) {
    g_variant_builder_add(&props, "{sv}", "children-display",
                          g_variant_new_string("submenu"));
  } else if (id == 1) {
    g_variant_builder_add(&props, "{sv}", "label",
                          g_variant_new_string(show_label_.c_str()));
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
                          g_variant_new_string(quit_label_.c_str()));
    g_variant_builder_add(&props, "{sv}", "enabled",
                          g_variant_new_boolean(TRUE));
    g_variant_builder_add(&props, "{sv}", "visible",
                          g_variant_new_boolean(TRUE));
  }
  return g_variant_builder_end(&props);
}

GVariant* TraySniController::BuildMenuItemPropertyValue(
    gint32 id, const gchar* name) const {
  if (name == nullptr) return g_variant_new_string("");
  if (id == 0 && g_strcmp0(name, "children-display") == 0) {
    return g_variant_new_string("submenu");
  }
  if (id == 1) {
    if (g_strcmp0(name, "label") == 0) {
      return g_variant_new_string(show_label_.c_str());
    }
    if (g_strcmp0(name, "enabled") == 0 || g_strcmp0(name, "visible") == 0) {
      return g_variant_new_boolean(TRUE);
    }
  } else if (id == 2) {
    if (g_strcmp0(name, "type") == 0) {
      return g_variant_new_string("separator");
    }
    if (g_strcmp0(name, "visible") == 0) {
      return g_variant_new_boolean(TRUE);
    }
  } else if (id == 3) {
    if (g_strcmp0(name, "label") == 0) {
      return g_variant_new_string(quit_label_.c_str());
    }
    if (g_strcmp0(name, "enabled") == 0 || g_strcmp0(name, "visible") == 0) {
      return g_variant_new_boolean(TRUE);
    }
  }
  return g_variant_new_string("");
}

GVariant* TraySniController::BuildMenuLayout(gint32 parent_id) const {
  GVariantBuilder children;
  g_variant_builder_init(&children, G_VARIANT_TYPE("av"));
  if (parent_id == 0) {
    for (const gint32 cid : {1, 2, 3}) {
      GVariantBuilder empty_children;
      g_variant_builder_init(&empty_children, G_VARIANT_TYPE("av"));
      GVariant* child_tuple = g_variant_new(
          "(i@a{sv}@av)", cid, BuildMenuItemProps(cid),
          g_variant_builder_end(&empty_children));
      g_variant_builder_add(&children, "v", child_tuple);
    }
  }
  return g_variant_new("(i@a{sv}@av)", parent_id, BuildMenuItemProps(parent_id),
                       g_variant_builder_end(&children));
}

void TraySniController::HandleMenuEvent(gint32 id, const gchar* event_id) {
  if (g_strcmp0(event_id, "clicked") != 0) return;
  if (id == 1 && callbacks_.on_restore != nullptr) {
    callbacks_.on_restore(callbacks_.user_data);
  } else if (id == 3 && callbacks_.on_quit != nullptr) {
    callbacks_.on_quit(callbacks_.user_data);
  }
}

void TraySniController::OnSessionBusReady(GObject* /*source_object*/,
                                          GAsyncResult* res,
                                          gpointer user_data) {
  auto* token = static_cast<AsyncToken*>(user_data);
  TraySniController* self = token->controller;
  GObject* owner = token->owner;
  delete token;

  g_autoptr(GError) err = nullptr;
  GDBusConnection* conn = g_bus_get_finish(res, &err);
  if (g_error_matches(err, G_IO_ERROR, G_IO_ERROR_CANCELLED)) {
    if (conn != nullptr) {
      g_object_unref(conn);
    }
    g_object_unref(owner);
    return;
  }

  self->bus_connecting_ = false;
  if (conn != nullptr) {
    g_clear_object(&self->dbus_conn_);
    self->dbus_conn_ = conn;
    if (self->enabled_) {
      self->RegisterObjectsOnBus();
    }
  }
  g_object_unref(owner);
}

void TraySniController::OnNameHasOwnerReady(GObject* source_object,
                                            GAsyncResult* res,
                                            gpointer user_data) {
  auto* token = static_cast<AsyncToken*>(user_data);
  TraySniController* self = token->controller;
  GObject* owner = token->owner;
  delete token;

  g_autoptr(GError) err = nullptr;
  g_autoptr(GVariant) has_owner = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source_object), res, &err);
  if (g_error_matches(err, G_IO_ERROR, G_IO_ERROR_CANCELLED)) {
    g_object_unref(owner);
    return;
  }

  if (has_owner != nullptr && self->enabled_ && self->sni_reg_id_ != 0) {
    gboolean owned = FALSE;
    g_variant_get(has_owner, "(b)", &owned);
    self->watcher_present_ = (owned != FALSE);
    if (self->watcher_present_) {
      self->RegisterWithWatcher();
    }
  }
  g_object_unref(owner);
}

void TraySniController::OnWatcherAppeared(GDBusConnection* /*connection*/,
                                          const gchar* /*name*/,
                                          const gchar* /*name_owner*/,
                                          gpointer user_data) {
  auto* self = static_cast<TraySniController*>(user_data);
  self->watcher_present_ = true;
  if (self->enabled_) {
    self->RegisterWithWatcher();
  }
}

void TraySniController::OnWatcherVanished(GDBusConnection* /*connection*/,
                                          const gchar* /*name*/,
                                          gpointer user_data) {
  auto* self = static_cast<TraySniController*>(user_data);
  self->watcher_present_ = false;
}

void TraySniController::SniMethodCallCb(GDBusConnection* /*connection*/,
                                        const gchar* /*sender*/,
                                        const gchar* /*object_path*/,
                                        const gchar* /*interface_name*/,
                                        const gchar* method_name,
                                        GVariant* /*parameters*/,
                                        GDBusMethodInvocation* invocation,
                                        gpointer user_data) {
  auto* self = static_cast<TraySniController*>(user_data);
  if ((g_strcmp0(method_name, "Activate") == 0 ||
       g_strcmp0(method_name, "SecondaryActivate") == 0) &&
      self->callbacks_.on_restore != nullptr) {
    self->callbacks_.on_restore(self->callbacks_.user_data);
  }
  g_dbus_method_invocation_return_value(invocation, nullptr);
}

GVariant* TraySniController::SniGetPropertyCb(GDBusConnection* /*connection*/,
                                              const gchar* /*sender*/,
                                              const gchar* /*object_path*/,
                                              const gchar* /*interface_name*/,
                                              const gchar* property_name,
                                              GError** /*error*/,
                                              gpointer user_data) {
  auto* self = static_cast<TraySniController*>(user_data);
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
    return g_variant_new_string(self->tray_icon_argb_.empty() ? "folder-remote"
                                                              : "");
  }
  if (g_strcmp0(property_name, "IconPixmap") == 0) {
    return BuildIconPixmapVariant(self->tray_icon_w_, self->tray_icon_h_,
                                  self->tray_icon_argb_);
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
                         g_variant_builder_end(&empty_icon), "Orbis", "");
  }
  return nullptr;
}

void TraySniController::MenuMethodCallCb(GDBusConnection* /*connection*/,
                                         const gchar* /*sender*/,
                                         const gchar* /*object_path*/,
                                         const gchar* /*interface_name*/,
                                         const gchar* method_name,
                                         GVariant* parameters,
                                         GDBusMethodInvocation* invocation,
                                         gpointer user_data) {
  auto* self = static_cast<TraySniController*>(user_data);

  if (g_strcmp0(method_name, "GetLayout") == 0) {
    gint32 parent_id = 0;
    gint32 recursion_depth = 0;
    g_variant_get(parameters, "(ii@as)", &parent_id, &recursion_depth, nullptr);
    (void)recursion_depth;
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(u@(ia{sv}av))", self->menu_revision_,
                                  self->BuildMenuLayout(parent_id)));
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
        g_variant_builder_add(&out, "(i@a{sv})", id,
                              self->BuildMenuItemProps(id));
      }
      g_variant_iter_free(ids_iter);
    }
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(@a(ia{sv}))", g_variant_builder_end(&out)));
    return;
  }
  if (g_strcmp0(method_name, "GetProperty") == 0) {
    gint32 id = 0;
    const gchar* name = nullptr;
    g_variant_get(parameters, "(i&s)", &id, &name);
    g_dbus_method_invocation_return_value(
        invocation,
        g_variant_new("(v)", self->BuildMenuItemPropertyValue(id, name)));
    return;
  }
  if (g_strcmp0(method_name, "Event") == 0) {
    gint32 id = 0;
    const gchar* event_id = nullptr;
    guint32 timestamp = 0;
    g_variant_get(parameters, "(i&svu)", &id, &event_id, nullptr, &timestamp);
    (void)timestamp;
    self->HandleMenuEvent(id, event_id);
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
        self->HandleMenuEvent(id, event_id);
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

GVariant* TraySniController::MenuGetPropertyCb(GDBusConnection* /*connection*/,
                                               const gchar* /*sender*/,
                                               const gchar* /*object_path*/,
                                               const gchar* /*interface_name*/,
                                               const gchar* property_name,
                                               GError** /*error*/,
                                               gpointer /*user_data*/) {
  if (g_strcmp0(property_name, "Version") == 0) {
    return g_variant_new_uint32(3);
  }
  if (g_strcmp0(property_name, "Status") == 0) {
    return g_variant_new_string("normal");
  }
  return nullptr;
}
