import 'dart:async';
// `Point` only. `dart:math` also exports `max`/`min`/`Rectangle`, and this
// file wants none of them — the camera's screen-space API speaks Point.
import 'dart:math' show Point;
import 'dart:ui';

// Material does not re-export these: the pin's drag is driven by a raw
// recognizer, not by GestureDetector's callbacks. See [_pinDragGestures].
import 'package:flutter/gestures.dart'
    show Drag, ImmediateMultiDragGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
// Prefixed to keep geolocator's `LocationPermission`/`LocationAccuracy` from
// reading as flutter_map or Mapbox types at a glance.
import 'package:geolocator/geolocator.dart' as geo;
import 'package:latlong2/latlong.dart';
import 'package:phosphor_flutter/phosphor_flutter.dart';

import 'package:monticello_villas_app/core/config/map_constants.dart';
import 'package:monticello_villas_app/core/theme/app_theme.dart';
import 'package:monticello_villas_app/core/widgets/map_controls.dart';
import 'package:monticello_villas_app/features/map/widgets/map_pin.dart';

typedef PinChanged = void Function(LatLng position);

/// Where the pin is drawn, and whether a finger is carrying it.
///
/// A record rather than two notifiers: the position and the carried state
/// always change together, and records compare by value, so a rebuild is
/// skipped when a drag frame lands on the same coordinate.
///
/// `at` is null when nothing is being dragged — the pin then follows
/// `widget.selected`, which is the committed truth.
typedef _PinDrag = ({LatLng? at, bool moving});

class SubdivisionMapPicker extends StatefulWidget {
  const SubdivisionMapPicker({
    super.key,
    required this.selected,
    required this.onChanged,
    this.height = 260,
    this.showHint = true,
    this.radarColor = AppColors.primary,
    this.radarLabel = 'Medium',
    this.liveCentre,
  });

  final LatLng selected;
  final PinChanged onChanged;
  final double height;
  final bool showHint;
  final Color radarColor;
  final String radarLabel;

  /// Where the pin is RIGHT NOW, written on every frame of a finger-driven
  /// drag, for a read-out that follows the pin without the form rebuilding
  /// sixty times a second. Same contract as [IncidentMapPicker.liveCentre],
  /// so the two pickers are interchangeable to the caller.
  final ValueNotifier<LatLng>? liveCentre;

  @override
  State<SubdivisionMapPicker> createState() => _SubdivisionMapPickerState();
}

class _SubdivisionMapPickerState extends State<SubdivisionMapPicker> {
  /// The control stack's distance from the map edge, matching the native
  /// picker so the two look like one screen.
  static const double _controlInset = 16;

  final MapController _controller = MapController();
  bool _showWarning = false;
  bool _satellite = false;

  /// Shown when the location button is tapped and no fix can be had.
  bool _showNoLocation = false;
  Timer? _noFixTimer;

  /// Held so a second out-of-bounds gesture restarts the banner's seconds
  /// rather than letting the first one's timer close it early.
  Timer? _warningTimer;

  /// ── THE PIN IS DRAGGED, NOT ONLY TAPPED ─────────────────────────────────
  ///
  /// Tap-to-place is still here and still the fastest way to move a long
  /// distance. What it could not do is adjust: a resident who had the pin
  /// almost right had to tap again and hope, because a tap is a one-shot
  /// guess with a fingertip over the very thing being aimed at. Dragging
  /// gives continuous feedback, and the pin head travels out from under the
  /// finger as it goes.
  ///
  /// Only the marker layer listens, so a drag frame does not rebuild the
  /// tile layer, the boundary or the controls.
  final ValueNotifier<_PinDrag> _pin =
      ValueNotifier<_PinDrag>((at: null, moving: false));

  /// The pin's position in SCREEN pixels during a drag.
  ///
  /// The drag accumulates here rather than re-projecting the pin's coordinate
  /// each frame, because the round trip through the CRS is lossy: feeding
  /// latLng → point → latLng back into itself every frame let the pin creep
  /// away from the finger. Pixels in, one projection out.
  Point<double>? _dragScreen;

