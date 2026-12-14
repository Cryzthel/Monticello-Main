import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:phosphor_flutter/phosphor_flutter.dart';

import 'package:monticello_villas_app/core/config/map_constants.dart';
import 'package:monticello_villas_app/core/widgets/map_controls.dart';
import 'package:monticello_villas_app/features/profile/services/user_profile_service.dart';
import 'package:monticello_villas_app/core/theme/app_theme.dart';

// ═══════════════════════════════════════════════════════════════════════════
// GeofencedMapCard  (Homepage — VIEW ONLY)
//
// The home map is for viewing the Monticello Villas premises and showing the
// resident's *own current location* (GPS). It deliberately does NOT let the
// user pin or select an arbitrary location — manual pin-dropping lives in the
// Incident Report flow instead. The map stays focused on the village (the view
// is clamped to the geofence), and the resident's live position is shown when
// they are inside the premises.
// ═══════════════════════════════════════════════════════════════════════════

TextStyle _t({
  double size = AppFontSize.body,
  FontWeight weight = FontWeight.w400,
  Color color = AppColors.textPrimary,
  double height = 1.3,
  double spacing = 0,
}) =>
    sfPro(
      fontSize: size,
      fontWeight: weight,
      color: color,
      height: height,
      letterSpacing: spacing,
    );

class GeofencedMapCard extends StatefulWidget {
  const GeofencedMapCard({
    super.key,
    this.height = 320,
    this.showReadout = true,
    this.rounded = true,
    this.compactStatusChip = false,
    this.overlayInset = EdgeInsets.zero,
  });

  /// Clearance for the floating overlay — the premises chip and the control
  /// cluster — on top of their own margin.
  ///
  /// Exists for the same reason [HomepageMapboxCard.overlayInset] does: on the
  /// dashboard this card is a FULL-BLEED layer with the green header floating
  /// over it as a sibling, so the map's own top edge is behind an opaque bar.
  /// Without this the layer toggle and the "find me" button are painted
  /// underneath the header, where nobody can see or tap them — which looks
  /// exactly like the controls not existing. Only the caller knows what is
  /// floating over the map, so the caller supplies the figure.
  final EdgeInsets overlayInset;

  /// Height of the map canvas (the readout sits below it). Ignored when
  /// [showReadout] is false — in that mode the map fills whatever space its
  /// parent gives it (e.g. a `Positioned.fill` inside a `Stack`), which is
  /// how the homepage uses this as a full-bleed background layer.
  final double height;

  /// Whether to render the live-location status card below the map. Off for
  /// the homepage's Life360-style background layer, where the map itself is
  /// the whole point and a detailed readout would just sit hidden behind the
  /// overlapping announcements panel.
  final bool showReadout;

  /// Whether the map canvas gets its own rounded-corner clip. Off when used
  /// as an edge-to-edge background layer.
  final bool rounded;

  /// Configuration hook for re-enabling the live-location status without
  /// the full readout card: when true, shows a compact pill chip (status
  /// color + icon + short label) floating over the map instead. Off by
  /// default — flip it on whenever the status needs to come back.
  final bool compactStatusChip;

  @override
  State<GeofencedMapCard> createState() => _GeofencedMapCardState();
}

enum _LiveLocationStatus { locating, live, outside, unavailable }

