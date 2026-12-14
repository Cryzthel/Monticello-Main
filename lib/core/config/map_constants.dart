// `Color` only — this file is configuration, not a widget library, and a
// full material import here would let UI creep into it.
import 'dart:ui' show Color;

import 'package:flutter/services.dart' show rootBundle;
import 'package:latlong2/latlong.dart';

import 'package:monticello_villas_app/core/config/subdivision_boundary.dart';

/// How the subdivision perimeter is painted, on every map in the app.
///
/// ── IT IS A COPY OF THE PORTALS', ON PURPOSE ──────────────────────────────
/// These five values mirror `BOUNDARY_STYLE` in
/// `web-portal/packages/shared/src/lib/subdivisionBoundary.js` exactly. The
/// dispatcher looking at the Admin map and the resident looking at the
/// report screen are looking at the same perimeter, and until now they were
/// looking at it in different colours: mobile had been simplified to a
/// single 2pt emerald stroke, with a note in the source conceding that it
/// "no longer matches the dispatcher's map on COLOUR".
///
/// ── WHY TWO STROKES ───────────────────────────────────────────────────────
/// Oxblood is very dark. On satellite imagery — trees, asphalt, shadow — a
/// dark line disappears into what it is drawn over. The gold casing is laid
/// down first and wider, so the core always sits on a bright halo and the
/// perimeter reads on any basemap. It is the standard road-casing trick,
/// used here for the same reason roads use it.
///
/// The casing must be drawn BEFORE the core at every call site, because
/// these are annotations and annotations stack in creation order.
///
/// ── THE FILL, AND WHAT IT COSTS ───────────────────────────────────────────
/// 7% oxblood inside the ring. It is what makes "inside" legible as an area
/// rather than as a line you have to trace, which matters most on the
/// picker, where the resident is deciding whether a spot counts.
///
/// It was removed from the home card once, for a real reason worth keeping
/// in view: that card opens on satellite, and a tint over the imagery is a
/// tint over the roofs a resident is reading. 7% is faint enough to live
/// with, and matching the portals was asked for explicitly — but if the
/// shading ever bites, this is the value to drop, not the strokes.
class BoundaryStyle {
  BoundaryStyle._();

  /// Oxblood core stroke.
  static const Color stroke = Color(0xFF3C0008);

  /// Gold casing, drawn UNDER the core.
  static const Color casing = Color(0xFFF5C451);

  static const Color fill = Color(0xFF3C0008);
  static const double fillOpacity = 0.07;

  static const double coreWidth = 2.2;
  static const double casingWidth = 5;
}


class MapConstants {
  MapConstants._();

  // ─────────────────────────────────────────────────────────────────────────
  // Mapbox credentials & styles
  // ─────────────────────────────────────────────────────────────────────────

  /// Public (`pk.*`) Mapbox access token, supplied at BUILD time — never
  /// committed (GitHub push protection blocked it, 2026-10-19). Build with:
  ///
  ///   flutter run --dart-define-from-file=dart_defines.json
  ///
  /// where `dart_defines.json` (gitignored) is a copy of
  /// `dart_defines.example.json` with the real token. Without it the app
  /// falls back to free basemaps (see [hasMapboxToken]). For production, also
  /// lock the token to your bundle IDs / URLs in the Mapbox dashboard.
  static const String _compiledToken =
      String.fromEnvironment('MAPBOX_ACCESS_TOKEN');

  /// Where the token is kept for builds that did NOT get the dart-define.
  ///
  /// Gitignored. The directory around it is declared in pubspec.yaml, so
  /// Flutter bundles whatever is there and bundles nothing when it is empty
  /// — which is the state of a fresh clone, on purpose.
  static const String tokenAssetPath = 'assets/secrets/mapbox_token.txt';

  static String? _assetToken;

  /// The token this build will actually use.
  ///
  /// ── WHY THIS IS NO LONGER JUST A `fromEnvironment` ────────────────
  ///
  /// It was, and being build-time ONLY meant every way of starting the app
  /// except two build scripts produced a map that could not draw.
  /// `flutter run`, the Run button and F5 all compiled it as the empty
  /// string; `setAccessToken('')` then succeeds without throwing, so the
  /// screen showed a notice where a map should be. Documenting the flag did
  /// not fix it, twice. People run apps, not flags.
  ///
  /// The dart-define stays FIRST: release builds and CI pass it, and a
  /// compiled token needs no file on disk. The gitignored asset is read only
  /// when it is absent. Both end up in the bundle, which is what a `pk.`
  /// public token is for — it is already in every shipped APK. What neither
  /// does is put the token in git, which is the line that actually matters
  /// and the one push protection enforces.
  static String get mapboxAccessToken =>
      _looksReal(_compiledToken) ? _compiledToken : (_assetToken ?? '');

