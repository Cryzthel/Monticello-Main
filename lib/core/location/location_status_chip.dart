import 'package:flutter/material.dart';
import 'package:phosphor_flutter/phosphor_flutter.dart';

import 'package:monticello_villas_app/core/location/location_access.dart';
import 'package:monticello_villas_app/core/theme/app_theme.dart';

/// The small, non-blocking pill a map shows while location access is missing.
///
/// There is no in-app pre-prompt any more: the map asks the OS directly on
/// init. This chip is what is left AFTER the system has answered, and each
/// state's tap does the one thing that can change it — see [resolve].
///
/// Solid white like the map controls, not frosted like the premises label:
/// it is something to tap, not something to read past. Hidden entirely when
/// access is granted.
class LocationStatusChip extends StatelessWidget {
  const LocationStatusChip({
    super.key,
    required this.access,
    required this.onTap,
  });

  final LocationAccess access;
  final VoidCallback onTap;

  /// The few words the chip SHOWS for each state.
  ///
  /// Empty for [LocationAccess.denied]: "Show my location" was removed from
  /// the map overlay by request (2026-12-14). The chip itself stays — it is
  /// the only way back to the system prompt once a resident has refused, and
  /// deleting it would leave them with a permanently pin-less map and nothing
  /// to tap. It simply renders as the GPS icon alone now.
  ///
  /// Screen readers still get words: see [actionLabelFor].
  static String labelFor(LocationAccess access) {
    switch (access) {
      case LocationAccess.denied:
        return '';
      case LocationAccess.deniedForever:
        return 'Location blocked · Settings';
      case LocationAccess.servicesOff:
        return 'Location is off · Turn on';
      case LocationAccess.unavailable:
        return 'Location unavailable';
      case LocationAccess.approximate:
        return 'Approximate location · Use precise';
      case LocationAccess.granted:
        return '';
    }
  }

  /// What the chip DOES, in words, for assistive technology.
  ///
  /// Separate from [labelFor] because a control that shows no text is still a
  /// control: an icon-only tap target announced as an unlabelled button is
  /// unusable with TalkBack, and "clean overlay" was a request about the
  /// visual design, not about who gets to use the map.
  static String actionLabelFor(LocationAccess access) =>
      access == LocationAccess.denied
          ? 'Show my location'
          : labelFor(access);

  /// What tapping the chip does, then where that left things:
  ///
  ///   • denied         → the system prompt again (the OS decides whether it
  ///                      still shows one);
  ///   • deniedForever  → the app's page in Settings — no prompt can appear;
  ///   • servicesOff    → the device location switch;
  ///   • approximate    → the OS's own "use precise location" dialog;
  ///   • unavailable    → nothing; there is no action that fixes it.
  ///
  /// For the two Settings paths the answer only changes after the resident
  /// comes back, which the map picks up on resume.
  static Future<LocationAccess> resolve(LocationAccess access) async {
    switch (access) {
      case LocationAccess.denied:
        return LocationAccessService.request();
      case LocationAccess.deniedForever:
        await LocationAccessService.openAppSettings();
        return access;
      case LocationAccess.servicesOff:
        await LocationAccessService.openLocationSettings();
        return access;
      case LocationAccess.approximate:
        return LocationAccessService.requestPrecise();
      case LocationAccess.unavailable:
      case LocationAccess.granted:
        return access;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Shown for approximate too: the pin is on the map, but blurred to a
    // circle the size of a neighbourhood, and only the resident can fix it.
    if (access == LocationAccess.granted) return const SizedBox.shrink();
    final blocked = access != LocationAccess.denied &&
        access != LocationAccess.approximate;
    final label = labelFor(access);

    return Semantics(
      button: true,
      label: actionLabelFor(access),
      excludeSemantics: true,
      child: Material(
        color: AppColors.backgroundSecondary,
        shape: const StadiumBorder(
          side: BorderSide(color: AppColors.innerStroke),
        ),
        elevation: 2,
        shadowColor: AppColors.glassShadow,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            // Square padding with no text, so the icon sits in a round pill
            // rather than a stadium with a gap where words used to be. 8 all
            // round keeps the tap target at 30px — still comfortably past the
            // 24px Material minimum for a secondary control.
            padding: label.isEmpty
                ? const EdgeInsets.all(8)
                : const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  blocked ? PhosphorIconsFill.gpsSlash : PhosphorIconsFill.gps,
                  size: 14,
                  color: blocked ? AppColors.danger : AppColors.accentPrimary,
                ),
                // The gap travels with the text: an empty Text still occupies
                // the SizedBox beside it, which is how an "icon-only" chip
                // ends up visibly lopsided.
                if (label.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: sfPro(
                      fontSize: AppFontSize.micro,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
