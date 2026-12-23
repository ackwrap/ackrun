#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <libayatana-appindicator/app-indicator.h>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  GtkGesture* window_press;
  AppIndicator* indicator;
  FlMethodChannel* channel;
  gboolean held_for_tray;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

static void show_panel(GtkMenuItem*, MyApplication* self) {
  if (!self->window) return;
  gtk_window_present(self->window);
  if (self->held_for_tray) {
    self->held_for_tray = FALSE;
    g_application_release(G_APPLICATION(self));
  }
}

static gboolean close_panel(GtkWidget* window, GdkEvent*, MyApplication* self) {
  if (!self->held_for_tray) {
    g_application_hold(G_APPLICATION(self));
    self->held_for_tray = TRUE;
  }
  gtk_widget_hide(window);
  return TRUE;
}

static void stop_core(GtkMenuItem*, MyApplication* self) {
  show_panel(nullptr, self);
  fl_method_channel_invoke_method(self->channel, "stopCore", nullptr, nullptr,
                                  nullptr, nullptr);
}

static void quit_panel(GtkMenuItem*, MyApplication* self) {
  if (self->held_for_tray) {
    self->held_for_tray = FALSE;
    g_application_release(G_APPLICATION(self));
  }
  g_application_quit(G_APPLICATION(self));
}

static const char* tray_label(FlValue* labels, const char* key,
                              const char* fallback) {
  FlValue* value = fl_value_lookup_string(labels, key);
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_STRING
             ? fl_value_get_string(value)
             : fallback;
}

static void ai_command(MyApplication* self, const char* command) {
  if (!self->channel || !command || !*command) return;
  if (*command != 's') show_panel(nullptr, self);
  g_autoptr(FlValue) value = fl_value_new_string(command);
  fl_method_channel_invoke_method(self->channel, "aiAction", value,
                                  nullptr, nullptr, nullptr);
}

static void ai_menu_action(GtkMenuItem* item, MyApplication* self) {
  ai_command(self, static_cast<const char*>(g_object_get_data(G_OBJECT(item), "ai-op")));
}

static void ai_notification_action(GSimpleAction*, GVariant* parameter, gpointer data) {
  ai_command(MY_APPLICATION(data), g_variant_get_string(parameter, nullptr));
}

// Flutter hit-tests the title bar. GTK owns the input device, event
// time and root coordinates needed by the compositor for a native drag.
static void handle_title_gesture(MyApplication* self, bool menu) {
  GtkGestureSingle* press = GTK_GESTURE_SINGLE(self->window_press);
  GdkEventSequence* sequence = gtk_gesture_single_get_current_sequence(press);
  const GdkEvent* event = gtk_gesture_get_last_event(self->window_press, sequence);
  if (!event) return;
  GdkWindow* window = gtk_widget_get_window(GTK_WIDGET(self->window));
  if (menu) {
    g_autoptr(GdkEvent) click = gdk_event_copy(event);
    gdk_window_show_window_menu(window, click);
    return;
  }
  gdouble x, y;
  if (gtk_gesture_single_get_current_button(press) == GDK_BUTTON_PRIMARY &&
      gdk_event_get_root_coords(event, &x, &y)) {
    gdk_window_begin_move_drag_for_device(window, gdk_event_get_device(event),
                                         GDK_BUTTON_PRIMARY, x, y,
                                         gdk_event_get_time(event));
  }
}

