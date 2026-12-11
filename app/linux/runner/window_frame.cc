#include "window_frame.h"

#include <cstring>

namespace {

struct WindowFrame {
  GtkWindow* window;
  FlMethodChannel* channel;

  // Whether the app asked for the window to cover the whole screen, and
  // the window has not come back from that since. The desktop grants it a
  // moment later, or not at all; until the window is seen to come back,
  // the app is answered that it covers the screen.
  gboolean asked;

  // How the desktop last said the window is.
  gboolean fullscreen;
  gboolean maximized;
  gboolean active;

  // What Dart was last told, so that it is told only of a change.
  gboolean told;
  gboolean told_fullscreen;
  gboolean told_maximized;
  gboolean told_active;
};

FlValue* State(const WindowFrame* self) {
  FlValue* state = fl_value_new_map();
  fl_value_set_string_take(state, "maximized",
                           fl_value_new_bool(self->maximized));
  fl_value_set_string_take(state, "active", fl_value_new_bool(self->active));
  fl_value_set_string_take(state, "fullscreen", fl_value_new_bool(self->asked));
  return state;
}

void Report(WindowFrame* self) {
  if (self->told && self->told_fullscreen == self->asked &&
      self->told_maximized == self->maximized &&
      self->told_active == self->active) {
    return;
  }
  self->told = TRUE;
  self->told_fullscreen = self->asked;
  self->told_maximized = self->maximized;
  self->told_active = self->active;
  g_autoptr(FlValue) state = State(self);
  fl_method_channel_invoke_method(self->channel, "changed", state, nullptr,
                                  nullptr, nullptr);
}

void SetFullscreen(WindowFrame* self, gboolean fullscreen) {
  self->asked = fullscreen;
  if (!fullscreen) {
    gtk_window_unfullscreen(self->window);
  } else if (!self->fullscreen) {
    gtk_window_fullscreen(self->window);
  }
  // Already covering the screen by the desktop's doing, it is the app's
  // from here on, and nothing more is asked of the desktop.
  Report(self);
}

void OnMethodCall(FlMethodChannel* channel, FlMethodCall* call,
                  gpointer user_data) {
  auto* self = static_cast<WindowFrame*>(user_data);
  const gchar* method = fl_method_call_get_name(call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(method, "state") == 0) {
    g_autoptr(FlValue) state = State(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(state));
  } else if (strcmp(method, "setFullscreen") == 0) {
    FlValue* fullscreen = fl_method_call_get_args(call);
    if (fullscreen == nullptr ||
        fl_value_get_type(fullscreen) != FL_VALUE_TYPE_BOOL) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "argument", "Whether to cover the whole screen: a bool.", nullptr));
    } else {
      SetFullscreen(self, fl_value_get_bool(fullscreen));
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    }
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

// The desktop says how the window now is.
gboolean OnWindowState(GtkWidget* widget, GdkEventWindowState* event,
                       gpointer user_data) {
  auto* self = static_cast<WindowFrame*>(user_data);
  const GdkWindowState state = event->new_window_state;
  const gboolean fullscreen = (state & GDK_WINDOW_STATE_FULLSCREEN) != 0;
  // Back from covering the screen, whoever brought it back: by the app's
  // asking, or from the desktop's own shortcut or menu.
  if (self->fullscreen && !fullscreen) {
    self->asked = FALSE;
  }
  self->fullscreen = fullscreen;
  self->maximized = (state & GDK_WINDOW_STATE_MAXIMIZED) != 0;
  self->active = (state & GDK_WINDOW_STATE_FOCUSED) != 0;
  Report(self);
  // Others are told of it too.
  return FALSE;
}

void Free(gpointer data) {
  auto* self = static_cast<WindowFrame*>(data);
  g_clear_object(&self->channel);
  g_free(self);
}

}  // namespace

void window_frame_attach(GtkWindow* window, FlBinaryMessenger* messenger) {
  WindowFrame* self = g_new0(WindowFrame, 1);
  self->window = window;
  // Until the desktop says otherwise, once the window is shown.
  self->active = TRUE;
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel =
      fl_method_channel_new(messenger, "modulo/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, OnMethodCall, self,
                                            nullptr);
  g_signal_connect(window, "window-state-event", G_CALLBACK(OnWindowState),
                   self);
  // Freed with the window, after which neither is heard from.
  g_object_set_data_full(G_OBJECT(window), "modulo-window-frame", self, Free);
}
