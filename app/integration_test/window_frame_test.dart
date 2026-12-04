// The window's own title bar, on the real Windows runner: the system's
// caption is gone and the whole window is Flutter's but for its edges, the
// top edge still resizes it, the system's menu for the window opens where
// the app asks, and the app's buttons maximize, restore and minimize it.
// Asked to, the window covers the whole of the screen it is on, with no
// frame, and comes back where it was: as it was placed, maximized, and on
// another screen where there is one.
// What the runner does is read back from Windows. Moving the window takes a
// real pointer, which a test cannot give without taking the person's: that
// it is asked for is in the widget tests, and that the system moves the
// window is checked by hand.
//
// From app/, on Windows, against a throwaway server (see
// docs/platform-checks.md):
//
//   flutter test integration_test/window_frame_test.dart -d windows --dart-define=MODULO_TEST_SERVER=http://127.0.0.1:4651

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:modulo/app.dart';
import 'package:modulo/auth/token_store.dart';
import 'package:modulo/core/core_info.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/server_providers.dart';
import 'package:modulo/shell/window_frame.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sign_in.dart';

const _server = String.fromEnvironment('MODULO_TEST_SERVER');

// What WM_NCHITTEST answers.
const _client = 1;
const _top = 12;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'the window has the app\'s own title bar',
    skip: !Platform.isWindows,
    (tester) async {
      final state = await WindowChrome.takeOver();
      expect(state, isNotNull, reason: 'the runner took the title bar over');

      SharedPreferences.setMockInitialValues({
        if (_server.isNotEmpty) 'server_url': _server,
      });
      final preferences = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            tokenStoreProvider.overrideWithValue(MemoryTokenStore()),
            offlineStoreProvider.overrideWithValue(MemoryOfflineStore()),
            coreVersionProvider.overrideWithValue('not loaded'),
            windowChromeProvider.overrideWithValue(state),
          ],
          child: const ModuloApp(),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(WindowTitleBar), findsOneWidget);

      final window = _Window.ours();
      final scale = tester.view.devicePixelRatio;
      final width = tester.view.physicalSize.width / scale;

      // The page reaches the top of the window: there is no caption above it.
      expect(window.clientTop, window.top);

      // The strip, its buttons and the page below are all Flutter's: the
      // app moves the window from the strip itself.
      expect(window.viewHit(200, 16, scale), _client);
      expect(window.hit(200, 16, scale), _client);
      expect(window.viewHit(width - 23, 16, scale), _client); // Close
      expect(window.viewHit(width - 69, 16, scale), _client); // Maximize
      expect(window.viewHit(200, 200, scale), _client);
      // The top edge resizes the window.
      expect(window.hit(200, 1, scale), _top);

      // Asked to move the window with no button held, as after a quick
      // flick, it leaves it be and comes back at once.
      final before = window.top;
      await WindowChrome.startDrag();
      await tester.pump(const Duration(milliseconds: 300));
      expect(window.top, before);

      // The system's menu for the window opens where the app asks, with
      // Restore grayed out while the window is not maximized.
      await WindowChrome.showSystemMenu();
      await waitFor(tester, 'the window menu', () => _openMenu() != 0);
      expect(window.grayed(_scRestore), isTrue);
      expect(window.grayed(_scMaximize), isFalse);
      window.cancelMenus();
      await waitFor(tester, 'the menu closed', () => _openMenu() == 0);

      await saveScreenshot(tester, 'w01-title-bar');
      await _readyForAPicture(tester, 'w01-window', window);

      // Maximized from the app's button, the window says so, and the button
      // offers to restore it. The top edge is Flutter's now, not a border.
      await tester.tap(find.byTooltip('Maximize'));
      await waitFor(tester, 'maximized', () => window.maximized);
      await waitFor(tester, 'Restore', () => shown(find.byTooltip('Restore')));
      expect(window.hit(200, 1, tester.view.devicePixelRatio), _client);
      await saveScreenshot(tester, 'w02-maximized');
      await _readyForAPicture(tester, 'w02-window-maximized', window);

      await tester.tap(find.byTooltip('Restore'));
      await waitFor(tester, 'restored', () => !window.maximized);
      await waitFor(
        tester,
        'Maximize',
        () => shown(find.byTooltip('Maximize')),
      );

      // Minimized, and shown again.
      await tester.tap(find.byTooltip('Minimize'));
      await waitFor(tester, 'minimized', () => window.minimized);
      window.restore();
      await waitFor(tester, 'shown again', () => !window.minimized);
      await tester.pump(const Duration(seconds: 1));

      // Asked to cover the whole screen, the window is the screen it is
      // on, edge to edge, all of it the page's, and says so; asked back, it
      // is where it was, with its edges.
      expect(state!.canFullscreen, isTrue);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ModuloApp)),
      );
      bool saidToCover() => container.read(windowStateProvider).fullscreen;
      Future<void> thereAndBack(String where) async {
        final placed = window.rect;
        final screen = window.screen;
        expect(placed, isNot(screen));
        await WindowChrome.setFullscreen(true);
        await waitFor(tester, 'the screen covered, $where', saidToCover);
        expect(window.rect, screen, reason: where);
        expect(window.clientRect, screen, reason: where);
        expect(window.hit(200, 1, tester.view.devicePixelRatio), _client);
        // In front, it is over the taskbar too. Behind something else, as
        // when the person at the computer is using it, that cannot be told.
        if (window.inFront) {
          final (left, _, right, bottom) = screen;
          await waitFor(
            tester,
            'the taskbar under it, $where',
            () => window.isAt((left + right) ~/ 2, bottom - 2),
          );
          debugPrint('over the taskbar, $where');
        } else {
          debugPrint('not in front, $where: the taskbar was not checked');
        }
        // Asked to be moved or maximized, it stays as it is.
        await WindowChrome.startDrag();
        await WindowChrome.toggleMaximize();
        await tester.pump(const Duration(milliseconds: 300));
        expect(window.rect, screen, reason: where);
        await saveScreenshot(tester, 'w03-whole-screen');

        await WindowChrome.setFullscreen(false);
        await waitFor(tester, 'back, $where', () => !saidToCover());
        expect(window.rect, placed, reason: where);
      }

      await thereAndBack('placed');
      expect(window.maximized, isFalse);
      expect(window.clientTop, window.top);
      expect(window.hit(200, 1, tester.view.devicePixelRatio), _top);

      await tester.tap(find.byTooltip('Maximize'));
      await waitFor(tester, 'maximized', () => window.maximized);
      await tester.pump(const Duration(milliseconds: 500));
      await thereAndBack('maximized');
      expect(window.maximized, isTrue);
      await waitFor(tester, 'Restore', () => shown(find.byTooltip('Restore')));
      await tester.tap(find.byTooltip('Restore'));
      await waitFor(tester, 'restored', () => !window.maximized);

      // On another screen, it covers that one.
      final here = window.screen;
      final others = _screens().where((screen) => screen != here);
      if (others.isEmpty) {
        debugPrint('one screen: another was not checked');
      } else {
        final (left, top, _, _) = others.first;
        window.moveTo(left + 80, top + 80);
        await tester.pump(const Duration(seconds: 1));
        expect(window.screen, others.first);
        await thereAndBack('on another screen');
      }
    },
  );
}

