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
  group('the basemaps', () {
    // ── EVERY BASEMAP IS MAPBOX (2026-12-14, by request) ──────────────────
    //
    // This group used to assert the opposite: that `tileUrl` pointed at
    // OpenStreetMap's own tile server and `satelliteTileUrl` at Esri. Those
    // were the keyless fallbacks a token-less build fell back to, and they
    // are gone — the app renders Mapbox's styles and nothing else.
    //
    // The history is worth keeping, because it is why the fallbacks went.
    // The street source was originally CARTO, which put its basemap CDN
    // behind a key and began answering every tile with HTTP 200 and a 2KB PNG
    // reading "API KEY REQUIRED". Nothing threw and nothing logged: the map
    // drew the words. Satellite came from ArcGIS and was unaffected, so the
    // report was "satellite works, streets says API key required" — a
    // description with no mention of the actual fault. Moving to OSM fixed
    // that instance and kept the shape of the problem: a build missing one
    // flag silently renders different cartography.
    test('are Mapbox, with no third-party tile source left', () {
      for (final url in [MapConstants.tileUrl, MapConstants.satelliteTileUrl]) {
        expect(url, startsWith('https://api.mapbox.com/'));
        expect(url, isNot(contains('cartocdn')));
        expect(url, isNot(contains('openstreetmap.org')));
        expect(url, isNot(contains('arcgisonline.com')));
      }
    });

    test('and they do not change with the token', () {
      // The selection is no longer conditional, so a token-less test build
      // resolves the same URLs a release build does — only the token query
      // value differs. That is the point: one code path, one basemap vendor.
      expect(MapConstants.hasMapboxToken, isFalse,
          reason: 'the test build carries no token; the URLs below must '
              'still be the Mapbox ones');
      expect(MapConstants.tileUrl, contains(MapConstants.styleStreet));
      expect(MapConstants.satelliteTileUrl,
          contains(MapConstants.styleSatellite));
    });

    test('and the credit names Mapbox on both layers', () {
      // Mapbox's street cartography is derived from OSM data and their terms
      // require that credit — attribution for the DATA, not a sign the app is
      // fetching OSM's tiles.
      for (final satellite in [true, false]) {
        expect(MapConstants.activeAttribution(satellite: satellite),
            '© Mapbox © OpenStreetMap');
      }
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
