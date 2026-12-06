#include "web_pages.h"

#include <WebView2.h>
#include <WebView2EnvironmentOptions.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shlwapi.h>
#include <wrl.h>

#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Make;

namespace {

using Result = std::shared_ptr<flutter::MethodResult<EncodableValue>>;

constexpr wchar_t kWindowClass[] = L"HonWebPage";
constexpr char kMissing[] =
    "This needs the Microsoft Edge WebView2 Runtime, which isn't installed. Get it from "
    "https://go.microsoft.com/fwlink/p/?LinkId=2124703, then restart Hon";

struct Page {
  int64_t id = 0;
  HWND window = nullptr;
  bool hidden = false;
  bool crashed = false;
  std::wstring title;
  std::wstring url;
  std::string html;
  ComPtr<ICoreWebView2Controller> controller;
  ComPtr<ICoreWebView2> web;
};

std::unique_ptr<flutter::MethodChannel<EncodableValue>> channel;
HWND parent = nullptr;
std::map<int64_t, std::shared_ptr<Page>> pages;
int64_t next_id = 1;

// One environment (browser process) for the app's lifetime, made on first use.
ComPtr<ICoreWebView2Environment> environment;
std::string environment_error;
bool environment_started = false;
std::vector<std::function<void()>> waiting;
std::wstring data_dir;

std::wstring Wide(const std::string& s) {
  if (s.empty()) return std::wstring();
  int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring w(n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), w.data(), n);
  return w;
}

std::string Utf8(const wchar_t* w) {
  if (w == nullptr || *w == 0) return std::string();
  int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, nullptr, 0, nullptr, nullptr);
  std::string s(n - 1, '\0');
  WideCharToMultiByte(CP_UTF8, 0, w, -1, s.data(), n, nullptr, nullptr);
  return s;
}

// A string WebView2 allocated, freed after use.
std::string Take(LPWSTR w) {
  std::string s = Utf8(w);
  CoTaskMemFree(w);
  return s;
}

const EncodableValue* Arg(const EncodableValue* args, const char* key) {
  const auto* map = std::get_if<EncodableMap>(args);
  if (map == nullptr) return nullptr;
  auto it = map->find(EncodableValue(key));
  return it == map->end() ? nullptr : &it->second;
}

std::string StringArg(const EncodableValue* args, const char* key, bool* present = nullptr) {
  const auto* s = std::get_if<std::string>(Arg(args, key));
  if (present != nullptr) *present = s != nullptr;
  return s ? *s : std::string();
}

int64_t IntArg(const EncodableValue* args, const char* key) {
  const EncodableValue* v = Arg(args, key);
  if (v == nullptr) return 0;
  if (const auto* i = std::get_if<int32_t>(v)) return *i;
  if (const auto* l = std::get_if<int64_t>(v)) return *l;
  return 0;
}

bool BoolArg(const EncodableValue* args, const char* key) {
  const auto* b = std::get_if<bool>(Arg(args, key));
  return b != nullptr && *b;
}

void Send(const char* method, int64_t id, EncodableValue value = EncodableValue()) {
  if (!channel) return;
  channel->InvokeMethod(method, std::make_unique<EncodableValue>(EncodableMap{
                                    {EncodableValue("id"), EncodableValue(id)},
                                    {EncodableValue("value"), std::move(value)},
                                }));
}

std::shared_ptr<Page> Find(int64_t id) {
  auto it = pages.find(id);
  return it == pages.end() ? nullptr : it->second;
}

void ClosePage(int64_t id) {
  auto page = Find(id);
  if (!page) return;
  pages.erase(id);
  if (page->controller) page->controller->Close();
  if (page->window) DestroyWindow(page->window);
}

LRESULT CALLBACK PageProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  int64_t id = static_cast<int64_t>(GetWindowLongPtr(hwnd, GWLP_USERDATA));
  switch (message) {
    case WM_SIZE:
      if (auto page = Find(id); page && page->controller) {
        RECT r;
        GetClientRect(hwnd, &r);
        page->controller->put_Bounds(r);
      }
      return 0;
    case WM_CLOSE:
      if (Find(id)) {
        ClosePage(id);
        Send("closed", id);
      } else {
        DestroyWindow(hwnd);
      }
      return 0;
  }
  return DefWindowProc(hwnd, message, wparam, lparam);
}