class _GeofencedMapCardState extends State<GeofencedMapCard>
    with WidgetsBindingObserver {
  final MapController _map = MapController();

  LatLng? _currentLocation;
  _LiveLocationStatus _status = _LiveLocationStatus.locating;
  bool _satellite = false;

  /// ── THE MARKER IS DRAWN FOR ANY FIX, NOT ONLY AN INSIDE ONE ──────────────
  ///
  /// This was `_status == live`, so the resident's own marker vanished the
  /// moment they stepped outside the perimeter — on the one screen whose job
  /// is "where am I". Standing at the gate, on the barangay road, or anywhere
  /// the GeoJSON ring does not enclose, the map showed no position at all and
  /// the "find me" button appeared to do nothing.
  ///
  /// Inside versus outside is still said, by the status chip and the readout,
  /// which is where that distinction belongs. The marker's job is only to say
  /// where the phone is.
  bool get _hasFix => _currentLocation != null;

  /// True while the resident is inside the perimeter — the status, not the
  /// marker's visibility.
  bool get _inside => _status == _LiveLocationStatus.live;

  /// ── LIVE, NOT A SNAPSHOT ─────────────────────────────────────────────────
  ///
  /// The position used to be a single `getCurrentPosition` fired from
  /// [initState] and never read again: the marker froze wherever the resident
  /// happened to be when the screen opened and stayed there while they walked
  /// the subdivision. A map that claims to show a live position has to
  /// subscribe to one.
  StreamSubscription<Position>? _positionSub;

  /// Shown when the "find me" button is pressed and no fix can be had.
  ///
  /// The button had no failure state at all: with location off or refused it
  /// moved the camera to the village centre and re-ran the permission check in
  /// silence, which is indistinguishable from a dead button. The incident
  /// picker has said so in a bar for months; this says it the same way.
  bool _showNoFix = false;
  Timer? _noFixTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _locate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _noFixTimer?.cancel();
    _positionSub?.cancel();
    _map.dispose();
    super.dispose();
  }

  /// Back from Settings, or from the system prompt's own activity on Android:
  /// the answer may have changed while the app was away and nothing else will
  /// say so. Only re-asks when there is something to fix.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (_status == _LiveLocationStatus.unavailable) unawaited(_locate());
  }

  // ── Resolve the resident's current GPS position ─────────────────────────────
  Future<void> _locate() async {
    if (mounted) {
      setState(() => _status = _LiveLocationStatus.locating);
    }
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _setUnavailable();
        return;
      }

      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        _setUnavailable();
        return;
      }

      // The cached fix first, so the marker appears on the frame the
      // permission is granted rather than after a cold GPS lock — then the
      // live one, which replaces it.
      final cached = await Geolocator.getLastKnownPosition();
      if (!mounted) return;
      if (cached != null) _adoptFix(cached, recentre: false);

      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      ).timeout(const Duration(seconds: 12));
      if (!mounted) return;
      _adoptFix(pos, recentre: true);
      _startTracking();
    } on TimeoutException {
      // Indoors, or no lock yet. If a cached fix got us a marker the map is
      // still useful; if it did not, say so rather than sitting on "Locating…"
      // forever.
      if (!mounted) return;
      if (_hasFix) {
        _startTracking();
      } else {
        _setUnavailable();
      }
    } catch (_) {
      _setUnavailable();
    }
  }

  /// Subscribes to the platform's position stream so the marker follows the
  /// resident as they walk. Idempotent — [_locate] can run again on resume.
  ///
  /// 5 m distance filter: this is a village-scale map at zoom 16, where a
  /// metre is under half a pixel, so every GPS jitter frame would be a
  /// setState that moves nothing visible.
  void _startTracking() {
    if (_positionSub != null) return;
    try {
      _positionSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 5,
        ),
      ).listen(
        (pos) {
          if (mounted) _adoptFix(pos, recentre: false);
        },
        // A dropped fix keeps the last marker rather than blanking the map.
        onError: (Object _) {},
      );
    } catch (_) {
      _positionSub = null;
    }
  }

  /// Takes a fix as the resident's position and, on the FIRST one only,
  /// frames the camera on it.
  ///
  /// `recentre` is false for every stream update: a camera that re-centres on
  /// its own every few metres cannot be panned, which is the bug a "follow
  /// me" map most often ships with.
  void _adoptFix(Position pos, {required bool recentre}) {
    final loc = LatLng(pos.latitude, pos.longitude);
    final inside = MapConstants.containsInSubdivision(loc);
    setState(() {
      _currentLocation = loc;
      _status = inside ? _LiveLocationStatus.live : _LiveLocationStatus.outside;
    });
    // Outside the premises the camera stays on the village — the same rule the
    // native card's `_followIfNearEstate` follows, and for the same reason: a
    // subdivision map that opens on wherever the phone last reported is a
    // subdivision map showing another municipality.
    if (recentre && inside) _moveCamera(loc);
  }

  /// Moves the camera, swallowing the one failure this call has: flutter_map
  /// throws if the controller is not attached to a map yet, which an async
  /// fix landing before the first frame can hit.
  void _moveCamera(LatLng target, [double? zoom]) {
    try {
      _map.move(target, zoom ?? MapConstants.plotZoom);
    } catch (_) {
      // Not mounted into a FlutterMap yet; the next gesture or fix re-frames.
    }
  }

  /// No real GPS fix could be resolved (denied / off / error). The map keeps
  /// framing the village itself — it never fabricates a placeholder pin.
  void _setUnavailable() {
    if (!mounted) return;
    _positionSub?.cancel();
    _positionSub = null;
    setState(() {
      _currentLocation = null;
      _status = _LiveLocationStatus.unavailable;
    });
  }

  /// "Where am I": centre on the live fix, and if there is none, go and get
  /// one — asking for permission if that is what is missing.
  ///
  /// It used to jump the camera to the village centre whenever there was no
  /// fix, which is the one thing the button does not mean. Now the camera only
  /// moves to a real position; a failure says so instead.
  Future<void> _recenter() async {
    HapticFeedback.selectionClick();
    final here = _currentLocation;
    if (here != null) {
      _moveCamera(here);
      // Pressing it while outside the perimeter is also how a resident asks
      // "am I in?", so the answer gets its moment on screen.
      if (!_inside && !widget.showReadout) _flashNoFix(outside: true);
      return;
    }
    await _locate();
    if (!mounted) return;
    final found = _currentLocation;
    if (found == null) {
      _flashNoFix();
      return;
    }
    _moveCamera(found);
  }

  void _flashNoFix({bool outside = false}) {
    setState(() => _showNoFix = true);
    _noFixTimer?.cancel();
    _noFixTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showNoFix = false);
    });
    _noFixOutside = outside;
  }

  /// Which message the bar carries: "we cannot find you" or "we found you, and
  /// you are not in the village".
  bool _noFixOutside = false;

  /// Up-to-two-letter initials from the profile name (falls back to the email,
  /// then 'M') — used when the resident has no profile photo.
  String _initialsFor(UserProfile? p) {
    final name = (p?.name ?? '').trim();
    if (name.isNotEmpty) {
      final parts = name.split(RegExp(r'\s+'));
      if (parts.length >= 2 && parts[1].isNotEmpty) {
        return (parts[0][0] + parts[1][0]).toUpperCase();
      }
      return name.substring(0, 1).toUpperCase();
    }
    final email = (p?.email ?? '').trim();
    if (email.isNotEmpty) return email.substring(0, 1).toUpperCase();
    return 'M';
  }

  // ── Build ──────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final map = widget.rounded
        ? ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.xl),
            child: _buildMapStack(),
          )
        : _buildMapStack();

    if (!widget.showReadout) {
      // Full-bleed background usage (Life360-style homepage layer) — fills
      // whatever box its parent gives it, whether that's a `Positioned.fill`
      // inside a `Stack` or an `Expanded` inside a `Column`.
      return SizedBox.expand(child: map);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: widget.height, width: double.infinity, child: map),
        const SizedBox(height: 12),
        _buildReadout(),
      ],
    );
  }

  /// Horizontal gutter for the floating chip/controls — mirrors the
  /// responsive inset the dashboard header uses, so the map's overlay
  /// elements line up with the header and sheet content above/below it
  /// instead of hugging the raw screen edge on wide layouts.
  double _hPad(BuildContext context) =>
      MediaQuery.of(context).size.width >= 600 ? 28.0 : 20.0;

  Widget _buildMapStack() {
    return Stack(
      children: [
        FlutterMap(
          mapController: _map,
          options: const MapOptions(
            initialCenter: MapConstants.propertyPlotCenter,
            initialZoom: MapConstants.plotZoom,
            // NO minZoom/maxZoom — pinch freely in both directions.
            //
            // ── AND NO CAMERA CAGE EITHER (2026-12-14) ────────────────────
            //
            // `onPositionChanged` used to clamp the camera CENTRE back inside
            // the perimeter on every frame it strayed, which is why this map
            // felt like it was fighting the finger: a pan that reached the
            // edge of the village was yanked back mid-gesture, repeatedly,
            // with nothing on screen explaining why. Over a texture-composited
            // basemap that reads as stutter, not as a boundary.
            //
            // It was also re-entrant — `_map.move` called from inside the
            // controller's own position callback — and it fired on
            // programmatic moves as well as gestures, so the snap-back could
            // catch a recentre that had not landed yet.
            //
            // The native card this one stands in for dropped its bounds for
            // exactly this reason and wrote down why: "this card is a viewing
            // surface — nothing is filed from it, so there is no correctness
            // argument for penning the camera in." Nothing is pinned here
            // either; the perimeter is drawn, and that is the whole job.
            //
            // View only: pan + pinch-zoom to look around, but no taps to drop
            // pins. Pin-dropping lives in the Report Incident flow, where the
            // point-in-polygon check on commit is the real guard.
            interactionOptions: InteractionOptions(
              flags: InteractiveFlag.drag |
                  InteractiveFlag.pinchZoom |
                  InteractiveFlag.doubleTapZoom |
                  InteractiveFlag.flingAnimation,
            ),
          ),
          children: [
            TileLayer(
              urlTemplate: _satellite
                  ? MapConstants.satelliteTileUrl
                  : MapConstants.tileUrl,
              userAgentPackageName: 'com.monticello_villas_app',
              // maxNativeZoom, NOT maxZoom — see subdivision_map_picker.
              maxNativeZoom: 19,
            ),
            // Geofence boundary (the village perimeter). Line only, emerald,
            // 2px — the same stroke all four maps draw.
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
            // Resident's current location, shown as their avatar marker —
            // whenever there is a fix, inside the premises or not. See
            // [_hasFix].
            if (_hasFix)
              MarkerLayer(
                markers: [
                  Marker(
                    width: 60,
                    height: 70,
                    point: _currentLocation!,
                    // Anchor the pin's tail tip (bottom) on the exact point.
                    alignment: Alignment.bottomCenter,
                    // View-only: no tap handler, so the marker can't open
                    // the profile/edit menu from the map.
                    child: ListenableBuilder(
                      listenable: UserProfileService.instance,
                      builder: (context, _) {
                        final profile = UserProfileService.instance.profile;
                        return _AvatarMarker(
                          photoUrl: profile?.photoUrl ?? '',
                          initials: _initialsFor(profile),
                        );
                      },
                    ),
                  ),
                ],
              ),
          ],
        ),

        // The basemap's credit, required by whichever service is serving
        // the tiles. Neither flutter_map surface showed one; the native
        // maps let the Mapbox SDK draw its own.
        Positioned(
          left: 8,
          bottom: 4,
          child: IgnorePointer(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.backgroundSecondary.withValues(alpha: 0.70),
                borderRadius: BorderRadius.circular(AppRadius.xxs),
              ),
              child: Text(
                MapConstants.activeAttribution(satellite: _satellite),
                style: _t(
                  size: AppFontSize.micro,
                  weight: FontWeight.w500,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ),
        ),

        // Floating overlay layer — boundary chip (top-left) and map controls
        // (top/bottom-right) are kept inside the same centered, max-width
        // column the header and announcement sheet use, so they read as one
        // organized dashboard instead of edge-pinned afterthoughts.
        Positioned.fill(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Padding(
                // The caller's clearance is added to the card's own gutter, so
                // the chip and the controls land on imagery rather than behind
                // whatever is floating over the map. See
                // [GeofencedMapCard.overlayInset].
                padding: EdgeInsets.symmetric(horizontal: _hPad(context)) +
                    widget.overlayInset,
                child: Stack(
                  children: [
                    Positioned(
                      left: 0,
                      top: 12,
                      // ── THE PREMISES CHIP IS GONE (2026-12-14, by request)
                      //
                      // A shield reading "Monticello Villas premises" sat
                      // here permanently. It named the subdivision the
                      // resident lives in, on the dashboard of that
                      // subdivision's own app, over the imagery they were
                      // trying to read — and the perimeter is drawn on the
                      // map, which says the same thing without a label.
                      //
                      // The status chip keeps the corner. It is the one thing
                      // here that changes, and the only one worth a chip.
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (widget.compactStatusChip) _statusChip(),
                        ],
                      ),
                    ),
                    Positioned(
                      right: 0,
                      top: widget.showReadout ? null : 12,
                      bottom: widget.showReadout ? 12 : null,
                      // ── THE SHARED CLUSTER, NOT A PRIVATE PAIR ────────
                      //
                      // This card drew its own 42px frosted discs with its
                      // own glyphs: `planet` for satellite where every
                      // other map draws `globeHemisphereWest`, and
                      // `navigationArrow` for "where am I" where they draw
                      // a crosshair — in Fill weight against their Bold,
                      // and tooltips that named the VIEW ("Satellite view")
                      // rather than the action. MapControlCluster exists
                      // because these copies drift; this was the last one
                      // still drifting.
                      child: MapControlCluster(
                        children: [
                          MapControlButton(
                            icon: _satellite
                                ? MapActionIcons.toStreets
                                : MapActionIcons.toSatellite,
                            tooltip: _satellite
                                ? 'Switch to Streets'
                                : 'Switch to Satellite',
                            onTap: () =>
                                setState(() => _satellite = !_satellite),
                          ),
                          MapControlButton(
                            icon: MapActionIcons.currentLocation,
                            tooltip: 'Recenter to my location',
                            onTap: _recenter,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),

        // The "find me" button's failure state. Bottom edge, clear of the
        // attribution chip, so it never covers the controls that produced it.
        if (_showNoFix)
          Positioned(
            left: 10,
            right: 10,
            bottom: 22 + widget.overlayInset.bottom,
            child: MapNoticeBar(
              tint: _noFixOutside ? AppColors.primary : AppColors.warning,
              message: _noFixOutside
                  ? "You're outside Monticello Villas. The map stays on the "
                      'premises.'
                  : "Couldn't get your location. Check that location is on.",
            ),
          ),
      ],
    );
  }

  // `_glassChip` stood here — the builder behind the permanent
  // "Monticello Villas premises" shield. Its one call site went with the
  // label (see the overlay above); the status chip builds its own pill, and a
  // second chip builder with no caller is the next label waiting to be added
  // back without anyone asking for it.

  /// Color/icon/label for the current GPS status — shared by the full
  /// readout card and the compact floating chip so both stay in sync.
  ///
  /// ── ONE PALETTE, NOT FOUR (2026-12-14, by request) ──────────────────────
  /// "Outside premises" was `AppColors.info` — blue. Between it, the green
  /// "Inside premises", the amber notice bar and the oxblood-over-gold
  /// perimeter, a map a resident glances at could carry four unrelated hues
  /// at once, none of which meant anything they had to act on. Being outside
  /// the perimeter is not a warning; it is simply where the phone is.
  ///
  /// Brand green, matching "Inside premises". The two states are told apart
  /// by their glyph and their words — a tick in a circle against a map pin,
  /// "Inside" against "Outside" — which is how they were distinguishable to
  /// anyone who could not separate blue from green anyway.
  (Color, IconData, String) _statusVisuals() {
    switch (_status) {
      case _LiveLocationStatus.locating:
        return (AppColors.textMuted, PhosphorIconsFill.crosshairSimple,
            'Locating…');
      case _LiveLocationStatus.live:
        return (AppColors.success, PhosphorIconsFill.checkCircle,
            'Inside premises');
      case _LiveLocationStatus.outside:
        return (AppColors.primary, PhosphorIconsFill.mapPinSimple,
            'Outside premises');
      case _LiveLocationStatus.unavailable:
        return (
          AppColors.textMuted,
          PhosphorIconsFill.gpsSlash,
          'Unavailable'
        );
    }
  }

  /// Compact pill chip alternative to the full readout card — status color,
  /// icon, and short label only, no coordinates. Toggled via
  /// [GeofencedMapCard.compactStatusChip].
  Widget _statusChip() {
    final (color, icon, label) = _statusVisuals();
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: AppColors.backgroundSecondary.withValues(alpha: 0.75),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(color: AppColors.glassBorderLight),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: color),
              const SizedBox(width: 6),
              Text(label,
                  style: _t(size: AppFontSize.micro, weight: FontWeight.w700, color: color)),
            ],
          ),
        ),
      ),
    );
  }

  // ── Live status / coordinates readout ──────────────────────────────────────
  Widget _buildReadout() {
    final (statusColor, statusIcon, statusLabel) = _statusVisuals();

    final coords = _currentLocation == null
        ? '—'
        : '${_currentLocation!.latitude.toStringAsFixed(5)}, '
            '${_currentLocation!.longitude.toStringAsFixed(5)}';

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.glassFill,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.glassBorderLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: AppColors.glassFillStrong,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(PhosphorIconsFill.navigationArrow,
                    size: 19, color: AppColors.primary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text('Your current location',
                    style: _t(
                        size: AppFontSize.body,
                        weight: FontWeight.w700,
                        color: AppColors.onGlassPrimary)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(statusIcon, size: 13, color: statusColor),
                    const SizedBox(width: 4),
                    Text(statusLabel,
                        style: _t(
                            size: AppFontSize.micro,
                            weight: FontWeight.w700,
                            color: statusColor)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _readoutRow(
            icon: PhosphorIconsFill.gpsFix,
            label: 'Coordinates',
            value: coords,
            mono: true,
          ),
          const SizedBox(height: 12),
          if (_status == _LiveLocationStatus.unavailable)
            GestureDetector(
              onTap: _locate,
              child: Row(
                children: [
                  const Icon(PhosphorIconsFill.arrowsClockwise,
                      size: 15, color: AppColors.primaryDark),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Live location is unavailable. Check location '
                      'permissions and tap to try again.',
                      style: _t(
                          size: AppFontSize.micro,
                          weight: FontWeight.w500,
                          color: AppColors.primaryDark),
                    ),
                  ),
                ],
              ),
            )
          else if (_status == _LiveLocationStatus.outside)
            Text(
              'Your live position is currently outside Monticello Villas.',
              style: _t(size: AppFontSize.micro, color: AppColors.onGlassMuted, height: 1.4),
            )
          else
            Text(
              'This map shows your live position within Monticello Villas. '
              'To report an incident at a specific spot, use Report.',
              style: _t(size: AppFontSize.micro, color: AppColors.onGlassMuted, height: 1.4),
            ),
        ],
      ),
    );
  }

  Widget _readoutRow({
    required IconData icon,
    required String label,
    required String value,
    bool mono = false,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 15, color: AppColors.onGlassMuted),
        const SizedBox(width: 10),
        SizedBox(
          width: 86,
          child: Text(label,
              style: _t(size: AppFontSize.caption, color: AppColors.onGlassSecondary)),
        ),
        Expanded(
          child: Text(
            value,
            style: mono
                // Geist Mono, bundled — the app's last runtime-fetched
                // typeface was here. The `monospace` fallback stays for the
                // same reason sfPro carries one: it is the chain behind a
                // glyph the family does not hold, and for a figure readout
                // the fallback must itself be fixed-width or the columns
                // stop lining up, which is the only reason this is not the
                // body face.
                ? sfPro(
                    fontSize: AppFontSize.caption,
                    fontWeight: FontWeight.w600,
                    color: AppColors.onGlassPrimary,
                  ).copyWith(
                    fontFamily: kMonoFontFamily,
                    fontFamilyFallback: const ['monospace'],
                  )
                : _t(
                    size: AppFontSize.caption,
                    weight: FontWeight.w600,
                    color: AppColors.onGlassPrimary),
          ),
        ),
      ],
    );
  }
}

