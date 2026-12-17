import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// The last press of the left mouse button in the window, which a drag of
  /// the window is started from.
  private(set) var lastMouseDown: NSEvent?

  private var titleBar: WindowFrame?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // What the app asks of its window: its title bar, and to be moved.
    titleBar = WindowFrame(
      window: self, messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseDown {
      lastMouseDown = event
    }
    super.sendEvent(event)
  }
}

/// The window's title bar, drawn by the app, over the "modulo/window"
/// channel it has on Windows and Linux too.
///
/// Until Dart asks for it ("enable"), the window keeps the system's title
/// bar. Once it has, the title bar draws nothing and hides the window's
/// title, and the app's page reaches the top of the window: the system's
/// buttons stay at its left, over a strip the app keeps clear for them, as
/// tall as the title bar was. Dart says where the window is moved from:
/// when the strip is dragged, Dart asks for the window to be moved
/// ("startDrag"), and the window server moves it as from the title bar;
/// when it is double-clicked ("titleBarDoubleClicked"), the window does
/// what the system's setting for a double click on a title bar says. Dart
/// is told when the window is zoomed, gains or loses the focus, or goes in
/// or out of full screen, where the strip is not needed.
///
/// Over the app's own layout Dart has the buttons moved into it
/// ("placeSystemButtons", with the first's left edge and their middle from
/// the window's top left): into the sidebar's top row, in line with the
/// page's. Dart is told how wide the buttons are, as the system spaces
/// them, to leave them that room. The title bar's buttons sit in a view of
/// the system's own, which is made as tall as the place asked for, and only
/// as wide as they need, so that nothing else at the top of the page is
/// under it. The system lays them out again as the window changes, so they
/// are put back each time.
///
/// The app does not ask for full screen itself here: that is the system's,
/// from the green button or its shortcut.
final class WindowFrame: NSObject {
  private weak var window: MainFlutterWindow?
  private let channel: FlutterMethodChannel
  private var enabled = false

  /// What Dart was last told, so that it is told only of a change.
  private var told: NSDictionary?

  /// Where the window was before a double click had it fill the screen, to
  /// go back to on the next.
  private var beforeFill: NSRect?

  /// Where Dart asked for the system's buttons, or nothing, for where the
  /// system has them.
  private var placed: (left: CGFloat, middle: CGFloat)?

  /// How tall the system had the view the buttons are in, and where it had
  /// them in it, to put them back.
  private var systemPlaces: (height: CGFloat, buttons: [NSPoint])?

  /// How wide the system's buttons are, as last measured: nothing until
  /// they are found.
  private var buttonsWidth = 0.0