/// Leaves a file saying the window is ready for a picture to be taken of it
/// from outside, as the system draws it, with its frame, and naming the
/// window; and waits while the picture is taken.
Future<void> _readyForAPicture(
  WidgetTester tester,
  String name,
  _Window window,
) async {
  const shots = String.fromEnvironment('MODULO_TEST_SHOTS');
  if (shots.isEmpty) return;
  final ready = File('$shots/$name.ready');
  await ready.writeAsString('${window.handle}');
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (ready.existsSync() && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

/// This app's window, as Windows has it.
class _Window {
  _Window(this.handle) : view = _getWindow(handle, 5 /* GW_CHILD */);

  /// The top-level window of this process that hosts Flutter.
  factory _Window.ours() {
    final className = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
    final processId = calloc<Uint32>();
    try {
      var found = 0;
      while (true) {
        found = _findWindowEx(0, found, className, nullptr);
        if (found == 0) throw StateError('no window of this process');
        _getWindowThreadProcessId(found, processId);
        if (processId.value == _getCurrentProcessId()) return _Window(found);
      }
    } finally {
      calloc.free(className);
      calloc.free(processId);
    }
  }

  final int handle;

  /// Flutter's view, inside the window.
  final int view;

  bool get maximized => _isZoomed(handle) != 0;

  /// Whether [command] is grayed out in the window's menu from the system.
  bool grayed(int command) =>
      _getMenuState(_getSystemMenu(handle, 0), command, 0 /* MF_BYCOMMAND */) &
          0x1 /* MF_GRAYED */ !=
      0;

  /// Closes any menu open over the window, as clicking elsewhere would.
  void cancelMenus() => _sendMessage(handle, 0x001F /* WM_CANCELMODE */, 0, 0);
  bool get minimized => _isIconic(handle) != 0;
  void restore() => _showWindow(handle, 9 /* SW_RESTORE */);

  /// Where the window is on the desktop: its left, top, right and bottom.
  (int, int, int, int) get rect {
    final rect = calloc<_Rect>();
    try {
      _getWindowRect(handle, rect);
      return rect.ref.edges;
    } finally {
      calloc.free(rect);
    }
  }

  /// Where the page in it is, likewise.
  (int, int, int, int) get clientRect {
    final rect = calloc<_Rect>();
    try {
      _getClientRect(handle, rect);
      final (left, top) = _toScreen(0, 0);
      return (left, top, left + rect.ref.right, top + rect.ref.bottom);
    } finally {
      calloc.free(rect);
    }
  }

  /// The screen most of the window is on, likewise.
  (int, int, int, int) get screen {
    final info = calloc<_MonitorInfo>()..ref.size = sizeOf<_MonitorInfo>();
    try {
      _getMonitorInfo(
        _monitorFromWindow(handle, 2 /* MONITOR_DEFAULTTONEAREST */),
        info,
      );
      return info.ref.monitor.edges;
    } finally {
      calloc.free(info);
    }
  }

  /// Whether it is the window the person at the computer is using.
  bool get inFront => _getForegroundWindow() == handle;

  /// Whether the window is what is at a point of the desktop, with
  /// nothing over it there.
  bool isAt(int x, int y) {
    final point = calloc<_Point>()
      ..ref.x = x
      ..ref.y = y;
    try {
      final found = _windowFromPoint(point.ref);
      return _getAncestor(found, 2 /* GA_ROOT */) == handle;
    } finally {
      calloc.free(point);
    }
  }

  /// Moves it, as it is, so that its corner is at a point of the desktop.
  void moveTo(int x, int y) => _setWindowPos(
    handle,
    0,
    x,
    y,
    0,
    0,
    0x0001 | 0x0004 | 0x0010 /* SWP_NOSIZE, NOZORDER, NOACTIVATE */,
  );

  int get top {
    final rect = calloc<_Rect>();
    try {
      _getWindowRect(handle, rect);
      return rect.ref.top;
    } finally {
      calloc.free(rect);
    }
  }

  /// Where the client area starts, on the screen.
  int get clientTop => _toScreen(0, 0).$2;

  (int, int) _toScreen(int x, int y) {
    final point = calloc<_Point>()
      ..ref.x = x
      ..ref.y = y;
    try {
      _clientToScreen(handle, point);
      return (point.ref.x, point.ref.y);
    } finally {
      calloc.free(point);
    }
  }

  /// What the window says is at [x], [y] logical pixels into its client area.
  int hit(double x, double y, double scale) => _hitTest(handle, x, y, scale);

  /// What Flutter's view says is there.
  int viewHit(double x, double y, double scale) => _hitTest(view, x, y, scale);

  int _hitTest(int target, double x, double y, double scale) {
    final (screenX, screenY) = _toScreen(
      (x * scale).round(),
      (y * scale).round(),
    );
    final position = ((screenY & 0xFFFF) << 16) | (screenX & 0xFFFF);
    return _sendMessage(target, 0x0084 /* WM_NCHITTEST */, 0, position);
  }
}

const _scRestore = 0xF120;
const _scMaximize = 0xF030;

/// Every screen of the desktop: its left, top, right and bottom.
List<(int, int, int, int)> _screens() {
  _found.clear();
  _enumDisplayMonitors(
    0,
    nullptr,
    Pointer.fromFunction<_MonitorFound>(_note, 0),
    0,
  );
  return List.of(_found);
}

final _found = <(int, int, int, int)>[];

int _note(int monitor, int context, Pointer<_Rect> rect, int data) {
  _found.add(rect.ref.edges);
  return 1;
}

typedef _MonitorFound = Int32 Function(IntPtr, IntPtr, Pointer<_Rect>, IntPtr);

/// The menu open on the screen, if one is: the system's menus are windows
/// of their own class.
int _openMenu() {
  final className = '#32768'.toNativeUtf16();
  try {
    final menu = _findWindowEx(0, 0, className, nullptr);
    return menu != 0 && _isWindowVisible(menu) != 0 ? menu : 0;
  } finally {
    calloc.free(className);
  }
}

final class _Rect extends Struct {
  @Int32()
  external int left;
  @Int32()
  external int top;
  @Int32()
  external int right;
  @Int32()
  external int bottom;

  (int, int, int, int) get edges => (left, top, right, bottom);
}

final class _MonitorInfo extends Struct {
  @Uint32()
  external int size;
  external _Rect monitor;
  external _Rect work;
  @Uint32()
  external int flags;
}

final class _Point extends Struct {
  @Int32()
  external int x;
  @Int32()
  external int y;
}

final _user32 = DynamicLibrary.open('user32.dll');
final _kernel32 = DynamicLibrary.open('kernel32.dll');

final _findWindowEx = _user32
    .lookupFunction<
      IntPtr Function(IntPtr, IntPtr, Pointer<Utf16>, Pointer<Utf16>),
      int Function(int, int, Pointer<Utf16>, Pointer<Utf16>)
    >('FindWindowExW');
final _getWindowThreadProcessId = _user32
    .lookupFunction<
      Uint32 Function(IntPtr, Pointer<Uint32>),
      int Function(int, Pointer<Uint32>)
    >('GetWindowThreadProcessId');
final _getCurrentProcessId = _kernel32
    .lookupFunction<Uint32 Function(), int Function()>('GetCurrentProcessId');
final _getWindow = _user32
    .lookupFunction<IntPtr Function(IntPtr, Uint32), int Function(int, int)>(
      'GetWindow',
    );
final _isWindowVisible = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
      'IsWindowVisible',
    );
final _getSystemMenu = _user32
    .lookupFunction<IntPtr Function(IntPtr, Int32), int Function(int, int)>(
      'GetSystemMenu',
    );
final _getMenuState = _user32
    .lookupFunction<
      Uint32 Function(IntPtr, Uint32, Uint32),
      int Function(int, int, int)
    >('GetMenuState');
final _isZoomed = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('IsZoomed');
final _isIconic = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('IsIconic');
final _showWindow = _user32
    .lookupFunction<Int32 Function(IntPtr, Int32), int Function(int, int)>(
      'ShowWindow',
    );
final _getWindowRect = _user32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<_Rect>),
      int Function(int, Pointer<_Rect>)
    >('GetWindowRect');
