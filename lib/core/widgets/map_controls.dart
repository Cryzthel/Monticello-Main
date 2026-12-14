import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:monticello_villas_app/core/theme/app_icons.dart';
import 'package:monticello_villas_app/core/theme/app_theme.dart';

/// The floating control cluster every map in the app uses.
///
/// ONE definition, shared by the dashboard card, the incident picker and the
/// standalone map screen. They previously had three private copies that had
/// already drifted — different icons for the same action, one stacked and one
/// in a row, and a recentre button that existed on one map and not another.
///
/// ── TWO BUTTONS. THAT IS THE WHOLE CONTROL SET. ───────────────────────────
/// Layer toggle, and "where am I". Everything else that used to float over
/// these maps — zoom in, zoom out, compass, fit-the-village — is gone.
///
/// The case for cutting them: every one of those actions is already a gesture
/// the resident performs without thinking (pinch, two-finger twist,
/// double-tap), so the buttons were a second, slower way to do things fingers
/// already do — while permanently occupying the corner of a 240px card and
/// covering the map they were meant to help read. The two that remain are the
/// two that have NO gesture: you cannot pinch your way to a different basemap,
/// and you cannot swipe to your own GPS coordinate.
///
/// What that costs, stated plainly: on the standalone map screen those buttons
/// were also the pointer-accessible path to zoom and north-reset. Keyboard
/// control survives them (`+`/`-` zoom, `Q`/`E` rotate, `0` resets north — see
/// AccessibleMap's shortcut handler) and recentre now resets bearing, so no
/// action has become unreachable. A user who can neither pinch nor use a
/// keyboard has lost zoom, and if that turns out to describe real residents the
/// answer is to bring back a zoom pair here, not to scatter private copies.
class MapControlCluster extends StatelessWidget {
  const MapControlCluster({
    super.key,
    required this.children,
    this.axis = Axis.vertical,
  });

  final List<Widget> children;

  /// Vertical by default. Horizontal reads better on a short, wide map where a
  /// stack would eat most of the height.
  final Axis axis;

  /// Gap between the two circles.
  ///
  /// They are SEPARATE buttons now, not two halves of one pill. A joined pill
  /// needed a hairline divider to say "these are different controls"; discs
  /// with air between them say it without the extra line.
  ///
  /// 8, down from 10 with the buttons themselves — a compact stack.
  static const double gap = 8;

  @override
  Widget build(BuildContext context) {
    final spaced = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        spaced.add(axis == Axis.vertical
            ? const SizedBox(height: gap)
            : const SizedBox(width: gap));
      }
      spaced.add(children[i]);
    }

    return axis == Axis.vertical
        ? Column(mainAxisSize: MainAxisSize.min, children: spaced)
        : Row(mainAxisSize: MainAxisSize.min, children: spaced);
  }
}

/// One circular map action — `w-11 h-11 rounded-full bg-white shadow-md border`.
///
/// 44x44 is the accessibility floor on both platforms, and these are tapped
/// one-handed outdoors, often in a hurry, which is the worst case for landing a
/// small target. The white is SOLID, not frosted: these sit on satellite
/// imagery by default, and a translucent disc over a dark roof loses its glyph.
class MapControlButton extends StatelessWidget {
  const MapControlButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;

  /// Doubles as the screen-reader label, so it has to read as an ACTION
  /// ("Switch to Satellite"), not as a name for the icon.
  final String tooltip;

  final VoidCallback onTap;

  /// 40px. Down from 44 — these float ON the imagery rather than sitting in a
  /// toolbar, and at 44 a stack of two ate a visible corner of a map that is
  /// already sharing the screen with a draggable sheet. 40 is the size every
  /// other circular control in the app uses, and it is still a comfortable
  /// thumb target on the largest uncovered region of the map.
  ///
  /// Note this is below the 44px WCAG 2.5.8 / iOS HIG figure, which is a real
  /// (small) trade: unlike the header bell — where a 40px disc sits inside a
  /// 44px hit box — these are round, adjacent, and inside a Material/InkWell
  /// whose ripple is bounded by the shape, so growing the target without
  /// growing the disc would put two overlapping hit areas 4px apart. 40 with
  /// [MapControlCluster]'s gap between them is the better of the two.
  ///
  /// 36 since the compact-controls pass: the stack sits on the imagery and at
  /// 40 it hid tiles and incident markers along the right edge. Further from
  /// the 44 guideline, a trade made knowingly for an always-visible map.
  static const double size = 36;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: Material(
          // `bg-white/90` — translucent so the imagery reads faintly through
          // and the control belongs to the map rather than hovering apart from
          // it. Opaque white was fine on a bordered card and reads as a sticker
          // on full-bleed satellite.
          color: AppColors.backgroundSecondary.withValues(alpha: 0.90),
          shape: const CircleBorder(),
          // `shadow-md`. Kept deliberately, and NOT in tension with the
          // no-shadow rule elsewhere: that rule is about focus states on form
          // inputs, where a shadow lifted a field off the page for no reason.
          // A control genuinely floating above a map is the one place
          // elevation is describing something true.
          elevation: 3,
          shadowColor: AppColors.glassShadow,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            child: Container(
              width: size,
              height: size,
              alignment: Alignment.center,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                // The hairline is what keeps a white disc from dissolving into
                // pale imagery — an overexposed roof or a concrete road.
                border: Border.fromBorderSide(
                  BorderSide(color: AppColors.innerStroke),
                ),
              ),
              // `text-slate-700`. Was primaryDark (emerald) — a green glyph on
              // a white disc over green-tinted satellite imagery is the least
              // separable combination available. Slate reads on any basemap.
              child: Icon(icon, size: 16, color: AppColors.neutralIcon),
            ),
          ),
        ),
      ),
    );
  }
}

