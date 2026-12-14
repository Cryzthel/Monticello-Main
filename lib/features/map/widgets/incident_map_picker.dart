import 'dart:async';
// PREFIXED. `mapbox_maps_flutter` exports its own `Size`, and Dart resolves a
// name from a package library over one from a `dart:` library — so an
// unprefixed `Size` in this file silently means Mapbox's pigeon type, not the
// geometry one CustomPainter expects.
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show Factory, kIsWeb;
import 'package:flutter/gestures.dart'
    show EagerGestureRecognizer, OneSequenceGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: geolocator's `LocationAccuracy` would shadow Mapbox's puck types.
import 'package:geolocator/geolocator.dart' as geo;
import 'package:latlong2/latlong.dart' as ll;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';
import 'package:phosphor_flutter/phosphor_flutter.dart';

import 'package:monticello_villas_app/core/config/map_constants.dart';
import 'package:monticello_villas_app/core/location/position_fix.dart';
import 'package:monticello_villas_app/core/theme/app_theme.dart';
import 'package:monticello_villas_app/features/map/widgets/map_pin.dart';
import 'package:monticello_villas_app/core/widgets/map_controls.dart';
import 'package:monticello_villas_app/features/map/widgets/subdivision_map_picker.dart';
import 'package:monticello_villas_app/features/property/services/lot_reference_store.dart';

typedef PinChanged = void Function(ll.LatLng position);

/// Native Mapbox incident location picker.
///
/// Renders through `mapbox_maps_flutter`, so the mobile app shows the SAME
/// vector styles the web dashboards' Mapbox GL JS maps do rather than
/// pre-rendered raster tiles of them, and the subdivision boundary is a real
/// map layer instead of a widget drawn on top.
///
/// [selected]/[onChanged] speak `latlong2.LatLng` because [MapConstants] does
/// the geofence maths in that type; conversion to Mapbox's `Point`/`Position`
/// geometry happens only at this boundary.
///
/// GRAB-STYLE PINNING. The pin is a widget fixed at the viewport centre and the
/// map slides underneath it. There is deliberately no tap-to-place: two ways to
/// move the pin meant a stray touch while steadying the phone could silently
/// relocate the incident.
///
/// The drag is LIVE from the first frame. There is no mode to enter, no chip to
/// tap and no scrim to dismiss first — the map answers the resident's first
/// touch. What that costs, and why it is worth paying, is written up at the
/// "NO INTERACTION GATE" note in the state class.
class IncidentMapPicker extends StatefulWidget {
  const IncidentMapPicker({
    super.key,
    required this.selected,
    required this.onChanged,
    this.height = 260,
    this.showHint = true,
    this.radarColor = AppColors.primary,
    this.liveCentre,
  });

  final ll.LatLng selected;

  /// The committed pin: called when the camera settles after the resident
  /// moves the map, after the geofence check. This is what the report files.
  final PinChanged onChanged;

  /// Where the needle points RIGHT NOW while the RESIDENT moves the map,
  /// written on every camera frame of a finger-driven move — for a read-out
  /// that follows the drag without the caller rebuilding on each frame.
  /// Programmatic eases do not write it. Owned by the caller, who keeps it
  /// equal to [selected] whenever it sets a pin itself, so a difference means
  /// a move that has not settled (and committed) yet. Never written during a
  /// build.
  final ValueNotifier<ll.LatLng>? liveCentre;
  final double height;
  final bool showHint;

  /// The selected incident category's hue — the pin takes it, so "what
  /// happened" and "where" read as one fact.
  final Color radarColor;

  // onPhaseDetected was here. It reported which phase the pin was nearest, and
  // the panel used it to warn about a disagreement with the typed address. Both
  // are gone: the phase was inferred from a four-point anchor table, so the
  // "disagreement" it flagged was as likely to be the table's fault as the
  // resident's — a warning that cannot tell you which side is wrong is noise.

  @override
  State<IncidentMapPicker> createState() => _IncidentMapPickerState();
}

class _IncidentMapPickerState extends State<IncidentMapPicker> {
  /// `right-4` / `top-4`: the control stack's distance from the map edge.
  static const double _controlInset = 16;


