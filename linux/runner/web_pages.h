#ifndef RUNNER_WEB_PAGES_H_
#define RUNNER_WEB_PAGES_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Web pages for extensions over the hon/web channel (lib/ui/web_login.dart): hidden pages
// for host.browser.run, and a window for sign-in and browser checks. WebKitGTK is loaded
// the first time one is needed, so Hon runs without it.
void web_pages_register(FlBinaryMessenger* messenger, GtkWindow* parent);

#endif  // RUNNER_WEB_PAGES_H_
