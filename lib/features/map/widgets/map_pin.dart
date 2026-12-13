import 'dart:async';

import 'package:flutter/material.dart';

import 'package:monticello_villas_app/core/theme/app_theme.dart';

/// The estate's map pin, on every map a resident can place a point on.
///
/// ── WHY IT IS SHARED ──────────────────────────────────────────────────────
/// It was private to the native incident picker, and the raster picker — the
/// one a build without a Mapbox token actually shows — drew its own: a
/// coloured dot inside a faint ring, static. So which pin a resident saw
/// depended on whether the build happened to carry a token, and the fallback
/// showed the plainer one.
///
/// This is the design, in one place, for both.
///
/// ── WHAT IT IS ────────────────────────────────────────────────────────────
/// A round head on a thin needle, standing on a dot of shadow, bouncing
/// gently while it is at rest. The needle's FOOT is the coordinate: a 3px
/// point is a far more exact thing to aim than the blunt apex of a triangle
/// under a wide disc.
///
/// ── PLACING IT ────────────────────────────────────────────────────────────
/// [boxHeight] is twice `head + tail`, so the tip sits on the widget's exact
/// vertical centre and the whole thing can be centred on its coordinate
/// without an anchor offset. A `flutter_map` Marker wants
/// `width: MapPin.headSize, height: MapPin.boxHeight,
/// alignment: Alignment.center`; a centre-locked camera pin wants it centred
/// in the viewport. Either way the maths is already done.

class MapPin extends StatefulWidget {
  const MapPin({super.key, required this.moving, required this.color});

  /// True while a finger is on the map or the camera is moving.
  final bool moving;

  /// The selected category's colour.
  final Color color;

  /// ── 42, AND THE BUDGET THAT SETS IT ──────────────────────────────────────
  ///
  /// This map is 240px tall and carries a badge tethered above the pin, so the
  /// head is capped by how far that badge ends up from the coordinate against
  /// the 120px of viewport above centre. Give the map more height and this is
  /// the number to raise.
  static const double headSize = 36;

  /// The white rim around the coloured disc.
  static const double _rimWidth = 3;

  /// ── THE GRAB PIN: A HEAD ON A STICK ────────────────────────────────────
  /// A round head on a thin needle, standing on a dot of shadow. The needle's
  /// FOOT is the coordinate — a 3px point is a far more exact thing to aim
  /// than the blunt apex of a triangle under a wide disc, which is the whole
  /// reason Grab's pin is drawn this way.
  static const double _tailHeight = 16;
  static const double _stickWidth = 3;

  /// How high the idle bounce lifts the pin, at its peak.
  static const double bounceHeight = 9;

  /// One full bounce, up and back down.
  static const Duration bouncePeriod = Duration(milliseconds: 1100);

  /// How far the top of the pin head sits above the coordinate under the tip.
  static const double pinHeightAboveCentre = headSize + _tailHeight;

  /// Height of the whole widget, and the arithmetic that keeps the pin's TIP on
  /// the exact centre of the viewport: content above the tip and the space
  /// below it balance, `head + tail` each.
  static const double boxHeight = (headSize + _tailHeight) * 2;

  @override
  State<MapPin> createState() => _MapPinState();
}

class _MapPinState extends State<MapPin>
    with SingleTickerProviderStateMixin {
  /// 0 = resting on the tip, 1 = top of the bounce.
  late final AnimationController _lift = AnimationController(vsync: this);
  Timer? _resume;

  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(MapPin oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.moving != widget.moving) _sync();
  }

  void _sync() {
    _resume?.cancel();
    if (widget.moving || _reduceMotion) {
      // Snap down: the finger is aiming, so the tip must be still.
      _lift.animateTo(0,
          duration: const Duration(milliseconds: 90), curve: Curves.easeOut);
      return;
    }
    // Released: settle, then a beat, then bounce.
    _resume = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || widget.moving) return;
      _lift.repeat(reverse: true, period: MapPin.bouncePeriod ~/ 2);
    });
  }

  @override
  void dispose() {
    _resume?.cancel();
    _lift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color;
    return SizedBox(
      width: MapPin.headSize,
      height: MapPin.boxHeight,
      child: AnimatedBuilder(
        animation: _lift,
        builder: (context, _) {
          // Eased both ways: slow at the top like something hanging, quicker
          // near the ground like something landing.
          final t = Curves.easeInOutSine.transform(_lift.value);
          final rise = t * MapPin.bounceHeight;
          return Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.topCenter,
            children: [
              // Ground shadow on the coordinate: smaller and fainter as the
              // pin rises, which is what sells the height.
              Positioned(
                top: MapPin.pinHeightAboveCentre - 2,
                child: Opacity(
                  opacity: 0.35 - 0.2 * t,
                  child: Container(
                    width: 10 - 4 * t,
                    height: 4 - 1.5 * t,
                    decoration: BoxDecoration(
                      color: Colors.black,
                      borderRadius: BorderRadius.circular(AppRadius.xs),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: -rise,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: MapPin.headSize,
                      height: MapPin.headSize,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: AppColors.onAccent,
                          width: MapPin._rimWidth,
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: AppColors.shadowMedium,
                            blurRadius: 8,
                            offset: Offset(0, 2),
                          ),
                        ],
                      ),
                      alignment: Alignment.center,
                      // The centre dot: the classic pin's "here", and what
                      // keeps a dark category colour from reading as a hole.
                      child: Container(
                        width: 12,
                        height: 12,
                        decoration: const BoxDecoration(
                          color: AppColors.onAccent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    // The needle, tucked 2px up under the head so the join has
                    // no gap, rounded at the foot. Its bottom is the
                    // coordinate.
                    Transform.translate(
                      offset: const Offset(0, -2),
                      child: Container(
                        width: MapPin._stickWidth,
                        height: MapPin._tailHeight + 2,
                        decoration: BoxDecoration(
                          color: Color.lerp(color, Colors.black, 0.25),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
