#include "window_frame.h"

#include <commctrl.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <windowsx.h>

#include <cmath>

namespace {

constexpr UINT_PTR kViewSubclassId = 1;

// Posted to the window to do what Dart asked once its message has been
// answered: both run loops of their own until the user is done.
constexpr UINT kStartDragMessage = WM_APP + 0x4D;
constexpr UINT kSystemMenuMessage = WM_APP + 0x4E;

// The smallest the window can be made, in logical pixels: the app is laid
// out to fit a phone this size.
constexpr double kMinimumWidth = 360;
constexpr double kMinimumHeight = 560;

// What of the window's style makes its frame, and lets the system maximize
// it and put it along an edge of the screen: gone while it covers the
// whole screen. It can still be minimized, from the taskbar.
constexpr LONG_PTR kFrameStyle = WS_CAPTION | WS_THICKFRAME | WS_MAXIMIZEBOX;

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
    if (!fullscreen_) {
      ShowWindow(window_, IsZoomed(window_) ? SW_RESTORE : SW_MAXIMIZE);
    }
    result->Success();
  } else if (method == "close") {
    // As the system's close button does, so the app shuts down as usual.
    PostMessage(window_, WM_SYSCOMMAND, SC_CLOSE, 0);
    result->Success();
  } else if (method == "startDrag") {
    // Over the whole screen there is nowhere to move it to, and nothing in
    // the system's menu that it could do.
    if (!fullscreen_) {
      PostMessage(window_, kStartDragMessage, 0, 0);
    }
    result->Success();
  } else if (method == "showSystemMenu") {
    if (!fullscreen_) {
      PostMessage(window_, kSystemMenuMessage, 0, 0);
    }
    result->Success();
  } else if (method == "setFullscreen") {
    const auto* fullscreen = std::get_if<bool>(call.arguments());
    if (fullscreen == nullptr) {
      result->Error("argument", "Whether to cover the whole screen: a bool.");
      return;
    }
    SetFullscreen(*fullscreen);
    // How it went, whether or not anything changed.
    Report();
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
      if (fullscreen_) {
        // All of the window is the page's: it has no frame.
        return 0;
      }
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
      return HTCLIENT;
    }

    case kStartDragMessage:
      StartDrag();
      return 0;

    case kSystemMenuMessage:
      ShowSystemMenu();
      return 0;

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

    case WM_SYSCOMMAND: {
      if (!fullscreen_) {
        break;
      }
      // From the system's menu by the keyboard, say: while it covers the
      // whole screen it is not moved, resized or maximized, and restored
      // only from being minimized.
      const WPARAM command = wparam & 0xFFF0;
      if (command == SC_MOVE || command == SC_SIZE ||
          command == SC_MAXIMIZE || (command == SC_RESTORE && !IsIconic(hwnd))) {
        return 0;
      }
      break;
    }

    case WM_DISPLAYCHANGE:
      // The screen it covers is another size now.
      if (fullscreen_ && !IsIconic(hwnd)) {
        CoverScreen();
      }
      break;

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
    if (frame->OnTopEdge(point)) {
      // Passed on to the window beneath, the top-level one.
      return HTTRANSPARENT;
    }
  }
  return DefSubclassProc(hwnd, message, wparam, lparam);
}

void WindowFrame::StartDrag() {
  // Let go already, as by a quick flick, there is nothing to move it with:
  // the system would go on moving it until the next click.
  if ((GetKeyState(VK_LBUTTON) & 0x8000) == 0) {
    return;
  }
  POINT cursor;
  GetCursorPos(&cursor);
  // As if the button had gone down on the caption: the system moves the
  // window until it is let go, and snaps it as it would from there.
  ReleaseCapture();
  SendMessage(window_, WM_NCLBUTTONDOWN, HTCAPTION,
              MAKELPARAM(cursor.x, cursor.y));
  // The system took the button's release, which Flutter's view still waits
  // for: without it, the view would take the button as held.
  GetCursorPos(&cursor);
  ScreenToClient(view_, &cursor);
  SendMessage(view_, WM_LBUTTONUP, 0, MAKELPARAM(cursor.x, cursor.y));
}

void WindowFrame::ShowSystemMenu() {
  HMENU menu = GetSystemMenu(window_, FALSE);
  if (menu == nullptr) {
    return;
  }
  // As the system has it from the caption: what cannot be done now is
  // grayed out.
  const bool maximized = IsZoomed(window_) != 0;
  const auto enable = [menu](UINT item, bool enabled) {
    EnableMenuItem(menu, item,
                   MF_BYCOMMAND | (enabled ? MF_ENABLED : MF_GRAYED));
  };
  enable(SC_RESTORE, maximized);
  enable(SC_MOVE, !maximized);
  enable(SC_SIZE, !maximized);
  enable(SC_MINIMIZE, true);
  enable(SC_MAXIMIZE, !maximized);
  enable(SC_CLOSE, true);
  POINT cursor;
  GetCursorPos(&cursor);
  const UINT align = GetSystemMetrics(SM_MENUDROPALIGNMENT) != 0
                         ? TPM_RIGHTALIGN
                         : TPM_LEFTALIGN;
  const BOOL command =
      TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | align, cursor.x,
                     cursor.y, 0, window_, nullptr);
  if (command != 0) {
    PostMessage(window_, WM_SYSCOMMAND, static_cast<WPARAM>(command), 0);
  }
}

void WindowFrame::SetFullscreen(bool fullscreen) {
  if (fullscreen == fullscreen_ || IsIconic(window_)) {
    return;
  }
  const LONG_PTR style = GetWindowLongPtr(window_, GWL_STYLE);
  if (fullscreen) {
    // Where it is on the screen, rather than where it would be restored
    // to: along an edge of the screen, those differ. Maximized, it stays
    // so underneath, and is so again when it comes back.
    if (!GetWindowRect(window_, &before_fullscreen_)) {
      return;
    }
    fullscreen_ = true;
    SetWindowLongPtr(window_, GWL_STYLE, style & ~kFrameStyle);
    if (!CoverScreen()) {
      fullscreen_ = false;
      SetWindowLongPtr(window_, GWL_STYLE, style);
      SetWindowPos(window_, nullptr, 0, 0, 0, 0,
                   SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                       SWP_NOACTIVATE);
    }
    return;
  }
  fullscreen_ = false;
  SetWindowLongPtr(window_, GWL_STYLE, style | kFrameStyle);
  const RECT& before = before_fullscreen_;
  SetWindowPos(window_, nullptr, before.left, before.top,
               before.right - before.left, before.bottom - before.top,
               SWP_FRAMECHANGED | SWP_NOZORDER | SWP_NOACTIVATE);
}

bool WindowFrame::CoverScreen() {
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);
  if (!GetMonitorInfo(MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST),
                      &monitor)) {
    return false;
  }
  // A window with no frame that covers its screen exactly is one the
  // taskbar goes under while it is in front.
  const RECT& screen = monitor.rcMonitor;
  return SetWindowPos(window_, nullptr, screen.left, screen.top,
                      screen.right - screen.left, screen.bottom - screen.top,
                      SWP_FRAMECHANGED | SWP_NOZORDER | SWP_NOACTIVATE) != 0;
}

bool WindowFrame::OnTopEdge(POINT point) const {
  return !fullscreen_ && !IsZoomed(window_) && point.y >= 0 &&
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
      {flutter::EncodableValue("fullscreen"),
       flutter::EncodableValue(fullscreen_)},
  });
}

void WindowFrame::Report() {
  channel_->InvokeMethod("changed",
                         std::make_unique<flutter::EncodableValue>(State()));
}
