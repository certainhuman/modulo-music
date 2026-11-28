// A mouse wheel glides a list where it would have jumped it, and only a
// wheel: a touchpad, the scroll bar and someone who asks for less motion
// get the list as it always was.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/widgets/collection_page.dart';
import 'package:modulo/widgets/wheel_glide.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

const _frame = Duration(milliseconds: 16);

/// [home] in an app whose lists glide as Modulo's do; a long list unless
/// given something else.
Future<void> _pump(WidgetTester tester, {Widget? home, ThemeData? theme}) =>
    tester.pumpWidget(
      MaterialApp(
        scrollBehavior: const GlidingScrollBehavior(),
        theme: theme,
        home:
            home ??
            ListView.builder(
              itemExtent: 50,
              itemCount: 100,
              itemBuilder: (context, index) => Text('Item $index'),
            ),
      ),
    );

ScrollPosition _positionOf(WidgetTester tester, Axis axis) => tester
    .stateList<ScrollableState>(find.byType(Scrollable))
    .map((scrollable) => scrollable.position)
    .firstWhere((position) => position.axis == axis);

/// Where the list is after each of [count] frames.
Future<List<double>> _frames(
  WidgetTester tester,
  ScrollPosition position,
  int count,
) async {
  final at = <double>[];
  for (var i = 0; i < count; i++) {
    await tester.pump(_frame);
    at.add(position.pixels);
  }
  return at;
}

/// A mouse over [at], ready to turn its wheel.
Future<TestPointer> _mouseOver(WidgetTester tester, Offset at) async {
  final mouse = TestPointer(1, PointerDeviceKind.mouse);
  await tester.sendEventToBinding(mouse.hover(at));
  return mouse;
}