  void _handleTap(TapPosition tapPosition, LatLng latlng) {
    // -- A TAP OUTSIDE SNAPS; IT USED TO BE REFUSED ------------------------
    //
    // This returned without committing anything: the resident tapped, a
    // banner said "outside boundary", and the pin stayed where it was. The
    // DRAG path below (onPositionChanged) has always clamped instead, so the
    // same gesture meant two different things depending on whether the finger
    // moved -- and the native picker settled this argument a while ago, in
    // its own words: refusing "left the pin visibly outside the estate while
    // the form quietly held the last valid coordinate".
    //
    // Snapping to the NEAREST point inside keeps what the resident meant. A
    // tap just past the fence means "there, at the edge" -- the gate, the
    // road frontage -- and the nearest perimeter point is that, where the old
    // pin is not.
    //
    // It matters more than it did: this picker is no longer only the web and
    // dev fallback, it is what every build without a Mapbox token now shows
    // on the report screen (see IncidentMapPicker.build).
    if (!MapConstants.containsInSubdivision(latlng)) {
      final snapped = MapConstants.clampToSubdivision(latlng);
      _flashOutOfBounds();
      // The box clamp behind clampToSubdivision can itself land outside a
      // concave ring before the GeoJSON loads; then there is no better
      // coordinate than the one already held, so nothing is committed.
      if (!MapConstants.containsInSubdivision(snapped)) return;
      HapticFeedback.heavyImpact();
      _controller.move(snapped, _controller.camera.zoom);
      widget.onChanged(snapped);
      return;
    }
    HapticFeedback.selectionClick();
    widget.onChanged(latlng);
    setState(() => _showWarning = false);
  }

  @override
  void didUpdateWidget(SubdivisionMapPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A coordinate set from outside — the address search, a snap-back, the
    // location button — wins. Releasing the drag's own hold here, rather
    // than at the end of the drag, is what stops the pin flicking back to
    // where it started for the one frame between `onChanged` and the parent
    // rebuilding with the new value.
    if (widget.selected != oldWidget.selected) {
      _pin.value = (at: null, moving: false);
    }
  }

  @override
  void dispose() {
    // The timer outlived the widget: its callback is `mounted`-guarded so it
    // never threw, but a four-second timer per out-of-bounds gesture was
    // being left to run after the sheet closed. This State had no dispose at
    // all, which is why there was nowhere obvious to notice that.
    _warningTimer?.cancel();
    _noFixTimer?.cancel();
    _pin.dispose();
    _controller.dispose();
    super.dispose();
  }

  // ── dragging the pin ──────────────────────────────────────────────────────

  /// ── WHY A RAW RECOGNIZER AND NOT `onPanStart` ───────────────────────────
  ///
  /// A plain `GestureDetector(onPanUpdate:)` on the pin did nothing at all:
  /// the drag reached the map and panned it, and the pin never moved.
  ///
  /// It is a slop race, not a hit-testing problem. This picker is wrapped in
  /// a GestureDetector that claims horizontal and vertical drags so an
  /// ancestor scrollable cannot treat a pan on the map as a page scroll, and
  /// a one-axis drag recognizer declares victory at 18 logical pixels while
  /// a pan recognizer waits for 36. The wrapper therefore won the arena
  /// every time, 18 pixels into a gesture the pin should have had — being
  /// the descendant does not help when the other side accepts first.
  ///
  /// [ImmediateMultiDragGestureRecognizer] is what `Draggable` uses to work
  /// inside a ListView, for this exact reason: it accepts on the same slop,
  /// so the tie is broken by arena order, and the innermost recognizer —
  /// this one — is the one that was added first.
  Map<Type, GestureRecognizerFactory> get _pinDragGestures => {
        ImmediateMultiDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<
                ImmediateMultiDragGestureRecognizer>(
          ImmediateMultiDragGestureRecognizer.new,
          (r) => r.onStart = _onPinDragStart,
        ),
      };

  Drag? _onPinDragStart(Offset globalPosition) {
    HapticFeedback.selectionClick();
    _dragScreen = _controller.camera.latLngToScreenPoint(widget.selected);
    _pin.value = (at: widget.selected, moving: true);
    return _PinDragSession(onMove: _onPinDragMove, onDone: _onPinDragEnd);
  }

  void _onPinDragMove(Offset delta) {
    final from = _dragScreen;
    if (from == null) return;
    final to = Point<double>(from.x + delta.dx, from.y + delta.dy);
    _dragScreen = to;

    final next = _controller.camera.pointToLatLng(to);
    // Live, every frame, outside the boundary included: the drag is allowed
    // to leave the estate and is corrected on release. Fighting the finger
    // mid-gesture reads as the map being broken, which is the same lesson
    // the tap path learned above.
    _pin.value = (at: next, moving: true);
    widget.liveCentre?.value = next;
  }

