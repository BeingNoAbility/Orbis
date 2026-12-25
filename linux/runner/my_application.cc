#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <gio/gio.h>

#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "native_dialogs.h"
#include "os_shell_drop_trash.h"
#include "tray_sni.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* main_window;
  FlMethodChannel* window_channel;
  gboolean close_to_tray;
  gboolean quitting_from_tray;
  GdkPixbuf* window_icon_pixbuf;
  GCancellable* secret_service_cancellable;
  TraySniController* tray_sni;
  NativeDialogManager* native_dialogs;
  LinuxExternalDropTarget* external_drop;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

namespace {

struct SecretProbeContext {
  MyApplication* app;
  FlMethodCall* method_call;
};

gboolean ReadBoolMapArg(FlValue* args, const gchar* key, gboolean fallback) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return fallback;
  }
  FlValue* val = fl_value_lookup_string(args, key);
  if (val != nullptr && fl_value_get_type(val) == FL_VALUE_TYPE_BOOL) {
    return fl_value_get_bool(val);
  }
  return fallback;
}

const gchar* ReadStringMapArg(FlValue* args, const gchar* key) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return nullptr;
  }
  FlValue* val = fl_value_lookup_string(args, key);
  if (val != nullptr && fl_value_get_type(val) == FL_VALUE_TYPE_STRING) {
    return fl_value_get_string(val);
  }
  return nullptr;
}

void RespondSecretServiceResult(SecretProbeContext* ctx, gboolean available) {
  g_autoptr(FlValue) out = fl_value_new_bool(available);
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(out));
  g_autoptr(GError) error = nullptr;
  fl_method_call_respond(ctx->method_call, response, &error);
  g_object_unref(ctx->method_call);
  g_object_unref(ctx->app);
  delete ctx;
}

void OnSecretServiceNameHasOwnerReady(GObject* source_object, GAsyncResult* res,
                                      gpointer user_data) {
  auto* ctx = static_cast<SecretProbeContext*>(user_data);
  g_autoptr(GError) err = nullptr;
  g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source_object), res, &err);
  gboolean available = FALSE;
  if (reply != nullptr && err == nullptr) {
    g_variant_get(reply, "(b)", &available);
  }
  RespondSecretServiceResult(ctx, available);
}

void OnSecretServiceBusReady(GObject* /*source_object*/, GAsyncResult* res,
                             gpointer user_data) {
  auto* ctx = static_cast<SecretProbeContext*>(user_data);
  g_autoptr(GError) err = nullptr;
  g_autoptr(GDBusConnection) conn = g_bus_get_finish(res, &err);
  if (conn == nullptr || err != nullptr) {
    RespondSecretServiceResult(ctx, FALSE);
    return;
  }
  g_dbus_connection_call(
      conn, "org.freedesktop.DBus", "/org/freedesktop/DBus",
      "org.freedesktop.DBus", "NameHasOwner",
      g_variant_new("(s)", "org.freedesktop.secrets"), G_VARIANT_TYPE("(b)"),
      G_DBUS_CALL_FLAGS_NONE, 800, ctx->app->secret_service_cancellable,
      OnSecretServiceNameHasOwnerReady, ctx);
}

void ProbeSecretServiceAsync(MyApplication* self, FlMethodCall* method_call) {
  const gchar* bus_addr = g_getenv("DBUS_SESSION_BUS_ADDRESS");
  if (bus_addr == nullptr || bus_addr[0] == '\0') {
    g_autoptr(FlValue) out = fl_value_new_bool(FALSE);
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_success_response_new(out));
    g_autoptr(GError) error = nullptr;
    fl_method_call_respond(method_call, response, &error);
    return;
  }
  if (self->secret_service_cancellable == nullptr) {
    self->secret_service_cancellable = g_cancellable_new();
  }
  auto* ctx = new SecretProbeContext{
      MY_APPLICATION(g_object_ref(self)),
      FL_METHOD_CALL(g_object_ref(method_call)),
  };
  g_bus_get(G_BUS_TYPE_SESSION, self->secret_service_cancellable,
            OnSecretServiceBusReady, ctx);
}

