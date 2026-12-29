#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>

#include <algorithm>
#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "web_pages.h"

namespace {

// The smallest window Hon's screens are laid out for, at 96 DPI.
constexpr int kMinWidth = 640;
constexpr int kMinHeight = 480;

int IntIn(const flutter::EncodableMap& map, const char* key) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return 0;
  if (const auto* number = std::get_if<int32_t>(&it->second)) return *number;
  return 0;
}

// Settings › Accessibility › Visual effects › Animation effects, turned off.
bool MotionReduced() {
  BOOL animated = TRUE;
  SystemParametersInfo(SPI_GETCLIENTAREAANIMATION, 0, &animated, 0);
  return !animated;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "hon/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto* arg = std::get_if<bool>(call.arguments());
        const bool on = arg != nullptr && *arg;
        if (call.method_name() == "setFullscreen") {
          SetFullscreen(on);
          result->Success();
        } else if (call.method_name() == "isFullscreen") {
          result->Success(flutter::EncodableValue(fullscreen_));
        } else if (call.method_name() == "keepAwake") {
          // Per thread; this is the platform thread, which lives as long as
          // the app.
          SetThreadExecutionState(on ? ES_CONTINUOUS | ES_DISPLAY_REQUIRED
                                     : ES_CONTINUOUS);
          result->Success();
        } else if (call.method_name() == "place") {
          if (const auto* at =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            Place(*at);
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  // Links Hon starts with reach Dart as arguments, so "initial" has nothing.
  links_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "hon/links",
          &flutter::StandardMethodCodec::GetInstance());
  links_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "initial") {
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  motion_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "hon/motion",
          &flutter::StandardMethodCodec::GetInstance());
  motion_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "reduced") {
          motion_reduced_ = MotionReduced();
          result->Success(flutter::EncodableValue(motion_reduced_));
        } else {
          result->NotImplemented();
        }
      });

  WebPagesRegister(flutter_controller_->engine()->messenger(), GetHandle());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (start_maximized_) {
      ::ShowWindow(GetHandle(), SW_SHOWMAXIMIZED);
    } else {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetFullscreen(bool on) {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr || on == fullscreen_) {
    return;
  }
  if (on) {
    saved_style_ = GetWindowLong(hwnd, GWL_STYLE);
    GetWindowPlacement(hwnd, &saved_placement_);
    MONITORINFO monitor{sizeof(MONITORINFO)};
    GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &monitor);
    SetWindowLong(hwnd, GWL_STYLE, saved_style_ & ~WS_OVERLAPPEDWINDOW);
    const RECT& r = monitor.rcMonitor;
    SetWindowPos(hwnd, HWND_TOP, r.left, r.top, r.right - r.left,
                 r.bottom - r.top, SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  } else {
    SetWindowLong(hwnd, GWL_STYLE, saved_style_);
    SetWindowPlacement(hwnd, &saved_placement_);
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                     SWP_FRAMECHANGED);
  }
  fullscreen_ = on;
}

void FlutterWindow::Place(const flutter::EncodableMap& at) {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  const auto maximized = at.find(flutter::EncodableValue("maximized"));
  if (maximized != at.end()) {
    const auto* on = std::get_if<bool>(&maximized->second);
    start_maximized_ = on != nullptr && *on;
  }
  int width = IntIn(at, "width");
  int height = IntIn(at, "height");
  if (width < kMinWidth || height < kMinHeight) return;
  const double scale = FlutterDesktopGetDpiForHWND(hwnd) / 96.0;
  MONITORINFO monitor{sizeof(MONITORINFO)};
  GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &monitor);
  const RECT& work = monitor.rcWork;
  width = std::min(static_cast<int>(width * scale),
                   static_cast<int>(work.right - work.left));
  height = std::min(static_cast<int>(height * scale),
                    static_cast<int>(work.bottom - work.top));
  SetWindowPos(hwnd, nullptr, 0, 0, width, height,
               SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
}

void FlutterWindow::TellPlaced() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr || !window_channel_ || fullscreen_ ||
      !IsWindowVisible(hwnd)) {
    return;
  }
  WINDOWPLACEMENT now{sizeof(WINDOWPLACEMENT)};
  if (!GetWindowPlacement(hwnd, &now) || now.showCmd == SW_SHOWMINIMIZED) {
    return;
  }
  const double scale = FlutterDesktopGetDpiForHWND(hwnd) / 96.0;
  const RECT& r = now.rcNormalPosition;
  flutter::EncodableMap at;
  at[flutter::EncodableValue("width")] =
      flutter::EncodableValue(static_cast<int>((r.right - r.left) / scale));
  at[flutter::EncodableValue("height")] =
      flutter::EncodableValue(static_cast<int>((r.bottom - r.top) / scale));
  at[flutter::EncodableValue("maximized")] =
      flutter::EncodableValue(now.showCmd == SW_SHOWMAXIMIZED);
  window_channel_->InvokeMethod(
      "placed", std::make_unique<flutter::EncodableValue>(std::move(at)));
}

void FlutterWindow::OnDestroy() {
  WebPagesShutdown();
  window_channel_ = nullptr;
  motion_channel_ = nullptr;
  links_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_SETTINGCHANGE:
      if (motion_channel_ && MotionReduced() != motion_reduced_) {
        motion_reduced_ = !motion_reduced_;
        motion_channel_->InvokeMethod(
            "changed",
            std::make_unique<flutter::EncodableValue>(motion_reduced_));
      }
      break;
    case WM_GETMINMAXINFO: {
      const double scale = FlutterDesktopGetDpiForHWND(hwnd) / 96.0;
      auto* limits = reinterpret_cast<MINMAXINFO*>(lparam);
      limits->ptMinTrackSize.x = static_cast<LONG>(kMinWidth * scale);
      limits->ptMinTrackSize.y = static_cast<LONG>(kMinHeight * scale);
      return 0;
    }
    case WM_EXITSIZEMOVE:
      TellPlaced();
      break;
    case WM_SIZE:
      // Maximized or put back with a button or a key; a drag ends above.
      if (wparam == SIZE_MAXIMIZED || wparam == SIZE_RESTORED) TellPlaced();
      break;
    case WM_COPYDATA: {
      const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
      if (data != nullptr && data->dwData == kHonLinkData && links_channel_) {
        links_channel_->InvokeMethod(
            "open", std::make_unique<flutter::EncodableValue>(std::string(
                        static_cast<const char*>(data->lpData), data->cbData)));
        return TRUE;
      }
      break;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