  void _onPinDragEnd() {
    _dragScreen = null;
    final dropped = _pin.value.at;
    if (dropped == null) return;

    if (MapConstants.containsInSubdivision(dropped)) {
      HapticFeedback.selectionClick();
      // Stays at the dropped point rather than reverting to `selected`:
      // didUpdateWidget hands the pin back to the parent once the commit has
      // travelled round, and until it does the pin belongs where it was let
      // go of.
      _pin.value = (at: dropped, moving: false);
      widget.liveCentre?.value = dropped;
      setState(() => _showWarning = false);
      widget.onChanged(dropped);
      return;
    }

    // Outside: the same snap the tap and pan paths use.
    final snapped = MapConstants.clampToSubdivision(dropped);
    _flashOutOfBounds();
    if (!MapConstants.containsInSubdivision(snapped)) {
      // Before the GeoJSON loads the box clamp can itself land outside the
      // ring; then the committed pin is the only coordinate known good.
      _pin.value = (at: null, moving: false);
      widget.liveCentre?.value = widget.selected;
      return;
    }
    HapticFeedback.heavyImpact();
    _pin.value = (at: snapped, moving: false);
    widget.liveCentre?.value = snapped;
    widget.onChanged(snapped);
  }

  // ── "use my location" ─────────────────────────────────────────────────────

  /// Moves the map to the resident's GPS fix and drops the pin there.
  ///
  /// Both, not just the camera: the button means "use my location", and a
  /// recentre that moved the view but left the pin behind would be the most
  /// confusing possible outcome on a screen whose job is placing a pin. Same
  /// behaviour, and the same wording, as the native picker's.
  Future<void> _recenterOnMe() async {
    try {
      if (!await geo.Geolocator.isLocationServiceEnabled()) {
        if (mounted) _showNoFix();
        return;
      }
      var perm = await geo.Geolocator.checkPermission();
      if (perm == geo.LocationPermission.denied) {
        // Tapping "my location" IS the consent moment.
        perm = await geo.Geolocator.requestPermission();
      }
      if (perm == geo.LocationPermission.denied ||
          perm == geo.LocationPermission.deniedForever) {
        if (mounted) _showNoFix();
        return;
      }

      final pos = await geo.Geolocator.getCurrentPosition(
        desiredAccuracy: geo.LocationAccuracy.high,
      ).timeout(const Duration(seconds: 5));
      if (!mounted) return;
      final here = LatLng(pos.latitude, pos.longitude);

      _controller.move(here, MapConstants.defaultZoom);
      if (!MapConstants.containsInSubdivision(here)) {
        // Centre, but do not pin: an incident cannot be filed against a lot
        // the resident is not standing in.
        _flashOutOfBounds();
        return;
      }
      _pin.value = (at: here, moving: false);
      widget.liveCentre?.value = here;
      widget.onChanged(here);
    } catch (_) {
      // Services off, permission refused, or nothing acquired indoors inside
      // the timeout. Say so rather than letting the tap look ignored.
      if (mounted) _showNoFix();
    }
  }

