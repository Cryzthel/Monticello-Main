import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:monticello_villas_app/core/config/map_constants.dart';
import 'package:monticello_villas_app/core/widgets/map_controls.dart';
import 'package:monticello_villas_app/features/contact/widgets/hoa_contact_sheet.dart';
import 'package:monticello_villas_app/features/home/widgets/homepage_mapbox_card.dart';
import 'package:monticello_villas_app/features/map/widgets/geofenced_map_card.dart';
import 'package:monticello_villas_app/features/map/widgets/map_pin.dart';
import 'package:monticello_villas_app/features/map/widgets/subdivision_map_picker.dart';

/// Hosts the fallback picker and records what it commits, the way the report
/// form does.
class _PickerHost extends StatefulWidget {
  const _PickerHost({required this.start});

  final LatLng start;

  @override
  State<_PickerHost> createState() => _PickerHostState();
}

class _PickerHostState extends State<_PickerHost> {
  late LatLng _selected = widget.start;
  final List<LatLng> committed = [];

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: SubdivisionMapPicker(
          selected: _selected,
          onChanged: (p) {
            committed.add(p);
            setState(() => _selected = p);
          },
        ),
      ),
    );
  }
}

void main() {
  group('the home map without a Mapbox token', () {
    // ── THE BUG THIS GUARDS ────────────────────────────────────────────────
    // The native MapWidget is handed its token once at boot from a
    // `String.fromEnvironment`. Built without `--dart-define-from-file`, that
    // is the empty string: `setAccessToken('')` succeeds, the platform view is
    // created, the style is requested, and NOTHING comes back — no tiles, no
    // exception, no log line. The resident sees the slate backdrop
    // BoundedMapWidget paints behind a map that has not drawn, which is
    // indistinguishable from a broken map.
    //
    // The incident picker has fallen back to the raster map for this case
    // since October. The dashboard card did not, which is how "the home map is
    // blank" and "the report map works" were both true on one phone.
    test('is the state a token-less build is actually in', () {
      expect(MapConstants.hasMapboxToken, isFalse,
          reason: 'these tests run without --dart-define, so this group is '
              'exercising the fallback path a token-less build takes');
    });

    testWidgets('draws the raster card instead of a dead rectangle',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HomepageMapboxCard(height: 240),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(GeofencedMapCard), findsOneWidget,
          reason: 'a token-less build must fall through to the raster map');
      // And it is a REAL map, not a placeholder: tiles, the perimeter, and the
      // two controls every map in the app carries.
      expect(find.byType(FlutterMap), findsOneWidget);
      expect(find.byType(TileLayer), findsOneWidget);
      expect(find.byType(MapControlButton), findsNWidgets(2));
      expect(find.text('Map unavailable'), findsNothing);
    });

    testWidgets('and still shows the "find me" control', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: HomepageMapboxCard(height: 240)),
        ),
      );
      await tester.pump();

      expect(find.bySemanticsLabel('Recenter to my location'), findsOneWidget);
      expect(find.bySemanticsLabel('Switch to Satellite'), findsOneWidget);
    });
  });

  group('the Pavia emergency hotlines', () {
    // Exact numbers, checked as digits. The display strings are grouped
    // 4-3-4 for reading aloud, which is cosmetic; what must never drift is
    // what the dialler is handed.
    const expected = <String, String>{
      'MDRRMO Pavia': '09462215965',
      'Pavia PNP Station': '09985986224',
      'Pavia Fire Station': '09106181660',
    };

    test('are the three municipal lines, and dial the right digits', () {
      expect(HoaContact.emergencyHotlines, hasLength(3));
      for (final line in HoaContact.emergencyHotlines) {
        expect(expected.containsKey(line.name), isTrue,
            reason: '${line.name} is not one of the three published lines');
        expect(
          HoaContact.dialUri(line.number).toString(),
          'tel:${expected[line.name]}',
          reason: '${line.name} must dial exactly the published number, with '
              'the display grouping stripped',
        );
      }
    });

    test('carry a distinguishing glyph each', () {
      final icons =
          HoaContact.emergencyHotlines.map((l) => l.icon.codePoint).toSet();
      expect(icons, hasLength(3),
          reason: 'fire and police must not share an icon — the glyph is what '
              'a resident scans for in an emergency');
    });

    testWidgets('appear in the HOA contact sheet, above the HOA roster',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showHoaContactSheet(context),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('EMERGENCY HOTLINES'), findsOneWidget);
      for (final name in expected.keys) {
        expect(find.text(name), findsOneWidget);
      }

      // Order matters: in an emergency the list cannot require a scroll past
      // the office and three guards first.
      final emergency = tester.getTopLeft(find.text('EMERGENCY HOTLINES')).dy;
      final hoa = tester.getTopLeft(find.text('HOA')).dy;
      expect(emergency, lessThan(hoa));
    });
  });

  group('the report map pans freely', () {
    // ── THE CAGE THIS REMOVED ──────────────────────────────────────────────
    // `onPositionChanged` clamped the camera CENTRE back inside the perimeter
    // on every frame it strayed, and raised the out-of-bounds banner while
    // doing it. Three faults in one callback: it fought the finger (a pan that
    // reached the village edge was yanked back mid-gesture, repeatedly), it
    // was re-entrant (`move` called from inside the controller's own position
    // callback), and it LIED — the banner says the pin moved, and nothing had
    // touched the pin.
    testWidgets('a long pan is not snapped back, and raises no banner',
        (tester) async {
      await tester.pumpWidget(
        const _PickerHost(start: MapConstants.subdivisionCenter),
      );
      await tester.pump();

      final pin = tester.getCenter(find.byType(MapPin));
      // Start well clear of the pin's own box so this is a MAP pan, not a pin
      // drag — the two are different gestures and only one of them edits the
      // report.
      final mapSize = tester.getSize(find.byType(SubdivisionMapPicker));
      final from = Offset(pin.dx, pin.dy + mapSize.height / 2 - 20);

      // Far enough west to carry the camera centre outside the premises.
      await tester.dragFrom(from, const Offset(500, 0));
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.textContaining('Outside boundary'), findsNothing,
          reason: 'panning the camera is not an edit to the pin, so it must '
              'not claim the pin was moved');
      expect(_hostOf(tester).committed, isEmpty,
          reason: 'panning the map commits nothing at all');
    });

    testWidgets('while the pin itself is still geofenced on drop',
        (tester) async {
      await tester.pumpWidget(
        const _PickerHost(start: MapConstants.subdivisionCenter),
      );
      await tester.pump();

      // The pin, dragged clear of the perimeter, still snaps back inside —
      // freeing the CAMERA did not free the coordinate the report files.
      await tester.drag(find.byType(MapPin), const Offset(600, 0));
      await tester.pump(const Duration(milliseconds: 60));

      final host = _hostOf(tester);
      expect(host.committed, hasLength(1));
      expect(MapConstants.containsInSubdivision(host.committed.single), isTrue);
      expect(find.textContaining('Outside boundary'), findsOneWidget);
    });
  });
}

_PickerHostState _hostOf(WidgetTester tester) =>
    tester.state<_PickerHostState>(find.byType(_PickerHost));