  init(window: MainFlutterWindow, messenger: FlutterBinaryMessenger) {
    self.window = window
    channel = FlutterMethodChannel(name: "modulo/window", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }
    let changes: [NSNotification.Name] = [
      NSWindow.didBecomeKeyNotification,
      NSWindow.didResignKeyNotification,
      NSWindow.didResizeNotification,
      NSWindow.didEndLiveResizeNotification,
      NSWindow.didEnterFullScreenNotification,
      NSWindow.didExitFullScreenNotification,
    ]
    for name in changes {
      NotificationCenter.default.addObserver(
        self, selector: #selector(windowChanged), name: name, object: window)
    }
    // Out of sight while the window leaves full screen, or they would be
    // seen to jump from where the system has them to where they were put.
    NotificationCenter.default.addObserver(
      self, selector: #selector(leavingFullScreen),
      name: NSWindow.willExitFullScreenNotification, object: window)
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let window = window else {
      result(nil)
      return
    }
    switch call.method {
    case "enable":
      if !enabled {
        enabled = true
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.styleMask.insert(.fullSizeContentView)
        // Dark, as the app always is, so that the system draws its buttons
        // for a dark window, grey on dark while it is not in front, whatever
        // the system's own appearance.
        window.appearance = NSAppearance(named: .darkAqua)
      }
      result(state(of: window))
    case "state":
      result(state(of: window))
    case "startDrag":
      startDrag(window)
      result(nil)
    case "titleBarDoubleClicked":
      if enabled && !isFullScreen(window) {
        doubleClicked(window)
      }
      result(nil)
    case "toggleMaximize":
      if !isFullScreen(window) {
        window.zoom(nil)
      }
      result(nil)
    case "minimize":
      window.miniaturize(nil)
      result(nil)
    case "close":
      // As the close button does, so the app ends as usual.
      window.performClose(nil)
      result(nil)
    case "showSystemMenu":
      // A Mac's title bar has no menu.
      result(nil)
    case "placeSystemButtons":
      if let place = call.arguments as? [String: Any],
        let left = place["left"] as? NSNumber,
        let middle = place["middle"] as? NSNumber
      {
        placed = (CGFloat(left.doubleValue), CGFloat(middle.doubleValue))
      } else {
        placed = nil
      }
      placeButtons(window)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Moves the window with the pointer, as from its title bar, while the
  /// left button pressed on the strip is held.
  private func startDrag(_ window: MainFlutterWindow) {
    // Let go already, as by a quick flick, there is nothing to move it with.
    guard enabled, !isFullScreen(window), let down = window.lastMouseDown,
      NSEvent.pressedMouseButtons & 1 != 0
    else {
      return
    }
    window.performDrag(with: down)
    // The window server takes the drag from here, and may not send the
    // button's release, which Flutter's view still waits for: without it,
    // the view would take the button as held. So one is queued for it, as
    // the system's events are. Given the release after all, the view takes
    // the second as the pointer passing over.
    if let up = NSEvent.mouseEvent(
      with: .leftMouseUp,
      location: window.mouseLocationOutsideOfEventStream,
      modifierFlags: down.modifierFlags,
      timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber,
      context: nil,
      eventNumber: down.eventNumber,
      clickCount: down.clickCount,
      pressure: 0)
    {
      NSApp.postEvent(up, atStart: false)
    }
  }

  /// Does what the system's setting says a double click on a title bar
  /// does: zoom the window (the setting's "Maximize"), have it fill the
  /// screen, minimize it, or nothing. Zoom where it was never set.
  private func doubleClicked(_ window: NSWindow) {
    let defaults = UserDefaults.standard
    switch defaults.string(forKey: "AppleActionOnDoubleClick") ?? "" {
    case "Minimize":
      window.miniaturize(nil)
    case "None":
      break
    case "Fill":
      fill(window)
    case "Maximize":
      window.zoom(nil)
    default:
      // As set before the setting had several choices.
      if defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick") {
        window.miniaturize(nil)
      } else {
        window.zoom(nil)
      }
    }
  }

  /// Has the window fill the screen but for the menu bar and the Dock, or
  /// brings it back to where it was before.
  private func fill(_ window: NSWindow) {
    guard let screen = window.screen else { return }
    let visible = screen.visibleFrame
    if let before = beforeFill, window.frame.equalTo(visible) {
      beforeFill = nil
      window.setFrame(before, display: true, animate: true)
    } else {
      beforeFill = window.frame
      window.setFrame(visible, display: true, animate: true)
    }
  }

  /// The window's close, minimize and zoom buttons, and the view of the
  /// system's that they sit in, where it is as expected.
  private func systemButtons(of window: NSWindow) -> (buttons: [NSButton], bar: NSView)? {
    let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    let buttons = kinds.compactMap { window.standardWindowButton($0) }
    guard buttons.count == kinds.count, let bar = buttons[0].superview?.superview else {
      return nil
    }
    return (buttons, bar)
  }

  /// Puts the system's buttons where Dart asked, or back where the system
  /// had them.
  private func placeButtons(_ window: NSWindow) {
    guard enabled, !isFullScreen(window), case let (buttons, bar)? = systemButtons(of: window)
    else {
      return
    }
    if systemPlaces == nil {
      systemPlaces = (bar.frame.height, buttons.map { $0.frame.origin })
    }
    let windowSize = window.frame.size
    guard let placed = placed else {
      if let system = systemPlaces {
        bar.frame = NSRect(
          x: 0, y: windowSize.height - system.height, width: windowSize.width,
          height: system.height)
        for (button, origin) in zip(buttons, system.buttons) {
          button.setFrameOrigin(origin)
        }
      }
      return
    }
    // As far apart as the system has them.
    let apart = buttons[1].frame.minX - buttons[0].frame.minX
    let height = placed.middle * 2
    let width = placed.left * 2 + apart * 2 + buttons[2].frame.width
    // The view's frame is in the window's, from its bottom left.
    bar.frame = NSRect(x: 0, y: windowSize.height - height, width: width, height: height)
    for (index, button) in buttons.enumerated() {
      button.setFrameOrigin(
        NSPoint(
          x: placed.left + CGFloat(index) * apart,
          y: (height - button.frame.height) / 2))
    }
  }

  @objc private func leavingFullScreen(_ notification: Notification) {
    guard placed != nil, let window = window, case let (_, bar)? = systemButtons(of: window)
    else { return }
    bar.isHidden = true
  }

  private func isFullScreen(_ window: NSWindow) -> Bool {
    return window.styleMask.contains(.fullScreen)
  }

  /// How the window is, how tall its title bar, and how wide its buttons,
  /// for Dart.
  private func state(of window: NSWindow) -> NSDictionary {
    // The title bar is what the window's frame has over the part of its
    // content that nothing covers: as the system has it, before any of its
    // buttons were moved.
    let titleBarHeight =
      systemPlaces?.height ?? max(0, window.frame.height - window.contentLayoutRect.height)
    // From the first button's left edge to the last's right, as the system
    // spaces them, which they keep where they are put: wider since macOS 26,
    // so that the app leaves them room as they are. As they were before
    // full screen, while in it, where the system has them elsewhere.
    if !isFullScreen(window), case let (buttons, _)? = systemButtons(of: window) {
      buttonsWidth = Double(buttons[2].frame.maxX - buttons[0].frame.minX)
    }
    return [
      "maximized": window.isZoomed,
      "active": window.isKeyWindow,
      "fullscreen": isFullScreen(window),
      // The app does not ask for full screen here; the system has its own.
      "canFullscreen": false,
      "titleBarHeight": Double(titleBarHeight),
      "systemButtonsWidth": buttonsWidth,
    ]
  }

  @objc private func windowChanged(_ notification: Notification) {
    guard let window = window else { return }
    placeButtons(window)
    if notification.name == NSWindow.didExitFullScreenNotification,
      case let (_, bar)? = systemButtons(of: window)
    {
      bar.isHidden = false
    }
    let now = state(of: window)
    if let told = told, told.isEqual(now) {
      return
    }
    told = now
    channel.invokeMethod("changed", arguments: now)
  }
}