static void handle_tray_method(MyApplication* self, FlMethodCall* call,
                               const gchar* method) {
  if (g_str_equal(method, "showAiWindow")) {
    show_panel(nullptr, self);
    fl_method_call_respond_success(call, nullptr, nullptr);
    return;
  }
  if (g_str_equal(method, "aiNotificationPermission")) {
    g_autoptr(FlValue) ok = fl_value_new_bool(
        g_application_get_dbus_connection(G_APPLICATION(self)) != nullptr);
    fl_method_call_respond_success(call, ok, nullptr);
    return;
  }
  if (!g_str_equal(method, "setDesktopLanguage") && !g_str_equal(method, "aiNotify")) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  FlValue* labels = fl_method_call_get_args(call);
  if (!labels || fl_value_get_type(labels) != FL_VALUE_TYPE_MAP) {
    fl_method_call_respond_error(call, "invalid_arguments", nullptr, nullptr,
                                 nullptr);
    return;
  }
  if (g_str_equal(method, "aiNotify")) {
    const bool available = g_application_get_dbus_connection(G_APPLICATION(self)) != nullptr;
    if (available) {
      g_autoptr(GNotification) notice = g_notification_new(tray_label(labels, "title", "Ackwrap"));
      g_notification_set_body(notice, tray_label(labels, "body", ""));
      const char* target = tray_label(labels, "target", "usage");
      g_notification_set_default_action_and_target(notice, "app.ai-alert", "s", target);
      g_application_send_notification(G_APPLICATION(self), target, notice);
    }
    g_autoptr(FlValue) ok = fl_value_new_bool(available);
    fl_method_call_respond_success(call, ok, nullptr);
    return;
  }
  GtkWidget* menu = gtk_menu_new();
  GtkWidget* open = gtk_menu_item_new_with_label(tray_label(labels, "open", "Open panel"));
  GtkWidget* stop = gtk_menu_item_new_with_label(tray_label(labels, "stop", "Stop core"));
  GtkWidget* quit = gtk_menu_item_new_with_label(tray_label(labels, "quit", "Quit panel"));
  g_signal_connect(open, "activate", G_CALLBACK(show_panel), self);
  g_signal_connect(stop, "activate", G_CALLBACK(stop_core), self);
  g_signal_connect(quit, "activate", G_CALLBACK(quit_panel), self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), open);
  const gchar* title = tray_label(labels, "aiTitle", "");
  if (*title) {
    GtkWidget* parent = gtk_menu_item_new_with_label(title);
    GtkWidget* sub = gtk_menu_new();
    for (int i = 0; i < 64; ++i) {
      g_autofree gchar* key = g_strdup_printf("aiLabel%d", i);
      const gchar* text = tray_label(labels, key, "");
      if (!*text) break;
      g_autofree gchar* action_key = g_strdup_printf("aiAction%d", i);
      const gchar* op = tray_label(labels, action_key, "");
      GtkWidget* item = gtk_menu_item_new_with_label(text);
      gtk_widget_set_sensitive(item, *op != 0);
      g_object_set_data_full(G_OBJECT(item), "ai-op", g_strdup(op), g_free);
      g_signal_connect(item, "activate", G_CALLBACK(ai_menu_action), self);
      gtk_menu_shell_append(GTK_MENU_SHELL(sub), item);
    }
    gtk_menu_item_set_submenu(GTK_MENU_ITEM(parent), sub);
    gtk_menu_shell_append(GTK_MENU_SHELL(menu), parent);
  }
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), stop);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), quit);
  gtk_widget_show_all(menu);
  app_indicator_set_menu(self->indicator, GTK_MENU(menu));
  app_indicator_set_status(self->indicator, APP_INDICATOR_STATUS_ACTIVE);
  fl_method_call_respond_success(call, nullptr, nullptr);
}

