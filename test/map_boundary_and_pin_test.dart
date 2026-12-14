import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monticello_villas_app/core/config/map_constants.dart';
import 'package:monticello_villas_app/features/map/widgets/map_pin.dart';

/// Guards the two things that had quietly drifted between the app and the
/// portals: the colour of the estate perimeter, and which pin a resident is
/// shown.
void main() {
  group('the boundary is painted the same here as in the portals', () {
    // Parsed, not re-typed. A test holding its own copy of #3C0008 proves
    // only that someone typed it twice; this one fails when the portals
    // change and the app does not, which is the drift that actually happens
    // — the comment conceding mobile "no longer matches the dispatcher's map
    // on COLOUR" is what this test is here to stop coming back.
    late final Map<String, String> portal = _readPortalBoundaryStyle();

    String hex(Color c) => '#'
        '${(c.r * 255).round().toRadixString(16).padLeft(2, '0')}'
        '${(c.g * 255).round().toRadixString(16).padLeft(2, '0')}'
        '${(c.b * 255).round().toRadixString(16).padLeft(2, '0')}';

    test('the portal file is where we think it is, and is readable', () {
      expect(portal.keys,
          containsAll(<String>['stroke', 'casing', 'fill', 'coreWidth', 'casingWidth']));
    });

    test('the core stroke matches', () {
      expect(hex(BoundaryStyle.stroke).toUpperCase(),
          portal['stroke']!.toUpperCase());
    });

    test('the casing matches', () {
      expect(hex(BoundaryStyle.casing).toUpperCase(),
          portal['casing']!.toUpperCase());
    });

    test('the fill and its opacity match', () {
      expect(hex(BoundaryStyle.fill).toUpperCase(), portal['fill']!.toUpperCase());
      expect(BoundaryStyle.fillOpacity, double.parse(portal['fillOpacity']!));
    });

    test('both stroke widths match', () {
      expect(BoundaryStyle.coreWidth, double.parse(portal['coreWidth']!));
      expect(BoundaryStyle.casingWidth, double.parse(portal['casingWidth']!));
    });

    test('the casing is the wider of the two, or it is not a casing', () {
      expect(BoundaryStyle.casingWidth, greaterThan(BoundaryStyle.coreWidth));
    });
  });

  group('and there is only one copy of it', () {
    // ── WHY THIS EXISTS ────────────────────────────────────────
    //
    // SubdivisionBoundary carried a second set of stroke / casing /
    // fillOpacity / coreWidth / casingWidth with the same values, and a
    // comment claiming it mirrored the portal. Nothing read it, and the
    // group above checks BoundaryStyle ALONE against the portal — so the
    // duplicate was unguarded, in the file named for the boundary, where
    // anyone looking for the colour would find it first and use it.
    //
    // The values are gone. This keeps them gone: the parity test is only
    // worth having while there is exactly one thing for it to check.
    test('subdivision_boundary.dart declares no paint of its own', () {
      final src =
          File('lib/core/config/subdivision_boundary.dart').readAsStringSync();
      expect(src, isNot(contains('Color(0x')));
      for (final name in const ['stroke', 'casing', 'fillOpacity',
          'coreWidth', 'casingWidth']) {
        expect(src, isNot(contains('static const Color $name')));
        expect(src, isNot(contains('static const double $name')));
      }
    });
  });

  group('every map draws the boundary through the one token', () {
    // The four files that render the perimeter. A fifth would have to be
    // added here deliberately, which is the point.
    const drawers = <String>[
      'lib/features/map/widgets/incident_map_picker.dart',
      'lib/features/map/widgets/subdivision_map_picker.dart',
      'lib/features/map/widgets/geofenced_map_card.dart',
      'lib/features/home/widgets/homepage_mapbox_card.dart',
    ];

    test('none of them paints the boundary a colour of its own', () {
      final offenders = <String>[];
      for (final path in drawers) {
        final src = File(path).readAsStringSync();
        // The boundary is drawn where the shared ring is; if a file names
        // the ring it must name BoundaryStyle too.
        if (!src.contains('subdivisionBoundary')) continue;
        if (!src.contains('BoundaryStyle.')) offenders.add(path);
      }
      expect(offenders, isEmpty,
          reason: 'these draw the estate ring without the shared paint: '
              '${offenders.join(', ')}');
    });
  });

  group('both pickers show the same pin', () {
    test('neither picker defines a pin of its own', () {
      for (final path in const [
        'lib/features/map/widgets/incident_map_picker.dart',
        'lib/features/map/widgets/subdivision_map_picker.dart',
      ]) {
        final src = File(path).readAsStringSync();
        expect(src.contains('MapPin('), isTrue,
            reason: '$path should render the shared MapPin');
        expect(RegExp(r'class _\w*Pin\b').hasMatch(src), isFalse,
            reason: '$path still declares a private pin widget');
      }
    });

    test('the tip sits on the widget centre, so a marker needs no offset', () {
      // boxHeight is twice (head + tail) for exactly this reason. If someone
      // trims the box, a centred marker stops pointing at its coordinate and
      // every pin on the raster picker silently moves half a pin north.
      expect(MapPin.boxHeight, MapPin.pinHeightAboveCentre * 2);
    });

    testWidgets('it bounces at rest, and holds still while the map moves',
        (tester) async {
      Widget host(bool moving) => MaterialApp(
            home: Scaffold(
              body: Center(
                child: MapPin(moving: moving, color: const Color(0xFF047857)),
              ),
            ),
          );

      // At rest. The bounce starts after a beat, so let that beat pass.
      await tester.pumpWidget(host(false));
      await tester.pump(const Duration(milliseconds: 400));
      final atRest = _pinTop(tester);
      await tester.pump(const Duration(milliseconds: 275));
      final midBounce = _pinTop(tester);
      expect(midBounce, isNot(atRest),
          reason: 'the pin should be moving when nothing is touching the map');

      // Moving: it must come down and stay down, because the tip is the aim.
      await tester.pumpWidget(host(true));
      await tester.pump(const Duration(milliseconds: 120));
      final settled = _pinTop(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(_pinTop(tester), settled,
          reason: 'the pin must not bounce while a finger is aiming it');

      // Leave nothing running.
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

/// The vertical offset of the pin head inside its box.
double _pinTop(WidgetTester tester) {
  final positioned = tester
      .widgetList<Positioned>(find.descendant(
        of: find.byType(MapPin),
        matching: find.byType(Positioned),
      ))
      .toList();
  // The head is the one that is lifted; the shadow sits at a fixed top.
  return positioned.map((p) => p.top ?? 0).reduce((a, b) => a < b ? a : b);
}

/// Pulls BOUNDARY_STYLE out of the portals' source.
Map<String, String> _readPortalBoundaryStyle() {
  final file =
      File('web-portal/packages/shared/src/lib/subdivisionBoundary.js');
  if (!file.existsSync()) {
    fail('the portal boundary file has moved: ${file.path}. '
        'Mobile and the portals share these values; point this test at the '
        'new location rather than deleting it.');
  }
  final src = file.readAsStringSync();
  final block = RegExp(r'BOUNDARY_STYLE\s*=\s*\{([^}]*)\}').firstMatch(src);
  if (block == null) fail('BOUNDARY_STYLE is no longer an object literal');

  final out = <String, String>{};
  for (final m in RegExp(r"(\w+):\s*'?([#\w.]+)'?")
      .allMatches(block.group(1)!)) {
    out[m.group(1)!] = m.group(2)!;
  }
  return out;
}
