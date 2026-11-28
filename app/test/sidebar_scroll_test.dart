// The folded sidebar's covers scroll without a scroll bar.
//
// In a file of its own: the app makes its theme once, and with it which
// platform it is on, so the test that runs first in a file decides. Here
// that is Windows, where scroll bars come of themselves.

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/shell/sidebar.dart';
import 'package:modulo/widgets/collection_page.dart';

import 'support/app_harness.dart';
import 'support/fakes.dart';

Finder _inSidebar(Finder finder) =>
    find.descendant(of: find.byType(Sidebar), matching: finder);

void main() {
  testWidgets(
    'folded, the sidebar lists everything, scrolled by the wheel with no '
    'scroll bar',
    (tester) async {
      final server = FakeServer()..pinEverything = true;
      for (var count = 0; count < 20; count++) {
        server.addPlaylist('Mix $count');
      }
      await pumpApp(tester, const Size(1280, 700), server: server);
      final scrollbars = _inSidebar(
        find.byWidgetPredicate((widget) => widget is RawScrollbar),
      );
      final covers = _inSidebar(find.byType(CollectionArtView));
      final first = tester.getTopLeft(covers.first).dy;
      expect(scrollbars, findsNothing);

      final wheel = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        wheel.hover(tester.getCenter(covers.first)),
      );
      await tester.sendEventToBinding(wheel.scroll(const Offset(0, 300)));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(covers.first).dy, lessThan(first));

      // On to the end of them.
      await tester.sendEventToBinding(wheel.scroll(const Offset(0, 5000)));
      await tester.pumpAndSettle();
      final list = tester
          .state<ScrollableState>(_inSidebar(find.byType(Scrollable)))
          .position;
      expect(list.maxScrollExtent, greaterThan(0));
      expect(list.pixels, list.maxScrollExtent);
      expect(scrollbars, findsNothing);
      await tester.sendEventToBinding(wheel.removePointer());

      // Unfolded, the list has its scroll bar, as lists do here.
      await tester.tap(find.byTooltip('Expand library'));
      await tester.pumpAndSettle();
      expect(scrollbars, findsWidgets);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