void CancelSecretServiceProbes(MyApplication* self) {
  if (self->secret_service_cancellable != nullptr) {
    g_cancellable_cancel(self->secret_service_cancellable);
    g_clear_object(&self->secret_service_cancellable);
  }
}

void RestoreMainWindow(MyApplication* self) {
  if (self->main_window == nullptr) return;
  gtk_widget_show(GTK_WIDGET(self->main_window));
  gtk_window_deiconify(self->main_window);
  gtk_window_present(self->main_window);
}

void QuitFromTray(MyApplication* self) {
  self->quitting_from_tray = TRUE;
  self->close_to_tray = FALSE;
  if (self->tray_sni != nullptr) {
    self->tray_sni->Unregister();
  }
  if (self->native_dialogs != nullptr) {
    self->native_dialogs->CancelAll();
  }
  if (self->main_window != nullptr) {
    gtk_widget_destroy(GTK_WIDGET(self->main_window));
    self->main_window = nullptr;
  }
  g_application_quit(G_APPLICATION(self));
}

void OnTrayRestoreCb(gpointer user_data) {
  RestoreMainWindow(MY_APPLICATION(user_data));
}

void OnTrayQuitCb(gpointer user_data) {
  QuitFromTray(MY_APPLICATION(user_data));
}

void OnWindowDestroy(GtkWidget* widget, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (GTK_WIDGET(self->main_window) == widget) {
    if (self->external_drop != nullptr) {
      self->external_drop->Detach();
    }
    self->main_window = nullptr;
  }
}

