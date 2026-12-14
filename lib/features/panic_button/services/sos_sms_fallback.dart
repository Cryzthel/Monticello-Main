import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:monticello_villas_app/features/panic_button/models/sos_payload.dart';
import 'package:monticello_villas_app/features/panic_button/services/sos_sms_recipients.dart';

/// Hands an emergency to the cellular network when the data network is gone.
///
/// ── WHY THIS DRAFTS AND DOES NOT SEND ─────────────────────────────────────
/// The obvious implementation is to send the SMS silently, and on neither
/// platform is that something the app can actually promise:
///
///   • iOS has no API for sending an SMS without the user. The composer always
///     opens and always needs a tap.
///   • Android can, with SEND_SMS — which Google classes as restricted for any
///     app that is not the default SMS handler, and "emergency alerts" is not
///     an approved use. It is deliberately not requested.
///
/// So the phone's own messaging app opens addressed to every guardhouse
/// number with the alert written out, and the resident presses send. That is
/// one tap, and it is honest: the app never says a message went out that a
/// carrier never accepted.
///
/// The queued Firestore delivery is unaffected and still the primary path.
class SosSmsFallback {
  SosSmsFallback._();

  /// Builds the `sms:` URI for [recipients] and [body].
  ///
  /// Written by hand rather than through `Uri(queryParameters:)`, which
  /// encodes spaces as `+` — iOS Messages shows those literally, so the alert
  /// would arrive as "SOS+Monticello+Villas". `Uri.encodeComponent` gives
  /// `%20`, which every client decodes.
  ///
  /// Several recipients: Android takes them separated by `;` (Google Messages
  /// and Samsung Messages both accept it; Samsung rejects `,`); iOS takes the
  /// `/open?addresses=` form, comma-separated.
  @visibleForTesting
  static Uri buildUri(List<SmsRecipient> recipients, String body, {required bool ios}) {
    final numbers = recipients.map((r) => r.dialable).where((n) => n.isNotEmpty).toList();
    final text = Uri.encodeComponent(body);
    if (ios) {
      return Uri.parse('sms:/open?addresses=${numbers.join(',')}&body=$text');
    }
    return Uri.parse('sms:${numbers.join(',')}?body=$text');
  }

  static const _channel = MethodChannel('monticello/sms');

  /// Opens the SMS composer addressed to ONE guard (picked in the offline
  /// modal's guard list) with [payload] written out. One recipient, so there
  /// is no separator for a messaging app to misread.
  ///
  /// Returns false if no messaging app could be opened (a tablet, an emulator,
  /// a data-only device). Callers treat that as "the fallback is not
  /// available", not as "the alert failed" — the encrypted queue still holds
  /// it and the sync service will still deliver it.
  static Future<bool> composeTo(SosPayload payload, SmsRecipient recipient) =>
      _open([recipient], payload.toSmsBody());

  /// Opens ONE composer addressed to every guard in [recipients].
  ///
  /// ── THIS IS THE CASE THE ONE-GUARD PATH WAS AVOIDING ────────────────
  ///
  /// The picker used to text one guard per tap, because messaging apps
  /// disagree about how a list of numbers is separated and a wrong guess
  /// opens an empty composer. That disagreement is handled now, in
  /// MainActivity.composeSms: it asks Android for the default SMS package
  /// and uses `;` for Samsung Messages, which rejects commas, and `,` for
  /// everyone else. iOS has only one Messages app and takes the
  /// `/open?addresses=` form.
  ///
  /// So several recipients are safe to send together, and the resident gets
  /// one message to press Send on instead of one per guard — which is the
  /// point, in the situation this screen exists for.
  ///
  /// Returns false if no messaging app could be opened; the caller can then
  /// fall back to [composeTo] one guard at a time.
  static Future<bool> composeToAll(
    SosPayload payload,
    List<SmsRecipient> recipients,
  ) =>
      recipients.isEmpty
          ? Future.value(false)
          : _open(recipients, payload.toSmsBody());

  static Future<bool> _open(List<SmsRecipient> recipients, String body) async {
    // Android: an explicit SENDTO intent through MainActivity.composeSms,
    // which does not depend on url_launcher resolving an `sms:` URI (the
    // "Could not launch sms:" failure) and passes the body as an extra too.
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        final opened = await _channel.invokeMethod<bool>('compose', {
          'numbers': [for (final r in recipients) r.dialable],
          'body': body,
        });
        if (opened == true) return true;
      } catch (e) {
        debugPrint('SOS SMS intent failed, trying the URI: $e');
      }
    }

    final uri = buildUri(recipients, body, ios: defaultTargetPlatform == TargetPlatform.iOS);
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('SOS SMS fallback unavailable: $e');
      return false;
    }
  }
}
