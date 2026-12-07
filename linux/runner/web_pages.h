#ifndef RUNNER_WEB_PAGES_H_
#define RUNNER_WEB_PAGES_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Web pages for extensions over the hon/web channel (lib/ui/web_login.dart): hidden pages
// for host.browser.run, and a window for sign-in and browser checks.
//
// WebKitGTK runs in a helper process (this same program, started with --hon-web-helper),
// started the first time a page is needed and told to quit once none has been open for a
// while, so its libraries and memory don't stay in Hon. Hon runs without WebKitGTK installed.
void web_pages_register(FlBinaryMessenger* messenger);

// The helper's main loop, talking to Hon over [fd]. Page ids start at [first_id], so an id Hon
// still holds from an earlier helper never names a new page.
int web_helper_main(int fd, int64_t first_id);

#endif  // RUNNER_WEB_PAGES_H_
