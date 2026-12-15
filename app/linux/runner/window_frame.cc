#include "window_frame.h"

#include <cstring>

namespace {

// How round the window's corners are, in logical pixels, where there is a
// shadow round it: as round as Windows 11 has its windows'.
constexpr int kCornerRadius = 8;

// The smallest the window can be made, in logical pixels: the app is laid
// out to fit a phone this size. As on Windows.
constexpr int kMinimumWidth = 360;
constexpr int kMinimumHeight = 560;

// What the window looks like under the app, where the app draws its own
// title bar: black, as before the app's first frame, with the corners of
// the window and of its shadow rounded. Square where it has no shadow, as
// where the desktop does not composite windows, and wherever it meets the
// screen's edges.
constexpr char kStyle[] = R"css(
window.modulo-frame,
window.modulo-frame decoration {
  border-radius: %dpx;
}
window.modulo-frame {
  background-color: #000000;
}
window.modulo-frame.solid-csd,
window.modulo-frame.solid-csd decoration,
window.modulo-frame.maximized,
window.modulo-frame.maximized decoration,
window.modulo-frame.fullscreen,
window.modulo-frame.fullscreen decoration,
window.modulo-frame.tiled,
window.modulo-frame.tiled decoration,
window.modulo-frame.tiled-top,
window.modulo-frame.tiled-top decoration,
window.modulo-frame.tiled-right,
window.modulo-frame.tiled-right decoration,
window.modulo-frame.tiled-bottom,
window.modulo-frame.tiled-bottom decoration,
window.modulo-frame.tiled-left,
window.modulo-frame.tiled-left decoration {
  border-radius: 0;
}
)css";

// The buttons' glyphs are the icon theme's at 16 pixels, as a title bar's
// are (a theme may draw a larger one otherwise: Breeze circles its close
// at 32), and drawn for the app at four times that, as sharp as a screen
// of four times the density needs.
constexpr gint kGlyphSize = 16;
constexpr gint kGlyphScale = 4;

// The buttons' glyphs, by the names the app knows them by.
constexpr const char* kGlyphs[] = {"minimize", "maximize", "restore", "close"};

constexpr GdkWindowState kTiled = static_cast<GdkWindowState>(
    GDK_WINDOW_STATE_TILED | GDK_WINDOW_STATE_TOP_TILED |
    GDK_WINDOW_STATE_RIGHT_TILED | GDK_WINDOW_STATE_BOTTOM_TILED |
    GDK_WINDOW_STATE_LEFT_TILED);

struct WindowFrame {
  GtkWindow* window;
  FlMethodChannel* channel;

  // Whether the app draws the window's title bar, rather than the system.
  gboolean own;

  // The last press of a mouse button in the window, which the desktop is
  // shown when asked to move the window or show its menu; and the hook
  // that keeps it.
  GdkEvent* press;
  gulong press_hook;

  // Whether the app asked for the window to cover the whole screen, and
  // the window has not come back from that since. The desktop grants it a
  // moment later, or not at all; until the window is seen to come back,
  // the app is answered that it covers the screen.
  gboolean asked;

  // How the desktop last said the window is.
  gboolean fullscreen;
  gboolean maximized;
  gboolean tiled;
  gboolean active;

  // What Dart was last told, so that it is told only of a change.
  gboolean told;
  gboolean told_fullscreen;
  gboolean told_maximized;
  gboolean told_active;
  gint told_radius;
};

guint ButtonPressSignal() {
  return g_signal_lookup("button-press-event", GTK_TYPE_WIDGET);
}

// How round the window's corners are now: round where GTK draws a shadow
// round it, unless it meets the screen's edges.
gint CornerRadius(const WindowFrame* self) {
  if (!self->own || self->asked || self->fullscreen || self->maximized ||
      self->tiled) {
    return 0;
  }
  GtkStyleContext* style =
      gtk_widget_get_style_context(GTK_WIDGET(self->window));
  return gtk_style_context_has_class(style, GTK_STYLE_CLASS_CSD)
             ? kCornerRadius
             : 0;
}