HWND MakeWindow(int64_t id, bool hidden, const std::wstring& title) {
  static bool registered = false;
  HINSTANCE instance = GetModuleHandle(nullptr);
  if (!registered) {
    WNDCLASS wc{};
    wc.lpfnWndProc = PageProc;
    wc.hInstance = instance;
    wc.lpszClassName = kWindowClass;
    wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
    wc.hIcon = LoadIcon(instance, MAKEINTRESOURCE(101));
    RegisterClass(&wc);
    registered = true;
  }
  HWND hwnd;
  if (hidden) {
    // Never shown: a page the user doesn't see.
    hwnd = CreateWindowEx(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, kWindowClass, L"", WS_POPUP, 0, 0, 1280, 800,
                          nullptr, nullptr, instance, nullptr);
  } else {
    UINT dpi = parent ? GetDpiForWindow(parent) : 96;
    int w = MulDiv(1000, dpi, 96), h = MulDiv(780, dpi, 96);
    RECT p{0, 0, w, h};
    if (parent) GetWindowRect(parent, &p);
    int x = p.left + ((p.right - p.left) - w) / 2, y = p.top + ((p.bottom - p.top) - h) / 2;
    // Owned by Hon's window: stays above it and goes with it.
    hwnd = CreateWindowEx(0, kWindowClass, title.c_str(), WS_OVERLAPPEDWINDOW, x, y, w, h, parent, nullptr,
                          instance, nullptr);
  }
  SetWindowLongPtr(hwnd, GWLP_USERDATA, static_cast<LONG_PTR>(id));
  if (!hidden) ShowWindow(hwnd, SW_SHOWNORMAL);
  return hwnd;
}

void WithEnvironment(std::function<void()> then) {
  if (environment || !environment_error.empty()) return then();
  waiting.push_back(std::move(then));
  if (environment_started) return;
  environment_started = true;
  auto done = [](HRESULT hr, ICoreWebView2Environment* env) {
    if (SUCCEEDED(hr) && env != nullptr) {
      environment = env;
    } else {
      environment_error = hr == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)
                              ? std::string(kMissing)
                              : "WebView2 didn't start (error " + std::to_string(hr) + ")";
    }
    auto run = std::move(waiting);
    waiting.clear();
    for (auto& f : run) f();
  };
  auto options = Make<CoreWebView2EnvironmentOptions>();
  // Hidden pages keep running at full speed.
  options->put_AdditionalBrowserArguments(
      L"--disable-background-timer-throttling --disable-renderer-backgrounding "
      L"--disable-backgrounding-occluded-windows");
  HRESULT hr = CreateCoreWebView2EnvironmentWithOptions(
      nullptr, data_dir.empty() ? nullptr : data_dir.c_str(), options.Get(),
      Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
          [done](HRESULT created, ICoreWebView2Environment* env) -> HRESULT {
            done(created, env);
            return S_OK;
          })
          .Get());
  if (FAILED(hr)) done(hr, nullptr);
}

bool SameUrl(const std::wstring& a, const std::wstring& b) { return a == b || a == b + L"/" || a + L"/" == b; }

