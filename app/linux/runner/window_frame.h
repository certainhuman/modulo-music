#ifndef RUNNER_WINDOW_FRAME_H_
#define RUNNER_WINDOW_FRAME_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// The window's frame, over the "modulo/window" channel it has on Windows
// too.
//
// Unless MODULO_TITLE_BAR=system is set, the system draws no title bar:
// GTK draws the window's edges, with a shadow round it and rounded corners
// where the desktop composites windows, and the rest of the window is the
// app's, which draws its own title bar. A desktop that would draw its own
// title bar, as KDE's does, leaves such a window to draw its own, on
// Wayland and on X11. The edges resize the window, as GTK has them. Dart
// says where the window is moved from: when something there is dragged,
// Dart asks for the window to be moved ("startDrag"), and the desktop moves
// it as from its own title bar, snapping it to an edge; when it is
// right-clicked, Dart asks for the desktop's menu for the window
// ("showSystemMenu"), where it has one. "minimize", "toggleMaximize" and
// "close" are the app's buttons. "enable" answers how the window is, or
// nothing where the system keeps its title bar, and which buttons the
// desktop's title bars have, at which end and in what order, as GTK's
// decoration layout says, with pictures of their glyphs from its icon
// theme; "changed" says them again when either changes.
//
// Either way, Dart can have the window cover the whole screen, with
// nothing of the desktop around it, and come back from that:
// "setFullscreen", with a bool. "state" answers how the window is, and
// "changed" tells Dart whenever that changes: whether it is maximized,
// whether it has the focus, whether it covers the whole screen, and how
// round its corners are, which the app leaves clear.
//
// It covers the whole screen only when the app asked for it. A window the
// desktop made to cover the screen, by a shortcut of its own, say, is the
// desktop's to bring back, and the app is not told that it covers the
// screen; asked to cover the screen then, the app has it from there on.
//
// Called before |view| is realized: the system's title bar can only be
// taken away before. Lasts as long as |window| does.
void window_frame_attach(GtkWindow* window, FlView* view,
                         FlBinaryMessenger* messenger);

#endif  // RUNNER_WINDOW_FRAME_H_
