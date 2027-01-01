#include "web_pages.h"

#include <dlfcn.h>
#include <fcntl.h>
#include <glib-unix.h>
#include <stdio.h>
#include <stdlib.h>

#include <map>

#include "web_wire.h"

namespace {

// WebKitGTK's types stay opaque: everything goes through pointers looked up at run time.
struct WebKit {
  GObject* (*context_new_ephemeral)();
  GtkWidget* (*view_new_with_context)(GObject*);
  GObject* (*context_get_cookie_manager)(GObject*);
  void (*set_accept_policy)(GObject*, int);
  void (*get_cookies)(GObject*, const char*, GCancellable*, GAsyncReadyCallback, gpointer);
  void (*add_cookie)(GObject*, gpointer, GCancellable*, GAsyncReadyCallback, gpointer);
  gboolean (*add_cookie_finish)(GObject*, GAsyncResult*, GError**);
  GList* (*get_cookies_finish)(GObject*, GAsyncResult*, GError**);
  GObject* (*get_settings)(GtkWidget*);
  void (*load_alternate_html)(GtkWidget*, const char*, const char*, const char*);
  void (*load_uri)(GtkWidget*, const char*);
  void (*reload)(GtkWidget*);
  void (*stop_loading)(GtkWidget*);
  const char* (*get_uri)(GtkWidget*);
  double (*get_progress)(GtkWidget*);
  GObject* (*action_get_request)(gpointer);
  const char* (*resource_get_uri)(GObject*);
  const char* (*request_get_uri)(GObject*);
  // WebKitGTK 2.40 and later.
  void (*evaluate)(GtkWidget*, const char*, gssize, const char*, const char*, GCancellable*, GAsyncReadyCallback,
                   gpointer);
  GObject* (*evaluate_finish)(GtkWidget*, GAsyncResult*, GError**);
  // Before 2.40.
  void (*run_js)(GtkWidget*, const char*, GCancellable*, GAsyncReadyCallback, gpointer);
  gpointer (*run_js_finish)(GtkWidget*, GAsyncResult*, GError**);
  GObject* (*result_value)(gpointer);
  void (*result_unref)(gpointer);
  char* (*to_json)(GObject*, unsigned);
  // libsoup's, reached through WebKitGTK's own dependencies.
  const char* (*cookie_name)(gpointer);
  const char* (*cookie_value)(gpointer);
  const char* (*cookie_domain)(gpointer);
  const char* (*cookie_path)(gpointer);
  void (*cookie_free)(gpointer);
  gpointer (*cookie_new)(const char*, const char*, const char*, const char*, int);
  void (*cookie_set_secure)(gpointer, gboolean);
};

WebKit wk;
bool tried = false;
gchar* missing = nullptr;
GMutex loading;

template <typename T>
bool find(void* lib, const char* name, T& slot, bool required = true) {
  slot = reinterpret_cast<T>(dlsym(lib, name));
  return slot != nullptr || !required;
}

const gchar* load_now() {
  tried = true;
  void* lib = nullptr;
  for (const char* name : {"libwebkit2gtk-4.1.so.0", "libwebkit2gtk-4.0.so.37"}) {
    lib = dlopen(name, RTLD_NOW | RTLD_LOCAL);
    if (lib != nullptr) break;
  }
  if (lib == nullptr) {
    missing = g_strdup(
        "This needs WebKitGTK, which isn't installed. Install webkit2gtk-4.1 (Arch, Fedora: webkit2gtk4.1; "
        "Debian, Ubuntu: libwebkit2gtk-4.1-0), then restart Hon");
    return missing;
  }
  bool ok = find(lib, "webkit_web_context_new_ephemeral", wk.context_new_ephemeral) &&
            find(lib, "webkit_web_view_new_with_context", wk.view_new_with_context) &&
            find(lib, "webkit_web_context_get_cookie_manager", wk.context_get_cookie_manager) &&
            find(lib, "webkit_cookie_manager_set_accept_policy", wk.set_accept_policy) &&
            find(lib, "webkit_cookie_manager_get_cookies", wk.get_cookies) &&
            find(lib, "webkit_cookie_manager_get_cookies_finish", wk.get_cookies_finish) &&
            find(lib, "webkit_cookie_manager_add_cookie", wk.add_cookie) &&
            find(lib, "webkit_cookie_manager_add_cookie_finish", wk.add_cookie_finish) &&
            find(lib, "webkit_web_view_get_settings", wk.get_settings) &&
            find(lib, "webkit_web_view_load_alternate_html", wk.load_alternate_html) &&
            find(lib, "webkit_web_view_load_uri", wk.load_uri) && find(lib, "webkit_web_view_reload", wk.reload) &&
            find(lib, "webkit_web_view_stop_loading", wk.stop_loading) &&
            find(lib, "webkit_web_view_get_uri", wk.get_uri) &&
            find(lib, "webkit_web_view_get_estimated_load_progress", wk.get_progress) &&
            find(lib, "webkit_navigation_action_get_request", wk.action_get_request) &&
            find(lib, "webkit_uri_request_get_uri", wk.request_get_uri) &&
            find(lib, "webkit_web_resource_get_uri", wk.resource_get_uri) &&
            find(lib, "webkit_web_view_evaluate_javascript", wk.evaluate, false) &&
            find(lib, "webkit_web_view_evaluate_javascript_finish", wk.evaluate_finish, false) &&
            find(lib, "webkit_web_view_run_javascript", wk.run_js, false) &&
            find(lib, "webkit_web_view_run_javascript_finish", wk.run_js_finish, false) &&
            find(lib, "webkit_javascript_result_get_js_value", wk.result_value, false) &&
            find(lib, "webkit_javascript_result_unref", wk.result_unref, false) &&
            find(lib, "jsc_value_to_json", wk.to_json) &&
            find(lib, "soup_cookie_get_name", wk.cookie_name) && find(lib, "soup_cookie_get_value", wk.cookie_value) &&
            find(lib, "soup_cookie_get_domain", wk.cookie_domain) &&
            find(lib, "soup_cookie_get_path", wk.cookie_path) && find(lib, "soup_cookie_free", wk.cookie_free) &&
            find(lib, "soup_cookie_new", wk.cookie_new) && find(lib, "soup_cookie_set_secure", wk.cookie_set_secure);
  bool evaluates = (wk.evaluate && wk.evaluate_finish) ||
                   (wk.run_js && wk.run_js_finish && wk.result_value && wk.result_unref);
  if (!ok || !evaluates) {
    const char* why = dlerror();
    missing = g_strdup_printf("This WebKitGTK is missing something Hon needs (%s). Update it, then restart Hon",
                              why ? why : "too old");
  }
  return missing;
}

// Null when WebKitGTK is ready, otherwise why not.
const gchar* load() {
  g_mutex_lock(&loading);
  const gchar* why = tried ? missing : load_now();
  g_mutex_unlock(&loading);
  return why;
}

struct Page {
  GtkWidget* window;
  GtkWidget* view;
  GObject* context;
  bool hidden;
  bool crashed;
  // Window pages only: Hon's notice (load failed, site not answering) and a progress bar.
  GtkWidget* bar;
  GtkWidget* label;
  GtkWidget* progress;
  // What to load once the starting cookies are in.
  int adding;
  gchar* url;
  gchar* html;
};

std::map<int64_t, Page> pages;
int64_t next_id = 1;
int hon = -1;  // the socket to Hon

// Takes ownership of [message]. Hon gone means nothing is left to do.
void tell_hon(FlValue* message) {
  bool sent = wire_write(hon, message);
  fl_value_unref(message);
  if (!sent) _exit(0);
}

// Takes ownership of [value].
void send(const char* method, int64_t id, FlValue* value) {
  FlValue* m = fl_value_new_list();
  fl_value_append_take(m, fl_value_new_string("event"));
  fl_value_append_take(m, fl_value_new_string(method));
  fl_value_append_take(m, fl_value_new_int(id));
  fl_value_append_take(m, value != nullptr ? value : fl_value_new_null());
  tell_hon(m);
}

int64_t id_of(gpointer data) { return GPOINTER_TO_INT(data); }

void close_page(int64_t id) {
  auto it = pages.find(id);
  if (it == pages.end()) return;
  Page page = it->second;
  pages.erase(it);
  g_free(page.url);
  g_free(page.html);
  wk.stop_loading(page.view);
  gtk_widget_destroy(page.window);
  g_object_unref(page.context);
}

// Logs what each page loads and what fails, for blank pages: HON_WEB_LOG=1 prints it,
// HON_WEB_LOG=<file> appends to that file.
FILE* log_file() {
  static FILE* out = nullptr;
  static bool opened = false;
  if (!opened) {
    opened = true;
    const char* to = g_getenv("HON_WEB_LOG");
    if (g_strcmp0(to, "1") == 0) {
      out = stderr;
    } else if (to != nullptr && *to != 0) {
      out = fopen(to, "a");
    }
  }
  return out;
}

bool logging() { return log_file() != nullptr; }

void log_line(gpointer data, const char* what, const char* uri, const char* detail = nullptr) {
  FILE* out = log_file();
  if (out == nullptr) return;
  fprintf(out, "[hon web %d] %s %s%s%s\n", GPOINTER_TO_INT(data), what, uri ? uri : "", detail ? ": " : "",
          detail ? detail : "");
  fflush(out);
}

void on_resource_failed(GObject* resource, GError* error, gpointer data) {
  log_line(data, "failed", wk.resource_get_uri(resource), error ? error->message : nullptr);
}

void on_resource(GtkWidget*, GObject* resource, GObject*, gpointer data) {
  log_line(data, "request", wk.resource_get_uri(resource));
  g_signal_connect(resource, "failed", G_CALLBACK(on_resource_failed), data);
}

// What the page shows: its title, visible text and frames with their sizes.
constexpr char kShows[] =
    "JSON.stringify({title: document.title, text: (document.body && document.body.innerText || '').trim()"
    ".replace(/\\s+/g, ' ').slice(0, 300), frames: Array.from(document.querySelectorAll('iframe')).map(f => {"
    "const r = f.getBoundingClientRect(); return (f.src || 'about:blank').slice(0, 80) + ' ' + Math.round(r.width) +"
    " 'x' + Math.round(r.height); })})";

void logged_shows(GObject* view, GAsyncResult* result, gpointer data) {
  g_autofree char* json = nullptr;
  if (wk.evaluate_finish) {
    GObject* value = wk.evaluate_finish(GTK_WIDGET(view), result, nullptr);
    if (value != nullptr) {
      json = wk.to_json(value, 0);
      g_object_unref(value);
    }
  }
  log_line(data, "shows", json);
}

gboolean log_shows(gpointer data) {
  auto it = pages.find(GPOINTER_TO_INT(data));
  if (it != pages.end() && wk.evaluate) {
    wk.evaluate(it->second.view, kShows, -1, nullptr, nullptr, nullptr, logged_shows, data);
  }
  return G_SOURCE_REMOVE;
}

void on_any_load(GtkWidget* view, int event, gpointer data) {
  static const char* names[] = {"started", "redirected", "committed", "finished"};
  log_line(data, event >= 0 && event < 4 ? names[event] : "load", wk.get_uri(view));
  if (event == 3) {
    log_shows(data);
    g_timeout_add_seconds(10, log_shows, data);
  }
}

gboolean on_tls_failed(GtkWidget*, char* uri, GObject*, int errors, gpointer data) {
  g_autofree gchar* detail = g_strdup_printf("TLS errors 0x%x (a VPN or proxy that intercepts HTTPS?)", errors);
  log_line(data, "failed", uri, detail);
  return FALSE;
}

Page* page_of(gpointer data) {
  auto it = pages.find(id_of(data));
  return it == pages.end() ? nullptr : &it->second;
}

void on_load_changed(GtkWidget* view, int event, gpointer data) {
  // WEBKIT_LOAD_STARTED is 0, WEBKIT_LOAD_FINISHED 3.
  if (event != 0 && event != 3) return;
  if (Page* page = page_of(data); page && page->progress) {
    gtk_widget_set_visible(page->progress, event == 0);
    if (event == 0) gtk_progress_bar_set_fraction(GTK_PROGRESS_BAR(page->progress), 0.05);
  }
  FlValue* value = fl_value_new_map();
  const char* uri = wk.get_uri(view);
  fl_value_set_string_take(value, "url", fl_value_new_string(uri ? uri : ""));
  fl_value_set_string_take(value, "finished", fl_value_new_bool(event == 3));
  send("page", id_of(data), value);
}

void on_progress(GtkWidget* view, GParamSpec*, gpointer data) {
  double done = wk.get_progress(view);
  if (Page* page = page_of(data); page && page->progress) {
    gtk_progress_bar_set_fraction(GTK_PROGRESS_BAR(page->progress), done);
  }
  send("progress", id_of(data), fl_value_new_int(static_cast<int64_t>(done * 100)));
}

gboolean on_load_failed(GtkWidget*, int, char* uri, GError* error, gpointer data) {
  log_line(data, "load failed", uri, error ? error->message : nullptr);
  // A load cut short by another one (102, 302) isn't a failure.
  if (error != nullptr && error->code != 102 && error->code != 302) {
    send("error", id_of(data), fl_value_new_string(error->message));
  }
  return FALSE;
}

void on_crashed(GtkWidget*, int, gpointer data) {
  log_line(data, "crashed", nullptr);
  auto it = pages.find(id_of(data));
  if (it == pages.end()) return;
  it->second.crashed = true;
  if (!it->second.hidden) send("error", it->first, fl_value_new_string("The page stopped working. Reload it"));
}

// Pages that open new windows (window.open, target=_blank) go on in the same one.
GtkWidget* on_create(GtkWidget* view, gpointer action, gpointer) {
  const char* uri = wk.request_get_uri(wk.action_get_request(action));
  if (uri != nullptr && (g_str_has_prefix(uri, "https://") || g_str_has_prefix(uri, "http://"))) {
    wk.load_uri(view, uri);
  }
  return nullptr;
}

// The notice's Reload: Hon hears of it, so it can start counting again.
void on_bar_response(GtkInfoBar*, int, gpointer data) {
  Page* page = page_of(data);
  if (page == nullptr) return;
  page->crashed = false;
  wk.reload(page->view);
  send("reloaded", id_of(data), nullptr);
}

gboolean on_delete(GtkWidget*, GdkEvent*, gpointer data) {
  int64_t id = id_of(data);
  close_page(id);
  send("closed", id, nullptr);
  return TRUE;
}

void set_bool(GObject* settings, const char* name, gboolean value) {
  if (g_object_class_find_property(G_OBJECT_GET_CLASS(settings), name) != nullptr) {
    g_object_set(settings, name, value, nullptr);
  }
}

void load(Page& page) {
  if (page.html != nullptr) {
    wk.load_alternate_html(page.view, page.html, page.url, page.url);
  } else {
    wk.load_uri(page.view, page.url);
  }
}

void cookie_added(GObject* manager, GAsyncResult* result, gpointer data) {
  wk.add_cookie_finish(manager, result, nullptr);
  auto it = pages.find(id_of(data));
  if (it != pages.end() && --it->second.adding == 0) load(it->second);
}

const char* map_string(FlValue* map, const char* key) {
  FlValue* v = fl_value_get_type(map) == FL_VALUE_TYPE_MAP ? fl_value_lookup_string(map, key) : nullptr;
  return v && fl_value_get_type(v) == FL_VALUE_TYPE_STRING ? fl_value_get_string(v) : nullptr;
}

int64_t open_page(const char* url, const char* html, bool hidden, bool images, const char* title, FlValue* cookies) {
  int64_t id = next_id++;
  // Each page gets its own profile in memory, gone when the page closes.
  GObject* context = wk.context_new_ephemeral();
  // Cloudflare's check runs in a frame from challenges.cloudflare.com and needs its cookie.
  wk.set_accept_policy(wk.context_get_cookie_manager(context), 0);
  GtkWidget* view = wk.view_new_with_context(context);
  GObject* settings = wk.get_settings(view);
  set_bool(settings, "enable-javascript", TRUE);
  set_bool(settings, "enable-html5-local-storage", TRUE);
  // A hidden page for a browser check has them: without, Cloudflare's waits some 10 s before it goes on.
  set_bool(settings, "auto-load-images", !hidden || images);
  // A hidden page only needs the site's scripts.
  set_bool(settings, "enable-media", !hidden);
  set_bool(settings, "enable-webaudio", !hidden);
  set_bool(settings, "enable-webgl", !hidden);
  gpointer data = GINT_TO_POINTER(id);
  g_signal_connect(view, "web-process-terminated", G_CALLBACK(on_crashed), data);
  if (logging()) {
    g_signal_connect(view, "resource-load-started", G_CALLBACK(on_resource), data);
    g_signal_connect(view, "load-changed", G_CALLBACK(on_any_load), data);
    g_signal_connect(view, "load-failed-with-tls-errors", G_CALLBACK(on_tls_failed), data);
    if (hidden) g_signal_connect(view, "load-failed", G_CALLBACK(on_load_failed), data);
  }
  GtkWidget* window;
  GtkWidget *bar = nullptr, *label = nullptr, *progress = nullptr, *content = view;
  if (hidden) {
    window = gtk_offscreen_window_new();
    gtk_window_set_default_size(GTK_WINDOW(window), 1280, 800);
  } else {
    window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    gtk_window_set_title(GTK_WINDOW(window), title ? title : "Hon");
    gtk_window_set_default_size(GTK_WINDOW(window), 1000, 780);
    gtk_window_set_position(GTK_WINDOW(window), GTK_WIN_POS_CENTER);
    g_signal_connect(view, "load-changed", G_CALLBACK(on_load_changed), data);
    g_signal_connect(view, "notify::estimated-load-progress", G_CALLBACK(on_progress), data);
    g_signal_connect(view, "load-failed", G_CALLBACK(on_load_failed), data);
    g_signal_connect(view, "create", G_CALLBACK(on_create), data);
    g_signal_connect(window, "delete-event", G_CALLBACK(on_delete), data);

    // [notice | Reload] above the page, a thin progress bar over its top edge.
    bar = gtk_info_bar_new_with_buttons("Reload", 1, nullptr);
    gtk_info_bar_set_message_type(GTK_INFO_BAR(bar), GTK_MESSAGE_WARNING);
    label = gtk_label_new("");
    gtk_label_set_line_wrap(GTK_LABEL(label), TRUE);
    gtk_label_set_xalign(GTK_LABEL(label), 0);
    gtk_container_add(GTK_CONTAINER(gtk_info_bar_get_content_area(GTK_INFO_BAR(bar))), label);
    gtk_widget_set_no_show_all(bar, TRUE);
    gtk_widget_show(label);
    g_signal_connect(bar, "response", G_CALLBACK(on_bar_response), data);
    progress = gtk_progress_bar_new();
    gtk_widget_set_valign(progress, GTK_ALIGN_START);
    gtk_widget_set_no_show_all(progress, TRUE);
    GtkWidget* overlay = gtk_overlay_new();
    gtk_container_add(GTK_CONTAINER(overlay), view);
    gtk_overlay_add_overlay(GTK_OVERLAY(overlay), progress);
    gtk_overlay_set_overlay_pass_through(GTK_OVERLAY(overlay), progress, TRUE);
    content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_box_pack_start(GTK_BOX(content), bar, FALSE, FALSE, 0);
    gtk_box_pack_start(GTK_BOX(content), overlay, TRUE, TRUE, 0);
  }
  gtk_container_add(GTK_CONTAINER(window), content);
  gtk_widget_show_all(window);
  Page& page = pages[id] = Page{window, view, context, hidden, false, bar, label, progress, 0, g_strdup(url), g_strdup(html)};
  // Cookies the extension already has for the site, such as a passed browser check.
  if (cookies != nullptr && fl_value_get_type(cookies) == FL_VALUE_TYPE_LIST) {
    GObject* jar = wk.context_get_cookie_manager(context);
    for (size_t i = 0; i < fl_value_get_length(cookies); i++) {
      FlValue* c = fl_value_get_list_value(cookies, i);
      const char *name = map_string(c, "name"), *value = map_string(c, "value"), *domain = map_string(c, "domain");
      if (name == nullptr || value == nullptr || domain == nullptr) continue;
      const char* path = map_string(c, "path");
      gpointer cookie = wk.cookie_new(name, value, domain, path ? path : "/", -1);
      wk.cookie_set_secure(cookie, TRUE);
      page.adding++;
      wk.add_cookie(jar, cookie, nullptr, cookie_added, data);
      wk.cookie_free(cookie);
    }
  }
  if (page.adding == 0) load(page);
  return id;
}

// A call from Hon, answered by its number.
using Call = int64_t;

struct Pending {
  Call call;
  GtkWidget* view;
};

// Answers with [value] and takes ownership of it.
void ok(Call call, FlValue* value = nullptr) {
  FlValue* m = fl_value_new_list();
  fl_value_append_take(m, fl_value_new_string("ok"));
  fl_value_append_take(m, fl_value_new_int(call));
  fl_value_append_take(m, value != nullptr ? value : fl_value_new_null());
  tell_hon(m);
}

void fail(Call call, const char* code, const char* message) {
  FlValue* m = fl_value_new_list();
  fl_value_append_take(m, fl_value_new_string("error"));
  fl_value_append_take(m, fl_value_new_int(call));
  fl_value_append_take(m, fl_value_new_string(code));
  fl_value_append_take(m, fl_value_new_string(message));
  tell_hon(m);
}

void not_implemented(Call call) {
  FlValue* m = fl_value_new_list();
  fl_value_append_take(m, fl_value_new_string("none"));
  fl_value_append_take(m, fl_value_new_int(call));
  tell_hon(m);
}

// The script's value as JSON, as WebView2 and Android give it.
FlValue* json_of(GObject* value) {
  g_autofree char* s = value ? wk.to_json(value, 0) : nullptr;
  return s ? fl_value_new_string(s) : fl_value_new_null();
}

void evaluated(GObject*, GAsyncResult* result, gpointer data) {
  auto* p = static_cast<Pending*>(data);
  FlValue* out;
  if (wk.evaluate_finish) {
    GObject* value = wk.evaluate_finish(p->view, result, nullptr);
    out = json_of(value);
    if (value != nullptr) g_object_unref(value);
  } else {
    gpointer js = wk.run_js_finish(p->view, result, nullptr);
    out = json_of(js ? wk.result_value(js) : nullptr);
    if (js != nullptr) wk.result_unref(js);
  }
  ok(p->call, out);
  g_object_unref(p->view);
  delete p;
}

void got_cookies(GObject* manager, GAsyncResult* result, gpointer data) {
  auto* p = static_cast<Pending*>(data);
  GList* cookies = wk.get_cookies_finish(manager, result, nullptr);
  FlValue* list = fl_value_new_list();
  for (GList* l = cookies; l != nullptr; l = l->next) {
    FlValue* c = fl_value_new_map();
    fl_value_set_string_take(c, "name", fl_value_new_string(wk.cookie_name(l->data)));
    fl_value_set_string_take(c, "value", fl_value_new_string(wk.cookie_value(l->data)));
    const char* domain = wk.cookie_domain(l->data);
    const char* path = wk.cookie_path(l->data);
    fl_value_set_string_take(c, "domain", fl_value_new_string(domain ? domain : ""));
    fl_value_set_string_take(c, "path", fl_value_new_string(path ? path : "/"));
    fl_value_append_take(list, c);
  }
  g_list_free_full(cookies, wk.cookie_free);
  ok(p->call, list);
  g_object_unref(p->view);
  delete p;
}

const char* string_arg(FlValue* args, const char* key) {
  FlValue* v = args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP ? fl_value_lookup_string(args, key) : nullptr;
  return v && fl_value_get_type(v) == FL_VALUE_TYPE_STRING ? fl_value_get_string(v) : nullptr;
}

int64_t int_arg(FlValue* args, const char* key) {
  FlValue* v = args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP ? fl_value_lookup_string(args, key) : nullptr;
  return v && fl_value_get_type(v) == FL_VALUE_TYPE_INT ? fl_value_get_int(v) : 0;
}

bool bool_arg(FlValue* args, const char* key) {
  FlValue* v = args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP ? fl_value_lookup_string(args, key) : nullptr;
  return v && fl_value_get_type(v) == FL_VALUE_TYPE_BOOL && fl_value_get_bool(v);
}

Page* page_arg(FlValue* args) {
  auto it = pages.find(int_arg(args, "id"));
  return it == pages.end() ? nullptr : &it->second;
}

void loaded(GObject*, GAsyncResult* result, gpointer data) {
  auto call = static_cast<Call>(GPOINTER_TO_SIZE(data));
  auto* why = static_cast<const gchar*>(g_task_propagate_pointer(G_TASK(result), nullptr));
  ok(call, why ? fl_value_new_string(why) : nullptr);
}

void on_call(Call call, const gchar* name, FlValue* args) {
  if (g_strcmp0(name, "available") == 0) {
    // Loading takes 25-50 ms, so it happens off the main thread.
    GTask* task = g_task_new(nullptr, nullptr, loaded, GSIZE_TO_POINTER(static_cast<gsize>(call)));
    g_task_run_in_thread(task, [](GTask* t, gpointer, gpointer, GCancellable*) {
      g_task_return_pointer(t, const_cast<gchar*>(load()), nullptr);
    });
    g_object_unref(task);
    return;
  }
  if (const gchar* why = load()) return fail(call, "missing", why);
  if (g_strcmp0(name, "open") == 0) {
    const char* url = string_arg(args, "url");
    if (url == nullptr) return fail(call, "args", "no url");
    FlValue* cookies = fl_value_get_type(args) == FL_VALUE_TYPE_MAP ? fl_value_lookup_string(args, "cookies") : nullptr;
    return ok(call, fl_value_new_int(open_page(url, string_arg(args, "html"), bool_arg(args, "hidden"), bool_arg(args, "images"),
                                               string_arg(args, "title"), cookies)));
  }
  if (g_strcmp0(name, "close") == 0) {
    close_page(int_arg(args, "id"));
    return ok(call);
  }
  Page* page = page_arg(args);
  if (page == nullptr) return fail(call, "closed", "The page is closed");
  if (g_strcmp0(name, "eval") == 0) {
    if (page->crashed) return fail(call, "crashed", "The page stopped working");
    const char* js = string_arg(args, "js");
    auto* p = new Pending{call, GTK_WIDGET(g_object_ref(page->view))};
    if (wk.evaluate) {
      wk.evaluate(page->view, js ? js : "null", -1, nullptr, nullptr, nullptr, evaluated, p);
    } else {
      wk.run_js(page->view, js ? js : "null", nullptr, evaluated, p);
    }
  } else if (g_strcmp0(name, "cookies") == 0) {
    const char* url = string_arg(args, "url");
    auto* p = new Pending{call, GTK_WIDGET(g_object_ref(page->view))};
    wk.get_cookies(wk.context_get_cookie_manager(page->context), url ? url : "", nullptr, got_cookies, p);
  } else if (g_strcmp0(name, "userAgent") == 0) {
    g_autofree gchar* ua = nullptr;
    g_object_get(wk.get_settings(page->view), "user-agent", &ua, nullptr);
    ok(call, fl_value_new_string(ua ? ua : ""));
  } else if (g_strcmp0(name, "reload") == 0) {
    page->crashed = false;
    wk.reload(page->view);
    ok(call);
  } else if (g_strcmp0(name, "notice") == 0) {
    // What the page is for (info), or what went wrong (warning).
    const char* text = string_arg(args, "text");
    if (page->bar != nullptr) {
      if (text != nullptr) gtk_label_set_text(GTK_LABEL(page->label), text);
      gtk_info_bar_set_message_type(GTK_INFO_BAR(page->bar),
                                    bool_arg(args, "warning") ? GTK_MESSAGE_WARNING : GTK_MESSAGE_INFO);
      gtk_widget_set_visible(page->bar, text != nullptr);
    }
    ok(call);
  } else if (g_strcmp0(name, "present") == 0) {
    gtk_window_present(GTK_WINDOW(page->window));
    ok(call);
  } else {
    not_implemented(call);
  }
}

WireReader* reader = nullptr;

gboolean on_hon(gint fd, GIOCondition, gpointer) {
  bool open = reader->fill(fd);
  while (FlValue* m = reader->next()) {
    size_t n = fl_value_get_type(m) == FL_VALUE_TYPE_LIST ? fl_value_get_length(m) : 0;
    const char* kind = n > 0 && fl_value_get_type(fl_value_get_list_value(m, 0)) == FL_VALUE_TYPE_STRING
                           ? fl_value_get_string(fl_value_get_list_value(m, 0))
                           : "";
    if (g_strcmp0(kind, "quit") == 0) {
      fl_value_unref(m);
      _exit(0);
    }
    if (g_strcmp0(kind, "call") == 0 && n == 4) {
      on_call(fl_value_get_int(fl_value_get_list_value(m, 1)), fl_value_get_string(fl_value_get_list_value(m, 2)),
              fl_value_get_list_value(m, 3));
    }
    fl_value_unref(m);
  }
  // Hon quit or crashed: the pages go with it.
  if (!open) _exit(0);
  return G_SOURCE_CONTINUE;
}

}  // namespace

int web_helper_main(int fd, int64_t first_id) {
  hon = fd;
  // WebKit's own processes mustn't hold Hon's socket open.
  fcntl(hon, F_SETFD, FD_CLOEXEC);
  next_id = first_id > 0 ? first_id : 1;
  reader = new WireReader();
  g_unix_fd_add(hon, static_cast<GIOCondition>(G_IO_IN | G_IO_HUP | G_IO_ERR), on_hon, nullptr);
  gtk_main();
  return 0;
}
