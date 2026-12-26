#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <pango/pangocairo.h>

#include "flutter/generated_plugin_registrant.h"
#include "web_pages.h"

// The smallest window Hon's screens are laid out for.
static const gint kMinWidth = 640;
static const gint kMinHeight = 480;

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* window_channel;
  FlMethodChannel* links_channel;
  // Tells Dart the window's size once it has kept still for a moment.
  guint placed_timer;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// The family of the font the desktop uses for its interface, as installed:
// Pango resolves the name GTK gives to a font that exists. Hon asks Flutter
// for this one family, because Flutter's own default on Linux makes fontconfig
// look for Roboto and other families first, a search through every installed
// font for each one that is missing, before the first frame.
static gchar* desktop_font_family() {
  g_autofree gchar* name = nullptr;
  g_object_get(gtk_settings_get_default(), "gtk-font-name", &name, nullptr);
  if (name == nullptr) return nullptr;
  PangoFontDescription* wanted = pango_font_description_from_string(name);
  PangoFontMap* map = pango_cairo_font_map_get_default();
  // Freed by hand: Pango before 1.56 (Ubuntu 24.04, Debian 12) has no
  // g_autoptr for its types.
  PangoContext* context = pango_font_map_create_context(map);
  PangoFont* font = pango_font_map_load_font(map, context, wanted);
  pango_font_description_free(wanted);
  g_object_unref(context);
  if (font == nullptr) return nullptr;
  PangoFontDescription* found = pango_font_describe(font);
  gchar* family = g_strdup(pango_font_description_get_family(found));
  pango_font_description_free(found);
  g_object_unref(font);
  return family;
}

static gint64 int_in(FlValue* map, const gchar* key) {
  FlValue* v = fl_value_lookup_string(map, key);
  return v != nullptr && fl_value_get_type(v) == FL_VALUE_TYPE_INT
             ? fl_value_get_int(v)
             : 0;
}

static gboolean tell_placed(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  self->placed_timer = 0;
  GtkWindow* window =
      gtk_application_get_active_window(GTK_APPLICATION(self));
  GdkWindow* gdk =
      window == nullptr ? nullptr : gtk_widget_get_window(GTK_WIDGET(window));
  if (gdk == nullptr || self->window_channel == nullptr) return G_SOURCE_REMOVE;
  // A tile's size is the desktop's choice, not one to open with next time
  // (where the desktop says it's a tile: Hyprland doesn't, and picks the size
  // again itself).
  const int not_chosen =
      GDK_WINDOW_STATE_FULLSCREEN | GDK_WINDOW_STATE_ICONIFIED |
      GDK_WINDOW_STATE_WITHDRAWN | GDK_WINDOW_STATE_TILED |
      GDK_WINDOW_STATE_TOP_TILED | GDK_WINDOW_STATE_RIGHT_TILED |
      GDK_WINDOW_STATE_BOTTOM_TILED | GDK_WINDOW_STATE_LEFT_TILED;
  const gboolean maximized = gtk_window_is_maximized(window);
  if (!maximized && (gdk_window_get_state(gdk) & not_chosen) != 0) {
    return G_SOURCE_REMOVE;
  }
  gint width = 0, height = 0;
  gtk_window_get_size(window, &width, &height);
  g_autoptr(FlValue) at = fl_value_new_map();
  fl_value_set_string_take(at, "width", fl_value_new_int(width));
  fl_value_set_string_take(at, "height", fl_value_new_int(height));
  fl_value_set_string_take(at, "maximized", fl_value_new_bool(maximized));
  fl_method_channel_invoke_method(self->window_channel, "placed", at, nullptr,
                                  nullptr, nullptr);
  return G_SOURCE_REMOVE;
}

static gboolean window_changed_cb(GtkWidget* window, GdkEvent* event,
                                  gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->placed_timer != 0) g_source_remove(self->placed_timer);
  self->placed_timer = g_timeout_add(300, tell_placed, self);
  return FALSE;
}