  static bool _looksReal(String token) =>
      token.startsWith('pk.') && token != 'YOUR_MAPBOX_ACCESS_TOKEN';

  /// True once a real Mapbox token is present. Synchronous on purpose — every
  /// map widget reads it in `build`, so [resolveAccessToken] must have run
  /// before the first frame. main.dart awaits it.
  static bool get hasMapboxToken => _looksReal(mapboxAccessToken);

  /// Reads [tokenAssetPath] when the build carries no compiled token.
  ///
  /// Call once, before `runApp`. Never throws: a missing or unreadable file
  /// leaves the app tokenless, which both maps already report clearly.
  static Future<void> resolveAccessToken() async {
    if (_looksReal(_compiledToken)) return;
    try {
      final token = (await rootBundle.loadString(tokenAssetPath)).trim();
      if (_looksReal(token)) _assetToken = token;
    } catch (_) {
      // Nothing in the bundle. hasMapboxToken stays false and the maps draw
      // MapTokenNotice, which names the fix.
    }
  }

  // Mapbox style IDs — the same identifiers Mapbox's native SDKs address as
  // `mapbox://styles/<id>` (see [mapboxStyleUri]); `flutter_map` instead
  // fetches them as pre-rendered raster tiles via the Static Tiles API
  // ([mapboxTiles]), which needs no native Mapbox SDK/downloads token and
  // still renders the exact same vector style server-side.
  static const String styleStreet = 'mapbox/streets-v12';
  static const String styleSatellite = 'mapbox/satellite-streets-v12';
  static const String styleHighContrast = 'mapbox/dark-v11'; // high contrast

  /// The style URI a native Mapbox SDK (`mapbox_maps_flutter`, GL-JS, etc.)
  /// would load directly — kept for reference/documentation and for when
  /// this app migrates off raster tiles onto the native SDK.
  static String mapboxStyleUri(String styleId) => 'mapbox://styles/$styleId';

  /// Builds a Mapbox raster-tiles URL for a given style id, at @2x for crisp
  /// labels on hi-dpi screens.
  ///
  /// 256, NOT 512. The endpoint was `/tiles/512/...`, and `flutter_map`'s
  /// TileLayer has a `tileSize` of 256: it asks for the z/x/y of a 256 grid
  /// and is handed the imagery of a 512 one, so every tile covered four times
  /// the ground it was drawn into. The map was legible — which is why this
  /// survived — but it sat a whole zoom level behind the camera, with labels
  /// at half size. The alternative fix is `tileSize: 512, zoomOffset: -1` at
  /// each call site; asking Mapbox for the size the layer actually wants
  /// cannot be forgotten at a new call site.
  static String mapboxTiles(String styleId) =>
      'https://api.mapbox.com/styles/v1/$styleId/tiles/256/{z}/{x}/{y}@2x'
      '?access_token=$mapboxAccessToken';

  // ── EVERY BASEMAP IN THIS APP IS MAPBOX (2026-12-14) ─────────────────────
  //
  // `_fallbackStreet` (OpenStreetMap's own tile server) and
  // `_fallbackSatellite` (Esri's World_Imagery) stood here, selected whenever
  // the build carried no Mapbox token. They are gone, by request: the app
  // renders Mapbox's styles and nothing else.
  //
  // WHAT THE KEYLESS FALLBACK WAS FOR, AND WHY LOSING IT IS RIGHT. It kept a
  // token-less build showing *a* map. The cost, learned twice over, is that a
  // missing `--dart-define-from-file=dart_defines.json` then looks like a
  // working app with the wrong cartography instead of like a build mistake —
  // so the bug reported is "the map is OpenStreetMap now" or "satellite works
  // but streets says API key required", and the actual fault, a flag missing
  // from one command, is nowhere in the description.
  //
  // A build without a token now says so, in as many words, where the map
  // would be. See `HomepageMapboxCard.build`.
  //
  // (For the record, the fallbacks had each failed in their own way: CARTO,
  // the original street source, put its basemap CDN behind a key and began
  // answering every tile with HTTP 200 and a 2KB PNG stamped "API KEY
  // REQUIRED", which nothing could detect because nothing had failed.)

  /// Active street/clean basemap — Mapbox `streets-v12`, as raster tiles.
  ///
  /// Raster rather than vector because the one surface still reading this is
  /// `flutter_map`, which has no vector renderer. It is the SAME style the
  /// native SDK loads as `mapbox://styles/mapbox/streets-v12`, rendered
  /// server-side, so the two agree on cartography.
  static String get tileUrl => mapboxTiles(styleStreet);

  /// Satellite imagery basemap — Mapbox `satellite-streets-v12`.
  static String get satelliteTileUrl => mapboxTiles(styleSatellite);