// How much of [picture] is drawn on, from 0 to 1.
double Coverage(GdkPixbuf* picture) {
  if (!gdk_pixbuf_get_has_alpha(picture) ||
      gdk_pixbuf_get_n_channels(picture) != 4) {
    return 1;
  }
  const gint width = gdk_pixbuf_get_width(picture);
  const gint height = gdk_pixbuf_get_height(picture);
  const gint stride = gdk_pixbuf_get_rowstride(picture);
  const guchar* pixels = gdk_pixbuf_read_pixels(picture);
  gint drawn = 0;
  for (gint y = 0; y < height; y++) {
    for (gint x = 0; x < width; x++) {
      if (pixels[y * stride + x * 4 + 3] >= 128) {
        drawn++;
      }
    }
  }
  return width * height == 0 ? 0 : static_cast<double>(drawn) / (width * height);
}

// The names in one end of GTK's decoration layout that are buttons the app
// draws: "minimize", "maximize" and "close", in order. The rest, as the
// application's icon or menu, it leaves out.
FlValue* ButtonsIn(const gchar* end) {
  FlValue* buttons = fl_value_new_list();
  g_auto(GStrv) names = g_strsplit(end != nullptr ? end : "", ",", -1);
  for (gchar** name = names; *name != nullptr; name++) {
    g_strstrip(*name);
    if (strcmp(*name, "minimize") == 0 || strcmp(*name, "maximize") == 0 ||
        strcmp(*name, "close") == 0) {
      fl_value_append_take(buttons, fl_value_new_string(*name));
    }
  }
  return buttons;
}

// The window's buttons as the desktop has its own: which, at the start of
// the title bar and at its end, in order, as GTK's decoration layout says
// ("icon:minimize,maximize,close" from KDE's own, "appmenu:close" on
// GNOME's), and pictures of their glyphs from the desktop's icon theme,
// whose window-minimize, window-maximize, window-restore and window-close
// are what its title bars draw. A glyph the theme lacks is left out.
FlValue* Buttons() {
  FlValue* buttons = fl_value_new_map();
  g_autofree gchar* layout = nullptr;
  g_object_get(gtk_settings_get_default(), "gtk-decoration-layout", &layout,
               nullptr);
  g_auto(GStrv) ends = g_strsplit(layout != nullptr ? layout : "", ":", 2);
  const gchar* start = ends[0];
  const gchar* end = start != nullptr ? ends[1] : nullptr;
  fl_value_set_string_take(buttons, "start", ButtonsIn(start));
  fl_value_set_string_take(buttons, "end", ButtonsIn(end));

  FlValue* glyphs = fl_value_new_map();
  GtkIconTheme* theme = gtk_icon_theme_get_default();
  for (const char* glyph : kGlyphs) {
    g_autofree gchar* symbolic = g_strdup_printf("window-%s-symbolic", glyph);
    g_autofree gchar* plain = g_strdup_printf("window-%s", glyph);
    const gchar* names[] = {symbolic, plain, nullptr};
    g_autoptr(GtkIconInfo) icon = gtk_icon_theme_choose_icon(
        theme, names, kGlyphSize, static_cast<GtkIconLookupFlags>(0));
    if (icon == nullptr) {
      continue;
    }
    // Its own file drawn larger, sharp where it is drawn from lines; or,
    // where it has none, as the theme draws it.
    const gchar* file = gtk_icon_info_get_filename(icon);
    g_autoptr(GdkPixbuf) picture =
        file != nullptr ? gdk_pixbuf_new_from_file_at_size(
                              file, kGlyphSize * kGlyphScale,
                              kGlyphSize * kGlyphScale, nullptr)
                        : nullptr;
    if (picture == nullptr) {
      picture = gtk_icon_info_load_icon(icon, nullptr);
    }
    // A close icon that is a badge, as Breeze's red disc with the cross cut
    // out of it, rather than the cross a title bar draws, KDE's own among
    // them, is left to the app, which draws a cross.
    if (picture != nullptr && strcmp(glyph, "close") == 0 &&
        Coverage(picture) > 0.3) {
      continue;
    }
    gchar* png = nullptr;
    gsize length = 0;
    if (picture != nullptr &&
        gdk_pixbuf_save_to_buffer(picture, &png, &length, "png", nullptr,
                                  nullptr)) {
      fl_value_set_string_take(
          glyphs, glyph,
          fl_value_new_uint8_list(reinterpret_cast<const uint8_t*>(png),
                                  length));
    }
    g_free(png);
  }
  fl_value_set_string_take(buttons, "glyphs", glyphs);
  return buttons;
}

