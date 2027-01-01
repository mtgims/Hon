// Hon's side of the hon/web channel: starts the helper that holds WebKitGTK (web_pages.cc),
// passes calls to it and its events back, and lets it go once no page has been open for a while.
#include <errno.h>
#include <glib-unix.h>
#include <sys/socket.h>
#include <unistd.h>

#include <map>
#include <set>

#include "web_pages.h"
#include "web_wire.h"

namespace {

// With no page open and nothing asked for this long, the helper quits.
constexpr guint kIdleSeconds = 20;

struct Helper {
  GSubprocess* process;
  int fd;
  guint watch;
  WireReader reader;
  std::map<int64_t, FlMethodCall*> waiting;  // by call number
  std::map<int64_t, bool> opening;           // calls that open a page
  std::set<int64_t> pages;
};

FlMethodChannel* channel = nullptr;
Helper* helper = nullptr;
int64_t next_call = 1;
int64_t next_page = 1;
guint idle = 0;
// The helper's answer to "available", kept: WebKitGTK won't appear or go while Hon runs.
bool known = false;
gchar* missing = nullptr;

void respond(FlMethodCall* call, FlMethodResponse* response) {
  fl_method_call_respond(call, response, nullptr);
  g_object_unref(response);
}

void fail(FlMethodCall* call, const char* code, const char* message) {
  respond(call, FL_METHOD_RESPONSE(fl_method_error_response_new(code, message, nullptr)));
}

void ok(FlMethodCall* call, FlValue* value) {
  respond(call, FL_METHOD_RESPONSE(fl_method_success_response_new(value)));
}

void event(const char* method, int64_t id, FlValue* value) {
  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string_take(args, "id", fl_value_new_int(id));
  if (value != nullptr && fl_value_get_type(value) != FL_VALUE_TYPE_NULL) fl_value_set_string(args, "value", value);
  fl_method_channel_invoke_method(channel, method, args, nullptr, nullptr, nullptr);
}

// Forgets the helper. Calls still waiting fail and its pages report closed. [quit] tells it to
// go; [in_watch] when called from its own socket's watch, which GLib then removes.
void drop(bool quit, bool in_watch = false) {
  Helper* h = helper;
  if (h == nullptr) return;
  helper = nullptr;
  if (idle != 0) g_source_remove(idle);
  idle = 0;
  if (quit) {
    g_autoptr(FlValue) m = fl_value_new_list();
    fl_value_append_take(m, fl_value_new_string("quit"));
    wire_write(h->fd, m);
  }
  if (!in_watch) g_source_remove(h->watch);
  close(h->fd);
  g_object_unref(h->process);
  for (auto& [n, call] : h->waiting) {
    fail(call, "crashed", "The web page process stopped");
    g_object_unref(call);
  }
  for (int64_t id : h->pages) event("closed", id, nullptr);
  delete h;
}

gboolean on_idle(gpointer) {
  idle = 0;
  if (helper != nullptr && helper->pages.empty() && helper->waiting.empty()) drop(true);
  return G_SOURCE_REMOVE;
}

void check_idle() {
  if (idle != 0) g_source_remove(idle);
  idle = 0;
  if (helper != nullptr && helper->pages.empty() && helper->waiting.empty()) {
    idle = g_timeout_add_seconds(kIdleSeconds, on_idle, nullptr);
  }
}

const char* item_string(FlValue* list, size_t i) {
  FlValue* v = fl_value_get_list_value(list, i);
  return fl_value_get_type(v) == FL_VALUE_TYPE_STRING ? fl_value_get_string(v) : "";
}

int64_t item_int(FlValue* list, size_t i) {
  FlValue* v = fl_value_get_list_value(list, i);
  return fl_value_get_type(v) == FL_VALUE_TYPE_INT ? fl_value_get_int(v) : 0;
}

void on_message(FlValue* m) {
  size_t n = fl_value_get_type(m) == FL_VALUE_TYPE_LIST ? fl_value_get_length(m) : 0;
  if (n < 2) return;
  const char* kind = item_string(m, 0);
  if (g_strcmp0(kind, "event") == 0 && n == 4) {
    const char* method = item_string(m, 1);
    int64_t id = item_int(m, 2);
    if (g_strcmp0(method, "closed") == 0) helper->pages.erase(id);
    event(method, id, fl_value_get_list_value(m, 3));
    return;
  }
  int64_t number = item_int(m, 1);
  auto it = helper->waiting.find(number);
  if (it == helper->waiting.end()) return;
  FlMethodCall* call = it->second;
  helper->waiting.erase(it);
  bool opens = helper->opening.erase(number) > 0;
  if (g_strcmp0(kind, "ok") == 0 && n == 3) {
    FlValue* value = fl_value_get_list_value(m, 2);
    if (opens && fl_value_get_type(value) == FL_VALUE_TYPE_INT) {
      helper->pages.insert(fl_value_get_int(value));
      next_page = MAX(next_page, fl_value_get_int(value) + 1);
    }
    if (g_strcmp0(fl_method_call_get_name(call), "available") == 0) {
      known = true;
      missing = fl_value_get_type(value) == FL_VALUE_TYPE_STRING ? g_strdup(fl_value_get_string(value)) : nullptr;
    }
    ok(call, value);
  } else if (g_strcmp0(kind, "error") == 0 && n == 4) {
    fail(call, item_string(m, 2), item_string(m, 3));
  } else {
    respond(call, FL_METHOD_RESPONSE(fl_method_not_implemented_response_new()));
  }
  g_object_unref(call);
}

gboolean on_helper(gint fd, GIOCondition, gpointer data) {
  Helper* h = static_cast<Helper*>(data);
  bool open = h->reader.fill(fd);
  while (helper == h) {
    g_autoptr(FlValue) m = h->reader.next();
    if (m == nullptr) break;
    on_message(m);
  }
  if (helper != h) return G_SOURCE_REMOVE;
  if (!open) {
    drop(false, true);
    return G_SOURCE_REMOVE;
  }
  check_idle();
  return G_SOURCE_CONTINUE;
}

Helper* start(GError** error) {
  int fds[2];
  if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, fds) != 0) {
    g_set_error(error, G_IO_ERROR, g_io_error_from_errno(errno), "socketpair: %s", g_strerror(errno));
    return nullptr;
  }
  g_autofree gchar* self = g_file_read_link("/proc/self/exe", error);
  if (self == nullptr) {
    close(fds[0]);
    close(fds[1]);
    return nullptr;
  }
  g_autofree gchar* first = g_strdup_printf("%" G_GINT64_FORMAT, next_page);
  g_autoptr(GSubprocessLauncher) launcher = g_subprocess_launcher_new(G_SUBPROCESS_FLAGS_NONE);
  g_subprocess_launcher_take_fd(launcher, fds[1], 3);
  // How much a page's scripts use before WebKit cleans up grows with the
  // computer's memory: 1 GB, as far as it knows, halves what a browser check takes.
  g_subprocess_launcher_setenv(launcher, "JSC_forceRAMSize", "1073741824", FALSE);
  GSubprocess* process = g_subprocess_launcher_spawn(launcher, error, self, "--hon-web-helper", "3", first, nullptr);
  if (process == nullptr) {
    close(fds[0]);
    return nullptr;
  }
  auto* h = new Helper{process, fds[0], 0, WireReader(), {}, {}, {}};
  h->watch = g_unix_fd_add(fds[0], static_cast<GIOCondition>(G_IO_IN | G_IO_HUP | G_IO_ERR), on_helper, h);
  return h;
}

