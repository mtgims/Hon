#include <gtk/gtk.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "memory.h"
#include "my_application.h"
#include "web_pages.h"

// Value of "ui.renderer" in the user's settings, "auto" if unset. Read here
// because the display backend must be chosen before GTK starts.
static gchar* renderer_setting() {
  g_autofree gchar* path =
      g_build_filename(g_get_user_data_dir(), "io.reader.hon",
                       "settings.json", nullptr);
  g_autofree gchar* text = nullptr;
  if (!g_file_get_contents(path, &text, nullptr, nullptr)) {
    return g_strdup("auto");
  }
  g_autoptr(GRegex) re = g_regex_new("\"ui\\.renderer\"\\s*:\\s*\"(\\w+)\"",
                                     (GRegexCompileFlags)0,
                                     (GRegexMatchFlags)0, nullptr);
  g_autoptr(GMatchInfo) m = nullptr;
  if (g_regex_match(re, text, (GRegexMatchFlags)0, &m)) {
    return g_match_info_fetch(m, 1);
  }
  return g_strdup("auto");
}

// Opens the display with the backend the settings ask for.
//
// Desktops export GDK_BACKEND as a preference list for the whole session
// (Omarchy: "wayland,x11,*"), so its presence alone is not a choice made for
// this app. An explicit setting always applies; "auto" gives way only to a
// variable that names one backend.
static void choose_backend(const gchar* renderer) {
  const gchar* env = g_getenv("GDK_BACKEND");
  const gchar* want = nullptr;
  if (strcmp(renderer, "x11") == 0) {
    want = "x11,*";
  } else if (strcmp(renderer, "wayland") == 0) {
    want = "wayland,*";
  } else if (strcmp(renderer, "auto") == 0 &&
             (env == nullptr || strpbrk(env, ",*") != nullptr) &&
             access("/proc/driver/nvidia/version", F_OK) == 0) {
    // Flutter 3.50's Wayland presenter has a separate NVIDIA path that can
    // show stale frames; XWayland does not use it.
    want = "x11,*";
  }
  if (want == nullptr) {
    return;
  }
  // GDK reads the variable only while opening the display. Put it back after,
  // so programs started from here (the browser) get the session's value.
  g_autofree gchar* old = g_strdup(env);
  g_setenv("GDK_BACKEND", want, TRUE);
  gtk_init_check(nullptr, nullptr);
  if (old != nullptr) {
    g_setenv("GDK_BACKEND", old, TRUE);
  } else {
    g_unsetenv("GDK_BACKEND");
  }
}

int main(int argc, char** argv) {
  g_autofree gchar* renderer = renderer_setting();
  // A renderer variable set by the user wins over the setting.
  if (strcmp(renderer, "software") == 0) {
    g_setenv("FLUTTER_LINUX_RENDERER", "software", FALSE);
  }
  // WebKitGTK's DMABUF renderer draws sign-in and check windows plain white on
  // NVIDIA (seen with 2.54 on an RTX 3060, X11 and Wayland). Those pages are
  // light, so they always draw the older way. Set before any thread starts.
  g_setenv("WEBKIT_DISABLE_DMABUF_RENDERER", "1", FALSE);
  give_memory_back();
  // Hon started this copy to hold its web pages (web_helper.cc): --hon-web-helper <fd> <first id>.
  if (argc == 4 && strcmp(argv[1], "--hon-web-helper") == 0) {
    g_set_prgname(APPLICATION_ID);
    choose_backend(renderer);
    if (!gtk_init_check(nullptr, nullptr)) return 1;
    return web_helper_main(atoi(argv[2]), g_ascii_strtoll(argv[3], nullptr, 10));
  }
  // Sets the program name, which GTK copies into the window class.
  g_autoptr(MyApplication) app = my_application_new();
  choose_backend(renderer);
  return g_application_run(G_APPLICATION(app), argc, argv);
}
