import 'dart:async';

import 'package:flutter/foundation.dart' show Factory, kIsWeb;
import 'package:flutter/gestures.dart'
    show EagerGestureRecognizer, OneSequenceGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: both packages export a `LocationSettings`, and geolocator's
// `LocationAccuracy` would shadow Mapbox's puck types unqualified.
import 'package:geolocator/geolocator.dart' as geo;
import 'package:latlong2/latlong.dart' as ll;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

import 'package:monticello_villas_app/core/config/map_constants.dart';
import 'package:monticello_villas_app/core/location/device_heading.dart';
import 'package:monticello_villas_app/core/location/location_access.dart';
import 'package:monticello_villas_app/core/location/location_status_chip.dart';
import 'package:monticello_villas_app/core/location/position_fix.dart';
import 'package:monticello_villas_app/core/theme/app_theme.dart';
import 'package:monticello_villas_app/core/widgets/bounded_map_widget.dart';
import 'package:monticello_villas_app/core/widgets/map_controls.dart';
import 'package:monticello_villas_app/features/map/widgets/geofenced_map_card.dart';
import 'package:monticello_villas_app/features/map/widgets/live_location_marker.dart';
import 'package:monticello_villas_app/features/profile/services/user_profile_service.dart';

/// The dashboard's embedded subdivision map.
///
/// Renders through the native Mapbox SDK (`mapbox_maps_flutter`), so the
/// homepage shows the same vector styles the web dashboards' Mapbox GL JS maps
/// do — not pre-rendered raster tiles of them. The subdivision perimeter is a
/// real map layer built from the shared GeoJSON asset
/// (`assets/geo/monticello_villas_boundary.geojson`), which is the same file
/// the React portals read, so the boundary drawn here is byte-for-byte the
/// boundary a dispatcher sees.
///
/// Bounds come from [BoundedMapWidget] rather than being reimplemented: a map
/// handed an unbounded height constraint (which is what a Column or scroll view
/// passes down) can collapse the surrounding layout to a sliver. That wrapper
/// pins a finite height and isolates a build failure to this card.
/// VIEWING SURFACE ONLY. This card reports where the resident is; it does not
/// start workflows. The "Report here" action that used to float over the
/// bottom-right corner is gone, and with it the card's dual role — filing an
/// incident now lives solely on the Reports flow, where the full wizard can
/// validate a category, a pin and evidence together. A map whose primary
/// gesture target is a submit button is also a map you cannot pan to the corner
/// it covers.
class HomepageMapboxCard extends StatefulWidget {
  const HomepageMapboxCard({
    super.key,
    this.height = 240,
    this.margin = EdgeInsets.zero,
    this.boxed = true,
    this.overlayInset = EdgeInsets.zero,
    this.cameraPadding = EdgeInsets.zero,
  });

  /// The part of the map hidden behind things floating over it — the header
  /// above, the announcements sheet below. When the camera centres on the
  /// resident it centres in what is LEFT, so the marker lands on visible
  /// imagery rather than under the sheet at the map's geometric middle.
  final EdgeInsets cameraPadding;

  /// Extra clearance for the floating overlay — the premises pill and the two
  /// map controls — on top of the overlay's own 10px margin.
  ///
  /// ── WHY THIS EXISTS ───────────────────────────────────────────────────────
  /// On the dashboard this map is a FULL-BLEED layer running the whole height
  /// of the screen, with the green header floating on top of it as a sibling.
  /// That is deliberate — it is what puts imagery behind the header's rounded
  /// bottom corners instead of two white notches — but it means the map's own
  /// top edge is somewhere behind an opaque bar.
  ///
  /// The overlay aligned itself to that edge, so the layer toggle, the recentre
  /// button and the premises chip were all being drawn UNDERNEATH the header
  /// and were invisible on the one screen that uses this card. Nothing was
  /// missing and nothing had failed; the controls were painted a hundred
  /// pixels above where anyone could see them.
  ///
  /// The caller supplies the clearance because only the caller knows what is
  /// floating over the map. It is measured rather than assumed — see
  /// `_HomeTabState._measureHeader` — so the buttons stay clear of the header
  /// at any status-bar height, text scale or screen size.
  final EdgeInsets overlayInset;

  final double height;

  /// Inset around the boxed container. The dashboard passes its screen gutter
  /// here so the card's border and shadow have room to read as a card — a
  /// bordered box flush to the viewport edge is indistinguishable from a
  /// full-bleed map with a line drawn on it.
  final EdgeInsetsGeometry margin;

  /// Whether to draw the card's frame — border, corner radius and shadow.
  ///
  /// False when the map is the dashboard's BACKDROP, running edge to edge under
  /// the announcements sheet. A frame there would be a rounded rectangle
  /// hairlined against the viewport's own edges and half-covered by the sheet:
  /// chrome describing a boundary the layout does not have. The bounds, gesture
  /// set and error boundary are unaffected — only the frame is dropped.
  final bool boxed;

  @override
  State<HomepageMapboxCard> createState() => _HomepageMapboxCardState();
}

