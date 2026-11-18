#include "window_frame.h"

#include <commctrl.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <windowsx.h>

#include <cmath>

namespace {

constexpr UINT_PTR kViewSubclassId = 1;

// The smallest the window can be made, in logical pixels: the app is laid
// out to fit a phone this size.
constexpr double kMinimumWidth = 360;
constexpr double kMinimumHeight = 560;

double NumberIn(const flutter::EncodableMap& map, const char* key) {
  const auto found = map.find(flutter::EncodableValue(key));
  if (found == map.end()) {
    return 0;
  }
  if (const auto* number = std::get_if<double>(&found->second)) {
    return *number;
  }
  if (const auto* number = std::get_if<int32_t>(&found->second)) {
    return *number;
  }
  return 0;
}

}  // namespace

WindowFrame::WindowFrame(HWND window, HWND view,
                         flutter::BinaryMessenger* messenger)
    : window_(window), view_(view) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "modulo/window",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleMethodCall(call, std::move(result));
  });
  SetWindowSubclass(view_, ViewProc, kViewSubclassId,
                    reinterpret_cast<DWORD_PTR>(this));
  maximized_ = IsZoomed(window_) != 0;
}

WindowFrame::~WindowFrame() {
  RemoveWindowSubclass(view_, ViewProc, kViewSubclassId);
  channel_->SetMethodCallHandler(nullptr);
}

void WindowFrame::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "enable") {
    if (const auto* arguments =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      caption_height_ = NumberIn(*arguments, "captionHeight");
      buttons_width_ = NumberIn(*arguments, "buttonsWidth");
    }
    enabled_ = true;
    // The frame is worked out again, now without the caption.
    SetWindowPos(window_, nullptr, 0, 0, 0, 0,
                 SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                     SWP_NOACTIVATE);
    result->Success(State());
  } else if (method == "minimize") {
    ShowWindow(window_, SW_MINIMIZE);
    result->Success();
  } else if (method == "toggleMaximize") {
    ShowWindow(window_, IsZoomed(window_) ? SW_RESTORE : SW_MAXIMIZE);
    result->Success();
  } else if (method == "close") {
    // As the system's close button does, so the app shuts down as usual.
    PostMessage(window_, WM_SYSCOMMAND, SC_CLOSE, 0);
    result->Success();
  } else {
    result->NotImplemented();
  }
}

std::optional<LRESULT> WindowFrame::HandleMessage(HWND hwnd, UINT message,
                                                  WPARAM wparam,
                                                  LPARAM lparam) {
  switch (message) {
    case WM_NCCALCSIZE: {
      if (!enabled_ || !wparam) {
        break;
      }
      // The system's frame stays on the left, right and bottom, where the
      // window is resized from, and goes from the top, where the caption
      // was: the client area reaches the top of the window.
      auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
      const LONG top = params->rgrc[0].top;
      const LRESULT result = DefWindowProc(hwnd, message, wparam, lparam);
      if (result != 0) {
        return result;
      }
      params->rgrc[0].top = top;
      // Maximized, the window reaches past the edges of the screen by its
      // resize border, which would hide the top of the page.
      if (IsZoomed(hwnd)) {
        params->rgrc[0].top += ResizeBorderHeight();
      }
      return 0;
    }

    case WM_NCHITTEST: {
      if (!enabled_) {
        break;
      }
      // The left, right and bottom edges, as the system has them.
      const LRESULT hit = DefWindowProc(hwnd, message, wparam, lparam);
      if (hit != HTCLIENT) {
        return hit;
      }
      POINT point{GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
      ScreenToClient(hwnd, &point);
      if (OnTopEdge(point)) {
        return HTTOP;
      }
      if (InCaption(point)) {
        return HTCAPTION;
      }
      return HTCLIENT;
    }

    case WM_SIZE: {
      if (wparam == SIZE_MINIMIZED) {
        break;
      }
      const bool maximized = wparam == static_cast<WPARAM>(SIZE_MAXIMIZED);
      if (maximized != maximized_) {
        maximized_ = maximized;
        Report();
      }
      // The child view is resized by the window as usual.
      break;
    }

    case WM_ACTIVATE: {
      const bool active = LOWORD(wparam) != WA_INACTIVE;
      if (active != active_) {
        active_ = active;
        Report();
      }
      break;
    }

    case WM_GETMINMAXINFO: {
      auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
      const double scale = Scale();
      info->ptMinTrackSize.x = std::lround(kMinimumWidth * scale);
      info->ptMinTrackSize.y = std::lround(kMinimumHeight * scale);
      return 0;
    }
  }
  return std::nullopt;
}

// static
LRESULT CALLBACK WindowFrame::ViewProc(HWND hwnd, UINT message, WPARAM wparam,
                                       LPARAM lparam, UINT_PTR id,
                                       DWORD_PTR data) {
  auto* frame = reinterpret_cast<WindowFrame*>(data);
  if (message == WM_NCHITTEST && frame->enabled_) {
    POINT point{GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
    ScreenToClient(frame->window_, &point);
    if (frame->OnTopEdge(point) || frame->InCaption(point)) {
      // Passed on to the window beneath, the top-level one.
      return HTTRANSPARENT;
    }
  }
  return DefSubclassProc(hwnd, message, wparam, lparam);
}

bool WindowFrame::InCaption(POINT point) const {
  RECT client;
  GetClientRect(window_, &client);
  const double scale = Scale();
  return point.y >= 0 && point.y < caption_height_ * scale && point.x >= 0 &&
         point.x < client.right - buttons_width_ * scale;
}

bool WindowFrame::OnTopEdge(POINT point) const {
  return !IsZoomed(window_) && point.y >= 0 &&
         point.y < ResizeBorderHeight();
}

int WindowFrame::ResizeBorderHeight() const {
  const UINT dpi = FlutterDesktopGetDpiForHWND(window_);
  return GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi) +
         GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi);
}

double WindowFrame::Scale() const {
  return FlutterDesktopGetDpiForHWND(window_) / 96.0;
}

flutter::EncodableValue WindowFrame::State() const {
  return flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("maximized"),
       flutter::EncodableValue(maximized_)},
      {flutter::EncodableValue("active"), flutter::EncodableValue(active_)},
  });
}

void WindowFrame::Report() {
  channel_->InvokeMethod("changed",
                         std::make_unique<flutter::EncodableValue>(State()));
}