void SetUp(const std::shared_ptr<Page>& page, const EncodableValue* cookies) {
  ComPtr<ICoreWebView2> web = page->web;
  ComPtr<ICoreWebView2Settings> settings;
  if (SUCCEEDED(web->get_Settings(&settings))) {
    settings->put_IsScriptEnabled(TRUE);
    settings->put_IsStatusBarEnabled(FALSE);
    settings->put_AreDevToolsEnabled(FALSE);
  }
  int64_t id = page->id;

  // Cookies the extension already has for the site, such as a passed browser check.
  ComPtr<ICoreWebView2_2> web2;
  ComPtr<ICoreWebView2CookieManager> jar;
  if (SUCCEEDED(web.As(&web2)) && SUCCEEDED(web2->get_CookieManager(&jar))) {
    if (const auto* list = std::get_if<EncodableList>(cookies)) {
      for (const auto& c : *list) {
        bool named, valued, placed;
        std::string name = StringArg(&c, "name", &named), value = StringArg(&c, "value", &valued),
                    domain = StringArg(&c, "domain", &placed), path = StringArg(&c, "path");
        if (!named || !valued || !placed) continue;
        ComPtr<ICoreWebView2Cookie> cookie;
        if (SUCCEEDED(jar->CreateCookie(Wide(name).c_str(), Wide(value).c_str(), Wide(domain).c_str(),
                                        Wide(path.empty() ? "/" : path).c_str(), &cookie))) {
          cookie->put_IsSecure(TRUE);
          jar->AddOrUpdateCookie(cookie.Get());
        }
      }
    }
  }

  // The given html stands in for the page's own address; a hidden page skips what it
  // doesn't need to run the site's scripts.
  if (!page->html.empty()) web->AddWebResourceRequestedFilter(L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT);
  if (page->hidden) {
    for (auto context : {COREWEBVIEW2_WEB_RESOURCE_CONTEXT_IMAGE, COREWEBVIEW2_WEB_RESOURCE_CONTEXT_MEDIA,
                         COREWEBVIEW2_WEB_RESOURCE_CONTEXT_FONT}) {
      web->AddWebResourceRequestedFilter(L"*", context);
    }
  }
  web->add_WebResourceRequested(
      Callback<ICoreWebView2WebResourceRequestedEventHandler>(
          [id](ICoreWebView2*, ICoreWebView2WebResourceRequestedEventArgs* args) -> HRESULT {
            auto page = Find(id);
            if (!page || !environment) return S_OK;
            COREWEBVIEW2_WEB_RESOURCE_CONTEXT context;
            ComPtr<ICoreWebView2WebResourceRequest> request;
            LPWSTR raw = nullptr;
            args->get_ResourceContext(&context);
            args->get_Request(&request);
            request->get_Uri(&raw);
            std::wstring uri = raw ? raw : L"";
            CoTaskMemFree(raw);
            ComPtr<ICoreWebView2WebResourceResponse> response;
            if (context == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT && !page->html.empty() && SameUrl(uri, page->url)) {
              ComPtr<IStream> body;
              body.Attach(SHCreateMemStream(reinterpret_cast<const BYTE*>(page->html.data()),
                                            static_cast<UINT>(page->html.size())));
              environment->CreateWebResourceResponse(body.Get(), 200, L"OK", L"Content-Type: text/html; charset=utf-8",
                                                     &response);
            } else if (page->hidden && context != COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT) {
              environment->CreateWebResourceResponse(nullptr, 404, L"Not Found", L"", &response);
            }
            if (response) args->put_Response(response.Get());
            return S_OK;
          })
          .Get(),
      nullptr);

  web->add_ProcessFailed(Callback<ICoreWebView2ProcessFailedEventHandler>(
                             [id](ICoreWebView2*, ICoreWebView2ProcessFailedEventArgs*) -> HRESULT {
                               auto page = Find(id);
                               if (!page) return S_OK;
                               page->crashed = true;
                               if (!page->hidden) Send("error", id, EncodableValue("The page stopped working. Reload it"));
                               return S_OK;
                             })
                             .Get(),
                         nullptr);

  // Pages that open new windows (window.open, target=_blank) go on in the same one.
  web->add_NewWindowRequested(Callback<ICoreWebView2NewWindowRequestedEventHandler>(
                                  [id](ICoreWebView2*, ICoreWebView2NewWindowRequestedEventArgs* args) -> HRESULT {
                                    args->put_Handled(TRUE);
                                    LPWSTR uri = nullptr;
                                    args->get_Uri(&uri);
                                    auto page = Find(id);
                                    if (page && uri && (wcsncmp(uri, L"https://", 8) == 0 || wcsncmp(uri, L"http://", 7) == 0)) {
                                      page->web->Navigate(uri);
                                    }
                                    CoTaskMemFree(uri);
                                    return S_OK;
                                  })
                                  .Get(),
                              nullptr);

  if (!page->hidden) {
    web->add_NavigationStarting(
        Callback<ICoreWebView2NavigationStartingEventHandler>(
            [id](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* args) -> HRESULT {
              LPWSTR uri = nullptr;
              args->get_Uri(&uri);
              Send("page", id,
                   EncodableValue(EncodableMap{{EncodableValue("url"), EncodableValue(Take(uri))},
                                               {EncodableValue("finished"), EncodableValue(false)}}));
              // WebView2 has no load progress: show that it started.
              Send("progress", id, EncodableValue(10));
              return S_OK;
            })
            .Get(),
        nullptr);
    web->add_NavigationCompleted(
        Callback<ICoreWebView2NavigationCompletedEventHandler>(
            [id](ICoreWebView2* sender, ICoreWebView2NavigationCompletedEventArgs* args) -> HRESULT {
              BOOL ok = TRUE;
              COREWEBVIEW2_WEB_ERROR_STATUS status = COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
              args->get_IsSuccess(&ok);
              args->get_WebErrorStatus(&status);
              // A load cut short by another one isn't a failure.
              if (!ok && status != COREWEBVIEW2_WEB_ERROR_STATUS_OPERATION_CANCELED) {
                Send("error", id, EncodableValue("The page didn't load (WebView2 error " + std::to_string(status) + ")"));
              }
              LPWSTR uri = nullptr;
              sender->get_Source(&uri);
              Send("page", id,
                   EncodableValue(EncodableMap{{EncodableValue("url"), EncodableValue(Take(uri))},
                                               {EncodableValue("finished"), EncodableValue(true)}}));
              Send("progress", id, EncodableValue(100));
              return S_OK;
            })
            .Get(),
        nullptr);
  }
  web->Navigate(page->url.c_str());
}

