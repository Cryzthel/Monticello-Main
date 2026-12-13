import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:phosphor_flutter/phosphor_flutter.dart';

import 'package:monticello_villas_app/core/config/map_constants.dart';
import 'package:monticello_villas_app/core/theme/app_theme.dart';
import 'package:monticello_villas_app/core/widgets/map_controls.dart';
import 'package:monticello_villas_app/features/map/widgets/map_pin.dart';

typedef PinChanged = void Function(LatLng position);

class SubdivisionMapPicker extends StatefulWidget {
  const SubdivisionMapPicker({
    super.key,
    required this.selected,
    required this.onChanged,
    this.height = 260,
    this.showHint = true,
    this.radarColor = AppColors.primary,
    this.radarLabel = 'Medium',
  });

  final LatLng selected;
  final PinChanged onChanged;
  final double height;
  final bool showHint;
  final Color radarColor;
  final String radarLabel;

  @override
  State<SubdivisionMapPicker> createState() => _SubdivisionMapPickerState();
}

class _SubdivisionMapPickerState extends State<SubdivisionMapPicker> {
  final MapController _controller = MapController();
  bool _showWarning = false;
  bool _satellite = false;

  /// Held so a second out-of-bounds gesture restarts the banner's seconds
  /// rather than letting the first one's timer close it early.
  Timer? _warningTimer;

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
  void dispose() {
    // The timer outlived the widget: its callback is `mounted`-guarded so it
    // never threw, but a four-second timer per out-of-bounds gesture was
    // being left to run after the sheet closed. This State had no dispose at
    // all, which is why there was nowhere obvious to notice that.
    _warningTimer?.cancel();
    _controller.dispose();
    super.dispose();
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
                // `moving` is always false here. On the native picker the pin
                // is locked to the viewport centre and the map slides under
                // it, so it must hold still while a finger is down; here the
                // pin sits on the point that was tapped and the map does not
                // carry it, so it is always at rest — and at rest it bounces.
                MarkerLayer(
                  markers: [
                    Marker(
                      width: MapPin.headSize,
                      height: MapPin.boxHeight,
                      point: widget.selected,
                      alignment: Alignment.center,
                      child: MapPin(
                        moving: false,
                        color: widget.radarColor,
                      ),
                    ),
                  ],
                ),
              ],
            ),

            // Top row: hint + satellite toggle
            if (widget.showHint)
              Positioned(
                left: AppSpacing.sm,
                right: AppSpacing.sm,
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
                                'Tap inside Monticello Villas to pin exact spot',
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

            // Satellite / Street toggle
            Positioned(
              right: 10,
              bottom: _showWarning ? 58 : 10,
              child: GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _satellite = !_satellite);
                },
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: AppColors.backgroundSecondary
                            .withValues(alpha: 0.75),
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        border:
                            Border.all(color: AppColors.glassBorderLight),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // MapActionIcons, NOT a pair chosen here. The same
                          // button on the native picker drew
                          // `globeHemisphereWest` for satellite while this one
                          // drew `planet`, in a different weight and size —
                          // one action, two icons, decided by which picker the
                          // build happened to show. The registry exists to
                          // stop exactly that, and this was the call site
                          // ignoring it.
                          Icon(
                            _satellite
                                ? MapActionIcons.toStreets
                                : MapActionIcons.toSatellite,
                            size: 15,
                            color: AppColors.textPrimary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _satellite ? 'Street' : 'Satellite',
                            style: sfPro(
                              fontSize: AppFontSize.micro,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // Out-of-bounds warning
            if (_showWarning)
              Positioned(
                left: 8,
                right: 8,
                bottom: 8,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: AppColors.backgroundSecondary
                            .withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        border: Border.all(
                            color: AppColors.primary.withValues(alpha: 0.30)),
                      ),
                      child: Row(
                        children: [
                          const Icon(PhosphorIconsFill.gpsSlash,
                              color: AppColors.primary, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Outside boundary — pin moved to the nearest '
                              'point inside Monticello Villas',
                              style: sfPro(
                                fontSize: AppFontSize.micro,
                                fontWeight: FontWeight.w600,
                                color: AppColors.primary,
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
      ),
    );
  }
}
