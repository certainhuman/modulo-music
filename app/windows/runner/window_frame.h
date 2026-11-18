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
// has, over the "modulo/window" channel, the caption goes; the strip along
// the top of the window, apart from Dart's buttons at its right end, moves
// the window as the caption did (dragging, snapping to an edge,
// double-clicking to maximize, right-clicking for the system menu); and the
// top edge still resizes it. Dart's buttons minimize, maximize and close it,
// and Dart is told when the window is maximized or restored, and when it
// gains or loses focus.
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
  // Lets the parts of Flutter's view that are caption fall through to the
  // top-level window, which says what they are.
  static LRESULT CALLBACK ViewProc(HWND hwnd, UINT message, WPARAM wparam,
                                   LPARAM lparam, UINT_PTR id, DWORD_PTR data);

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // Whether a point, in the window's client coordinates, is on the strip
  // that moves the window.
  bool InCaption(POINT point) const;

  // Whether a point is on the band along the top edge that resizes it.
  bool OnTopEdge(POINT point) const;

  int ResizeBorderHeight() const;
  double Scale() const;
  flutter::EncodableValue State() const;
  void Report();

  HWND window_;
  HWND view_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  bool enabled_ = false;
  // In logical pixels, as Dart lays them out.
  double caption_height_ = 0;
  double buttons_width_ = 0;

  bool maximized_ = false;
  bool active_ = true;
};

#endif  // RUNNER_WINDOW_FRAME_H_
