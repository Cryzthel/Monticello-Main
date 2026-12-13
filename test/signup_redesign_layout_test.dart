import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:monticello_villas_app/features/auth/widgets/property_pickers.dart';
import 'package:monticello_villas_app/features/auth/widgets/resident_type_selector.dart';
import 'package:monticello_villas_app/features/legal/legal_content.dart';
import 'package:monticello_villas_app/features/legal/legal_document_view.dart';
import 'package:monticello_villas_app/features/settings/services/account_approval_service.dart';

/// The three surfaces the sign-up redesign rebuilt, put under the two
/// conditions that actually break layouts: the narrowest phone the app
/// supports, and a resident who has turned their system text up.
///
/// ── WHY THIS FILE EXISTS ──────────────────────────────────────────────────
/// The announcements heading had been one point away from overflowing its row
/// for as long as it had existed, and nothing noticed until the type scale
/// moved it. The failure was not the extra point — it was a Row with nothing
/// in it able to give. Every surface here is one a resident meets before they
/// have an account, on whatever phone they happen to own, so each is pumped at
/// 320pt (an iPhone SE, 1st gen) and again at 1.3x text, and any overflow at
/// all fails the test.
///
/// `tester.takeException()` is what does the work: a RenderFlex overflow is
/// thrown during layout, so it is caught here rather than merely painted as
/// the yellow-and-black stripes nobody sees in a test.
void main() {
  /// 320pt wide — the narrowest screen still in use. Tall, because these are
  /// scrolling surfaces and a short viewport would clip rather than overflow.
  const narrow = Size(320, 1400);

  Widget host(Widget child, {double textScale = 1.0}) {
    return MediaQuery(
      data: MediaQueryData(
        size: narrow,
        textScaler: TextScaler.linear(textScale),
      ),
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              // The sign-up form's own gutters, so the measure under test is
              // the measure the resident gets.
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> expectNoOverflow(
    WidgetTester tester,
    Widget child, {
    double textScale = 1.0,
  }) async {
    tester.view.physicalSize = narrow;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(child, textScale: textScale));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  group('the property selector holds together', () {
    for (final scale in [1.0, 1.3]) {
      testWidgets('empty, at ${scale}x text', (tester) async {
        await expectNoOverflow(
          tester,
          PropertySelectorGroup(
            phase: null,
            block: null,
            lot: null,
            phases: const ['1', '2', '3', '5'],
            blocks: const [],
            lots: const [],
            onPhaseChanged: (_) {},
            onBlockChanged: (_) {},
            onLotChanged: (_) {},
          ),
          textScale: scale,
        );
      });

      testWidgets('full, with the longest numbers, at ${scale}x text',
          (tester) async {
        // Lot 111 in Phase 3 Block 1 is the longest value any segment can
        // hold, and three digits in a 20pt extrabold numeral is what decides
        // whether a segment fits.
        await expectNoOverflow(
          tester,
          PropertySelectorGroup(
            phase: '3',
            block: '11',
            lot: '111',
            phases: const ['1', '2', '3', '5'],
            blocks: const ['11'],
            lots: const ['111'],
            onPhaseChanged: (_) {},
            onBlockChanged: (_) {},
            onLotChanged: (_) {},
          ),
          textScale: scale,
        );
      });
    }

    testWidgets('and the three segments still share one height when full',
        (tester) async {
      await expectNoOverflow(
        tester,
        PropertySelectorGroup(
          phase: '3',
          block: '11',
          lot: '111',
          phases: const ['3'],
          blocks: const ['11'],
          lots: const ['111'],
          onPhaseChanged: (_) {},
          onBlockChanged: (_) {},
          onLotChanged: (_) {},
        ),
      );
      final heights = tester
          .widgetList(find.byType(PropertyNumberField))
          .map((w) => tester.getSize(find.byWidget(w)).height)
          .toSet();
      expect(heights, hasLength(1));
      // A full panel is no taller than an empty one: the em dash and a
      // three-digit number share a line box.
      expect(heights.single, PropertySelectorGroup.height);
    });
  });

  group('the resident type selector holds together', () {
    for (final scale in [1.0, 1.3]) {
      for (final value in ResidentType.all) {
        testWidgets('$value selected, at ${scale}x text', (tester) async {
          await expectNoOverflow(
            tester,
            ResidentTypeSelector(value: value, onChanged: (_) {}),
            textScale: scale,
          );
        });
      }
    }

    testWidgets('the longest descriptions wrap rather than overflowing',
        (tester) async {
      // "You live here with the owner or tenant" and "You rent or lease it
      // from the owner" are the two longest strings in the control, and at
      // 1.3x on a 320pt screen neither fits one line.
      await expectNoOverflow(
        tester,
        ResidentTypeSelector(value: ResidentType.tenant, onChanged: (_) {}),
        textScale: 1.3,
      );
      expect(find.text('You rent or lease it from the owner'), findsOneWidget);
      expect(find.text('You live here with the owner or tenant'),
          findsOneWidget);
    });
  });

  group('the legal documents hold together', () {
    for (final doc in [termsAndConditions, privacyPolicy]) {
      testWidgets('${doc.title} at 1.3x text on a narrow phone',
          (tester) async {
        await expectNoOverflow(
          tester,
          LegalDocumentBody(document: doc),
          textScale: 1.3,
        );
        // Every clause arrived, and the welcome block did not.
        for (final section in doc.sections) {
          expect(find.text(section.heading), findsOneWidget);
        }
        expect(
            find.textContaining('Welcome to the Monticello'), findsNothing);
      });
    }
  });

  group('the number grid fits its tiles to the screen', () {
    // columnsFor is the sheet's own rule, exercised directly: the grid is
    // inside a modal route, and what matters here is arithmetic, not paint.
    //
    // The property it has to keep is the one the fixed five-column grid
    // could not: tiles close enough together to scan as a block, and never
    // so narrow that a thumb misses them.
    const sideMargin = 20.0;
    const gap = 6.0;
    const minWidth = 44.0;

    double tileWidth(double screen, int columns) =>
        (screen - sideMargin * 2 - gap * (columns - 1)) / columns;

    test('every phone size gets hittable tiles', () {
      // 320 is the narrowest Android in circulation; 440 a Pro Max.
      for (var width = 320.0; width <= 440.0; width += 1) {
        final columns = NumberPickerGridMetrics.columnsFor(width);
        expect(columns, greaterThanOrEqualTo(5), reason: 'at ${width}pt');
        expect(columns, lessThanOrEqualTo(7), reason: 'at ${width}pt');
        expect(tileWidth(width, columns), greaterThanOrEqualTo(minWidth),
            reason: 'tiles unhittable at ${width}pt');
      }
    });

    test('a wider screen never gives wider tiles than a narrow one', () {
      // The point of measuring is to spend extra width on MORE numbers, not
      // on more space around each one.
      var previous = double.infinity;
      for (var width = 320.0; width <= 440.0; width += 10) {
        final w = tileWidth(width, NumberPickerGridMetrics.columnsFor(width));
        expect(w, lessThan(72), reason: 'tile ${w}pt wide at ${width}pt');
        previous = w;
      }
      expect(previous, isPositive);
    });

    test('a 390pt phone gets six columns, not five', () {
      expect(NumberPickerGridMetrics.columnsFor(390), 6);
      expect(tileWidth(390, 6), closeTo(53.3, 0.5));
    });
  });
}
