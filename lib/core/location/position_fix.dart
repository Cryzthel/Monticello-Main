import 'dart:async';

import 'package:geolocator/geolocator.dart' as geo;

/// How a request for the resident's position ended.
///
/// Three outcomes, not two, because "no coordinate yet" and "no coordinate,
/// and none is coming" need different words on screen. Collapsing them is
/// what produced the bug this file exists to fix.
enum PositionFixOutcome {
  /// A coordinate was obtained.
  found,

  /// Nothing yet, but the phone is able to produce one: services are on and
  /// the app may read them. Indoors, a cold GPS chip with no cached fix
  /// genuinely takes longer than any timeout worth making a resident wait
  /// through. The honest answer is "still looking", not "it failed".
  searching,

  /// The phone cannot produce one: location services are switched off, or
  /// the permission is not granted. This is the only case where telling the
  /// resident to go and check a setting is useful advice.
  unavailable,
}

/// The answer, and the coordinate when there is one.
class PositionFix {
  const PositionFix(this.outcome, [this.position]);

  final PositionFixOutcome outcome;
  final geo.Position? position;

  bool get isFound => outcome == PositionFixOutcome.found;
}

/// Finds the resident's position without inventing a failure.
///
/// ── THE FALSE "COULDN'T GET YOUR LOCATION" ──────────────────────────────
/// The map used to ask for ONE high-accuracy fix with an eight-second
/// timeout and treat the timeout as failure. High accuracy means the GPS
/// chip; indoors, or on a phone that has not had a fix since it was last
/// switched on, that routinely takes longer than eight seconds — while
/// Wi-Fi and cell positioning, which the same phone can answer from almost
/// immediately, were never asked. So a resident standing in their own living
/// room with Location switched on and granted was told their location could
/// not be obtained, and the advice offered was to check a setting that was
/// already correct.
///
/// What happens now, in order, stopping at the first answer:
///
///   1. the phone's cached fix — instant, and good enough to frame a camera;
///   2. a MEDIUM-accuracy fix — network positioning, usually sub-second,
///      accurate to a block, which is far better than nothing on a map
///      showing a whole subdivision;
///   3. a HIGH-accuracy fix with the remaining budget — the GPS chip, for
///      when the first two have nothing.
///
/// Only when all three come back empty does it ask WHY, and it answers
/// [PositionFixOutcome.searching] rather than failure unless the phone
/// genuinely cannot help.
class PositionFixFinder {
  const PositionFixFinder({
    this.cached = geo.Geolocator.getLastKnownPosition,
    this.current = geo.Geolocator.getCurrentPosition,
    this.serviceEnabled = geo.Geolocator.isLocationServiceEnabled,
    this.permission = geo.Geolocator.checkPermission,
    this.mediumBudget = defaultMediumBudget,
    this.highBudget = defaultHighBudget,
  });

  /// Seams for tests. The defaults are the real plugin; nothing in the app
  /// passes anything else.
  final Future<geo.Position?> Function() cached;
  final Future<geo.Position> Function({geo.LocationAccuracy desiredAccuracy})
      current;
  final Future<bool> Function() serviceEnabled;
  final Future<geo.LocationPermission> Function() permission;

  /// Network positioning first. It is the stage that fixes the bug.
  static const Duration defaultMediumBudget = Duration(seconds: 4);

  /// Then the GPS chip, with room to actually acquire.
  static const Duration defaultHighBudget = Duration(seconds: 10);

  /// Overridable so a test can exercise a stage that never answers without
  /// waiting out the real budget; nothing in the app passes these.
  final Duration mediumBudget;
  final Duration highBudget;

  Future<PositionFix> find() async {
    final cachedFix = await _try(cached);
    if (cachedFix != null) return PositionFix(PositionFixOutcome.found, cachedFix);

    final medium = await _try(
      () => current(desiredAccuracy: geo.LocationAccuracy.medium)
          .timeout(mediumBudget),
    );
    if (medium != null) return PositionFix(PositionFixOutcome.found, medium);

    final high = await _try(
      () => current(desiredAccuracy: geo.LocationAccuracy.high)
          .timeout(highBudget),
    );
    if (high != null) return PositionFix(PositionFixOutcome.found, high);

    return PositionFix(await _why());
  }

  /// Nothing came back. Whether that is worth telling the resident about
  /// depends entirely on whether the phone COULD have answered.
  Future<PositionFixOutcome> _why() async {
    try {
      if (!await serviceEnabled()) return PositionFixOutcome.unavailable;
      final p = await permission();
      final allowed = p == geo.LocationPermission.always ||
          p == geo.LocationPermission.whileInUse;
      return allowed
          ? PositionFixOutcome.searching
          : PositionFixOutcome.unavailable;
    } catch (_) {
      // The plugin could not say. Claiming the location is unavailable on the
      // strength of a question that failed would be the same mistake again.
      return PositionFixOutcome.searching;
    }
  }

  Future<geo.Position?> _try(Future<geo.Position?> Function() read) async {
    try {
      return await read();
    } on TimeoutException {
      return null;
    } catch (_) {
      // A stage that throws is a stage with no answer, not a verdict on the
      // stages after it.
      return null;
    }
  }
}