  /// The credit Mapbox's terms require on a surface that does not draw its
  /// own attribution.
  ///
  /// One string now, for both basemaps, because both come from Mapbox. It
  /// names OpenStreetMap because Mapbox's street cartography is DERIVED from
  /// OSM data and their terms require the credit — that is attribution for
  /// the data, not a sign that the app is fetching OSM's tiles. It is not.
  ///
  /// The native maps let the Mapbox SDK draw its own attribution and never
  /// read this; the raster surfaces draw it in a corner chip.
  static String activeAttribution({required bool satellite}) =>
      '© Mapbox © OpenStreetMap';

  // ── Monticello Villas, Brgy. Balabag, Pavia, 5001 Iloilo ──
  // Real-world coordinates sourced from OpenStreetMap for the Monticello Villas
  // subdivision (replaces the earlier placeholder location near Mandurriao).
  static const LatLng subdivisionCenter = LatLng(10.7646606, 122.5160917);

  // Axis-aligned extent of the premises polygon.
  //
  // These stay as the FALLBACK extent only. Anything framing a camera should
  // read [premisesSouthWest] / [premisesNorthEast], which derive the same box
  // from the boundary polygon itself — a hand-maintained bounding box is
  // exactly the geometry that silently disagrees with the shape it describes
  // once someone re-traces the perimeter.
  //
  // These two are the one copy of the extent that CANNOT be derived: they are
  // what [containsInSubdivision] and [clampToSubdivision] fall back to before
  // the GeoJSON asset has finished loading. Re-trace the perimeter and they
  // must be refreshed by hand — the geojson's `howToReplace` note says so too.
  static const LatLng subdivisionSouthWest = LatLng(10.760150, 122.513400);
  static const LatLng subdivisionNorthEast = LatLng(10.770241, 122.519922);

  static const double defaultZoom = 16.0;
  static const double minZoom = 14.5;
  static const double maxZoom = 19;

  /// The phases that actually exist at Monticello Villas.
  ///
  /// There is no Phase 4 — the numbering skips it on the ground. Mirrors
  /// `SUBDIVISION_PHASES` in `web-portal/src/shared/lib/subdivisionBoundary.js`,
  /// which is the canonical list the dispatcher's phase dropdowns are built
  /// from. A legacy record still carrying "4" is not erased anywhere; it simply
  /// has no phase of its own to be offered as a destination.
  static const List<String> subdivisionPhases = ['1', '2', '3', '5'];

  /// What the premises polygon actually encloses, spelled out for the map's
  /// framing chip. The boundary is one ring around the whole village, so a
  /// label naming a single phase misdescribes what is on screen.
  static const String premisesLabel = 'Monticello Villas · Phases 1–3, 5';

  // ── Resident property focus ──
  // Phase 1 Monticello Villas (the pinned location in the reference).
  static const String propertyAddress =
      'Phase 1, Monticello Villas, Brgy. Balabag, Pavia, 5001 Iloilo';
  static const String propertyShortLabel = 'Phase 1 · Monticello Villas';

  /// Default map focus — the centre of the subdivision. Sits inside the
  /// geofence so it survives the recentre/clamp logic.
  static const LatLng propertyPlotCenter = LatLng(10.7646606, 122.5160917);

  /// Zoom used to frame the village on open / recentre.
  static const double plotZoom = 16.0;

  /// A small rectangular footprint drawn as a distinct overlay to highlight the
  /// pinned area within the village (~44 m square around the focus point).
  static final List<LatLng> propertyPlotBoundary = [
    const LatLng(10.76486, 122.51589),
    const LatLng(10.76486, 122.51629),
    const LatLng(10.76446, 122.51629),
    const LatLng(10.76446, 122.51589),
  ];

  /// The real premises outline, loaded from the canonical GeoJSON shared with
  /// the web dashboards (see [SubdivisionBoundary]).
  ///
  /// The perimeter encloses the whole village PREMISES — the built phases plus
  /// the undeveloped land south and west of them — bounded by Angela Avenue to
  /// the north. That is deliberately wider than the built-up area: 66.9 ha
  /// against 18.2 ha of houses. It means the geofence also covers ground a
  /// resident can stand on that has no roof on it yet.
  static List<LatLng> get subdivisionBoundary => SubdivisionBoundary.isLoaded
      ? SubdivisionBoundary.ring
      : _bboxRing;

  /// Rectangular fallback, used only if the GeoJSON asset fails to load. Still
  /// geofences — just coarsely — rather than failing open.
  ///
  /// Derived from the two extent constants rather than repeating their numbers,
  /// so a re-traced perimeter cannot leave this ring describing the old one.
  static final List<LatLng> _bboxRing = [
    LatLng(subdivisionNorthEast.latitude, subdivisionSouthWest.longitude),
    subdivisionNorthEast,
    LatLng(subdivisionSouthWest.latitude, subdivisionNorthEast.longitude),
    subdivisionSouthWest,
    LatLng(subdivisionNorthEast.latitude, subdivisionSouthWest.longitude),
  ];