int64_t int_arg(FlValue* args, const char* key) {
  FlValue* v = args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP ? fl_value_lookup_string(args, key) : nullptr;
  return v && fl_value_get_type(v) == FL_VALUE_TYPE_INT ? fl_value_get_int(v) : 0;
}

void on_call(FlMethodChannel*, FlMethodCall* call, gpointer) {
  const gchar* name = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (g_strcmp0(name, "available") == 0 && known) {
    return ok(call, missing ? fl_value_new_string(missing) : nullptr);
  }
  bool opens = g_strcmp0(name, "open") == 0;
  if (!opens && g_strcmp0(name, "available") != 0) {
    // About a page: one the helper no longer has (it quit or stopped) needs no new helper.
    int64_t id = int_arg(args, "id");
    if (helper == nullptr || helper->pages.count(id) == 0) {
      if (g_strcmp0(name, "close") == 0) return ok(call, nullptr);
      return fail(call, "closed", "The page is closed");
    }
    if (g_strcmp0(name, "close") == 0) helper->pages.erase(id);
  }
  if (helper == nullptr) {
    g_autoptr(GError) error = nullptr;
    helper = start(&error);
    if (helper == nullptr) {
      g_autofree gchar* why = g_strdup_printf("Hon couldn't start its web page process (%s)", error->message);
      return fail(call, "missing", why);
    }
  }
  if (idle != 0) g_source_remove(idle);
  idle = 0;
  int64_t number = next_call++;
  g_autoptr(FlValue) m = fl_value_new_list();
  fl_value_append_take(m, fl_value_new_string("call"));
  fl_value_append_take(m, fl_value_new_int(number));
  fl_value_append_take(m, fl_value_new_string(name));
  if (args != nullptr) {
    fl_value_append(m, args);
  } else {
    fl_value_append_take(m, fl_value_new_null());
  }
  helper->waiting[number] = FL_METHOD_CALL(g_object_ref(call));
  if (opens) helper->opening[number] = true;
  if (!wire_write(helper->fd, m)) drop(false);
}

}  // namespace

void web_pages_register(FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  channel = fl_method_channel_new(messenger, "hon/web", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, on_call, nullptr, nullptr);
}
