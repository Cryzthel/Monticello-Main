import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:monticello_villas_app/core/location/location_access.dart';
import 'package:monticello_villas_app/core/location/location_status_chip.dart';
import 'package:monticello_villas_app/core/theme/app_theme.dart';

/// Reads a source file through the repo root, whichever directory the suite
/// was started from. See the apostrophe note in the project memory: these
/// tests run from a junction, so a path relative to cwd is the only one that
/// resolves.
String _source(String path) {
  final file = File(path);
  if (!file.existsSync()) fail('expected to find $path');
  return file.readAsStringSync();
}

void main() {
  group('the home map overlay', () {
    testWidgets('the denied chip is the icon alone, with no stray gap',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: Center(
            child: LocationStatusChip(
              access: LocationAccess.denied,
              onTap: _noop,
            ),
          ),
        ),
      ));

      // The words are gone from the map...
      expect(find.text('Show my location'), findsNothing);
      expect(find.byType(Text), findsNothing);
      // ...but the control is not: this is the only route back to the system
      // prompt once a resident has refused.
      expect(find.byType(InkWell), findsOneWidget);
      // And it still announces itself to a screen reader.
      final semantics = tester.getSemantics(find.byType(InkWell).first);
      expect(semantics.label, 'Show my location');
      // The 6px spacer that lived beside the text must go with it: a chip
      // with no words but the old gap still in place is a lopsided pill.
      // Measured rather than asserted structurally, because Center and
      // Scaffold contribute SizedBoxes of their own.
      final box = tester.getSize(find.byType(InkWell).first);
      expect(box.width, closeTo(box.height, 0.5),
          reason: 'icon-only, so the chip should be square');
      expect(box.width, lessThan(40),
          reason: 'a 14px icon in 8px padding is 30px; more means a gap or '
              'an empty Text is still taking room');
    });

    testWidgets('a chip that still has words keeps them', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: Center(
            child: LocationStatusChip(
              access: LocationAccess.servicesOff,
              onTap: _noop,
            ),
          ),
        ),
      ));
      expect(find.text('Location is off · Turn on'), findsOneWidget);
    });

    test('the status label is green, and nothing on the map is amber', () {
      final card =
          _source('lib/features/home/widgets/homepage_mapbox_card.dart');

      // The feedback label's resting tint.
      expect(card, contains('Color _statusTint = AppColors.accentPrimary'));
      // The amber bar it replaced is gone. AppColors.warning is amber-500;
      // the brief asked for it off this map entirely.
      expect(card.contains('AppColors.warning'), isFalse,
          reason: 'the amber notice bar should no longer appear on the map');
      // It fades rather than vanishing.
      expect(card, contains('AnimatedOpacity'));
    });

    test('the live marker is never gated on the estate boundary', () {
      // A resident standing OUTSIDE Monticello Villas must still see
      // themselves on the map. Nothing in the home card may make the puck or
      // the pin conditional on the polygon — the only gate is permission.
      final card =
          _source('lib/features/home/widgets/homepage_mapbox_card.dart');
      for (final gate in const [
        'containsInSubdivision',
        'clampToSubdivision',
      ]) {
        expect(card.contains(gate), isFalse,
            reason: '$gate in the home map would hide a resident who has '
                'left the estate');
      }
    });
  });

  group('the incident map', () {
    final picker = _source('lib/features/map/widgets/incident_map_picker.dart');

    test('the out-of-bounds label is the compact one', () {
      expect(picker, contains('compact: true'));
      expect(picker, contains('fontSize: AppFontSize.micro'));
      // AppFontSize.micro is the floor for this label; caption would be the
      // old size.
      expect(AppFontSize.micro, lessThan(AppFontSize.caption));
    });

    test('the geofence return is curved, and does not overshoot the fence',
        () {
      expect(picker, contains('_easeBackInside'));
      expect(picker, contains('Curves.easeOutCubic'));
      // An overshooting curve would carry the pin back out through the
      // perimeter it was just pulled inside.
      for (final overshoot in const [
        'Curves.easeOutBack',
        'Curves.elasticOut',
        'Curves.bounceOut',
      ]) {
        expect(picker.contains(overshoot), isFalse,
            reason: '$overshoot would put the pin back outside the boundary');
      }
    });

    test('the snap honours the reduce-motion switch', () {
      expect(picker, contains('MediaQuery.disableAnimationsOf(context)'));
      expect(picker, contains('if (_reduceMotion)'));
    });
  });

  group('no map tells a resident their location failed when it has not', () {
    // One high-accuracy read with a short timeout, treated as failure, was
    // the same defect in three places. A map that reintroduces it here is
    // the regression this guards.
    const maps = [
      'lib/features/home/widgets/homepage_mapbox_card.dart',
      'lib/features/map/widgets/incident_map_picker.dart',
      'lib/features/map/widgets/subdivision_map_picker.dart',
    ];

    test('every map goes through the staged finder', () {
      for (final path in maps) {
        expect(_source(path), contains('PositionFixFinder'),
            reason: '$path should not read a position directly');
      }
    });

    test('no map paints a location message amber', () {
      for (final path in maps) {
        expect(_source(path).contains('AppColors.warning'), isFalse,
            reason: '$path still has the amber warning styling');
      }
    });
  });
}

void _noop() {}
