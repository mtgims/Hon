#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

// WM_COPYDATA from a second start: a hon:// link, UTF-8 (main.cpp).
constexpr ULONG_PTR kHonLinkData = 0x484F4E;

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // hon/window: setFullscreen(bool), isFullscreen(), keepAwake(bool), and
  // place({width, height, maximized}), sent before the window shows. "placed"
  // goes back the same way when the user changes it.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> window_channel_;
  void SetFullscreen(bool on);
  void Place(const flutter::EncodableMap& at);
  void TellPlaced();

  // hon/links (lib/core/links.dart): "open" with a link a second start sent.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> links_channel_;

  // hon/motion (lib/platform/motion.dart): "reduced" answers whether Windows'
  // animation effects are off, and "changed" tells when that changes.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> motion_channel_;
  bool motion_reduced_ = false;
  bool start_maximized_ = false;
  bool fullscreen_ = false;
  LONG saved_style_ = 0;
  WINDOWPLACEMENT saved_placement_{sizeof(WINDOWPLACEMENT)};
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