// How the window is, and with [buttons], the window's buttons too.
FlValue* State(const WindowFrame* self, gboolean buttons = FALSE) {
  FlValue* state = fl_value_new_map();
  fl_value_set_string_take(state, "maximized",
                           fl_value_new_bool(self->maximized));
  fl_value_set_string_take(state, "active", fl_value_new_bool(self->active));
  fl_value_set_string_take(state, "fullscreen", fl_value_new_bool(self->asked));
  fl_value_set_string_take(state, "cornerRadius",
                           fl_value_new_float(CornerRadius(self)));
  if (buttons) {
    fl_value_set_string_take(state, "buttons", Buttons());
  }
  return state;
}

void Report(WindowFrame* self) {
  const gint radius = CornerRadius(self);
  if (self->told && self->told_fullscreen == self->asked &&
      self->told_maximized == self->maximized &&
      self->told_active == self->active && self->told_radius == radius) {
    return;
  }
  self->told = TRUE;
  self->told_fullscreen = self->asked;
  self->told_maximized = self->maximized;
  self->told_active = self->active;
  self->told_radius = radius;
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

// Moves the window with the pointer, as from a title bar of the desktop's,
// while the button pressed on it is held.
void StartDrag(WindowFrame* self) {
  GdkEvent* press = self->press;
  GdkWindow* window = gtk_widget_get_window(GTK_WIDGET(self->window));
  if (press == nullptr || window == nullptr ||
      press->button.button != GDK_BUTTON_PRIMARY) {
    return;
  }
  GdkDevice* pointer = gdk_event_get_device(press);
  gint x, y;
  GdkModifierType buttons;
  gdk_window_get_device_position(window, pointer, nullptr, nullptr, &buttons);
  // Let go already, as by a quick flick, there is nothing to move it with.
  if ((buttons & GDK_BUTTON1_MASK) == 0) {
    return;
  }
  gdk_device_get_position(pointer, nullptr, &x, &y);
  gtk_window_begin_move_drag(self->window, press->button.button, x, y,
                             press->button.time);

  // The desktop takes the button's release, which Flutter's view still
  // waits for: without it, the view would take the button as held. Given
  // the release after all, the view lets the second go.
  GdkEvent* release = gdk_event_copy(press);
  release->type = GDK_BUTTON_RELEASE;
  release->button.send_event = TRUE;
  // Where the pointer is now.
  gdk_window_get_device_position_double(release->button.window, pointer,
                                        &release->button.x,
                                        &release->button.y, nullptr);
  gtk_main_do_event(release);
  gdk_event_free(release);
}

// Shows the desktop's menu for the window where the pointer was pressed,
// where the desktop has one.
void ShowSystemMenu(WindowFrame* self) {
  GdkWindow* window = gtk_widget_get_window(GTK_WIDGET(self->window));
  if (self->press == nullptr || window == nullptr) {
    return;
  }
  gdk_window_show_window_menu(window, self->press);
}

void OnMethodCall(FlMethodChannel* channel, FlMethodCall* call,
                  gpointer user_data) {
  auto* self = static_cast<WindowFrame*>(user_data);
  const gchar* method = fl_method_call_get_name(call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(method, "state") == 0) {
    g_autoptr(FlValue) state = State(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(state));
  } else if (strcmp(method, "enable") == 0) {
    // Nothing where the system keeps its title bar.
    g_autoptr(FlValue) state = self->own ? State(self, TRUE) : nullptr;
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
  } else if (strcmp(method, "minimize") == 0) {
    gtk_window_iconify(self->window);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "toggleMaximize") == 0) {
    if (!self->asked) {
      if (gtk_window_is_maximized(self->window)) {
        gtk_window_unmaximize(self->window);
      } else {
        gtk_window_maximize(self->window);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "close") == 0) {
    // As the desktop's close button does, so the app shuts down as usual.
    gtk_window_close(self->window);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "startDrag") == 0) {
    // Over the whole screen there is nowhere to move it to, and nothing in
    // the desktop's menu that it could do.
    if (self->own && !self->asked) {
      StartDrag(self);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "showSystemMenu") == 0) {
    if (self->own && !self->asked) {
      ShowSystemMenu(self);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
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
  self->tiled = (state & kTiled) != 0;
  self->active = (state & GDK_WINDOW_STATE_FOCUSED) != 0;
  Report(self);
  // Others are told of it too.
  return FALSE;
}

// Keeps each press of a mouse button in the window, whichever of its
// widgets has it: Flutter's view keeps it to itself.
gboolean OnButtonPress(GSignalInvocationHint* hint, guint count,
                       const GValue* values, gpointer user_data) {
  auto* self = static_cast<WindowFrame*>(user_data);
  if (count < 2) {
    return TRUE;
  }
  auto* widget = GTK_WIDGET(g_value_get_object(&values[0]));
  auto* event = static_cast<GdkEvent*>(g_value_get_boxed(&values[1]));
  // A double click's second press is the first's again.
  if (event == nullptr || event->type != GDK_BUTTON_PRESS ||
      gtk_widget_get_toplevel(widget) != GTK_WIDGET(self->window)) {
    return TRUE;
  }
  g_clear_pointer(&self->press, gdk_event_free);
  self->press = gdk_event_copy(event);
  return TRUE;
}

// The desktop's buttons have changed, in their layout or their theme: Dart
// is told of them, with how the window is.
void OnButtonsChanged(gpointer user_data) {
  auto* self = static_cast<WindowFrame*>(user_data);
  g_autoptr(FlValue) state = State(self, TRUE);
  fl_method_channel_invoke_method(self->channel, "changed", state, nullptr,
                                  nullptr, nullptr);
}

// Takes the system's title bar away: GTK draws the window's edges and
// shadow, and a title bar of its own that is never shown.
void TakeTitleBar(WindowFrame* self, FlView* view) {
  GtkWidget* titlebar = gtk_event_box_new();
  gtk_window_set_titlebar(self->window, titlebar);
  gtk_style_context_add_class(
      gtk_widget_get_style_context(GTK_WIDGET(self->window)), "modulo-frame");

  g_autoptr(GtkCssProvider) style = gtk_css_provider_new();
  g_autofree gchar* css = g_strdup_printf(kStyle, kCornerRadius);
  gtk_css_provider_load_from_data(style, css, -1, nullptr);
  gtk_style_context_add_provider_for_screen(
      gtk_window_get_screen(self->window), GTK_STYLE_PROVIDER(style),
      GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);

  // The window's black, under the app, shows instead of the view's, which
  // would be square at the corners.
  GdkRGBA clear = {0, 0, 0, 0};
  fl_view_set_background_color(view, &clear);

  self->press_hook = g_signal_add_emission_hook(
      ButtonPressSignal(), 0, OnButtonPress, self, nullptr);

  g_signal_connect_swapped(gtk_settings_get_default(),
                           "notify::gtk-decoration-layout",
                           G_CALLBACK(OnButtonsChanged), self);
  g_signal_connect_swapped(gtk_icon_theme_get_default(), "changed",
                           G_CALLBACK(OnButtonsChanged), self);
}

void Free(gpointer data) {
  auto* self = static_cast<WindowFrame*>(data);
  if (self->press_hook != 0) {
    g_signal_remove_emission_hook(ButtonPressSignal(), self->press_hook);
  }
  g_signal_handlers_disconnect_by_data(gtk_settings_get_default(), self);
  g_signal_handlers_disconnect_by_data(gtk_icon_theme_get_default(), self);
  g_clear_pointer(&self->press, gdk_event_free);
  g_clear_object(&self->channel);
  g_free(self);
}

}  // namespace

void window_frame_attach(GtkWindow* window, FlView* view,
                         FlBinaryMessenger* messenger) {
  WindowFrame* self = g_new0(WindowFrame, 1);
  self->window = window;
  // Until the desktop says otherwise, once the window is shown.
  self->active = TRUE;
  self->own = g_strcmp0(g_getenv("MODULO_TITLE_BAR"), "system") != 0;
  if (self->own) {
    TakeTitleBar(self, view);
  }
  // Asked of the view rather than the window, whose size takes in the
  // shadow round it.
  gtk_widget_set_size_request(GTK_WIDGET(view), kMinimumWidth, kMinimumHeight);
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