  void _showNoFix() {
    setState(() => _showNoLocation = true);
    _noFixTimer?.cancel();
    _noFixTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showNoLocation = false);
    });
  }

  void _flashOutOfBounds() {
    setState(() => _showWarning = true);
    _warningTimer?.cancel();
    _warningTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _showWarning = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: SizedBox(
        height: widget.height,
        width: double.infinity,
        // Claims vertical/horizontal drag gestures for this region before
        // any ancestor scrollable can treat them as a page scroll — the map
        // sits in a form that scrolls elsewhere on the same screen, so
        // without this a pan gesture that starts on the map can otherwise
        // be interpreted as scrolling the surrounding page instead of
        // panning the map itself.
        child: GestureDetector(
          onVerticalDragStart: (_) {},
          onVerticalDragUpdate: (_) {},
          onHorizontalDragStart: (_) {},
          onHorizontalDragUpdate: (_) {},
          child: Stack(
          children: [
            FlutterMap(
              mapController: _controller,
              options: MapOptions(
                initialCenter: widget.selected,
                initialZoom: MapConstants.defaultZoom,
                // NO minZoom/maxZoom — pinch-to-zoom is unconstrained in both
                // directions, matching the native picker this stands in for.
                // Over-zoom past the deepest tile is handled by the TileLayer's
                // maxNativeZoom below, so the map softens rather than blanks.
                keepAlive: true,
                // Explicit rather than relying on the library default, so
                // drag/pinch/double-tap-zoom/fling are guaranteed enabled
                // regardless of future default changes upstream.
                interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.drag |
                      InteractiveFlag.pinchZoom |
                      InteractiveFlag.doubleTapZoom |
                      InteractiveFlag.flingAnimation,
                ),
                onPositionChanged: (position, _) {
                  final center = position.center;
                  if (center == null) return;
                  if (MapConstants.containsInSubdivision(center)) return;
                  final clamped = MapConstants.clampToSubdivision(center);
                  // Say why the camera just moved. The drag path clamped
                  // silently, so the map appeared to fight the finger for no
                  // stated reason, while the tap path raised a banner and did
                  // nothing. Both now do the same thing and say so.
                  _flashOutOfBounds();
                  _controller.move(
                    clamped,
                    position.zoom ?? MapConstants.defaultZoom,
                  );
                },
                onTap: _handleTap,
              ),
              children: [
                TileLayer(
                  urlTemplate: _satellite
                      ? MapConstants.satelliteTileUrl
                      : MapConstants.tileUrl,
                  userAgentPackageName: 'com.monticello_villas_app',
                  // maxNativeZoom, NOT maxZoom — `maxZoom` stops the layer
                  // drawing past 19 and leaves a blank grid on over-zoom.
                  maxNativeZoom: 19,
                ),
                // THE PORTALS' BOUNDARY, two strokes and a faint interior —
                // see BoundaryStyle. Two layers rather than one Polygon,
                // because flutter_map gives a Polygon a single border: the
                // casing is the wider one underneath, and it has to be its
                // own layer to be painted first.
                PolygonLayer(
                  polygons: [
                    Polygon(
                      points: MapConstants.subdivisionBoundary,
                      color: BoundaryStyle.fill
                          .withValues(alpha: BoundaryStyle.fillOpacity),
                      borderColor: BoundaryStyle.casing,
                      borderStrokeWidth: BoundaryStyle.casingWidth,
                    ),
                  ],
                ),
                PolygonLayer(
                  polygons: [
                    Polygon(
                      points: MapConstants.subdivisionBoundary,
                      color: Colors.transparent,
                      borderColor: BoundaryStyle.stroke,
                      borderStrokeWidth: BoundaryStyle.coreWidth,
                    ),
                  ],
                ),
                // THE SAME PIN THE NATIVE PICKER DRAWS — see MapPin. This
                // used to be a static dot in a faint ring, and because a
                // build without a Mapbox token lands here, the plainer pin
                // was the one most residents actually saw.
                //
                // `alignment: center` with MapPin's own box puts the needle's
                // FOOT on the coordinate: the box is twice `head + tail`
                // tall precisely so the tip lands on its centre.
                //
                // `moving` is true for exactly as long as a finger is
                // carrying the pin: the bounce stops and the pin plants on
                // its tip, so while the resident is aiming the needle's foot
                // is still and exactly on the coordinate being reported.
                //
                // The GestureDetector is INSIDE the marker, not over the map.
                // That is what keeps dragging the pin and panning the map
                // from fighting: a pan that starts on the pin is claimed by
                // this detector (the innermost in the arena), and one that
                // starts anywhere else never reaches it, so the map keeps
                // every gesture it had.
                ValueListenableBuilder<_PinDrag>(
                  valueListenable: _pin,
                  builder: (context, pin, _) => MarkerLayer(
                    markers: [
                      Marker(
                        width: MapPin.headSize,
                        height: MapPin.boxHeight,
                        point: pin.at ?? widget.selected,
                        alignment: Alignment.center,
                        child: RawGestureDetector(
                          // The pin is a needle over a shadow dot, so most of
                          // its box is transparent. Opaque makes the whole
                          // box the handle; aiming at a 3px needle with a
                          // fingertip is not a target.
                          behavior: HitTestBehavior.opaque,
                          gestures: _pinDragGestures,
                          child: MapPin(
                            moving: pin.moving,
                            color: widget.radarColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            // The hint, clear of the control stack on the right edge.
            if (widget.showHint)
              Positioned(
                left: AppSpacing.sm,
                right: _controlInset + MapControlButton.size + AppSpacing.sm,
                top: AppSpacing.sm,
                child: Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                          child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.backgroundSecondary
                              .withValues(alpha: 0.75),
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                          border:
                              Border.all(color: AppColors.glassBorderLight),
                        ),
                        child: Row(
                          children: [
                            Icon(PhosphorIconsFill.handTap,
                                color: widget.radarColor, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Tap or drag the pin to the exact spot',
                                style: sfPro(
                                  fontSize: AppFontSize.caption,
                                  color: AppColors.textSecondary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: widget.radarColor
                                    .withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(AppRadius.pill),
                                border: Border.all(
                                  color: widget.radarColor
                                      .withValues(alpha: 0.30),
                                ),
                              ),
                              child: Text(
                                widget.radarLabel,
                                style: sfPro(
                                  fontSize: AppFontSize.micro,
                                  fontWeight: FontWeight.w700,
                                  color: widget.radarColor,
                                  letterSpacing: 0.2,
                                ),
                              ),
                            ),
                          ],
                        ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

            // ── THE CONTROL STACK ───────────────────────────────────────────
            //
            // A bordered pill reading "Satellite" / "Street" sat in the
            // BOTTOM-right corner, and it shuffled upwards whenever the
            // out-of-bounds banner appeared. Two problems with that, beyond
            // its not matching the native picker's controls.
            //
            // The word was the wrong half of the control. A label naming the
            // DESTINATION next to an icon naming the destination says the
            // same thing twice, in the widest possible form, over the
            // imagery the resident is reading — and it is the icon that
            // survives at a glance. The tooltip and the semantics label keep
            // the words for anyone the picture does not reach.
            //
            // And there was no way to say "I am here". The native picker has
            // had a location button since October; this one, which is what a
            // build without a Mapbox token actually shows, did not — so the
            // control set a resident got depended on their build.
            //
            // Same corner, same cluster, same two buttons as every other map
            // in the app.
            Positioned(
              right: _controlInset,
              top: _controlInset,
              child: MapControlCluster(
                children: [
                  MapControlButton(
                    icon: _satellite
                        ? MapActionIcons.toStreets
                        : MapActionIcons.toSatellite,
                    tooltip:
                        _satellite ? 'Switch to Streets' : 'Switch to Satellite',
                    onTap: () => setState(() => _satellite = !_satellite),
                  ),
                  MapControlButton(
                    icon: MapActionIcons.currentLocation,
                    tooltip: 'Recenter to my location',
                    onTap: _recenterOnMe,
                  ),
                ],
              ),
            ),

            // The basemap's credit. Small, bottom-left, out of the way of
            // the pin and the controls — but present, which it was not.
            Positioned(
              left: 6,
              bottom: 4,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    // A chip, not bare text: satellite imagery is an
                    // unpredictable backdrop, and a credit no one can read
                    // is not a credit.
                    color: AppColors.backgroundSecondary
                        .withValues(alpha: 0.70),
                    borderRadius: BorderRadius.circular(AppRadius.xxs),
                  ),
                  child: Text(
                    MapConstants.activeAttribution(satellite: _satellite),
                    style: sfPro(
                      fontSize: AppFontSize.micro,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ),

            // Both notices share one slot and stack, rather than each
            // claiming `bottom: 8`: a failed location fix and an
            // out-of-bounds snap can be on screen at the same time, and two
            // Positioned children at the same offset draw one on top of the
            // other.
            if (_showNoLocation || _showWarning)
              Positioned(
                left: 8,
                right: 8,
                // Clear of the attribution chip below, which is permanent.
                bottom: 24,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_showNoLocation)
                      const _GlassNotice(
                        tint: AppColors.warning,
                        message: "Couldn't get your location. Check that "
                            'location is on.',
                      ),
                    if (_showNoLocation && _showWarning)
                      const SizedBox(height: 6),
                    if (_showWarning)
                      const _GlassNotice(
                        tint: AppColors.primary,
                        message: 'Outside boundary — pin moved to the nearest '
                            'point inside Monticello Villas',
                      ),
                  ],
                ),
              ),
          ],
          ),
        ),
      ),
    );
  }
}

/// One pin drag, as a [Drag] the multi-drag recognizer can hand the pointer
/// to.
///
/// `cancel` ends the drag the same way `end` does rather than reverting:
/// a cancel here means the pointer went away (the app backgrounded, the
/// route was popped), and a pin that silently jumped back to where it
/// started would lose a correction the resident had already made.
class _PinDragSession extends Drag {
  _PinDragSession({required this.onMove, required this.onDone});

  final void Function(Offset delta) onMove;
  final VoidCallback onDone;

  @override
  void update(DragUpdateDetails details) => onMove(details.delta);

  @override
  void end(DragEndDetails details) => onDone();

  @override
  void cancel() => onDone();
}

/// A frosted notice bar over the map.
///
/// One definition for the two this picker shows. They were two near-identical
/// forty-line blocks inline in `build`, which is how they came to disagree on
/// their background alpha for no reason anyone intended.
class _GlassNotice extends StatelessWidget {
  const _GlassNotice({required this.tint, required this.message});

  /// Carries the whole meaning of the bar: the icon, the border and the text
  /// all take it, so a warning and a boundary correction are distinguishable
  /// without reading.
  final Color tint;

  final String message;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.backgroundSecondary.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(color: tint.withValues(alpha: 0.30)),
          ),
          child: Row(
            children: [
              Icon(PhosphorIconsFill.gpsSlash, color: tint, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  style: sfPro(
                    fontSize: AppFontSize.micro,
                    fontWeight: FontWeight.w600,
                    color: tint,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
