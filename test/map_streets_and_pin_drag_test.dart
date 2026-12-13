import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:monticello_villas_app/core/config/map_constants.dart';
import 'package:monticello_villas_app/core/widgets/map_controls.dart';
import 'package:monticello_villas_app/features/map/widgets/map_pin.dart';
import 'package:monticello_villas_app/features/map/widgets/subdivision_map_picker.dart';

/// Hosts the picker and records what it commits, the way the report form does.
class _Host extends StatefulWidget {
  const _Host({required this.start, this.liveCentre});

  final LatLng start;
  final ValueNotifier<LatLng>? liveCentre;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late LatLng _selected = widget.start;
  final List<LatLng> committed = [];

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: SubdivisionMapPicker(
          selected: _selected,
          liveCentre: widget.liveCentre,
          onChanged: (p) {
            committed.add(p);
            setState(() => _selected = p);
          },
        ),
      ),
    );
  }
}

_HostState _hostOf(WidgetTester tester) =>
    tester.state<_HostState>(find.byType(_Host));

void main() {
  group('the streets basemap', () {
    // ── THE BUG THIS GUARDS ──────────────────────────────────────────────
    // The street fallback pointed at CARTO's basemap CDN, which now answers
    // every tile with HTTP 200 and a 2KB PNG reading "API KEY REQUIRED".
    // Nothing threw, nothing logged: the map simply drew the words. Satellite
    // comes from ArcGIS and was unaffected, which is why the report was
    // "satellite works, streets says API key required".
    test('does not come from a CDN that needs a key', () {
      // These tests run without --dart-define, so the fallback is what
      // `tileUrl` resolves to here.
      expect(MapConstants.hasMapboxToken, isFalse,
          reason: 'the test build must not carry a token, or this group is '
              'checking the Mapbox path instead of the fallback');
      expect(MapConstants.tileUrl, isNot(contains('cartocdn')));
      expect(MapConstants.tileUrl, contains('tile.openstreetmap.org'));
    });

    test('and neither does satellite', () {
      expect(MapConstants.satelliteTileUrl, isNot(contains('cartocdn')));
      expect(MapConstants.satelliteTileUrl, contains('arcgisonline.com'));
    });

    test('asks Mapbox for the tile size the layer draws', () {
      // flutter_map's TileLayer is 256px here. Asking for /512/ and drawing
      // it into a 256 grid put the whole basemap a zoom level behind the
      // camera — legible, which is why it survived, and wrong.
      final url = MapConstants.mapboxTiles(MapConstants.styleStreet);
      expect(url, contains('/tiles/256/'));
      expect(url, isNot(contains('/tiles/512/')));
      expect(url, contains('access_token='));
    });
  });

  group('the map controls', () {
    testWidgets('are icons only, on the right edge', (tester) async {
      await tester.pumpWidget(
        const _Host(start: MapConstants.subdivisionCenter),
      );
      await tester.pump();

      // The labelled pill is gone. Both words, because the control showed
      // whichever one named the destination.
      expect(find.text('Satellite'), findsNothing);
      expect(find.text('Street'), findsNothing);

      // Two buttons: the style toggle and "where am I". The second did not
      // exist on this picker at all, which is what a token-less build shows.
      expect(find.byType(MapControlButton), findsNWidgets(2));
      expect(find.bySemanticsLabel('Switch to Satellite'), findsOneWidget);
      expect(find.bySemanticsLabel('Recenter to my location'), findsOneWidget);

      final cluster = tester.getTopLeft(find.byType(MapControlCluster));
      final map = tester.getSize(find.byType(SubdivisionMapPicker));
      expect(cluster.dx, greaterThan(map.width / 2),
          reason: 'the stack belongs on the right half of the map');
    });

    testWidgets('the toggle names the destination, not the current style',
        (tester) async {
      await tester.pumpWidget(
          const _Host(start: MapConstants.subdivisionCenter));
      await tester.pump();

      await tester.tap(find.bySemanticsLabel('Switch to Satellite'));
      await tester.pump(const Duration(milliseconds: 60));

      expect(find.bySemanticsLabel('Switch to Streets'), findsOneWidget);
      expect(find.bySemanticsLabel('Switch to Satellite'), findsNothing);
    });
  });

  group('dragging the pin', () {
    testWidgets('moves it and commits where it was let go', (tester) async {
      final live = ValueNotifier<LatLng>(MapConstants.subdivisionCenter);
      addTearDown(live.dispose);

      await tester.pumpWidget(
        _Host(start: MapConstants.subdivisionCenter, liveCentre: live),
      );
      await tester.pump();

      final before = _hostOf(tester);
      expect(before.committed, isEmpty);

      // East, far enough to read and well inside the perimeter: at zoom 16
      // a pixel is about 2.1e-5 degrees of longitude.
      final gesture =
          await tester.startGesture(tester.getCenter(find.byType(MapPin)));
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump();

      // Live DURING the drag — the read-out under the map follows the pin
      // without the form rebuilding on every frame.
      expect(live.value.longitude,
          greaterThan(MapConstants.subdivisionCenter.longitude),
          reason: 'the live coordinate did not follow the finger');
      expect(_hostOf(tester).committed, isEmpty,
          reason: 'nothing is committed until the pin is let go');

      await gesture.up();
      await tester.pump(const Duration(milliseconds: 60));

      final host = _hostOf(tester);
      expect(host.committed, hasLength(1));
      expect(host.committed.single.longitude,
          greaterThan(MapConstants.subdivisionCenter.longitude));
      expect(MapConstants.containsInSubdivision(host.committed.single), isTrue);
    });

    testWidgets('snaps back inside when it is dropped past the perimeter',
        (tester) async {
      await tester.pumpWidget(
          const _Host(start: MapConstants.subdivisionCenter));
      await tester.pump();

      // Far enough east to clear the premises box.
      await tester.drag(find.byType(MapPin), const Offset(600, 0));
      await tester.pump(const Duration(milliseconds: 60));

      final host = _hostOf(tester);
      expect(host.committed, hasLength(1),
          reason: 'the drop should still commit — at the nearest point '
              'inside, not nowhere');
      expect(MapConstants.containsInSubdivision(host.committed.single), isTrue);
      expect(find.textContaining('Outside boundary'), findsOneWidget);
    });
  });
}