  /// The OS "reduce motion" switch. Read in [didChangeDependencies] and
  /// cached: the snap runs from an async continuation, where reaching into
  /// the MediaQuery would register this State as a dependent of an
  /// InheritedElement it no longer has a safe handle on.
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
  }

  MapboxMap? _map;

  /// The subdivision perimeter — one stroke, no fill. See [_drawBoundary].
  PolygonAnnotationManager? _boundaryFill;
  PolylineAnnotationManager? _boundaryCasing;
  PolylineAnnotationManager? _boundaryCore;

  /// The Grab-style nearby-lot tags: a dot at each known lot and its label
  /// above it. Two managers because Mapbox draws circles and symbols through
  /// different layers.
  ///
  /// These live in the MAP's coordinate space, not the widget's, which is the
  /// whole reason they can update on idle rather than every frame — a tag sits
  /// on a fixed real-world point, so while the map is being dragged it slides
  /// along with the imagery for free. Only the SET of nearby lots changes, and
  /// that can wait for the camera to settle.
  CircleAnnotationManager? _lotDots;
  PointAnnotationManager? _lotLabels;

  /// Guards against two refreshes overlapping — each one deletes and recreates
  /// every annotation, and interleaving them leaves orphans on the map.
  bool _refreshingLots = false;

  /// Satellite first, matching the dashboard map. Pinning is the one task where
  /// imagery beats a street basemap: the resident identifies a spot by what
  /// they can see, not by a road name they already know.
  bool _satellite = true;

  bool _showWarning = false;
  Timer? _warningTimer;

  /// Shown when the location button is tapped but no fix can be had.
  bool _showNoLocation = false;
  Timer? _noFixTimer;

  /// True while the map is moving under the centre-anchored pin.
  ///
  /// A ValueNotifier, NOT a setState flag. This is the fix for "zoom does not
  /// work": camera-change events fire every frame, and calling setState on each
  /// one rebuilt this whole widget including [MapWidget]. Because
  /// [CameraViewportState] has no value equality, a rebuilt widget always looks
  /// like it carries a NEW viewport, so MapWidget re-applied it and snapped the
  /// camera back to the opening centre and zoom — mid-pinch, on every frame,
  /// which is indistinguishable from zooming being disabled.
  ///
  /// Only the pin listens, so the map subtree is never rebuilt by its own
  /// camera movement.
  final ValueNotifier<bool> _dragging = ValueNotifier<bool>(false);

  /// Where the camera is RIGHT NOW, updated on every camera frame.
  ///
  /// A ValueNotifier for exactly the reason [_dragging] is one: this changes
  /// sixty times a second while a finger is down, and routing it through
  /// setState would rebuild [MapWidget] and snap the camera back mid-gesture.
  /// Only the pin badge and the status pill listen.
  ///
  /// Null until the camera first moves. The status bar reads it for the
  /// out-of-estate warning.
  final ValueNotifier<ll.LatLng?> _liveCentre = ValueNotifier<ll.LatLng?>(null);

  // ── NO INTERACTION GATE ───────────────────────────────────────────────────
  //
  // `_interactive` was here: the map opened inert behind a transparent overlay
  // and a "Tap to move the pin" chip handed it its gestures. That bought the
  // page one thing — a vertical drag starting on the map scrolled the form
  // instead of panning — and charged every resident an extra tap, plus a
  // reading of the chip, before the primary action of the screen would respond
  // at all. A map that ignores the first drag reads as broken far more often
  // than a map that pans when the page was meant to scroll.
  //
  // The map is now live from the frame it appears. The trade-off is real and
  // unchanged in nature — the EagerGestureRecognizer below claims a pointer the
  // instant it lands, so a drag STARTING inside the map card does not reach the
  // step's SingleChildScrollView. It is bounded, though: the card is a few
  // hundred pixels of a much taller column, and the address and description fields above
  // it, the coordinate read-out below it, and the gutters either side
  // all scroll normally.

  /// Last centre reported while dragging, committed on idle.
  ll.LatLng? _pendingCentre;

  /// Whether the live puck came up. Does not gate the recentre button — it only
  /// avoids re-running permission setup on every tap.
  bool _hasLiveLocation = false;

  /// Standard GPS blue, deliberately not the category colour: "where I am" and
  /// "where the incident is" are two different facts.
  static const Color _liveBlue = Color(0xFF2563EB);

  /// True from a finger landing on the map until the idle that follows it.
  ///
  /// ── THE PIN THAT WOULD NOT MOVE (2026-10-19) ──────────────────────────────
  /// This replaced `_programmaticMove`, a flag raised by every camera move this
  /// widget started and cleared by the NEXT idle event, whatever caused it.
  /// That idle was not always ours:
  ///   • picking a lot eases the camera for 520ms; a resident who grabbed the
  ///     map during it cancelled the ease, and the one idle that followed their
  ///     drag was swallowed as "our own landing" — the pin sat on the new spot
  ///     while the form kept the old coordinate;
  ///   • an ease to where the camera already was produces no idle at all, so
  ///     the flag stayed up and silently ate the resident's next drag.
  /// Either way the report was filed at a coordinate the resident had moved
  /// away from, and the guard's map plotted it there.
  ///
  /// Ownership is now decided by the finger, not by guessing which idle
  /// belongs to which move: an idle commits only when the map was touched
  /// since the last one. Programmatic moves never touch it, so they can never
  /// commit (no feedback loop), and a touch always commits, interrupted ease
  /// or not.
  bool _touchedSinceIdle = false;

  /// True while a return is in flight. The ease lands on the perimeter, and a
  /// point ON the ring can read as outside it, so without this the landing's
  /// own idle starts another return and the pin walks.
  bool _returning = false;

  /// The camera the map OPENS on, built exactly once.
  ///
  /// Load-bearing, not a micro-optimisation: `CameraViewportState` compares by
  /// identity, so a fresh instance each build reads to MapWidget as "the caller
  /// wants a different camera" and triggers a transition, undoing whatever the
  /// resident had just panned or zoomed to.
  late final CameraViewportState _initialViewport;

  @override
  void initState() {
    super.initState();
    _initialViewport = CameraViewportState(
      center: _toPoint(widget.selected),
      // Opens WIDE, with the whole subdivision in frame. Starting at street
      // zoom means the resident's first gesture is always a pinch-out to work
      // out where they are.
      zoom: MapConstants.premisesMinZoom,
    );
  }

  @override
  void dispose() {
    _warningTimer?.cancel();
    _noFixTimer?.cancel();
    _dragging.dispose();
    _liveCentre.dispose();
    super.dispose();
  }

  // ── geometry conversion ───────────────────────────────────────────────────
  static Point _toPoint(ll.LatLng p) =>
      Point(coordinates: Position(p.longitude, p.latitude));

  static ll.LatLng _toLatLng(Point p) => ll.LatLng(
        p.coordinates.lat.toDouble(),
        p.coordinates.lng.toDouble(),
      );

  String get _styleUri => _satellite
      ? MapConstants.mapboxStyleUri(MapConstants.styleSatellite)
      : MapConstants.mapboxStyleUri(MapConstants.styleStreet);

  Future<void> _onMapCreated(MapboxMap map) async {
    _map = map;

    // Chrome the design doesn't use. Attribution stays enabled — Mapbox terms
    // require it to remain reachable.
    await map.scaleBar.updateSettings(ScaleBarSettings(enabled: false));
    await map.compass.updateSettings(CompassSettings(enabled: false));

    // Every gesture stated explicitly rather than left to the platform default:
    // the Android and iOS SDKs do not agree on those, and "pinch works on my
    // phone" is exactly the bug that hides in the gap. Deceleration is what
    // makes a drag feel like it has weight instead of stopping dead.
    //
    // NORTH UP, like the dispatch map (2026-10-19, web parity). Rotate was on
    // here; the centre coordinate does not change with bearing, but a resident
    // who twisted the map lined their pin up against streets drawn at an
    // angle the guard's north-up map never shows, and two-finger rotation
    // fought pinch-zoom on small screens. Pitch stays off for the reason the
    // web gives: tilting moves the horizon and makes the point under the pin
    // ambiguous.
    await map.gestures.updateSettings(
      GesturesSettings(
        scrollEnabled: true,
        pinchToZoomEnabled: true,
        doubleTapToZoomInEnabled: true,
        doubleTouchToZoomOutEnabled: true,
        quickZoomEnabled: true,
        pinchPanEnabled: true,
        scrollMode: ScrollMode.HORIZONTAL_AND_VERTICAL,
        scrollDecelerationEnabled: true,
        pinchToZoomDecelerationEnabled: true,
        rotateDecelerationEnabled: false,
        rotateEnabled: false,
        simultaneousRotateAndPinchToZoomEnabled: false,
        pitchEnabled: false,
      ),
    );

    // NO CAMERA BOUNDS. NO MINIMUM ZOOM. NO MAXIMUM ZOOM.
    //
    // This map used to clamp the camera centre to the premises box and floor
    // the zoom, so a resident could not pull back to see which barangay road
    // they were beside. Orientation is most of the work of pinning, and the
    // constraint was fighting the task.
    //
    // Dropping them does NOT let anyone file against a neighbouring property.
    // The real guard is the point-in-polygon check on commit (see
    // [_onMapIdle]), which rejects a pin outside the premises no matter where
    // the camera can travel.
    //
    // The ceiling went too. Past ~19 the vector tiles carry no new detail, so
    // the cap was defensible — but it also meant a pinch that had been
    // magnifying suddenly stopped dead with fingers still moving, which reads
    // as the map having frozen rather than as having run out of data. Mapbox
    // over-zooms past the last tile level by scaling it, so the map keeps
    // responding; it just gets softer, which is legible as "no more detail".
    //
    // `infiniteBounds` explicitly, rather than not calling setBounds at all:
    // the SDK carries its own defaults and this states the intent in code.
    await map.setBounds(
      CameraBoundsOptions(
        bounds: CoordinateBounds(
          southwest: _toPoint(const ll.LatLng(-90, -180)),
          northeast: _toPoint(const ll.LatLng(90, 180)),
          infiniteBounds: true,
        ),
      ),
    );

    // NO TAP-TO-PLACE. Deliberately not registering a TapInteraction — see the
    // class doc.

    await _enableLiveLocation();
    await _buildAnnotations();
  }

  /// The resident's own position, as a live pulsing puck.
  ///
  /// Mapbox's location component subscribes to the platform location stream
  /// itself, so the puck follows without this widget polling or holding a
  /// subscription to leak. A denial is not an error: pinning still works, the
  /// resident just places the pin by eye.
  Future<void> _enableLiveLocation() async {
    final map = _map;
    if (map == null) return;

    try {
      if (!await geo.Geolocator.isLocationServiceEnabled()) return;
      var perm = await geo.Geolocator.checkPermission();
      if (perm == geo.LocationPermission.denied) {
        perm = await geo.Geolocator.requestPermission();
      }
      if (perm == geo.LocationPermission.denied ||
          perm == geo.LocationPermission.deniedForever) {
        return;
      }
      if (!mounted) return;

      await map.location.updateSettings(
        LocationComponentSettings(
          enabled: true,
          pulsingEnabled: true,
          pulsingColor: _liveBlue.toARGB32(),
          showAccuracyRing: true,
          accuracyRingColor: _liveBlue.withValues(alpha: 0.16).toARGB32(),
          accuracyRingBorderColor:
              _liveBlue.withValues(alpha: 0.40).toARGB32(),
        ),
      );
      if (mounted) setState(() => _hasLiveLocation = true);
    } catch (_) {
      // Location is an enhancement here, never a precondition for pinning.
    }
  }

  /// Moves the camera to the resident's GPS fix and drops the pin there.
  ///
  /// Both, not just the camera: the button means "use my location", and a
  /// recentre that moved the view but left the pin behind would be the most
  /// confusing possible outcome on a screen whose job is placing a pin.
  Future<void> _recenterOnMe() async {
    final map = _map;
    if (map == null) return;

    // The button is always on screen, so this is also where permission gets
    // asked for. Tapping "my location" IS the consent moment.
    if (!_hasLiveLocation) {
      await _enableLiveLocation();
      if (!mounted) return;
    }

    // Staged cached → network → GPS. This used to be one high-accuracy read
    // with a FIVE second timeout, which indoors is a coin toss, and every
    // loss was reported to the resident as a failure of their phone's
    // settings. Same defect as the home map's, same fix.
    final found = await const PositionFixFinder().find();
    if (!mounted) return;
    if (!found.isFound) {
      _showNoFix(found.outcome);
      return;
    }
    final pos = found.position!;
    final here = ll.LatLng(pos.latitude, pos.longitude);

    // Outside the premises, centre but do not pin — an incident cannot be
    // filed against a lot the resident is not standing in.
    //
    // THEN COME BACK. This used to centre on a resident standing outside the
    // estate and stop there, which left the pin sitting beyond the fence with
    // nothing to bring it back: the one way to reach that state and never
    // leave it. The drag path has always corrected itself; this one did not,
    // so whether the pin returned depended on how it got out. It no longer
    // does — every route out of the boundary comes back the same way.
    //
    // The dwell is the point of the detour: the resident asked where they
    // are, so they get to see it before the camera takes the pin back to the
    // nearest place an incident can actually be filed against.
    final inside = MapConstants.containsInSubdivision(here);
    await _moveCameraTo(here, duration: 420);
    if (!mounted) return;
    if (inside) {
      widget.onChanged(here);
    } else {
      await Future<void>.delayed(_reduceMotion ? Duration.zero : _outsideDwell);
      if (!mounted) return;
      await _returnInside(here);
    }
  }

  /// The tint the no-fix bar carries. Green while the phone is still looking,
  /// red only when it cannot look at all. Never amber.
  Color _noFixTint = AppColors.accentPrimary;

  void _showNoFix(PositionFixOutcome outcome) {
    setState(() {
      _showNoLocation = true;
      _noFixTint = outcome == PositionFixOutcome.unavailable
          ? AppColors.danger
          : AppColors.accentPrimary;
    });
    _noFixTimer?.cancel();
    _noFixTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showNoLocation = false);
    });
  }

  /// Annotation managers are owned by the style, so they do not survive a
  /// `loadStyleURI` call and must be recreated whenever the basemap changes.
  Future<void> _buildAnnotations() async {
    final map = _map;
    if (map == null) return;

    // One manager for one line.
    // Creation order IS paint order: fill, then casing, then core on top.
    _boundaryFill = await map.annotations.createPolygonAnnotationManager();
    _boundaryCasing = await map.annotations.createPolylineAnnotationManager();
    _boundaryCore = await map.annotations.createPolylineAnnotationManager();
    await _drawBoundary();

    // Order matters: circles first, so the labels' layer sits above the dots
    // and a label is never hidden behind a neighbouring lot's marker.
    _lotDots = await map.annotations.createCircleAnnotationManager();
    _lotLabels = await map.annotations.createPointAnnotationManager();

    if (!LotReferenceStore.isLoaded) await LotReferenceStore.load();
    if (!mounted) return;
    await _refreshNearbyLots(widget.selected);
  }

  /// Redraws the nearby-lot tags around [centre].
  ///
  /// Deletes and recreates rather than diffing: the set is at most four
  /// annotations and this runs when the camera stops, so the simple version
  /// costs nothing worth the bug surface of an incremental update.
  ///
  /// Quiet by design when the reference table is empty — which it is until the
  /// estate supplies lot coordinates. No tags appear, and the pin badge falls
  /// back to naming the phase.
  Future<void> _refreshNearbyLots(ll.LatLng centre) async {
    final dots = _lotDots;
    final labels = _lotLabels;
    if (dots == null || labels == null) return;
    if (_refreshingLots) return;
    _refreshingLots = true;

    try {
      await dots.deleteAll();
      await labels.deleteAll();

      final locator = LotReferenceStore.locator;
      if (locator.isEmpty) return;

      // The lot the badge is already naming is excluded — it is the primary
      // marker at the centre of the screen, and drawing it a second time as a
      // secondary tag is the map telling the resident the same thing twice.
      final resolved = locator.resolve(centre);
      final nearby = locator
          .nearby(centre)
          .where((m) => m.address != resolved?.address)
          .toList();
      if (nearby.isEmpty) return;

      for (final match in nearby) {
        final point = _toPoint(match.point.centre);
        await dots.create(
          CircleAnnotationOptions(
            geometry: point,
            circleRadius: 5,
            circleColor: AppColors.primaryDark.toARGB32(),
            circleStrokeWidth: 2,
            circleStrokeColor: AppColors.onAccent.toARGB32(),
          ),
        );
        await labels.create(
          PointAnnotationOptions(
            geometry: point,
            textField: match.address.shortLabel,
            textSize: 11,
            textColor: AppColors.textPrimary.toARGB32(),
            // A white halo rather than a filled plate: these sit on satellite
            // imagery, and a halo keeps the text legible over foliage without
            // covering the roof the resident is trying to identify.
            textHaloColor: AppColors.onAccent.toARGB32(),
            textHaloWidth: 1.6,
            textAnchor: TextAnchor.BOTTOM,
            // Ems, not pixels. Lifts the label clear of its own dot.
            textOffset: [0, -0.9],
          ),
        );
      }
    } catch (_) {
      // The style can be swapped out from under an in-flight refresh. Losing
      // the tags is not worth interrupting the report.
    } finally {
      _refreshingLots = false;
    }
  }

  Future<void> _drawBoundary() async {
    final source = MapConstants.subdivisionBoundary;
    if (source.length < 4) return;

    final ring = source.map(_toPoint).map((p) => p.coordinates).toList();
    // A GeoJSON linear ring must repeat its first position. The canonical asset
    // already does, but the rectangular fallback in MapConstants may not.
    if (ring.first.lat != ring.last.lat || ring.first.lng != ring.last.lng) {
      ring.add(ring.first);
    }

    // ── ONE LINE. No fill, no halo, no outer square. ────────────────────────
    //
    // Everything else that used to be drawn here shaded the imagery a resident
    // reads to find the spot they are reporting: a 5% interior tint, an 8px
    // glow casing three times the width of the line it supported, and an outer
    // bounding-box frame that only raised the question of which boundary the
    // rule followed.
    //
    // The trade: a 2px emerald stroke can lose itself against dark foliage. If
    // that bites, the fix is a thin WHITE casing either side rather than
    // bringing the coloured bloom back — white separates the line from the
    // imagery without tinting it.
    //
    // PARITY RESTORED (2026-12-14): the oxblood core over a gold casing, and
    // the 7% interior, are BoundaryStyle — a direct copy of the portals'
    // BOUNDARY_STYLE. The geometry was always the shared GeoJSON; now the
    // paint agrees too, so a dispatcher and a resident describing "the line"
    // are describing the same thing.
    await _boundaryFill?.create(
      PolygonAnnotationOptions(
        geometry: Polygon(coordinates: [ring]),
        fillColor: BoundaryStyle.fill.toARGB32(),
        fillOpacity: BoundaryStyle.fillOpacity,
      ),
    );
    await _boundaryCasing?.create(
      PolylineAnnotationOptions(
        geometry: LineString(coordinates: ring),
        lineColor: BoundaryStyle.casing.toARGB32(),
        lineWidth: BoundaryStyle.casingWidth,
        lineJoin: LineJoin.ROUND,
      ),
    );
    await _boundaryCore?.create(
      PolylineAnnotationOptions(
        geometry: LineString(coordinates: ring),
        lineColor: BoundaryStyle.stroke.toARGB32(),
        lineWidth: BoundaryStyle.coreWidth,
        lineJoin: LineJoin.ROUND,
      ),
    );
  }

  /// Moves the camera. Its idle never commits, because no finger touched the
  /// map for it — see [_touchedSinceIdle].
  /// How long the return takes. Long enough to read as a correction being
  /// made rather than a jump; short enough not to feel like it is arguing.
  static const int _returnMs = 560;

  /// How long the resident gets to SEE where they are, when "my location"
  /// put the pin outside the estate, before the camera brings it back.
  static const Duration _outsideDwell = Duration(milliseconds: 900);

  /// Brings the camera — and so the pin, which is fixed to the viewport
  /// centre — back to the nearest point inside the perimeter.
  ///
  /// ── WHY THE PLATFORM ANIMATES THIS, AND NOT US (2026-12-14) ─────────────
  /// This drove the interpolation itself for about an hour: an
  /// AnimationController, Curves.easeOutCubic, and `setCamera` once per
  /// frame. The reasoning was sound as far as it went — MapAnimationOptions
  /// carries a duration and a delay and no curve, so an SDK move cannot be
  /// SHAPED — but it bought the right curve at the cost of the thing actually
  /// being asked for. Thirty-odd platform-channel calls in half a second,
  /// racing tile decode and annotation updates on the same map, is a
  /// stutter risk precisely where smoothness was the requirement.
  ///
  /// easeTo is one call. The platform animates on its own render thread, at
  /// whatever frame rate the device can hold, with no Dart in the loop and
  /// nothing to congest. Its curve is the SDK's rather than ours, and that
  /// is the right trade: a correction that is slightly less sculpted and
  /// definitely smooth beats one that is theoretically ideal and might jank.
  ///
  /// It also cannot overshoot, which matters here more than it looks. The
  /// target is a point ON the perimeter, so any curve that passes its
  /// destination carries the pin straight back OUT through the fence it was
  /// pulled inside, and "Outside Monticello Villas" flickers on again at the
  /// end of the animation that exists to clear it.
  Future<void> _returnInside(ll.LatLng outside) async {
    if (_returning) return;
    _returning = true;
    try {
      // TIME-BOXED, and that is the whole point of the wrapper.
      //
      // easeTo returns a future that the native view completes. Start a new
      // gesture mid-ease and that future may never complete at all — and
      // _returning latched true for the rest of the screen's life, so the
      // guard that exists to stop ONE double-correction silently blocked
      // EVERY later one. First drag out came back; every drag after it sat
      // outside. That is the "it does not go back" being reported.
      //
      // Nothing here may wait on the platform without a deadline.
      await _returnInsideImpl(outside).timeout(
        const Duration(milliseconds: _returnMs + 1200),
        onTimeout: () {},
      );
    } catch (_) {
      // A dead style or view; the guard still has to clear.
    } finally {
      _returning = false;
    }
  }

  Future<void> _returnInsideImpl(ll.LatLng outside) async {
    final snapped = MapConstants.clampToSubdivision(outside);
    // Before the polygon loads, the box clamp can itself land outside the
    // ring; the last valid pin is then the only coordinate known good.
    final target = MapConstants.containsInSubdivision(snapped)
        ? snapped
        : widget.selected;

    _liveCentre.value = target;
    widget.liveCentre?.value = target;

    // COMMITTED BEFORE THE ANIMATION, not after it.
    //
    // This waited for the camera to land, so that the form's coordinate and
    // the pin could never disagree. Correct in spirit and wrong in fact: the
    // await above it can hang, and then the commit never ran and the form
    // kept a coordinate outside the subdivision — the report stayed
    // unsubmittable, which is the actual complaint.
    //
    // The target is known good the moment it is computed. A resident whose
    // ease stalls still gets a filable report; the pin catches up.
    if (target != widget.selected) {
      widget.onChanged(target);
      unawaited(_refreshNearbyLots(target));
    }

    await _moveCameraTo(target, duration: _reduceMotion ? 0 : _returnMs);
  }

  Future<void> _moveCameraTo(ll.LatLng target, {int duration = 380}) async {
    final map = _map;
    if (map == null) return;
    try {
      await map.easeTo(
        // North up, stated explicitly, matching the dispatch map.
        CameraOptions(center: _toPoint(target), bearing: 0),
        MapAnimationOptions(duration: duration),
      );
    } catch (_) {
      // The style or view went away mid-ease; there is nothing to commit.
    }
  }

  /// Lifts the pin the instant a finger MOVES, not when the map reports back.
  ///
  /// The lift used to be triggered by the first camera-change event, which
  /// arrives from the native view over a platform channel — a round trip the
  /// finger has already outrun, so the pin visibly lagged the drag. A
  /// [Listener] sees Flutter's own pointer stream with no channel hop and no
  /// arena to win, and does not claim the gesture, so the map's
  /// EagerGestureRecognizer still gets everything.
  void _onPointerMove(PointerMoveEvent event) => _dragging.value = true;

  /// A finger DOWN on the map plants the pin, before it has moved: the brief's
  /// Grab behaviour stops the idle bounce the moment the screen is touched.
  void _onPointerDown(PointerDownEvent event) {
    _touchedSinceIdle = true;
    _dragging.value = true;
  }

  /// Drops the pin early when the drag never actually moved the map — no idle
  /// event is coming in that case, and the pin would stay lifted forever.
  void _onPointerUp(PointerEvent event) {
    if (_pendingCentre != null) return;
    // A tap that never moved the camera: no idle is coming for it, so the
    // touch must not stay armed and claim the next programmatic move's idle.
    _dragging.value = false;
    _touchedSinceIdle = false;
  }

  void _onCameraChanged(CameraChangedEventData event) {
    final centre = _toLatLng(event.cameraState.center);
    _pendingCentre = centre;
    // No setState — see [_dragging] and [_liveCentre]. This only records where
    // the camera got to; the two notifiers repaint the pin badge and the status
    // pill without touching the map subtree.
    _liveCentre.value = centre;
    // Only while a finger drives the camera. A programmatic ease (a lot pick,
    // Locate me) already handed the caller its target, and publishing the
    // in-between frames would let the caller adopt a point the camera was
    // merely passing through. So `liveCentre` differing from the committed
    // pin always means "the resident moved it and it has not settled yet".
    if (_touchedSinceIdle) widget.liveCentre?.value = centre;
    _dragging.value = true;
  }

  /// Fires once the camera settles. This is where the pin is committed.
  ///
  /// Committing on every camera frame instead would rebuild the whole report
  /// form behind the map sixty times a second.
  Future<void> _onMapIdle(MapIdleEventData event) async {
    var centre = _pendingCentre;
    _pendingCentre = null;
    _dragging.value = false;

    // An easeTo landing, or the map's first settle, with no finger involved.
    // Nothing the resident DID, so nothing to commit — but the fence is still
    // checked below, because this gate is how the pin got stranded outside.
    //
    // _onPointerUp clears this flag whenever no camera-change event is in
    // flight, so a drag that settles a beat after the finger lifts arrives
    // here with the gate shut. The whole geofence correction sat behind it:
    // no check, no return, pin outside, and a form that cannot be submitted
    // because the coordinate it holds is not in the subdivision. The
    // animation was never the bug — the check simply was not running.
    final committing = _touchedSinceIdle;
    _touchedSinceIdle = false;

    // The camera's own word on where it stopped. Camera-change events cross a
    // platform channel and the last one before idle can be dropped, which left
    // the commit a frame (or a fling's tail) short of where the needle points.
    try {
      final state = await _map?.getCameraState();
      if (state != null) centre = _toLatLng(state.center);
    } catch (_) {
      // Keep the last reported centre.
    }
    if (!mounted || centre == null) return;
    _liveCentre.value = centre;
    widget.liveCentre?.value = centre;

    // ── GEOFENCE: alert, then snap back ─────────────────────────────────────
    //
    // This used to refuse to commit and show a banner, which left the pin
    // visibly outside the estate while the form quietly held the last valid
    // coordinate — the screen said one thing and the record said another.
    // Returning the camera keeps them in agreement.
    //
    // To the NEAREST PERIMETER POINT, not back to the last valid pin. A
    // resident who drags just past the fence meant "here, at the edge" — the
    // gate, the road frontage — and returning them to wherever the pin was
    // before threw that intent away and made them drag the whole way again.
    if (!MapConstants.containsInSubdivision(centre)) {
      if (_returning) return;
      // No banner, no badge, no haptic scolding. The pin comes straight back
      // inside on its own, and telling someone off for a drag the map is
      // already undoing just puts a red box over the imagery they are trying
      // to read. The correction IS the feedback — they watch the pin move.
      unawaited(_returnInside(centre));
      return;
    }

    if (!committing) return;
    if (centre == widget.selected) return;
    HapticFeedback.selectionClick();
    if (mounted) setState(() => _showWarning = false);
    widget.onChanged(centre);
    // Fire and forget: the tags are decoration on a commit that has already
    // happened, and awaiting them here would hold up the form's rebuild.
    unawaited(_refreshNearbyLots(centre));
  }

  /// Raises the out-of-coverage alert.
  ///
  /// Drops every annotation manager this widget made.
  ///
  /// A style load destroys the managers' underlying layers, so the Dart-side
  /// handles are dead afterwards — but only the handles the map still knows
  /// about are worth removing, and a manager whose layer is already gone
  /// throws on removal. Hence the per-manager catch: this is cleanup, and
  /// cleanup that can fail loudly is worse than none.
  ///
  /// Nulling the fields is the part that matters. [_buildAnnotations] overwrites
  /// them anyway, but a failure between the two would otherwise leave the
  /// widget holding managers that no longer exist.
  Future<void> _discardAnnotations() async {
    final map = _map;
    if (map == null) return;
    for (final m in <dynamic>[_boundaryFill, _boundaryCasing, _boundaryCore, _lotDots, _lotLabels]) {
      if (m == null) continue;
      try {
        await map.annotations.removeAnnotationManager(m);
      } catch (_) {
        // Already gone with the old style.
      }
    }
    _boundaryFill = null;
    _boundaryCasing = null;
    _boundaryCore = null;
    _lotDots = null;
    _lotLabels = null;
  }

  /// ── THE STATE FOLLOWS THE MAP, NOT THE TAP ───────────────────────────
  /// This used to flip `_satellite` in a setState and THEN ask the map to
  /// load the new style. Two things went wrong with that, and both were
  /// invisible in the happy case.
  ///
  /// The button lied. `_satellite` is what draws the icon and the label, so
  /// the moment it flipped the control read "Street" — meaning "you are on
  /// satellite" — whether or not the imagery ever arrived. A load that threw
  /// (a dropped connection, a style the token cannot fetch) left a button
  /// insisting the map was showing something it was not, and no error
  /// anywhere, because nothing caught one.
  ///
  /// And it drew the boundary twice. A style load destroys the annotation
  /// managers, so the rebuild afterwards is correct — but if the load failed,
  /// the style and its managers were still there, and the rebuild added a
  /// SECOND set of annotations on top of the first. Toggle a few times
  /// against a bad connection and the perimeter quietly thickens.
  ///
  /// Now: load first, and only adopt the new state if the map took it. The
  /// old managers are removed explicitly before the new ones are made, so
  /// the count cannot creep whichever way the load goes.
  Future<void> _toggleStyle() async {
    final map = _map;
    if (map == null) return;
    final next = !_satellite;

    try {
      await map.loadStyleURI(
        next
            ? MapConstants.mapboxStyleUri(MapConstants.styleSatellite)
            : MapConstants.mapboxStyleUri(MapConstants.styleStreet),
      );
    } catch (_) {
      // The map kept the style it had, so the button must say so.
      return;
    }
    if (!mounted) return;

    setState(() => _satellite = next);
    await _discardAnnotations();
    await _buildAnnotations();
  }

  @override
  void didUpdateWidget(IncidentMapPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected == oldWidget.selected) return;

    // ── A SELECTION MADE SOMEWHERE ELSE ─────────────────────────────────────
    //
    // Nothing is redrawn on the map itself — the pin is a widget fixed at the
    // viewport centre, so the only way to reflect a coordinate set from
    // outside is to move the CAMERA under it.
    //
    // This is what makes picking a lot in the search field take the map there.
    // Before it, choosing "Phase 2, Block 4, Lot 12" updated the badge tethered
    // to the pin while the pin itself stayed wherever it had been left, so the
    // label and the coordinate underneath it disagreed until the resident
    // dragged the map to fix it by hand.
    //
    // The guard is what keeps this from fighting the resident's own drag. A
    // finger-driven commit runs `onChanged` → parent setState → back here as a
    // new `selected`, and easing to a coordinate the camera is already on
    // would restart the whole cycle. [_liveCentre] holds where the camera
    // actually settled, so a round trip is recognised and ignored.
    if (_liveCentre.value == widget.selected) return;
    _liveCentre.value = widget.selected;
    _moveCameraTo(widget.selected, duration: 520);
  }

  @override
  Widget build(BuildContext context) {
    // ── TWO REASONS THE NATIVE MAP CANNOT DRAW, AND THEY ARE NOT ALIKE ──
    //
    // WEB is a platform limit. `mapbox_maps_flutter` has no web
    // implementation — its MapWidget is a native platform view that cannot be
    // created in a browser — and there is a real map to show instead: the
    // raster picker, drawing the SAME Mapbox styles server-side. Its pin is
    // dragged rather than camera-tracked, which is a different interaction
    // model, and that is now a WEB-ONLY divergence rather than something a
    // resident on a phone could ever meet.
    //
    // NO TOKEN is a build mistake, and is reported as one — see
    // [MapTokenNotice] for why a substitute basemap was the wrong answer. It
    // matters more here than on the dashboard: with the keyless tile sources
    // gone, the raster picker's own tiles are Mapbox's, so a token-less build
    // sent down that path would draw a picker with no imagery at all and a
    // pin floating over nothing — while still letting a report be filed
    // against whatever coordinate was underneath it.
    if (!kIsWeb && !MapConstants.hasMapboxToken) {
      return MapTokenNotice(height: widget.height, boxed: false);
    }

    if (kIsWeb) {
      return SubdivisionMapPicker(
        selected: widget.selected,
        onChanged: widget.onChanged,
        height: widget.height,
        // `showHint` stops here: the raster picker's permanent instruction
        // bar is gone (see its own note), so there is no hint for the flag to
        // gate. This picker's own `showHint` still gates ITS overlay, which
        // is a transient out-of-estate status rather than an instruction.
        radarColor: widget.radarColor,
        // The read-out below the map follows the pin on the web picker too.
        // It did not before: `liveCentre` stopped at this boundary, so the
        // coordinate line only updated once the pin was let go.
        liveCentre: widget.liveCentre,
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: SizedBox(
        height: widget.height,
        width: double.infinity,
        child: Stack(
          children: [
            // Listener, not GestureDetector: it observes the pointer stream
            // without entering the gesture arena, so the eager recognizer below
            // is unaffected. This is what makes the pin's lift land on the same
            // frame as the finger.
            Listener(
              onPointerDown: _onPointerDown,
              onPointerMove: _onPointerMove,
              onPointerUp: _onPointerUp,
              onPointerCancel: _onPointerUp,
              child: MapWidget(
                key: const ValueKey('incident-map-picker'),
                styleUri: _styleUri,
                // ── THE STICKY-PAN FIX ──────────────────────────────────────
                //
                // The dashboard card has rendered into a texture since it was
                // written; this one never did, and it is the map with the
                // clip around it.
                //
                // BoundedMapWidget wrote the reason down: wrapping a native
                // platform view in a ClipRRect forces Android onto the
                // hybrid-composition path, where every frame of the map
                // round-trips through an extra copy before the system can
                // composite it. That is precisely the "pan sticks, pinch-zoom
                // is sluggish" symptom — the gestures were always configured
                // correctly, they were just being rendered through a detour.
                // The card avoids it by dropping its clip at radius 0; this
                // picker cannot, because its rounded corner is real.
                //
                // Rendering into a TextureView instead means the Mapbox
                // renderer draws straight into something Flutter can clip and
                // composite on the GPU, so the corner costs nothing per frame
                // and Flutter repaints nothing while the map moves.
                textureView: true,
                // The ONE stable instance — see [_initialViewport].
                viewport: _initialViewport,
                // The first frame's camera, set natively at creation — the
                // viewport is only applied once the platform view exists, and
                // until then Mapbox drew its default world view.
                // ignore: deprecated_member_use
                cameraOptions: CameraOptions(
                  center: _toPoint(widget.selected),
                  zoom: MapConstants.premisesMinZoom,
                ),
                onMapCreated: _onMapCreated,
                onCameraChangeListener: _onCameraChanged,
                onMapIdleListener: _onMapIdle,
                // ── THE FROZEN-MAP FIX ──────────────────────────────────────
                //
                // Without this the map cannot be dragged at all. This picker
                // lives inside the report step's SingleChildScrollView, and
                // MapWidget's own docs are explicit: with no gestureRecognizers
                // "the map will only handle pointer events for gestures that
                // were not claimed by any other gesture recognizer." The scroll
                // view's vertical drag recognizer claims every drag first, so
                // the platform view was handed nothing.
                //
                // EagerGestureRecognizer claims on the first pointer event
                // rather than waiting to win an arena, which is what a map
                // needs: pan, pinch and rotate all begin as an ambiguous drag.
                // The cost is that the page can no longer be scrolled by
                // dragging ON the map — correct for an interactive map, and the
                // form scrolls from anywhere else.
                gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
                  Factory<OneSequenceGestureRecognizer>(
                      () => EagerGestureRecognizer()),
                },
              ),
            ),

            // The pin, fixed to the viewport centre — not in the map's
            // coordinate space at all. ValueListenableBuilder so the lift
            // rebuilds ONLY this subtree; rebuilding the parent would rebuild
            // MapWidget with it.
            IgnorePointer(
              child: Center(
                child: ValueListenableBuilder<bool>(
                  valueListenable: _dragging,
                  builder: (context, dragging, _) =>
                      MapPin(moving: dragging, color: widget.radarColor),
                ),
              ),
            ),

            // The scroll/pan arbiter — a full-bleed scrim that swallowed the
            // first touch — and the "Tap to move the pin" chip that turned it
            // off both stood here. Nothing replaces them: the map is live, so
            // there is nothing between the finger and the platform view.

            // Two controls in a compact vertical stack on the right edge, the
            // same arrangement as the dashboard map. Top-right: the warning
            // bars use the bottom edge, and at 36px wide the stack stays well
            // clear of the pin in the middle.
            Positioned(
              right: _controlInset,
              top: _controlInset,
              child: MapControlCluster(
                children: [
                  MapControlButton(
                    icon: _satellite
                        ? MapActionIcons.toStreets
                        : MapActionIcons.toSatellite,
                    tooltip: _satellite
                        ? 'Switch to Streets'
                        : 'Switch to Satellite',
                    onTap: _toggleStyle,
                  ),
                  MapControlButton(
                    icon: MapActionIcons.currentLocation,
                    tooltip: 'Recenter to my location',
                    onTap: _recenterOnMe,
                  ),
                ],
              ),
            ),

            // ── THE STATUS PILL ─────────────────────────────────────────────
            //
            // One state, and it is HIDDEN the rest of the time: it warns when
            // the pin has left the estate.
            //
            // It used to fill the gap between those with "Pin placed — enter
            // the address below", which was the auto-address prompt wearing a
            // different hat: a nag, from the middle of the frame, about a field
            // already visible below. An empty slot says the same thing.
            //
            // Content-sized rather than full-bleed, so the satellite imagery
            // either side of it stays readable.
            if (widget.showHint)
              Positioned(
                left: AppSpacing.sm,
                // Clear of the control stack on the right edge.
                right: _controlInset + MapControlButton.size + AppSpacing.sm,
                top: AppSpacing.sm,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ValueListenableBuilder<ll.LatLng?>(
                    valueListenable: _liveCentre,
                    builder: (context, live, _) {
                      // Nothing is labelled here any more (2026-12-15, by
                      // request). "Drag the map to place the pin" went on
                      // 2026-10-19, and "Outside Monticello Villas" now: the
                      // pin never STAYS outside, so the badge only ever
                      // flashed over the imagery during a correction that
                      // was already fixing itself.
                      const String? label = null;

                      return AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        child: label == null
                            ? const SizedBox.shrink()
                            // Compact (2026-12-14, by request): this sits ON
                            // the imagery the resident is reading to place a
                            // pin, and at the old size it covered a strip of
                            // it to say four words. Smaller type, a smaller
                            // icon, half the padding and a tighter corner.
                            // It stays legible on satellite because the glass
                            // behind it is near-opaque, not because it is big.
                            : _GlassBar(
                                key: ValueKey(label),
                                compact: true,
                                radius: AppRadius.xs,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      PhosphorIconsFill.handGrabbing,
                                      color: widget.radarColor,
                                      size: 13,
                                    ),
                                    const SizedBox(width: 5),
                                    Flexible(
                                      child: Text(
                                        label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: sfPro(
                                          fontSize: AppFontSize.micro,
                                          color: AppColors.textSecondary,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                      );
                    },
                  ),
                ),
              ),

            if (_showNoLocation)
              Positioned(
                left: 8,
                right: 8,
                bottom: 8,
                child: _GlassBar(
                  radius: AppRadius.md,
                  borderColor: _noFixTint.withValues(alpha: 0.40),
                  child: Row(
                    children: [
                      Icon(PhosphorIconsFill.gpsSlash,
                          color: _noFixTint, size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _noFixTint == AppColors.danger
                              ? 'Location is off. Turn it on to use this.'
                              : 'Still finding you — stay put a moment.',
                          style: sfPro(
                            fontSize: AppFontSize.micro,
                            fontWeight: FontWeight.w500,
                            color: AppColors.textSecondary,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            if (_showWarning)
              Positioned(
                left: 8,
                right: 8,
                bottom: 8,
                child: _GlassBar(
                  radius: AppRadius.md,
                  borderColor: AppColors.danger.withValues(alpha: 0.40),
                  child: Row(
                    children: [
                      const Icon(PhosphorIconsFill.gpsSlash,
                          color: AppColors.danger, size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Out of coverage',
                              style: sfPro(
                                fontSize: AppFontSize.caption,
                                fontWeight: FontWeight.w800,
                                color: AppColors.danger,
                              ),
                            ),
                            Text(
                              // Says what happened AND what the map just did,
                              // because the camera snaps back underneath the
                              // message and that would otherwise look like the
                              // drag simply failed.
                              'Incidents can only be reported inside Monticello '
                              'Villas. Pin moved to the nearest point inside.',
                              style: sfPro(
                                fontSize: AppFontSize.micro,
                                fontWeight: FontWeight.w500,
                                color: AppColors.textSecondary,
                                height: 1.35,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The frosted surface every floating overlay on this map sits on.
class _GlassBar extends StatelessWidget {
  const _GlassBar({
    super.key,
    required this.child,
    this.radius = AppRadius.sm,
    this.borderColor,
    this.compact = false,
  });

  final Widget child;
  final double radius;
  final Color? borderColor;

  /// Tighter padding, for a bar that is a passing status rather than
  /// something to read. Opt-in so the two bars that are NOT transient keep
  /// the roomier original.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          padding: compact
              ? const EdgeInsets.symmetric(horizontal: 8, vertical: 4)
              : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            // Dense rather than lightly translucent: these sit on SATELLITE
            // imagery, a busy unpredictable backdrop where a thin white loses
            // its text.
            color: AppColors.backgroundSecondary.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: borderColor ?? AppColors.glassBorderLight,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// The pin, fixed at the viewport centre while the map slides beneath it.
///
/// ── A LOCATION PIN, NOT AN AVATAR ─────────────────────────────────────────
/// A Grab-style pin: a disc in the selected category's colour with a white rim
/// and centre dot, on a thin needle whose foot is the coordinate being
/// reported. It shares the category hue with the hint glyph and the
/// severity chip, so "what happened" and "where" read as one fact.
///
/// ── GRAB-STYLE: BOUNCING AT REST, PLANTED WHILE AIMING ────────────────────
/// Idle, the pin hovers in a slow continuous bounce over a ground shadow that
/// shrinks as it rises — it reads as waiting to be placed. The instant a
/// finger touches the map ([moving]) the bounce stops and the pin snaps down
/// onto its tip in ~90ms, so while aiming the tip is still and exactly on the
/// centre. Released, it settles, holds a beat, and starts bouncing again.
/// Under reduced motion it never bounces: it simply sits on its tip.
///
/// The bounce lifts only the drawing — the tip's resting position, and so the
/// coordinate reported, never moves.