gboolean OnWindowDeleteEvent(GtkWidget* widget, GdkEvent* /*event*/,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->close_to_tray && !self->quitting_from_tray) {
    if (self->tray_sni != nullptr) {
      self->tray_sni->EnsureRegistered(self->window_icon_pixbuf);
    }
    if (self->tray_sni != nullptr && self->tray_sni->IsWatcherReady()) {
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

void WindowControlMethodCallCb(FlMethodChannel* /*channel*/,
                               FlMethodCall* method_call, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (g_strcmp0(method, "setFullscreen") == 0) {
    const gboolean enabled = ReadBoolMapArg(args, "enabled", FALSE);
    if (self->main_window != nullptr) {
      if (enabled) {
        gtk_window_fullscreen(self->main_window);
      } else {
        gtk_window_unfullscreen(self->main_window);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "setCloseToTray") == 0) {
    const gboolean enabled = ReadBoolMapArg(args, "enabled", FALSE);
    self->close_to_tray = enabled;
    if (self->tray_sni != nullptr) {
      self->tray_sni->SetEnabled(enabled != FALSE, self->window_icon_pixbuf);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "setTrayLabels") == 0) {
    const gchar* show_label = ReadStringMapArg(args, "showLabel");
    const gchar* quit_label = ReadStringMapArg(args, "quitLabel");
    if (self->tray_sni != nullptr) {
      self->tray_sni->SetLabels(show_label != nullptr ? show_label : "",
                                quit_label != nullptr ? quit_label : "");
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "setTitleBarAppearance") == 0) {
    const gboolean is_dark = ReadBoolMapArg(args, "isDark", FALSE);
    GtkSettings* settings = gtk_settings_get_default();
    if (settings != nullptr) {
      g_object_set(settings, "gtk-application-prefer-dark-theme", is_dark,
                   nullptr);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "isSecretServiceAvailable") == 0) {
    ProbeSecretServiceAsync(self, method_call);
    return;
  } else if (g_strcmp0(method, "pickSaveFile") == 0) {
    self->native_dialogs->ShowChooser(
        self->main_window, method_call, GTK_FILE_CHOOSER_ACTION_SAVE,
        ReadStringMapArg(args, "title"),
        ReadStringMapArg(args, "suggestedName"), FALSE,
        ReadStringMapArg(args, "initialDirectory"));
    return;
  } else if (g_strcmp0(method, "pickOpenFiles") == 0) {
    self->native_dialogs->ShowChooser(
        self->main_window, method_call, GTK_FILE_CHOOSER_ACTION_OPEN,
        ReadStringMapArg(args, "title"), nullptr,
        ReadBoolMapArg(args, "allowMultiple", TRUE));
    return;
  } else if (g_strcmp0(method, "pickDirectory") == 0) {
    self->native_dialogs->ShowChooser(
        self->main_window, method_call, GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER,
        ReadStringMapArg(args, "title"), nullptr, FALSE,
        ReadStringMapArg(args, "initialDirectory"));
    return;
  } else if (g_strcmp0(method, "moveToTrash") == 0) {
    response = HandleMoveToTrash(args);
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  g_autoptr(GError) error = nullptr;
  fl_method_call_respond(method_call, response, &error);
}

// Called when first Flutter frame is received.
void FirstFrameCb(MyApplication* /*self*/, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

}  // namespace

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->main_window != nullptr) {
    RestoreMainWindow(self);
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->main_window = window;
  gtk_window_set_default_size(window, 1280, 720);
  gtk_window_set_title(window, "Orbis");

  const std::string logo_path = TraySniController::ResolveBrandLogoPath();
  if (!logo_path.empty()) {
    g_autoptr(GError) icon_err = nullptr;
    g_clear_object(&self->window_icon_pixbuf);
    self->window_icon_pixbuf = gdk_pixbuf_new_from_file_at_scale(
        logo_path.c_str(), 128, 128, TRUE, &icon_err);
    if (self->window_icon_pixbuf != nullptr) {
      gtk_window_set_icon(window, self->window_icon_pixbuf);
    }
  }

  g_signal_connect(window, "delete-event", G_CALLBACK(OnWindowDeleteEvent),
                   self);
  g_signal_connect(window, "destroy", G_CALLBACK(OnWindowDestroy), self);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, "#141923");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(FirstFrameCb), self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlEngine* engine = fl_view_get_engine(view);
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(engine), "com.orbis.orbis/window_control",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->window_channel, WindowControlMethodCallCb, self, nullptr);
  if (self->external_drop != nullptr) {
    self->external_drop->Attach(GTK_WIDGET(view), self->window_channel);
  }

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
  CancelSecretServiceProbes(self);
  if (self->native_dialogs != nullptr) {
    self->native_dialogs->CancelAll();
  }
  if (self->external_drop != nullptr) {
    self->external_drop->Detach();
  }
  if (self->tray_sni != nullptr) {
    self->tray_sni->Unregister();
  }
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  if (self->external_drop != nullptr) {
    delete self->external_drop;
    self->external_drop = nullptr;
  }
  if (self->window_channel != nullptr) {
    fl_method_channel_set_method_call_handler(self->window_channel, nullptr,
                                              nullptr, nullptr);
  }
  g_clear_object(&self->window_channel);
  CancelSecretServiceProbes(self);
  if (self->native_dialogs != nullptr) {
    delete self->native_dialogs;
    self->native_dialogs = nullptr;
  }
  if (self->tray_sni != nullptr) {
    delete self->tray_sni;
    self->tray_sni = nullptr;
  }
  g_clear_object(&self->window_icon_pixbuf);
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
  self->dart_entrypoint_arguments = nullptr;
  self->main_window = nullptr;
  self->window_channel = nullptr;
  self->close_to_tray = FALSE;
  self->quitting_from_tray = FALSE;
  self->window_icon_pixbuf = nullptr;
  self->secret_service_cancellable = nullptr;
  self->tray_sni = new TraySniController(
      G_OBJECT(self), TraySniCallbacks{OnTrayRestoreCb, OnTrayQuitCb, self});
  self->native_dialogs = new NativeDialogManager();
  self->external_drop = new LinuxExternalDropTarget();
}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
