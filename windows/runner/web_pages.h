#ifndef RUNNER_WEB_PAGES_H_
#define RUNNER_WEB_PAGES_H_

#include <flutter/binary_messenger.h>
#include <windows.h>

// Web pages for extensions over the hon/web channel (lib/ui/web_login.dart), in WebView2:
// hidden pages for host.browser.run, and a window for sign-in and browser checks. The
// same contract as linux/runner/web_pages.cc.
void WebPagesRegister(flutter::BinaryMessenger* messenger, HWND parent);

// Closes every page; the channel goes with the engine.
void WebPagesShutdown();

#endif  // RUNNER_WEB_PAGES_H_