void main() {
  testWidgets('a turn of the wheel glides the list there, easing in', (
    tester,
  ) async {
    await _pump(tester);
    final list = _positionOf(tester, Axis.vertical);
    final mouse = await _mouseOver(tester, const Offset(400, 300));

    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    // Not a jump...
    expect(list.pixels, 0);
    final at = await _frames(tester, list, 30);
    // ...but on its way from the very next frame, slowing as it comes and
    // never past where it was sent.
    expect(at.first, inExclusiveRange(5, 30));
    for (var i = 1; i < at.length; i++) {
      expect(at[i], greaterThanOrEqualTo(at[i - 1]));
      expect(at[i], lessThanOrEqualTo(100));
    }
    expect(at[3] - at[2], lessThan(at[1] - at[0]));
    expect(at[10], greaterThan(90));
    expect(list.pixels, 100);
    expect(list.isScrollingNotifier.value, isFalse);
    await tester.sendEventToBinding(mouse.removePointer());
  });

  testWidgets('a further turn adds to where it is heading, without a restart', (
    tester,
  ) async {
    await _pump(tester);
    final list = _positionOf(tester, Axis.vertical);
    final mouse = await _mouseOver(tester, const Offset(400, 300));

    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    final before = await _frames(tester, list, 3);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    final after = await _frames(tester, list, 40);
    // Picking up speed from where it was, rather than setting off again
    // from rest.
    expect(after.first - before.last, greaterThan(before[2] - before[1]));
    expect(list.pixels, 200);

    // And back the other way at once.
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    await _frames(tester, list, 2);
    final turning = list.pixels;
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -100)));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -100)));
    final back = await _frames(tester, list, 40);
    expect(back.first, lessThan(turning));
    expect(list.pixels, 100);
    await tester.sendEventToBinding(mouse.removePointer());
  });

  testWidgets('it comes to rest at the end of the list', (tester) async {
    await _pump(tester);
    final list = _positionOf(tester, Axis.vertical);
    final mouse = await _mouseOver(tester, const Offset(400, 300));

    for (var i = 0; i < 80; i++) {
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    }
    final at = await _frames(tester, list, 60);
    expect(at.every((pixels) => pixels <= list.maxScrollExtent), isTrue);
    expect(list.pixels, list.maxScrollExtent);
    expect(list.isScrollingNotifier.value, isFalse);
    await tester.sendEventToBinding(mouse.removePointer());
  });

  testWidgets('with less motion asked for, a turn jumps at once', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await _pump(tester);
    final list = _positionOf(tester, Axis.vertical);
    final mouse = await _mouseOver(tester, const Offset(400, 300));

    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    expect(list.pixels, 100);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    expect(list.pixels, 200);
    await tester.pump();
    expect(list.isScrollingNotifier.value, isFalse);
    await tester.sendEventToBinding(mouse.removePointer());
  });

  testWidgets('a touchpad moves the list directly', (tester) async {
    await _pump(tester);
    final list = _positionOf(tester, Axis.vertical);
    const center = Offset(400, 300);

    // One that the system passes off as a wheel, a few pixels at a time.
    final mouse = await _mouseOver(tester, center);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 6)));
    expect(list.pixels, 6);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 9)));
    expect(list.pixels, 15);
    await tester.sendEventToBinding(mouse.removePointer());

    // One that the browser says is a touchpad, however far it goes.
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        kind: PointerDeviceKind.trackpad,
        position: center,
        scrollDelta: Offset(0, 120),
      ),
    );
    expect(list.pixels, 135);

    // And one as a touchpad, as Windows, macOS and Linux tell of it.
    final pad = TestPointer(2, PointerDeviceKind.trackpad);
    await tester.sendEventToBinding(pad.panZoomStart(center));
    await tester.sendEventToBinding(
      pad.panZoomUpdate(center, pan: const Offset(0, -40)),
    );
    await tester.sendEventToBinding(
      pad.panZoomUpdate(center, pan: const Offset(0, -80)),
    );
    final moved = list.pixels;
    expect(moved, greaterThan(135));
    await tester.pump(_frame);
    expect(list.pixels, moved);
    await tester.sendEventToBinding(pad.panZoomEnd());
    await tester.pumpAndSettle();
  });

  testWidgets(
    'a row of covers in a list leaves the wheel to the list, and glides '
    'sideways with shift held',
    (tester) async {
      await _pump(
        tester,
        home: ListView(
          children: [
            SizedBox(
              height: 100,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemExtent: 100,
                itemCount: 30,
                itemBuilder: (context, index) => Text('Cover $index'),
              ),
            ),
            for (var index = 0; index < 50; index++)
              SizedBox(height: 50, child: Text('Item $index')),
          ],
        ),
      );
      final list = _positionOf(tester, Axis.vertical);
      final row = _positionOf(tester, Axis.horizontal);
      final mouse = await _mouseOver(tester, const Offset(400, 50));

      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 40)));
      final down = await _frames(tester, list, 30);
      expect(down.first, inExclusiveRange(0, 40));
      expect(list.pixels, 40);
      expect(row.pixels, 0);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      addTearDown(() => tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 200)));
      final across = await _frames(tester, row, 40);
      expect(across.first, inExclusiveRange(0, 200));
      expect(row.pixels, 200);
      expect(list.pixels, 40);
      await tester.sendEventToBinding(mouse.removePointer());
    },
  );

  testWidgets('pages that snap take the wheel as they always have', (
    tester,
  ) async {
    await _pump(
      tester,
      home: PageView(
        scrollDirection: Axis.vertical,
        children: const [Text('One'), Text('Two'), Text('Three')],
      ),
    );
    final pages = _positionOf(tester, Axis.vertical);
    final mouse = await _mouseOver(tester, const Offset(400, 300));

    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    expect(pages.pixels, 100);
    await tester.pumpAndSettle();
    expect(pages.pixels, 0);
    await tester.sendEventToBinding(mouse.removePointer());
  });

  testWidgets('the list hears that a person moved it, which way, and when '
      'it stops', (tester) async {
    final heard = <String>[];
    await _pump(
      tester,
      home: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          switch (notification) {
            case UserScrollNotification(:final direction):
              heard.add(direction.name);
            case ScrollEndNotification():
              heard.add('end');
          }
          return false;
        },
        child: ListView.builder(
          itemExtent: 50,
          itemCount: 100,
          itemBuilder: (context, index) => Text('Item $index'),
        ),
      ),
    );
    final mouse = await _mouseOver(tester, const Offset(400, 300));

    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    await _frames(tester, _positionOf(tester, Axis.vertical), 40);
    // As the lyrics listen for, to leave a reader be.
    expect(heard, ['reverse', 'end', 'idle']);
    await tester.sendEventToBinding(mouse.removePointer());
  });

  testWidgets(
    'dragging the scroll bar moves the list directly, even mid-glide',
    (tester) async {
      await _pump(
        tester,
        theme: ThemeData(
          scrollbarTheme: const ScrollbarThemeData(
            thumbVisibility: WidgetStatePropertyAll(true),
          ),
        ),
      );
      // The scroll bar takes a frame to learn how long the list is.
      await tester.pump();
      final list = _positionOf(tester, Axis.vertical);
      final mouse = await _mouseOver(tester, const Offset(400, 300));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      await tester.pump(_frame);
      expect(list.pixels, inExclusiveRange(0, 100));
      await tester.sendEventToBinding(mouse.removePointer());

      // The thumb, at the right edge near the top.
      final thumb = await tester.startGesture(
        const Offset(796, 30),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(_frame);
      await thumb.moveBy(const Offset(0, 60));
      await tester.pump(_frame);
      final dragged = list.pixels;
      expect(dragged, greaterThan(300));
      await _frames(tester, list, 20);
      expect(list.pixels, dragged);
      await thumb.up();
      await tester.pump(_frame);
      expect(list.pixels, dragged);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets("the app's lists glide, the folded sidebar's covers among them", (
    tester,
  ) async {
    final server = FakeServer()..pinEverything = true;
    for (var count = 0; count < 20; count++) {
      server.addPlaylist('Mix $count');
    }
    await pumpApp(tester, desktop, server: server, motion: true);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final sidebar = find.byType(Sidebar);
    final list = tester
        .state<ScrollableState>(
          find.descendant(of: sidebar, matching: find.byType(Scrollable)),
        )
        .position;
    final covers = find.descendant(
      of: sidebar,
      matching: find.byType(CollectionArtView),
    );
    final mouse = await _mouseOver(tester, tester.getCenter(covers.first));

    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    expect(list.pixels, 0);
    await tester.pump(_frame);
    expect(list.pixels, inExclusiveRange(0, 100));
    await _frames(tester, list, 40);
    expect(list.pixels, 100);
    await tester.sendEventToBinding(mouse.removePointer());
  });
}