/// View-only "you are here" avatar pin — the resident's profile photo, or their
/// initials on a branded gradient when no photo is set, shaped like the
/// reference: a white-ringed circle above a small pointed tail whose tip marks
/// the location. Static by design: it carries no tap handler, so it can't open
/// the edit-profile menu.
class _AvatarMarker extends StatelessWidget {
  const _AvatarMarker({required this.photoUrl, required this.initials});

  final String photoUrl;
  final String initials;

  @override
  Widget build(BuildContext context) {
    final hasPhoto = photoUrl.isNotEmpty;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: hasPhoto ? Colors.white : null,
            gradient: hasPhoto
                ? null
                : const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [AppColors.primary, AppColors.primaryLight],
                  ),
            border: Border.all(color: Colors.white, width: 3),
            image: hasPhoto
                ? DecorationImage(
                    image: NetworkImage(photoUrl), fit: BoxFit.cover)
                : null,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.28),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: hasPhoto
              ? null
              : Center(
                  child: Text(
                    initials,
                    style: _t(
                        size: AppFontSize.headline, weight: FontWeight.w700, color: Colors.white),
                  ),
                ),
        ),
        // Pointed tail (white, matching the ring) — its tip marks the spot.
        Transform.translate(
          offset: const Offset(0, -3),
          child: CustomPaint(
            size: const Size(16, 12),
            painter: _PinTailPainter(),
          ),
        ),
      ],
    );
  }
}

/// Draws the small downward-pointing white tail beneath the avatar circle.
class _PinTailPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final path = ui.Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();

    // Soft shadow under the tip.
    canvas.drawShadow(path, Colors.black.withValues(alpha: 0.35), 3, false);
    canvas.drawPath(path, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