  // ── Premises framing ──────────────────────────────────────────────────────
  // The mobile mirror of `boundaryBounds()` / `boundaryMaxBounds()` in
  // web-portal/src/shared/lib/subdivisionBoundary.js. Both platforms compute
  // their camera limits from the same ring, so the area a resident can pan
  // over on a phone is the area a dispatcher can pan over on the wall map.

  /// Axis-aligned extent of [subdivisionBoundary], as (south, west, north,
  /// east). Falls back to the OSM bounding box before the asset has loaded.
  static ({double south, double west, double north, double east}) get _extent {
    final ring = subdivisionBoundary;
    if (ring.length < 4) {
      return (
        south: subdivisionSouthWest.latitude,
        west: subdivisionSouthWest.longitude,
        north: subdivisionNorthEast.latitude,
        east: subdivisionNorthEast.longitude,
      );
    }

    var south = ring.first.latitude;
    var north = ring.first.latitude;
    var west = ring.first.longitude;
    var east = ring.first.longitude;
    for (final p in ring) {
      if (p.latitude < south) south = p.latitude;
      if (p.latitude > north) north = p.latitude;
      if (p.longitude < west) west = p.longitude;
      if (p.longitude > east) east = p.longitude;
    }
    return (south: south, west: west, north: north, east: east);
  }

  /// Camera-limit padding, in degrees (~130 m). Matches `boundaryMaxBounds`'
  /// default on the web side.
  ///
  /// Without it the perimeter line can never leave the viewport edge, because
  /// a Mapbox camera bound constrains the camera CENTRE: a resident inspecting
  /// a lot that sits on the boundary itself could not centre it.
  static const double premisesFramePadding = 0.0012;

  /// South-west corner of the camera limit for the premises.
  static LatLng get premisesSouthWest => LatLng(
        _extent.south - premisesFramePadding,
        _extent.west - premisesFramePadding,
      );

  /// North-east corner of the camera limit for the premises.
  static LatLng get premisesNorthEast => LatLng(
        _extent.north + premisesFramePadding,
        _extent.east + premisesFramePadding,
      );

  /// Centre of the premises extent — the camera target that frames the whole
  /// village rather than one phase of it.
  static LatLng get premisesCenter => LatLng(
        (_extent.south + _extent.north) / 2,
        (_extent.west + _extent.east) / 2,
      );

  /// Floor for a premises-scoped camera when the fitted zoom cannot be
  /// computed (the map is gone, or the platform call fails).
  ///
  /// The premises run ~1109 m north-south (1374 m once padded), so a card
  /// 190–320 px tall frames the padded box at roughly zoom 14.4–15.1. 14.7 sits
  /// inside that band: close enough that a fallback still reads as "the
  /// subdivision", tight enough that it can never read as "the municipality".
  /// The measured value replaces it as soon as the map can report its own size.
  ///
  /// Was 15.0 back when the ring covered only the 928 m built extent. Left at
  /// 15.0 the fallback frame would now clip the premises on any card under
  /// ~300 px tall.
  static const double premisesMinZoom = 14.7;

  /// Ceiling on a *fitted* frame zoom.
  ///
  /// A platform call that fails quietly returns an unusable number rather than
  /// throwing, and a fit answer above this for a box ~1.4 km across is not
  /// credible at any card size this app renders. Past it the documented floor
  /// is the better answer — a slightly loose frame beats a camera pinned at
  /// street level with no way to pull back.
  static const double premisesMaxFrameZoom = 17.0;

  static bool _withinBoundingBox(LatLng point) {
    return point.latitude >= subdivisionSouthWest.latitude &&
        point.latitude <= subdivisionNorthEast.latitude &&
        point.longitude >= subdivisionSouthWest.longitude &&
        point.longitude <= subdivisionNorthEast.longitude;
  }

  /// True only when the point is inside the actual premises polygon.
  static bool containsInSubdivision(LatLng point) {
    return SubdivisionBoundary.contains(point, fallback: _withinBoundingBox);
  }

  /// The nearest point inside the premises — on the polygon once it has
  /// loaded (see [SubdivisionBoundary.nearestInside]), the bounding box
  /// before that.
  static LatLng clampToSubdivision(LatLng point) {
    final snapped = SubdivisionBoundary.nearestInside(point);
    if (snapped != null) return snapped;
    final lat = point.latitude
        .clamp(subdivisionSouthWest.latitude, subdivisionNorthEast.latitude)
        .toDouble();
    final lng = point.longitude
        .clamp(subdivisionSouthWest.longitude, subdivisionNorthEast.longitude)
        .toDouble();
    return LatLng(lat, lng);
  }
}
