#ifndef RUNNER_WINDOW_FRAME_H_
#define RUNNER_WINDOW_FRAME_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// What the app has to say about its window, over the "modulo/window"
// channel it has on Windows too. Here the system keeps the window's title
// bar, so all there is to ask is for the window to cover the whole screen,
// with nothing of the desktop around it, and to come back from that:
// "setFullscreen", with a bool. "state" answers how the window is, and
// "changed" tells Dart whenever that changes: whether it is maximized,
// whether it has the focus, and whether it covers the whole screen.
//
// That last is so only when the app asked for it. A window the desktop
// made to cover the screen, by a shortcut of its own, say, is the desktop's
// to bring back, and the app is not told that it covers the screen; asked
// to cover the screen then, the app has it from there on.
//
// Lasts as long as |window| does.
void window_frame_attach(GtkWindow* window, FlBinaryMessenger* messenger);

#endif  // RUNNER_WINDOW_FRAME_H_