/// A frosted notice bar floating over a map.
///
/// ── ONE DEFINITION, THREE MAPS ────────────────────────────────────────────
/// Every map surface in the app needs to say the same two or three things —
/// "couldn't get your location", "that is outside the perimeter" — and each
/// one had grown its own forty-line copy inline in `build`. They had already
/// drifted on background alpha, border tint and icon weight, which is the
/// usual way a copy announces itself.
///
/// A bar INSIDE the map, not a SnackBar: a SnackBar appears at the bottom of
/// the SCREEN, detached from the map that raised it and possibly behind the
/// keyboard, and a dialog demands dismissal for something the map is already
/// correcting.
class MapNoticeBar extends StatelessWidget {
  const MapNoticeBar({
    super.key,
    required this.tint,
    required this.message,
    this.icon = AppIcons.locationOff,
  });

  /// Carries the whole meaning of the bar — the icon, the border and the text
  /// all take it, so a warning and a boundary correction are distinguishable
  /// without reading.
  final Color tint;

  final String message;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            // Dense rather than lightly translucent: these sit on SATELLITE
            // imagery, a busy unpredictable backdrop where a thin white loses
            // its text.
            color: AppColors.backgroundSecondary.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(color: tint.withValues(alpha: 0.30)),
          ),
          child: Row(
            children: [
              Icon(icon, color: tint, size: 18),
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

/// What stands where a map would be when the build carries no Mapbox token.
///
/// ── WHY THIS IS A MESSAGE AND NOT A DIFFERENT MAP ─────────────────────────
/// Because the fault is a build command, and only a build command can fix it.
///
/// Both map surfaces used to fall through to free OpenStreetMap and Esri
/// tiles here, so the app always showed *a* map. That was the wrong kindness.
/// A substitute basemap hides the cause: the app looks like it works and the
/// cartography is merely wrong, so the report that comes back is "the map is
/// OpenStreetMap now" or "satellite works but streets says API key required",
/// and a flag missing from one command appears nowhere in either description.
/// Worse, the substitute drew a plausible map on top of every other possible
/// fault too — a dead network, a malformed style URI, an SDK that failed to
/// initialise — so the screen could not tell them apart.
///
/// It names the flag. That is the whole point: the distance between "the map
/// is broken" and `--dart-define-from-file=dart_defines.json` is the distance
/// this widget exists to close.
///
/// A resident never sees it. `scripts/deploy-apk.sh` and `codemagic.yaml`
/// both pass the token, so every build that reaches a phone has one; this is
/// for whoever is running `flutter run` by hand.
class MapTokenNotice extends StatelessWidget {
  const MapTokenNotice({
    super.key,
    required this.height,
    this.margin = EdgeInsets.zero,
    this.boxed = true,
  });

  final double height;
  final EdgeInsetsGeometry margin;

  /// Whether to draw the card's frame. False when the map it replaces is a
  /// full-bleed backdrop rather than a bordered card.
  final bool boxed;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: margin,
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: AppColors.backgroundSecondary,
            borderRadius:
                boxed ? BorderRadius.circular(AppRadius.xl) : BorderRadius.zero,
            border:
                boxed ? Border.all(color: AppColors.glassBorderLight) : null,
          ),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(AppIcons.toSatellite,
                      color: AppColors.textMuted, size: 28),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'Mapbox token missing',
                    textAlign: TextAlign.center,
                    style: sfPro(
                      fontSize: AppFontSize.callout,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Run with\n--dart-define-from-file=dart_defines.json',
                    textAlign: TextAlign.center,
                    style: sfPro(
                      fontSize: AppFontSize.caption,
                      color: AppColors.textSecondary,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The map action glyphs, forwarded from [AppIcons].
///
/// Kept as a named surface because the map call sites read better for it
/// (`MapActionIcons.toStreets` says which map it means), but the glyphs
/// themselves now live in the app-wide registry so a map icon and a settings
/// icon cannot end up at different weights.
///
/// Both toggle glyphs name the DESTINATION, never the current state. An icon
/// showing what you are already looking at is a coin flip the resident gets
/// wrong half the time; the tooltip and semantics label say it in words for
/// anyone the picture does not reach.
class MapActionIcons {
  MapActionIcons._();

  /// Recentre on the resident's live position.
  static const IconData currentLocation = AppIcons.currentLocation;

  /// Switch to the streets basemap — shown WHILE SATELLITE IS ACTIVE.
  static const IconData toStreets = AppIcons.toStreets;

  /// Switch to satellite — shown while streets is active.
  static const IconData toSatellite = AppIcons.toSatellite;
}