// Handles hon/window: setFullscreen(bool), isFullscreen(), and place({width,
// height, maximized}), sent before the window shows. "placed" goes back the
// same way when the user changes it.
static void window_method_call_cb(FlMethodChannel* channel,
                                  FlMethodCall* call, gpointer user_data) {
  GtkWindow* window = GTK_WINDOW(user_data);
  const gchar* name = fl_method_call_get_name(call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (g_strcmp0(name, "setFullscreen") == 0) {
    FlValue* args = fl_method_call_get_args(call);
    gboolean on = args != nullptr &&
                  fl_value_get_type(args) == FL_VALUE_TYPE_BOOL &&
                  fl_value_get_bool(args);
    if (on) {
      gtk_window_fullscreen(window);
    } else {
      gtk_window_unfullscreen(window);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "isFullscreen") == 0) {
    GdkWindow* gdk = gtk_widget_get_window(GTK_WIDGET(window));
    gboolean on = gdk != nullptr && (gdk_window_get_state(gdk) &
                                     GDK_WINDOW_STATE_FULLSCREEN) != 0;
    response = FL_METHOD_RESPONSE(
        fl_method_success_response_new(fl_value_new_bool(on)));
  } else if (g_strcmp0(name, "place") == 0) {
    FlValue* args = fl_method_call_get_args(call);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      const gint64 width = int_in(args, "width");
      const gint64 height = int_in(args, "height");
      if (width >= kMinWidth && width <= 16384 && height >= kMinHeight &&
          height <= 16384) {
        gtk_window_set_default_size(window, width, height);
        gtk_window_resize(window, width, height);
      }
      FlValue* maximized = fl_value_lookup_string(args, "maximized");
      if (maximized != nullptr &&
          fl_value_get_type(maximized) == FL_VALUE_TYPE_BOOL &&
          fl_value_get_bool(maximized)) {
        gtk_window_maximize(window);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

// hon/links (lib/core/links.dart): links reach Dart as arguments at start, so
// "initial" has nothing; later ones arrive through my_application_open.
static void links_method_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                                 gpointer user_data) {
  g_autoptr(FlMethodResponse) response =
      g_strcmp0(fl_method_call_get_name(call), "initial") == 0
          ? FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr))
          : FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  fl_method_call_respond(call, response, nullptr);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  // Started again while running: show the window there is.
  GtkWindow* open =
      gtk_application_get_active_window(GTK_APPLICATION(application));
  if (open != nullptr) {
    gtk_window_present(open);
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  gtk_window_set_default_size(window, 1400, 880);
  // A hint, which tiling desktops may go below, unlike a size request.
  GdkGeometry least = {};
  least.min_width = kMinWidth;
  least.min_height = kMinHeight;
  gtk_window_set_geometry_hints(window, nullptr, &least, GDK_HINT_MIN_SIZE);

  gtk_window_set_title(window, "Hon");

  // Window icon from the bundle's data folder, next to the executable.
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  if (exe != nullptr) {
    g_autofree gchar* dir = g_path_get_dirname(exe);
    g_autofree gchar* icon = g_build_filename(dir, "data", "app_icon.png", nullptr);
    gtk_window_set_icon_from_file(window, icon, nullptr);
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  g_autofree gchar* family = desktop_font_family();
  if (family != nullptr) {
    // Ahead of the user's arguments (hon:// links), as --hon-ui-font=<family>.
    guint n = g_strv_length(self->dart_entrypoint_arguments);
    gchar** with_font = g_new0(gchar*, n + 2);
    with_font[0] = g_strconcat("--hon-ui-font=", family, nullptr);
    for (guint i = 0; i < n; i++) {
      with_font[i + 1] = g_strdup(self->dart_entrypoint_arguments[i]);
    }
    g_strfreev(self->dart_entrypoint_arguments);
    self->dart_entrypoint_arguments = with_font;
  }
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  // The software renderer cannot be combined with Impeller.
  if (g_strcmp0(g_getenv("FLUTTER_LINUX_RENDERER"), "software") == 0) {
    fl_dart_project_set_enable_impeller(project, FALSE);
  }

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, "#141518");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  // Fullscreen control for the reader and the F11 shortcut.
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "hon/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->window_channel, window_method_call_cb, window, nullptr);
  g_signal_connect(window, "configure-event", G_CALLBACK(window_changed_cb),
                   self);
  g_signal_connect(window, "window-state-event", G_CALLBACK(window_changed_cb),
                   self);

  self->links_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "hon/links",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->links_channel, links_method_call_cb, nullptr, nullptr);

  web_pages_register(fl_engine_get_binary_messenger(fl_view_get_engine(view)));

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

  // Hon is already running (found on the session bus): hand it the hon://
  // links among the arguments, or just bring it forward, and leave.
  if (g_application_get_is_remote(application)) {
    g_autoptr(GPtrArray) links = g_ptr_array_new_with_free_func(g_object_unref);
    for (char** a = self->dart_entrypoint_arguments; *a != nullptr; a++) {
      if (g_ascii_strncasecmp(*a, "hon:", 4) == 0) {
        g_ptr_array_add(links, g_file_new_for_uri(*a));
      }
    }
    if (links->len > 0) {
      g_application_open(application, (GFile**)links->pdata, links->len, "");
    } else {
      g_application_activate(application);
    }
    *exit_status = 0;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::open: links a second start handed over.
static void my_application_open(GApplication* application, GFile** files,
                                gint n_files, const gchar* hint) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->links_channel == nullptr) return;
  for (gint i = 0; i < n_files; i++) {
    g_autofree gchar* uri = g_file_get_uri(files[i]);
    fl_method_channel_invoke_method(self->links_channel, "open",
                                    fl_value_new_string(uri), nullptr, nullptr,
                                    nullptr);
  }
  GtkWindow* open =
      gtk_application_get_active_window(GTK_APPLICATION(application));
  if (open != nullptr) gtk_window_present(open);
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  if (self->placed_timer != 0) g_source_remove(self->placed_timer);
  self->placed_timer = 0;
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->window_channel);
  g_clear_object(&self->links_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->open = my_application_open;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // The program name becomes the window class, which desktops match to the
  // .desktop file.
  g_set_prgname(APPLICATION_ID);

  // Unique, so a hon:// link opened while Hon runs goes to that Hon
  // (my_application_open). Without a session bus every start is on its own.
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_HANDLES_OPEN, nullptr));
}