void Open(const EncodableValue* args, Result result) {
  bool has_url;
  std::string url = StringArg(args, "url", &has_url);
  if (!has_url) return result->Error("args", "no url");
  std::string dir = StringArg(args, "dir");
  if (!dir.empty() && !environment_started) data_dir = Wide(dir);

  auto page = std::make_shared<Page>();
  page->id = next_id++;
  page->hidden = BoolArg(args, "hidden");
  page->url = Wide(url);
  page->html = StringArg(args, "html");
  std::string title = StringArg(args, "title");
  page->title = Wide(title.empty() ? "Hon" : title);
  page->window = MakeWindow(page->id, page->hidden, page->title);
  pages[page->id] = page;
  EncodableValue cookies = Arg(args, "cookies") ? *Arg(args, "cookies") : EncodableValue();

  WithEnvironment([page, result, cookies]() {
    auto fail = [&](const char* code, const std::string& message) {
      ClosePage(page->id);
      result->Error(code, message);
    };
    if (!Find(page->id)) return result->Error("closed", "The page is closed");
    if (!environment) return fail("missing", environment_error);
    ComPtr<ICoreWebView2Environment10> env10;
    ComPtr<ICoreWebView2ControllerOptions> options;
    if (FAILED(environment.As(&env10)) || FAILED(env10->CreateCoreWebView2ControllerOptions(&options))) {
      return fail("missing", "This WebView2 Runtime is too old. Update it, then restart Hon");
    }
    // Each page gets a profile of its own in memory, gone when the page closes.
    options->put_IsInPrivateModeEnabled(TRUE);
    options->put_ProfileName((L"hon" + std::to_wstring(page->id)).c_str());
    HRESULT hr = env10->CreateCoreWebView2ControllerWithOptions(
        page->window, options.Get(),
        Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
            [page, result, cookies](HRESULT made, ICoreWebView2Controller* controller) -> HRESULT {
              if (!Find(page->id)) {
                if (controller) controller->Close();
                result->Error("closed", "The page is closed");
                return S_OK;
              }
              if (FAILED(made) || controller == nullptr) {
                ClosePage(page->id);
                result->Error("browser", "WebView2 couldn't open the page (error " + std::to_string(made) + ")");
                return S_OK;
              }
              page->controller = controller;
              controller->get_CoreWebView2(&page->web);
              RECT r;
              GetClientRect(page->window, &r);
              controller->put_Bounds(r);
              controller->put_IsVisible(TRUE);
              SetUp(page, &cookies);
              result->Success(EncodableValue(page->id));
              return S_OK;
            })
            .Get());
    if (FAILED(hr)) fail("browser", "WebView2 couldn't open the page (error " + std::to_string(hr) + ")");
  });
}