static void handle_window_method(FlMethodChannel*, FlMethodCall* call,
                                 gpointer data) {
  MyApplication* self = MY_APPLICATION(data);
  const gchar* method = fl_method_call_get_name(call);
  if (g_str_equal(method, "minimize")) {
    gtk_window_iconify(self->window);
  } else if (g_str_equal(method, "toggleMaximize")) {
    if (gtk_window_is_maximized(self->window)) {
      gtk_window_unmaximize(self->window);
    } else {
      gtk_window_maximize(self->window);
    }
  } else if (g_str_equal(method, "close")) {
    // Route through delete-event, just like Alt+F4, to preserve the tray.
    gtk_window_close(self->window);
  } else if (g_str_equal(method, "startDrag") ||
             g_str_equal(method, "showWindowMenu")) {
    handle_title_gesture(self, g_str_equal(method, "showWindowMenu"));
  } else {
    return handle_tray_method(self, call, method);
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

static gboolean resize_press(GtkWidget* widget, GdkEventButton* event,
                             gpointer edge) {
  if (event->button != GDK_BUTTON_PRIMARY) return FALSE;
  gtk_window_begin_resize_drag(
      GTK_WINDOW(gtk_widget_get_toplevel(widget)),
      static_cast<GdkWindowEdge>(GPOINTER_TO_INT(edge)), event->button,
      event->x_root, event->y_root, event->time);
  return TRUE;
}

static gboolean resize_enter(GtkWidget* widget, GdkEventCrossing* event,
                             gpointer) {
  g_autoptr(GdkCursor) cursor = gdk_cursor_new_from_name(
      gtk_widget_get_display(widget), gtk_widget_get_name(widget));
  gdk_window_set_cursor(event->window, cursor);
  return FALSE;
}

static void add_resize_handles(GtkWindow* window, GtkOverlay* overlay) {
  // The edges are input-only. They must not change the Flutter allocation
  // when the compositor maximizes or restores the window.
  static const struct {
    GdkWindowEdge edge;
    GtkAlign x, y;
    const char* cursor;
  } handles[] = {
      {GDK_WINDOW_EDGE_NORTH, GTK_ALIGN_FILL, GTK_ALIGN_START, "n-resize"},
      {GDK_WINDOW_EDGE_SOUTH, GTK_ALIGN_FILL, GTK_ALIGN_END, "s-resize"},
      {GDK_WINDOW_EDGE_WEST, GTK_ALIGN_START, GTK_ALIGN_FILL, "w-resize"},
      {GDK_WINDOW_EDGE_EAST, GTK_ALIGN_END, GTK_ALIGN_FILL, "e-resize"},
      {GDK_WINDOW_EDGE_NORTH_WEST, GTK_ALIGN_START, GTK_ALIGN_START, "nw-resize"},
      {GDK_WINDOW_EDGE_NORTH_EAST, GTK_ALIGN_END, GTK_ALIGN_START, "ne-resize"},
      {GDK_WINDOW_EDGE_SOUTH_WEST, GTK_ALIGN_START, GTK_ALIGN_END, "sw-resize"},
      {GDK_WINDOW_EDGE_SOUTH_EAST, GTK_ALIGN_END, GTK_ALIGN_END, "se-resize"},
  };
  for (const auto& handle : handles) {
    GtkWidget* box = gtk_event_box_new();
    gtk_event_box_set_visible_window(GTK_EVENT_BOX(box), FALSE);
    gtk_widget_set_name(box, handle.cursor);
    gtk_widget_set_halign(box, handle.x);
    gtk_widget_set_valign(box, handle.y);
    const int size = handle.x == GTK_ALIGN_FILL || handle.y == GTK_ALIGN_FILL
                         ? 4 : 9;
    gtk_widget_set_size_request(box, size, size);
    gtk_widget_add_events(box, GDK_ENTER_NOTIFY_MASK | GDK_BUTTON_PRESS_MASK);
    g_signal_connect(box, "enter-notify-event", G_CALLBACK(resize_enter), nullptr);
    g_signal_connect(box, "button-press-event", G_CALLBACK(resize_press),
                     GINT_TO_POINTER(handle.edge));
    gtk_overlay_add_overlay(overlay, box);
    g_object_bind_property(window, "is-maximized", box, "visible",
                           static_cast<GBindingFlags>(G_BINDING_SYNC_CREATE |
                                                      G_BINDING_INVERT_BOOLEAN));
  }
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->window) {
    show_panel(nullptr, self);
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;
  g_signal_connect(window, "delete-event", G_CALLBACK(close_panel), self);
  g_signal_connect(window, "destroy", G_CALLBACK(gtk_widget_destroyed), &self->window);
  gtk_window_set_default_size(window, 1280, 720);

  // Request client-side decorations before realization. On Wayland GTK's
  // changing shadow extents can stall the Flutter renderer during maximize.
  GtkWidget* titlebar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
  gtk_widget_set_no_show_all(titlebar, TRUE);
  gtk_window_set_titlebar(window, titlebar);
  g_autoptr(GtkCssProvider) style = gtk_css_provider_new();
  gtk_css_provider_load_from_data(
      style, "decoration { margin: 0; padding: 0; border: none;"
             " border-radius: 0; box-shadow: none; }", -1, nullptr);
  gtk_style_context_add_provider(gtk_widget_get_style_context(GTK_WIDGET(window)),
                                 GTK_STYLE_PROVIDER(style),
                                 GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  self->window_press = gtk_gesture_multi_press_new(GTK_WIDGET(window));
  gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(self->window_press), 0);
  gtk_event_controller_set_propagation_phase(
      GTK_EVENT_CONTROLLER(self->window_press), GTK_PHASE_CAPTURE);

  gtk_window_set_title(window, "Ackwrap");
  g_autofree gchar* executable = g_file_read_link("/proc/self/exe", nullptr);
  g_autofree gchar* bundle = executable ? g_path_get_dirname(executable) : nullptr;
  g_autofree gchar* icons = bundle ? g_build_filename(bundle, "data", nullptr) : nullptr;
  if (icons) {
    g_autofree gchar* icon = g_build_filename(icons, APPLICATION_ID ".png", nullptr);
    g_autoptr(GdkPixbuf) window_icon =
        gdk_pixbuf_new_from_file_at_scale(icon, 64, 64, TRUE, nullptr);
    if (window_icon) gtk_window_set_icon(window, window_icon);
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  GtkWidget* overlay = gtk_overlay_new();
  gtk_container_add(GTK_CONTAINER(overlay), GTK_WIDGET(view));
  add_resize_handles(window, GTK_OVERLAY(overlay));
  gtk_widget_show(overlay);
  gtk_container_add(GTK_CONTAINER(window), overlay);

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  if (icons) {
    self->indicator = app_indicator_new_with_path(
        APPLICATION_ID, APPLICATION_ID, APP_INDICATOR_CATEGORY_APPLICATION_STATUS, icons);
  } else {
    self->indicator = app_indicator_new(APPLICATION_ID, APPLICATION_ID,
                                         APP_INDICATOR_CATEGORY_APPLICATION_STATUS);
  }
  app_indicator_set_title(self->indicator, "Ackwrap");
  app_indicator_set_icon_full(self->indicator, APPLICATION_ID, "Ackwrap");
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "ackwrap/window",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, handle_window_method,
                                            self, nullptr);

  g_autoptr(GSimpleAction) alert = g_simple_action_new("ai-alert", G_VARIANT_TYPE_STRING);
  g_signal_connect(alert, "activate", G_CALLBACK(ai_notification_action), self);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(alert));
  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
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
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  if (self->channel) {
    fl_method_channel_set_method_call_handler(self->channel, nullptr, nullptr, nullptr);
  }
  g_clear_object(&self->channel);
  g_clear_object(&self->window_press);
  g_clear_object(&self->indicator);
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

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                      G_APPLICATION_DEFAULT_FLAGS, nullptr));
}
