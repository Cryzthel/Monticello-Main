import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

import 'package:monticello_villas_app/app/app.dart';
import 'package:monticello_villas_app/core/config/map_constants.dart';
import 'package:monticello_villas_app/core/config/subdivision_boundary.dart';
import 'package:monticello_villas_app/core/firebase/firebase_bootstrap.dart';
import 'package:monticello_villas_app/features/panic_button/services/sos_sms_recipients.dart';
import 'package:monticello_villas_app/features/panic_button/services/sos_sync_service.dart';
import 'package:monticello_villas_app/core/theme/app_theme.dart';
import 'package:monticello_villas_app/core/theme/theme_mode_controller.dart';
import 'package:monticello_villas_app/core/updates/update_service.dart';

/// Runs one start-up step without letting it take the whole app down.
///
/// Everything in [main] happens BEFORE `runApp`, which makes this the most
/// dangerous code in the project: an unhandled exception here means `runApp` is
/// never reached, no widget tree is ever mounted, and the user sees a blank
/// screen with no error and nothing to tap. That is a strictly worse outcome
/// than starting with one subsystem degraded.
///
/// So each step is isolated. A failure is logged and start-up continues; the
/// feature that depends on it degrades on its own terms (the boundary loader
/// falls back to a bounding box, an unset Mapbox token shows an empty map
/// surface, and so on).
Future<void> _bootStep(String label, Future<void> Function() step) async {
  try {
    await step();
  } catch (error, stack) {
    debugPrint('Start-up step "$label" failed (continuing): $error');
    if (kDebugMode) debugPrintStack(stackTrace: stack);
  }
}

Future<void> main() async {
  // ── NOTHING IS LOGGED FROM A RELEASE BUILD (security audit, 2026-12-12) ───
  //
  // `debugPrint` is not stripped from a release build. The name says debug and
  // the behaviour does not: in profile and release it still reaches the
  // platform log, which on Android is logcat — readable by `adb logcat` from
  // any machine the phone is plugged into, and, on a rooted or
  // developer-enabled device, by other software on the phone.
  //
  // The audit read all 34 call sites in `lib/` and none of them prints a
  // credential, an FCM token or a resident's details — they print failure
  // causes. But they do print the SHAPE of the system to anyone holding the
  // phone: which Firestore listener was refused, that an SOS was dropped from
  // the offline queue, that an ID upload failed for a named uid
  // (sign_up_screen.dart:480). That is reconnaissance, it is free to remove,
  // and "today's log lines happen to be harmless" is a property that holds
  // only until the next one is written.
  //
  // `debugPrint` is a reassignable top-level hook precisely so this is
  // possible, so this is ONE line rather than 34 edits and a lint rule, and a
  // future call site is covered the moment it is written.
  //
  // THE TRADE-OFF, STATED — the same one the portals' `dropConsole` took
  // (web-portal/apps/*/vite.config.js). This removes the only field
  // diagnostics a release APK has: when a resident's app misbehaves, there is
  // now nothing in logcat to read. Debug and profile builds are untouched, so
  // every message is still there while developing, and a release build can be
  // made to talk again by deleting these four lines. If diagnosing installed
  // phones ever matters more than this, the better answer is a crash/log
  // reporter that redacts, not turning the platform log back on.
  if (kReleaseMode) {
    debugPrint = (String? message, {int? wrapWidth}) {};
  }

  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: AppColors.background,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  // Resolve BEFORE the token is handed to Mapbox and before the first frame:
  // every map widget reads MapConstants.hasMapboxToken synchronously in
  // `build`, so a token that arrived later would leave the maps showing the
  // "token missing" notice for the whole session. Runs on web too — the
  // raster basemaps there use the same token in their tile URLs.
  await _bootStep('Mapbox token', MapConstants.resolveAccessToken);

  // `mapbox_maps_flutter` ships Android and iOS implementations only — there is
  // no web plugin — so on Flutter web this call reaches a method channel that
  // nothing is registered against and throws MissingPluginException. Guarded on
  // BOTH counts: skipped entirely off-device, and wrapped anyway in case the
  // native side is unavailable for some other reason.
  if (!kIsWeb) {
    await _bootStep('Mapbox SDK token', () async {
      MapboxOptions.setAccessToken(MapConstants.mapboxAccessToken);
    });
  }

  // Loaded before the first frame so no map screen can mount with an empty
  // boundary and fall back to the coarse bounding-box geofence.
  await _bootStep('Subdivision boundary', SubdivisionBoundary.load);

  await _bootStep('Firebase', initializeFirebaseApp);

  await _bootStep('Theme preferences', () async {
    // Reading currentUser is only meaningful once Firebase is up; if that step
    // failed this resolves to null and the controller loads its defaults.
    final uid = FirebaseAuth.instance.currentUser?.uid;
    await ThemeModeController.instance.load(userId: uid);
  });

  // Must come up before the first frame, not lazily when the SOS screen is
  // opened. An alert queued in a dead spot has to be delivered whether or not
  // the resident ever goes back to that screen — most will not; from their side
  // the emergency is already over.
  await _bootStep('Offline SOS queue', SosSyncService.instance.start);

  // The guardhouse numbers the offline SOS texts, cached while there is
  // signal, because the moment they are needed is the moment there is none.
  // Not awaited: a slow network must not hold up the first frame.
  await _bootStep('SOS SMS numbers', () async {
    await SosSmsRecipients.load();
    unawaited(SosSmsRecipients.refresh());
  });

  // The update check, BEFORE the first frame, so a waiting update can go
  // straight to Android's own installer (see UpdateGate — there is no in-app
  // update screen). Capped at three seconds — a slow network must not hold
  // the app (or its SOS button) back; UpdateGate checks again once it is up.
  await _bootStep('Update check', () => UpdateService.instance
      .check(force: true)
      .timeout(const Duration(seconds: 3)));

  runApp(const MonticelloVillasApp());
}