final _clientToScreen = _user32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<_Point>),
      int Function(int, Pointer<_Point>)
    >('ClientToScreen');
final _getClientRect = _user32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<_Rect>),
      int Function(int, Pointer<_Rect>)
    >('GetClientRect');
final _monitorFromWindow = _user32
    .lookupFunction<IntPtr Function(IntPtr, Uint32), int Function(int, int)>(
      'MonitorFromWindow',
    );
final _getMonitorInfo = _user32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<_MonitorInfo>),
      int Function(int, Pointer<_MonitorInfo>)
    >('GetMonitorInfoW');
final _enumDisplayMonitors = _user32
    .lookupFunction<
      Int32 Function(
        IntPtr,
        Pointer<_Rect>,
        Pointer<NativeFunction<_MonitorFound>>,
        IntPtr,
      ),
      int Function(
        int,
        Pointer<_Rect>,
        Pointer<NativeFunction<_MonitorFound>>,
        int,
      )
    >('EnumDisplayMonitors');
final _getForegroundWindow = _user32
    .lookupFunction<IntPtr Function(), int Function()>('GetForegroundWindow');
final _windowFromPoint = _user32
    .lookupFunction<IntPtr Function(_Point), int Function(_Point)>(
      'WindowFromPoint',
    );
final _getAncestor = _user32
    .lookupFunction<IntPtr Function(IntPtr, Uint32), int Function(int, int)>(
      'GetAncestor',
    );
final _setWindowPos = _user32
    .lookupFunction<
      Int32 Function(IntPtr, IntPtr, Int32, Int32, Int32, Int32, Uint32),
      int Function(int, int, int, int, int, int, int)
    >('SetWindowPos');
final _sendMessage = _user32
    .lookupFunction<
      IntPtr Function(IntPtr, Uint32, IntPtr, IntPtr),
      int Function(int, int, int, int)
    >('SendMessageW');
