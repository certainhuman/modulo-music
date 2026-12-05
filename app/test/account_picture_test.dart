import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:modulo/auth/session.dart';
import 'package:modulo/shell/account_button.dart';
import 'package:modulo/widgets/account_picture.dart';

import 'support/app_harness.dart';

/// The cells of [look], row by row: # lit, . not.
String _rows(AccountLook look) => [
  for (var row = 0; row < 5; row++)
    look.cells.sublist(row * 5, row * 5 + 5).map((on) => on ? '#' : '.').join(),
].join('/');

void main() {
  group('an account picture', () {
    test('is drawn the same for an account each time, here or elsewhere', () {
      // Worked out from its id alone: these are what every device draws.
      final look = AccountLook.of('00000000-0000-0000-0000-000000000001');
      expect(_rows(look), '#.#.#/...../..#../#####/.....');
      expect(look.ground.toARGB32(), 0xFF082D24);
      expect(look.top.toARGB32(), 0xFF41D6B2);
      expect(look.bottom.toARGB32(), 0xFFA0D1C3);
      expect(_rows(AccountLook.of('sam')), '..#../..#../#####/#####/.###.');
    });

    test('is mirrored, and never looks empty or solid', () {
      for (var i = 0; i < 3000; i++) {
        final look = AccountLook.of('account-$i');
        var lit = 0;
        for (var row = 0; row < 5; row++) {
          final cells = look.cells.sublist(row * 5, row * 5 + 5);
          expect(cells[0], cells[4], reason: 'account-$i');
          expect(cells[1], cells[3], reason: 'account-$i');
          lit += cells.take(3).where((on) => on).length;
        }
        expect(lit, inInclusiveRange(6, 10), reason: 'account-$i');
      }
    });

    test('tells accounts apart', () {
      final shapes = <String>{};
      final hues = <int>{};
      for (var i = 0; i < 500; i++) {
        final look = AccountLook.of('account-$i');
        shapes.add(_rows(look));
        hues.add(HSVColor.fromColor(look.top).hue ~/ 15);
      }
      // A few shapes repeat by chance among 25,883; the hue, spread round
      // the whole wheel, tells those apart.
      expect(shapes.length, greaterThan(490));
      expect(hues.length, 24);
    });

    testWidgets('paints at every size it is shown at', (tester) async {
      for (final ratio in [1.0, 1.25, 3.0]) {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(devicePixelRatio: ratio),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Wrap(
                children: [
                  for (final size in const <double>[
                    12,
                    16,
                    22,
                    26,
                    28,
                    32,
                    36,
                    120,
                  ])
                    AccountPicture('sam', size: size),
                ],
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byType(AccountPicture).last),
          const Size.square(120),
        );
      }
    });

    testWidgets('is the account button, drawn from whoever is signed in', (
      tester,
    ) async {
      await pumpApp(tester, desktop);
      final picture = tester.widget<AccountPicture>(
        find.descendant(
          of: find.byType(AccountButton).first,
          matching: find.byType(AccountPicture),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AccountButton).first),
      );
      final user = container.read(sessionProvider).value!.user;
      expect(picture.accountId, user.id);
      expect(picture.size, 32);
      // No letter in it any more.
      expect(
        find.descendant(
          of: find.byType(AccountButton).first,
          matching: find.text(user.username.characters.first.toUpperCase()),
        ),
        findsNothing,
      );
    });
  });
}