class _HomepageMapboxCardState extends State<HomepageMapboxCard>
    with WidgetsBindingObserver {
  MapboxMap? _map;

  /// Where the camera is told to be. HELD, not built inline in [build]: the
  /// MapWidget compares viewports by identity and re-runs the transition for
  /// every new instance, so `viewport: CameraViewportState(...)` written in
  /// build snapped the camera back to the opening frame on EVERY setState —
  /// a basemap toggle, a permission change, the chip appearing. Only the two
  /// camera buttons and the first live fix replace it.
  ViewportState _viewport = CameraViewportState(
    center: _toPoint(MapConstants.premisesCenter),
    zoom: MapConstants.premisesMinZoom,
  );

  /// Where location access stands. Null until the first check answers, so the
  /// status chip never flashes "Location is off" on a phone that has it on.
  LocationAccess? _access;

  /// True while the system permission prompt is up, so the resume it causes
  /// (the prompt is its own activity on Android) does not re-enter the flow.
  bool _requesting = false;

  /// Follows the device's location switch, so turning it on from the quick
  /// settings shade brings the pin up without a restart.
  StreamSubscription<geo.ServiceStatus>? _serviceSub;

  /// The platform's reduced-motion setting, cached for the same reason as
  /// [_pixelRatio]. Turns off the camera glides.
  bool _reduceMotion = false;

  /// Whether the phone has a compass. Null until asked; see [DeviceHeading].
  bool? _hasHeading;

  /// The subdivision perimeter — one stroke, no fill. See [_drawBoundary].
  PolygonAnnotationManager? _boundaryFill;
  PolylineAnnotationManager? _boundaryCasing;
  PolylineAnnotationManager? _boundaryCore;

  /// What the puck is currently showing, so a refresh that would send
  /// identical images is skipped. Cleared whenever the style is rebuilt.
  String? _markerKey;

  /// Serialises puck refreshes so two can never interleave.
  bool _refreshing = false;
  bool _refreshPending = false;

  /// The heading beam, painted once per pixel ratio and colour.
  Uint8List? _coneBytes;
  String? _coneKey;

  /// The cone's colour for the basemap on screen (2026-10-30, by request):
  /// black over satellite imagery, white over the street map.
  Color get _coneColor => _satellite ? const Color(0xFF000000) : const Color(0xFFFFFFFF);

  /// The resident's pin, as an upright annotation of its own (2026-10-30).
  /// See [_renderMarker] for why it is no longer the puck's top image.
  PointAnnotationManager? _pinManager;
  PointAnnotation? _pin;
  LiveLocationMarkerImage? _pinImage;
  bool _pinImageChanged = false;

  /// Serialises [_placePin]: a fix that lands mid-placement is not dropped,
  /// it runs once the current one finishes.
  bool _placing = false;
  bool _placePending = false;
  geo.Position? _fix;
  StreamSubscription<geo.Position>? _positionSub;

  /// Satellite by default.
  ///
  /// A street basemap of a subdivision is mostly empty road casing — the
  /// resident already knows the street names. Imagery is what makes a specific
  /// house findable, which is the job this card actually does.
  bool _satellite = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // The permission prompt goes up on the FIRST FRAME, not after the map.
    // It used to wait for the platform view to be created, the camera to be
    // framed and the boundary to be drawn — a second or two of map loading
    // between opening the screen and the OS dialog. Nothing about asking needs
    // the map; whatever the answer, the map picks it up when it is ready
    // ([_buildLayers] draws the puck from [_access], and the follow camera is
    // applied as soon as the platform view exists).
    //
    // Skipped entirely on the fallback path — see [build]. The raster card
    // runs its own permission flow, and two flows asking the same OS for the
    // same permission on one screen is two system prompts, back to back, with
    // the second one appearing to be the first one failing.
    if (_usesNativeMap) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_initLocation());
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _serviceSub?.cancel();
    _positionSub?.cancel();
    _statusTimer?.cancel();
    super.dispose();
  }

  /// Back from Settings, or from the system prompt's own activity: the answer
  /// may have changed while the app was away, and nothing else will tell us.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_requesting) {
      unawaited(_refreshAccess());
    }
  }

  /// The screen's pixel ratio, read HERE and cached.
  ///
  /// ── WHY THIS IS NOT READ WHERE IT IS USED ────────────────────────────────
  /// [_renderMarker] needs it to rasterise the pin, and it used to call
  /// `MediaQuery.of(context)` inline. That crashed the app:
  ///
  ///     'framework.dart': Failed assertion: '_dependents.isEmpty': is not true
  ///
  /// `MediaQuery.of` does not just read a value — it REGISTERS this element as
  /// a dependent of the MediaQuery [InheritedElement]. Doing that from inside
  /// `build` is fine, because the framework unwinds the registration when the
  /// element deactivates. [_renderMarker] is not build: it runs from a
  /// one-minute timer and from async
  /// continuations after the platform view answers. Any of those can fire while
  /// this element is deactivated — `mounted` is still true then — and the
  /// dependency registered at that moment is never unwound. The next time the
  /// MediaQuery element deactivates it finds a stale dependent and asserts.
  ///
  /// [didChangeDependencies] is the sanctioned place to depend on an inherited
  /// widget: it is called on mount and again whenever the MediaQuery changes,
  /// so the cached value stays correct across rotation, a keyboard opening, or
  /// a move to another display — and nothing outside the build pipeline ever
  /// touches an InheritedWidget again.
  double _pixelRatio = 3;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    if (ratio == _pixelRatio) return;
    _pixelRatio = ratio;
    // The pin is a bitmap baked at that ratio, so a change means the one on
    // screen is now the wrong resolution. Repaint it.
    unawaited(_refreshMarker());
  }

  /// Whether this card draws through the native Mapbox SDK.
  ///
  /// Read in both [initState] and [build], which is the reason it is a getter
  /// rather than the condition written out twice: the two must never
  /// disagree, or the card runs a location flow for a map it is not drawing —
  /// two OS permission prompts on one screen, the second looking like the
  /// first one failing. See [build] for what each condition means.
  bool get _usesNativeMap => !kIsWeb && MapConstants.hasMapboxToken;

  static Point _toPoint(ll.LatLng p) =>
      Point(coordinates: Position(p.longitude, p.latitude));

  String get _styleUri => _satellite
      ? MapConstants.mapboxStyleUri(MapConstants.styleSatellite)
      : MapConstants.mapboxStyleUri(MapConstants.styleStreet);

  Future<void> _onMapCreated(MapboxMap map) async {
    _map = map;

    // Chrome the card design doesn't use. Attribution stays enabled — Mapbox
    // terms require it to remain reachable.
    await map.scaleBar.updateSettings(ScaleBarSettings(enabled: false));
    await map.compass.updateSettings(CompassSettings(enabled: false));

    // Every navigation gesture stated explicitly rather than left to the
    // platform default, because the defaults differ between the Android and
    // iOS SDKs and "pinch works on my phone" is exactly the bug that hides in
    // that gap. Pan, pinch, double-tap-in, two-finger-tap-out and quick-zoom
    // (double-tap-hold-drag) are the full set a one-handed viewer expects.
    //
    // Rotate and pitch stay off: both put the camera into a state the resident
    // cannot undo from a 240px box with no reset control, and a north-up plan
    // view is the only orientation the subdivision boundary reads correctly in.
    await map.gestures.updateSettings(
      GesturesSettings(
        scrollEnabled: true,
        pinchToZoomEnabled: true,
        doubleTapToZoomInEnabled: true,
        doubleTouchToZoomOutEnabled: true,
        quickZoomEnabled: true,
        pinchPanEnabled: true,
        // Swiping is unrestricted on both axes. Stated rather than assumed for
        // the same reason as the rest: the default is already this, but a
        // scrollMode left null is a default someone else can change.
        scrollMode: ScrollMode.HORIZONTAL_AND_VERTICAL,
        // Momentum after the finger lifts — the difference between a map that
        // feels native and one that feels like it is redrawing on every frame.
        scrollDecelerationEnabled: true,
        pinchToZoomDecelerationEnabled: true,
        rotateEnabled: false,
        pitchEnabled: false,
        // With rotate off this is belt and braces, but a two-finger zoom that
        // twists a few degrees can still nudge the bearing on some SDK builds,
        // and a boundary that reads north-up everywhere else must here too.
        simultaneousRotateAndPinchToZoomEnabled: false,
      ),
    );

    await _frameOnPremises(map);
    await _buildLayers();
  }

  /// Location on the first frame: straight to the OS.
  ///
  /// No in-app pre-prompt. If the system prompt can still be shown it is shown
  /// now; whatever the resident answers, the map stays fully usable. Granted
  /// brings up the pin. Anything else leaves the map without one and puts the
  /// small [LocationStatusChip] over it — no modal, nothing to dismiss.
  ///
  /// On Android "denied" is asked again on the next visit, because the OS
  /// allows it; after the second refusal Android itself stops showing the
  /// prompt and reports permanently denied, and the chip switches to Settings.
  Future<void> _initLocation() async {
    _watchServiceStatus();
    final access = await _refreshAccess();
    if (!mounted || access == null || !access.canPrompt) return;
    // Straight to Android's own prompt: the in-app explainer that stood in
    // front of it was removed by request (2026-10-30).
    await _resolveAccess(access);
  }

  /// Re-reads access without prompting and brings the map in line with it.
  Future<LocationAccess?> _refreshAccess() async {
    final access = await LocationAccessService.check();
    if (!mounted) return null;
    await _applyAccess(access);
    return access;
  }

  Future<void> _applyAccess(LocationAccess access) async {
    final was = _access;
    if (was == access) return;
    setState(() => _access = access);
    // Camera first, marker second: the follow transition is a widget-level
    // change that needs no platform round trip, so it is queued before the
    // puck images are painted and sent — the snap never waits on a bitmap.
    //
    // Every time location BECOMES available — on load with it already on, or
    // the moment the resident answers "Allow" — the camera goes to them with
    // no further tap. Follow mode waits for the puck's first fix, so it never
    // centres on a guess; a gesture hands the camera back. Approximate →
    // precise is not a transition (both are granted), so it does not re-snap
    // a camera the resident may have moved.
    if (access.isGranted && !(was?.isGranted ?? false)) {
      unawaited(_followIfNearEstate());
    }
    await _refreshMarker();
  }

  /// How close the resident must be for the map to follow them on its own.
  static const double _autoFollowRadiusM = 3000;

  /// Follows the resident automatically ONLY when they are at or near the
  /// estate; otherwise the camera stays on Monticello Villas.
  ///
  /// ── THE "MAP OPENS IN A FOREIGN COUNTRY" BUG ────────────────────────────
  /// Following on every grant sent the camera wherever the phone said it
  /// was — on an emulator that is Google's default fix in California, and
  /// for a resident travelling it is wherever they are. Either way the
  /// dashboard of a subdivision map opened on another continent. This map is
  /// about the estate: it now opens on it, and only moves to the resident if
  /// they are within [_autoFollowRadiusM] of it. The locate button still
  /// follows them anywhere, because pressing it asks for exactly that.
  ///
  /// The check reads the phone's cached fix first (instant) and takes a fresh
  /// one only if there is none. No answer means no move.
  Future<void> _followIfNearEstate() async {
    geo.Position? pos;
    try {
      pos = await geo.Geolocator.getLastKnownPosition();
      pos ??= await geo.Geolocator.getCurrentPosition(
        desiredAccuracy: geo.LocationAccuracy.medium,
      ).timeout(const Duration(seconds: 6));
    } catch (_) {
      pos = null;
    }
    if (!mounted || pos == null) return;
    final centre = MapConstants.premisesCenter;
    final metres = geo.Geolocator.distanceBetween(
        pos.latitude, pos.longitude, centre.latitude, centre.longitude);
    if (metres <= _autoFollowRadiusM) _followResident(duration: 650);
  }

  /// The one action each missing state allows — the system prompt, the app's
  /// Settings page, or the location switch. Used by init, the chip and the
  /// locate button alike.
  Future<void> _resolveAccess([LocationAccess? known]) async {
    if (_requesting) return;
    _requesting = true;
    try {
      // Fresh unless just read: the switch may have been flipped from the
      // quick-settings shade since the last check.
      final current = known ?? await LocationAccessService.check();
      if (!mounted) return;
      final after = current.isGranted
          ? current
          : await LocationStatusChip.resolve(current);
      if (!mounted) return;
      await _applyAccess(after);
    } finally {
      _requesting = false;
    }
  }

  void _watchServiceStatus() {
    _serviceSub?.cancel();
    try {
      _serviceSub = geo.Geolocator.getServiceStatusStream().listen(
        (_) => unawaited(_refreshAccess()),
        onError: (_) {},
      );
    } catch (_) {
      // Not every platform reports this; resume checks cover the gap.
    }
  }

  /// Opens the camera on Monticello Villas — Phases 1, 2, 3 and 5.
  ///
  /// FRAMING, NOT A CAGE. This method once set a camera bound and a minimum
  /// zoom to pen the resident inside the village; both are gone (see the
  /// setBounds call at the end). What survives is the opening shot: where the
  /// camera starts, and at what zoom. Everything after the first frame is the
  /// resident's.
  ///
  /// The framing zoom is asked of the map rather than hard-coded, because the
  /// answer depends on the card's real pixel size — the same constant cannot
  /// fit the ring on a 240px card and on a tablet's taller one. The rectangle
  /// is derived from the boundary polygon (see [MapConstants.premisesSouthWest]),
  /// so re-tracing `assets/geo/monticello_villas_boundary.geojson` re-frames
  /// this card with no code change here.
  Future<void> _frameOnPremises(MapboxMap map) async {
    final bounds = CoordinateBounds(
      southwest: _toPoint(MapConstants.premisesSouthWest),
      northeast: _toPoint(MapConstants.premisesNorthEast),
      infiniteBounds: false,
    );

    var frameZoom = MapConstants.premisesMinZoom;
    try {
      final fitted = await map.cameraForCoordinateBounds(
        bounds,
        MbxEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
        null, // bearing — north-up, matching the disabled rotate gesture
        null, // pitch — plan view, matching the disabled pitch gesture
        MapConstants.maxZoom,
        null,
      );
      final zoom = fitted.zoom;
      // A platform call that fails quietly returns something unusable rather
      // than throwing, and the answer here becomes the camera's MINIMUM — so an
      // implausible one does not merely look wrong, it locks the resident at
      // that zoom with no way to pull back. Only a credible fit is accepted;
      // anything outside the band keeps the documented floor.
      if (zoom != null &&
          zoom.isFinite &&
          zoom >= MapConstants.minZoom &&
          zoom <= MapConstants.premisesMaxFrameZoom) {
        frameZoom = zoom;
      }
    } catch (_) {
      // Keep the documented floor — a coarser frame, never an unbounded one.
    }
    if (!mounted) return;

    // NO LIMITS. Matching the incident picker, which dropped its own bounds
    // and minimum zoom for the same reason: the resident could not pull back
    // to see which road the village sits on, and could not pan to check a
    // corner of it. This card is a viewing surface — nothing is filed from it,
    // so there is no correctness argument for penning the camera in.
    //
    // `infiniteBounds` explicitly, rather than simply not calling setBounds:
    // the previous call may already have installed a bound, and on a style
    // reload this method runs again.
    await map.setBounds(
      CameraBoundsOptions(
        bounds: CoordinateBounds(
          southwest: _toPoint(const ll.LatLng(-90, -180)),
          northeast: _toPoint(const ll.LatLng(90, 180)),
          infiniteBounds: true,
        ),
      ),
    );
    // Open on that exact frame. The widget's initial viewport is a fixed
    // centre/zoom pair chosen before the card's height is known, so it is a
    // starting point, not the framing — this is what makes the village fill
    // the box on first paint instead of after the first gesture.
    // ...unless location was granted before the map finished loading, in
    // which case the camera is already following the resident and framing the
    // village over the top of that would undo the snap.
    if (_viewport is FollowPuckViewportState) return;
    await map.setCamera(
      CameraOptions(
        center: _toPoint(MapConstants.premisesCenter),
        zoom: frameZoom,
      ),
    );
  }

  /// Moves the camera to the resident and keeps it there as they move.
  ///
  /// Without access the tap is a request for it: the one action that can
  /// change the state (system prompt, Settings, or the location switch). If
  /// that still leaves no access, that action WAS the answer to the tap.
  Future<void> _recenterOnMe() async {
    final map = _map;
    if (map == null) return;
    HapticFeedback.selectionClick();
    if (!(_access?.isGranted ?? false)) {
      await _resolveAccess();
      // The resident refused, or the location switch is still off. The chip
      // over the top-left corner already says which and what to do about it,
      // so this is not silence — but the tap itself gets an answer too.
      if (!mounted || !(_access?.isGranted ?? false)) {
        _flashNoFix(PositionFixOutcome.unavailable);
        return;
      }
    }
    _followResident(duration: 420);

    // ── THE BUTTON THAT DID NOTHING ───────────────────────────────────────
    //
    // Follow-puck is the right camera when the puck exists: it tracks the
    // same position the pin is drawn at, with no second location stream to
    // disagree with. But it is a camera that waits for the PUCK's first fix,
    // and the puck is Mapbox's location component — which is only enabled
    // from [_renderMarker], and is left off whenever that failed (a
    // rasterise that threw, a style mid-swap) or has not run yet.
    //
    // In that state the viewport was set, nothing moved, and the tap had no
    // visible effect at all. So: give it a moment to land, and if the camera
    // has not reached the resident, ease there using the fix this widget is
    // already holding from geolocator. Same coordinate, no puck required.
    unawaited(_ensureCameraReachedMe());
  }

  /// How long follow-puck gets to take the camera before the manual ease
  /// stands in. Long enough for a fix that is already cached, short enough
  /// that a dead puck does not read as a dead button.
  static const Duration _followGrace = Duration(milliseconds: 1200);

  Future<void> _ensureCameraReachedMe() async {
    await Future<void>.delayed(_followGrace);
    final map = _map;
    if (!mounted || map == null) return;
    // A gesture since the tap means the resident took the camera back; moving
    // it now would be the map overriding them.
    if (_viewport is! FollowPuckViewportState) return;

    // The live stream's fix if it has produced one; otherwise the staged
    // lookup. A stream fix is already known good, so it skips the stages.
    var fix = _fix;
    if (fix == null) {
      final found = await _lastResortFix();
      if (!mounted) return;
      if (!found.isFound) {
        _flashNoFix(found.outcome);
        return;
      }
      fix = found.position;
    }
    if (!mounted || fix == null) return;
    try {
      final state = await map.getCameraState();
      final metres = geo.Geolocator.distanceBetween(
        state.center.coordinates.lat.toDouble(),
        state.center.coordinates.lng.toDouble(),
        fix.latitude,
        fix.longitude,
      );
      // Already there — follow-puck did its job.
      if (metres < 60) {
        _flashStatus('Centred on you');
        return;
      }
      await map.easeTo(
        CameraOptions(
          center: Point(coordinates: Position(fix.longitude, fix.latitude)),
          zoom: MapConstants.defaultZoom,
          bearing: 0,
          padding: MbxEdgeInsets(
            top: widget.cameraPadding.top,
            left: widget.cameraPadding.left,
            bottom: widget.cameraPadding.bottom,
            right: widget.cameraPadding.right,
          ),
        ),
        MapAnimationOptions(duration: _reduceMotion ? 0 : 420),
      );
      if (mounted) _flashStatus('Centred on you');
    } catch (_) {
      // The platform view went away mid-call; nothing to correct.
    }
  }

  /// One direct read, for the case where the position stream has not produced
  /// anything yet. Staged cached → network → GPS; see [PositionFixFinder] for
  /// why a single high-accuracy read with a short timeout was reporting
  /// failure to residents whose location was working perfectly well.
  final PositionFixFinder _finder = const PositionFixFinder();

  Future<PositionFix> _lastResortFix() => _finder.find();

  /// The transient status label, top-left, where "Show my location" used to
  /// sit. Green by default; red only when the phone genuinely cannot help.
  /// Never amber — a map correcting itself is not a warning.
  String? _statusMessage;
  Color _statusTint = AppColors.accentPrimary;
  bool _statusVisible = false;
  Timer? _statusTimer;

  /// How long the label stays at full opacity before it begins to fade.
  static const Duration _statusHold = Duration(milliseconds: 2200);

  /// The fade itself. Long enough to read as a fade rather than a cut, short
  /// enough that it is gone before the eye goes looking for it again.
  static const Duration _statusFade = Duration(milliseconds: 450);

  void _flashStatus(String message, {Color tint = AppColors.accentPrimary}) {
    if (!mounted) return;
    setState(() {
      _statusMessage = message;
      _statusTint = tint;
      _statusVisible = true;
    });
    _statusTimer?.cancel();
    _statusTimer = Timer(_statusHold, () {
      if (!mounted) return;
      // Opacity to zero FIRST, and the widget is dropped only once the fade
      // has run. Clearing the message here instead would remove the child
      // mid-animation, which is the abrupt disappearance this replaces.
      setState(() => _statusVisible = false);
      _statusTimer = Timer(_statusFade, () {
        if (mounted) setState(() => _statusMessage = null);
      });
    });
  }

  /// What to say when no coordinate arrived, which is not always bad news.
  void _flashNoFix(PositionFixOutcome outcome) {
    switch (outcome) {
      case PositionFixOutcome.searching:
        _flashStatus('Still finding you — stay put a moment.');
      case PositionFixOutcome.unavailable:
        _flashStatus(
          'Location is off for Monticello Villas.',
          tint: AppColors.danger,
        );
      case PositionFixOutcome.found:
        break;
    }
  }

  /// Mapbox's follow-puck camera: centred on the SAME position the pin is
  /// drawn at, because it reads the puck rather than a second location
  /// stream. A gesture hands the camera back to the resident (Mapbox drops to
  /// idle on interaction). Centred in the strip left visible between the
  /// header and the sheet — see [HomepageMapboxCard.cameraPadding] — and
  /// north-up, matching the disabled rotate gesture.
  void _followResident({required int duration}) {
    final p = widget.cameraPadding;
    // Mapbox flags the whole viewport API experimental. It is also the only
    // way to give a viewport change a duration — which reduced motion needs
    // to be zero — so the flag is accepted here, in one place.
    // ignore: experimental_member_use
    setStateWithViewportAnimation(
      () => _viewport = FollowPuckViewportState(
        zoom: MapConstants.defaultZoom,
        bearing: const FollowPuckViewportStateBearingConstant(0),
        pitch: 0,
        padding: MbxEdgeInsets(
          top: p.top,
          left: p.left,
          bottom: p.bottom,
          right: p.right,
        ),
      ),
      transition: EasingViewportTransition(
        duration: Duration(milliseconds: _reduceMotion ? 0 : duration),
      ),
    );
  }

  /// Shows the resident: Mapbox's location component for the heading cone
  /// and the accuracy disk, and an upright annotation for the pin.
  ///
  /// ── WHY THE PIN LEFT THE PUCK (2026-10-30) ───────────────────────────────
  /// It was the puck's `topImage`, and Mapbox turns the WHOLE location
  /// indicator to the compass heading — so the resident's face tilted as they
  /// turned (seen on a real phone). The cone and the ring stay on the puck,
  /// where the native compass turns the cone with no Dart in the loop. The pin
  /// is a point annotation, never rotated, placed from geolocator.
  ///
  /// The last time the pin was an annotation it sat 15–20 m from Mapbox's own
  /// dot. That version seeded from a stale last-known fix and filtered moves
  /// under 10 m, while a second, blue puck showed the live position beside it.
  /// Now the stream is high accuracy with no distance filter, nothing else
  /// draws a dot, and the cone and ring come from the same fused provider.
  ///
  /// Not granted → the puck is off and there is no pin at all. The map stays
  /// usable; the chip says what to do.
  Future<void> _refreshMarker() async {
    if (_refreshing) {
      _refreshPending = true;
      return;
    }
    _refreshing = true;
    try {
      do {
        _refreshPending = false;
        await _renderMarker();
      } while (_refreshPending && mounted);
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _renderMarker() async {
    final map = _map;
    if (map == null || !mounted) return;

    final live = _access?.isGranted ?? false;
    if (!live) {
      _stopFollowingPosition();
      if (_markerKey == 'off') return;
      try {
        await map.location.updateSettings(LocationComponentSettings(
          enabled: false,
          pulsingEnabled: false,
          showAccuracyRing: false,
        ));
        await _pinManager?.deleteAll();
        _pin = null;
        _markerKey = 'off';
      } catch (_) {
        _markerKey = null;
      }
      return;
    }
    _startFollowingPosition();

    final profile = UserProfileService.instance.profile;
    // Cached, NOT read from the context here — see [_pixelRatio]. This runs
    // from async continuations, and touching an InheritedWidget from there is
    // what crashed the app.
    final ratio = _pixelRatio;
    final initials = LiveLocationMarker.initialsFor(profile?.name);
    _hasHeading ??= await DeviceHeading.isAvailable();
    final heading = _hasHeading!;
    final key = ['live', initials, profile?.photoUrl, ratio, heading, _satellite].join('|');
    if (key == _markerKey) return;

    try {
      // Resolved before the paint and awaited: the bitmap is baked in one
      // pass. Flutter's image cache makes every call after the first free.
      final photo = await LiveLocationMarker.resolvePhoto(profile?.photoUrl);
      if (!mounted) return;
      final pin = await LiveLocationMarker.paint(
        initials: initials,
        photo: photo,
        pixelRatio: ratio,
      );
      Uint8List cone = Uint8List(0);
      if (heading) {
        final color = _coneColor;
        final coneKey = '$ratio|${color.toARGB32()}';
        if (_coneBytes == null || _coneKey != coneKey) {
          _coneBytes = await LiveLocationMarker.paintHeadingCone(pixelRatio: ratio, color: color);
          _coneKey = coneKey;
        }
        cone = _coneBytes!;
      }
      if (!mounted || !(_access?.isGranted ?? false)) return;

      await map.location.updateSettings(
        LocationComponentSettings(
          enabled: true,
          // No pulse: the reference pin does not have one, and a repeating
          // ring around a face read as a second marker.
          pulsingEnabled: false,
          showAccuracyRing: true,
          // White, like the cone (2026-10-29, by request): one light-coloured
          // halo under the pin instead of a violet disc.
          accuracyRingColor: Colors.white.withValues(alpha: 0.22).toARGB32(),
          accuracyRingBorderColor: Colors.white.withValues(alpha: 0.6).toARGB32(),
          // Device heading drives the cone. Off without a compass, so no cone
          // confidently points north on a phone that cannot know.
          puckBearingEnabled: heading,
          puckBearing: PuckBearing.HEADING,
          locationPuck: LocationPuck(
            locationPuck2D: LocationPuck2D(
              // Empty bytes mean "no image" to both platform mappings. No top
              // image: the pin is an annotation (see above), so the only
              // thing the compass turns is the cone.
              topImage: Uint8List(0),
              bearingImage: cone,
              shadowImage: Uint8List(0),
            ),
          ),
        ),
      );
      _pinImage = pin;
      _pinImageChanged = true;
      await _placePin();
      _markerKey = key;
    } catch (_) {
      // A failed rasterise or a dead platform view must not take the card
      // down; the next refresh tries again from scratch.
      _markerKey = null;
    }
  }

  /// Live position for the pin: high accuracy, every fix (no distance
  /// filter), seeded with a fresh reading rather than a cached one.
  void _startFollowingPosition() {
    if (_positionSub != null) return;
    try {
      _positionSub = geo.Geolocator.getPositionStream(
        locationSettings: const geo.LocationSettings(
          accuracy: geo.LocationAccuracy.best,
          distanceFilter: 0,
        ),
      ).listen((pos) {
        _fix = pos;
        unawaited(_placePin());
      }, onError: (Object _) {/* a dropped fix keeps the last pin */});
    } catch (_) {
      _positionSub = null;
      return;
    }
    unawaited(() async {
      try {
        final now = await geo.Geolocator.getCurrentPosition(
          desiredAccuracy: geo.LocationAccuracy.best,
        ).timeout(const Duration(seconds: 10));
        _fix ??= now;
        await _placePin();
      } catch (_) {}
    }());
  }

  void _stopFollowingPosition() {
    _positionSub?.cancel();
    _positionSub = null;
  }

  /// Puts the pin on the latest fix: created once, then only moved. Never
  /// given an `iconRotate`, so it stays upright whatever the phone does.
  Future<void> _placePin() async {
    if (_placing) {
      _placePending = true;
      return;
    }
    _placing = true;
    try {
      do {
        _placePending = false;
        await _placeOnce();
      } while (_placePending && mounted);
    } finally {
      _placing = false;
    }
  }

  Future<void> _placeOnce() async {
    final manager = _pinManager;
    final image = _pinImage;
    final fix = _fix;
    if (manager == null || image == null || fix == null || !mounted) return;
    final point = Point(coordinates: Position(fix.longitude, fix.latitude));
    try {
      if (_pin != null && !_pinImageChanged) {
        _pin!.geometry = point;
        await manager.update(_pin!);
        return;
      }
    } catch (_) {
      // The annotation went with a style swap: fall through and re-create.
      _pin = null;
    }
    try {
      await manager.deleteAll();
      _pin = await manager.create(
        PointAnnotationOptions(
          geometry: point,
          image: image.bytes,
          // ── THE RENDERING FIX (2026-10-30) ─────────────────────────────
          // The painter puts the stem's point at the bitmap's exact centre
          // (see [LiveLocationMarker.paint]), so CENTER puts it on the
          // coordinate with no offset. It was TOP_LEFT plus an icon-offset of
          // the tip in BITMAP pixels — but Mapbox reads icon-offset in
          // logical pixels, so on a 3x screen the pin landed two-thirds of
          // its own size up and left of the resident.
          iconAnchor: IconAnchor.CENTER,
          iconSize: 1.0,
          iconRotate: 0,
        ),
      );
      _pinImageChanged = false;
    } catch (_) {
      // A dead platform view or a style mid-swap: the next fix tries again.
      _pin = null;
    }
  }

  /// Annotation managers belong to the style, so they do not survive a
  /// `loadStyleURI` call and must be recreated whenever the basemap changes.
  /// The puck's images go with the style too, hence the cleared key.
  Future<void> _buildLayers() async {
    final map = _map;
    if (map == null) return;

    _pinManager = null;
    _pin = null;
    _markerKey = null;
    try {
      // Creation order IS paint order: fill, then casing, then core.
      _boundaryFill = await map.annotations.createPolygonAnnotationManager();
      _boundaryCasing =
          await map.annotations.createPolylineAnnotationManager();
      _boundaryCore = await map.annotations.createPolylineAnnotationManager();
      // After the boundary, so the pin draws above the line.
      final pins = await map.annotations.createPointAnnotationManager();
      // Always drawn, even where it would collide with a map label.
      await pins.setIconAllowOverlap(true);
      await pins.setIconIgnorePlacement(true);
      _pinManager = pins;
    } catch (_) {
      // The style is not ready (or the view is gone): the next style load or
      // map rebuild calls this again.
      return;
    }

    await _drawBoundary();
    await _refreshMarker();
  }

  Future<void> _drawBoundary() async {
    final source = MapConstants.subdivisionBoundary;
    if (source.length < 4) return;

    final ring = source.map(_toPoint).map((p) => p.coordinates).toList();
    // A GeoJSON linear ring must repeat its first position. The canonical
    // asset already does; the rectangular fallback in MapConstants may not.
    if (ring.first.lat != ring.last.lat || ring.first.lng != ring.last.lng) {
      ring.add(ring.first);
    }

    // ONE LINE, no fill — the same treatment the incident picker uses, so the
    // subdivision looks identical on both maps.
    //
    // BACK, and matching the portals: see BoundaryStyle, which records both
    // the reason and the cost. This card opens on satellite, so it is the one
    // place the 7% interior is most likely to be felt; it is also the place a
    // resident most often compares what they see here with what a guard sees
    // on the dispatch map.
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

  /// Drops every annotation manager this widget made.
  ///
  /// A style load destroys the managers' underlying layers, so the Dart-side
  /// handles are dead afterwards — but only the handles the map still knows
  /// about are worth removing, and a manager whose layer is already gone
  /// throws on removal. Hence the per-manager catch: this is cleanup, and
  /// cleanup that can fail loudly is worse than none.
  ///
  /// Nulling the fields is the part that matters. [_buildLayers] overwrites
  /// them anyway, but a failure between the two would otherwise leave the
  /// widget holding managers that no longer exist.
  Future<void> _discardAnnotations() async {
    final map = _map;
    if (map == null) return;
    for (final m in <dynamic>[_boundaryFill, _boundaryCasing, _boundaryCore, _pinManager]) {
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
    _pinManager = null;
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
    HapticFeedback.selectionClick();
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
    await _buildLayers();
  }

  @override
  Widget build(BuildContext context) {
    // ── TWO REASONS THE NATIVE MAP CANNOT DRAW, AND THEY ARE NOT ALIKE ──────
    //
    // WEB is a platform limit. `mapbox_maps_flutter` ships Android and iOS
    // implementations only; its MapWidget is a native platform view that
    // cannot be created in a browser. Nothing is misconfigured, and there is a
    // real map to show instead — the raster card, drawing the SAME Mapbox
    // styles server-side through the Static Tiles API.
    //
    // NO TOKEN is a build mistake, and it is now treated as one. The native
    // SDK is handed its token once, at boot, from
    // `MapConstants.mapboxAccessToken` — a `String.fromEnvironment`. Run
    // without `--dart-define-from-file=dart_defines.json` and that is the
    // EMPTY STRING: `setAccessToken('')` succeeds, the widget is created, the
    // style is requested, and nothing comes back. No tiles, no exception, no
    // log line.
    //
    // This used to fall through to the raster card on free OpenStreetMap and
    // Esri tiles, so the dashboard always showed *a* map. That was the wrong
    // kindness, twice over: the fault reads as "the map is OpenStreetMap now"
    // or "the map is blank", and a flag missing from one command appears
    // nowhere in either description. A token-less build now says exactly what
    // is missing, where the map would be — the only message that shortens the
    // distance between the symptom and the cause.
    if (!kIsWeb && !MapConstants.hasMapboxToken) {
      return MapTokenNotice(
        height: widget.height,
        margin: widget.margin,
        boxed: widget.boxed,
      );
    }

    if (kIsWeb) {
      final raster = GeofencedMapCard(
        height: widget.height,
        showReadout: false,
        // The frame belongs to the wrapper below, not to the inner card:
        // doubling it would draw a rounded clip inside a rounded clip.
        rounded: false,
        // The resident's own position, said in words, because the raster card
        // has no puck with a heading cone to say it with.
        compactStatusChip: true,
        // Clear of whatever floats over the map — on the dashboard, the
        // header. Without this the raster card's controls are painted under
        // the green bar, the identical bug the native overlayInset fixes.
        overlayInset: widget.overlayInset,
      );
      return BoundedMapWidget(
        height: widget.height,
        margin: widget.margin,
        borderRadius: widget.boxed ? AppRadius.xl : 0,
        showBorder: widget.boxed,
        placeholderLabel: 'Map unavailable',
        shadows: widget.boxed
            ? [
                const BoxShadow(
                  color: AppColors.glassShadow,
                  blurRadius: 18,
                  offset: Offset(0, 8),
                ),
              ]
            : null,
        child: raster,
      );
    }

    return BoundedMapWidget(
      height: widget.height,
      margin: widget.margin,
      borderRadius: widget.boxed ? AppRadius.xl : 0,
      showBorder: widget.boxed,
      placeholderLabel: 'Map unavailable',
      // A single soft shadow rather than a stack of them: the card sits on the
      // dashboard's gradient, where anything heavier reads as a dark halo
      // instead of elevation. Offset down-only, matching the incident cards.
      shadows: widget.boxed
          ? [
              const BoxShadow(
                color: AppColors.glassShadow,
                blurRadius: 18,
                offset: Offset(0, 8),
              ),
            ]
          : null,
      overlay: _buildOverlay(context),
      child: RepaintBoundary(
        child: MapWidget(
          key: const ValueKey('homepage-mapbox-card'),
          styleUri: _styleUri,
          // GPU-composited texture: the native renderer draws vector tiles
          // straight into it, and Flutter repaints nothing on a pan.
          textureView: true,
          // The held state — see [_viewport] for why never a new one here.
          viewport: _viewport,
          // The FIRST frame's camera, set natively at creation. The viewport
          // above is only applied once the platform view exists, and until
          // then Mapbox drew its default world camera — a flash of ocean and
          // another country before the map jumped to the estate. Deprecated
          // in favour of `viewport`, which cannot do this part.
          // ignore: deprecated_member_use
          cameraOptions: CameraOptions(
            center: _toPoint(MapConstants.premisesCenter),
            zoom: MapConstants.premisesMinZoom,
          ),
          onMapCreated: _onMapCreated,
          // Claims the pointer on first contact instead of waiting out the
          // gesture arena. With no recognizers the platform view is handed a
          // drag only after nothing else claims it, which reads as a map
          // that lags a beat behind the finger. The incident picker does the
          // same for the same reason.
          gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
            Factory<OneSequenceGestureRecognizer>(
                () => EagerGestureRecognizer()),
          },
        ),
      ),
    );
  }

  Widget _buildOverlay(BuildContext context) {
    return Padding(
      // 16 on the right (`right-4`) for the control stack; 10 elsewhere.
      padding: const EdgeInsets.fromLTRB(10, 10, 16, 10) + widget.overlayInset,
      child: Stack(
        children: [
          // Location status, top-left — only when access is
          // missing, and only once the first check has answered. The one
          // standing indicator of a state the resident has to act on; tapping
          // it opens the sheet that says how.
          //
          // Stood down while the status label is up: both live in this
          // corner, and the label is the same news said louder and briefly.
          // Two overlapping pills saying the same thing is worse than either.
          if (_access != null &&
              _access != LocationAccess.granted &&
              _statusMessage == null)
            Align(
              alignment: Alignment.topLeft,
              child: LocationStatusChip(
                access: _access!,
                onTap: _resolveAccess,
              ),
            ),

          // Every control in ONE top-right column.
          //
          // They used to be spread down the right edge — basemap toggle at the
          // top, zoom stack at centre-right. That worked when the map was a
          // self-contained card. As the dashboard's backdrop it is not: the
          // announcements sheet covers the bottom half and can be dragged to
          // cover nearly all of it, so anything below the top strip is a
          // control the resident cannot reach without first closing the panel
          // they were reading. The top-right corner is the only region
          // guaranteed to stay uncovered at every sheet position.
          //
          // Recentre sits in the same stack rather than off on its own because
          // it belongs to the same job: once the camera cannot zoom out past
          // the village, "pull back until I recognise something" stops being
          // available, and this is what replaces it.
          Align(
            alignment: Alignment.topRight,
            // TWO CONTROLS. See MapControlCluster for why the zoom pair, the
            // compass and the fit-village button are gone.
            //
            // Stacked rather than side by side: this card is wider than it is
            // tall, so a row would reach further across the imagery than a
            // column reaches down it.
            child: MapControlCluster(
              children: [
                MapControlButton(
                  icon: _satellite
                      ? MapActionIcons.toStreets
                      : MapActionIcons.toSatellite,
                  tooltip:
                      _satellite ? 'Switch to Streets' : 'Switch to Satellite',
                  onTap: _toggleStyle,
                ),
                // The SAME crosshair the incident picker uses, from the same
                // constant. Two maps, one "find me".
                MapControlButton(
                  icon: MapActionIcons.currentLocation,
                  tooltip: 'Recentre on my location',
                  onTap: _recenterOnMe,
                ),
              ],
            ),
          ),

          // The transient status label, in the TOP-LEFT corner the chip
          // occupies — the spot "Show my location" used to hold (2026-12-14,
          // by request). It stood across the top under the control stack and
          // in amber; both are gone. Amber because the map correcting itself
          // is not a warning, and the full width because a bar spanning the
          // card is a banner, which is more weight than a one-line answer to
          // one tap deserves.
          //
          // Right-constrained so a long message wraps inside the card instead
          // of running under the control cluster.
          if (_statusMessage != null)
            Positioned(
              top: 0,
              left: 0,
              right: MapControlButton.size + AppSpacing.md,
              child: IgnorePointer(
                // Fades itself out and is only then removed; see
                // [_flashStatus]. Pointer-transparent throughout, so a label
                // mid-fade never swallows a tap meant for the map under it.
                child: AnimatedOpacity(
                  opacity: _statusVisible ? 1 : 0,
                  duration: _statusFade,
                  curve: Curves.easeOut,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: MapNoticeBar(
                      tint: _statusTint,
                      message: _statusMessage!,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