void OnCall(const flutter::MethodCall<EncodableValue>& call,
            std::unique_ptr<flutter::MethodResult<EncodableValue>> unique) {
  Result result(unique.release());
  const std::string& name = call.method_name();
  const EncodableValue* args = call.arguments();
  if (name == "available") {
    LPWSTR version = nullptr;
    HRESULT hr = GetAvailableCoreWebView2BrowserVersionString(nullptr, &version);
    bool there = SUCCEEDED(hr) && version != nullptr;
    CoTaskMemFree(version);
    return result->Success(there ? EncodableValue() : EncodableValue(std::string(kMissing)));
  }
  if (name == "open") return Open(args, result);
  if (name == "close") {
    ClosePage(IntArg(args, "id"));
    return result->Success();
  }
  auto page = Find(IntArg(args, "id"));
  if (!page || !page->web) return result->Error("closed", "The page is closed");
  if (name == "eval") {
    if (page->crashed) return result->Error("crashed", "The page stopped working");
    std::string js = StringArg(args, "js");
    // The value comes back as JSON, as the contract says.
    HRESULT hr = page->web->ExecuteScript(Wide(js.empty() ? "null" : js).c_str(),
                                          Callback<ICoreWebView2ExecuteScriptCompletedHandler>(
                                              [result](HRESULT ran, LPCWSTR json) -> HRESULT {
                                                if (SUCCEEDED(ran) && json) {
                                                  result->Success(EncodableValue(Utf8(json)));
                                                } else {
                                                  result->Success();
                                                }
                                                return S_OK;
                                              })
                                              .Get());
    if (FAILED(hr)) result->Success();
  } else if (name == "cookies") {
    ComPtr<ICoreWebView2_2> web2;
    ComPtr<ICoreWebView2CookieManager> jar;
    if (FAILED(page->web.As(&web2)) || FAILED(web2->get_CookieManager(&jar))) return result->Success(EncodableList());
    HRESULT hr = jar->GetCookies(
        Wide(StringArg(args, "url")).c_str(),
        Callback<ICoreWebView2GetCookiesCompletedHandler>([result](HRESULT got, ICoreWebView2CookieList* list) -> HRESULT {
          EncodableList out;
          UINT count = 0;
          if (SUCCEEDED(got) && list) list->get_Count(&count);
          for (UINT i = 0; i < count; i++) {
            ComPtr<ICoreWebView2Cookie> c;
            if (FAILED(list->GetValueAtIndex(i, &c))) continue;
            LPWSTR n = nullptr, v = nullptr, d = nullptr, p = nullptr;
            c->get_Name(&n);
            c->get_Value(&v);
            c->get_Domain(&d);
            c->get_Path(&p);
            out.push_back(EncodableValue(EncodableMap{
                {EncodableValue("name"), EncodableValue(Take(n))},
                {EncodableValue("value"), EncodableValue(Take(v))},
                {EncodableValue("domain"), EncodableValue(Take(d))},
                {EncodableValue("path"), EncodableValue(Take(p))},
            }));
          }
          result->Success(EncodableValue(out));
          return S_OK;
        }).Get());
    if (FAILED(hr)) result->Success(EncodableList());
  } else if (name == "userAgent") {
    ComPtr<ICoreWebView2Settings> settings;
    ComPtr<ICoreWebView2Settings2> settings2;
    LPWSTR ua = nullptr;
    if (SUCCEEDED(page->web->get_Settings(&settings)) && SUCCEEDED(settings.As(&settings2))) settings2->get_UserAgent(&ua);
    result->Success(EncodableValue(Take(ua)));
  } else if (name == "reload") {
    page->crashed = false;
    page->web->Reload();
    result->Success();
  } else if (name == "notice") {
    // WebView2 shows its own error pages; a notice (such as a site that doesn't answer)
    // goes in the window's title.
    // What the page is for stays in Hon's page; what went wrong goes in the title too.
    bool has_text;
    std::string text = StringArg(args, "text", &has_text);
    bool warning = has_text && BoolArg(args, "warning");
    SetWindowText(page->window, warning ? (page->title + L" \u2014 " + Wide(text)).c_str() : page->title.c_str());
    result->Success();
  } else if (name == "present") {
    ShowWindow(page->window, SW_SHOWNORMAL);
    SetForegroundWindow(page->window);
    result->Success();
  } else {
    result->NotImplemented();
  }
}

}  // namespace

void WebPagesRegister(flutter::BinaryMessenger* messenger, HWND window) {
  parent = window;
  channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(messenger, "hon/web",
                                                                     &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(OnCall);
}

void WebPagesShutdown() {
  channel = nullptr;
  std::vector<int64_t> ids;
  for (const auto& [id, page] : pages) ids.push_back(id);
  for (int64_t id : ids) ClosePage(id);
  environment = nullptr;
}
