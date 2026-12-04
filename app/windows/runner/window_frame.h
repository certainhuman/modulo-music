#ifndef RUNNER_WINDOW_FRAME_H_
#define RUNNER_WINDOW_FRAME_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <optional>

// The window's own title bar, drawn by Flutter.
//
// Until Dart asks for it, the window keeps the system's caption. Once it
// has, over the "modulo/window" channel, the caption goes and the whole
// window is Flutter's, but for its edges, which still resize it. Dart says
// where the window is moved from: when something there is dragged, Dart
// asks for the window to be moved, and the system moves it as it did from
// the caption (snapping to an edge, out of being maximized); when it is
// right-clicked, Dart asks for the system's menu. Dart's buttons minimize,
// maximize and close the window, and Dart is told when the window is
// maximized or restored, and when it gains or loses focus.
//
// Dart can also have the window cover the whole of the screen it is on,
// with no frame, over the taskbar, and bring it back to where it was.
class WindowFrame {
 public:
  // |window| is the top-level window, |view| Flutter's view inside it.
  WindowFrame(HWND window, HWND view, flutter::BinaryMessenger* messenger);
  ~WindowFrame();

  WindowFrame(const WindowFrame&) = delete;
  WindowFrame& operator=(const WindowFrame&) = delete;

  // Handles the messages to the top-level window that concern its frame,
  // returning nothing for the rest, and for those others need too.
  std::optional<LRESULT> HandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                                       LPARAM lparam);

 private:
  // Lets the band along the top edge of Flutter's view fall through to the
  // top-level window, which resizes the window from it.
  static LRESULT CALLBACK ViewProc(HWND hwnd, UINT message, WPARAM wparam,
                                   LPARAM lparam, UINT_PTR id, DWORD_PTR data);

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // Whether a point is on the band along the top edge that resizes it.
  bool OnTopEdge(POINT point) const;

  int ResizeBorderHeight() const;
  double Scale() const;
  flutter::EncodableValue State() const;
  void Report();

  // Moves the window with the pointer, as from the caption, while the
  // left button is held.
  void StartDrag();

  // Shows the system's menu for the window where the pointer is.
  void ShowSystemMenu();

  // Has the window cover the whole of the screen it is on, without a
  // frame, or brings it back to where it was before, as it was: maximized,
  // or along an edge of the screen.
  void SetFullscreen(bool fullscreen);

  // Puts the window over all of the screen most of it is on.
  bool CoverScreen();

  HWND window_;
  HWND view_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  bool enabled_ = false;

  bool maximized_ = false;
  bool active_ = true;

  // Whether the window covers the whole screen, and where it was before.
  bool fullscreen_ = false;
  RECT before_fullscreen_{};
};

#endif  // RUNNER_WINDOW_FRAME_H_
