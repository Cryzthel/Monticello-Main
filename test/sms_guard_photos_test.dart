import 'package:flutter_test/flutter_test.dart';

import 'package:monticello_villas_app/features/panic_button/services/sos_sms_recipients.dart';

/// The recipient mirror carries a guard's photo because the app cannot fetch
/// one: a resident may not read `users/{uid}`, and this screen exists for the
/// moment there is no connection at all. These are the rules for reading what
/// the portal wrote.
void main() {
  group('a mirrored guard photo', () {
    test('is kept when the portal sent one', () {
      final r = SmsRecipient.fromJson({
        'label': 'Officer Santos',
        'number': '09985986224',
        'uid': 'guard-1',
        'photoUrl': 'https://firebasestorage.googleapis.com/x.jpg?alt=media&v=7',
      });
      expect(r, isNotNull);
      expect(r!.uid, 'guard-1');
      expect(r.photoUrl, startsWith('https://'));
    });

    test('is absent for a line that is not a person', () {
      // "Main gate" is a handset on a desk. No account, so no face, and the
      // row falls back to initials — the common case, not a failure.
      final r = SmsRecipient.fromJson({'label': 'Main gate', 'number': '09512801347'});
      expect(r, isNotNull);
      expect(r!.uid, isNull);
      expect(r.photoUrl, isNull);
    });

    test('is refused when it is not an http URL', () {
      // Whatever arrives here is handed to Image.network. A `javascript:` or
      // `file:` value is not something to hand it, and a bad photo must never
      // cost the resident the number itself.
      for (final bad in ['javascript:alert(1)', 'file:///etc/passwd', '', 'data:image/png;base64,AAA']) {
        final r = SmsRecipient.fromJson({
          'label': 'Officer Cruz',
          'number': '09462215965',
          'photoUrl': bad,
        });
        expect(r, isNotNull, reason: 'the number survives a bad photo: $bad');
        expect(r!.photoUrl, isNull, reason: 'not drawable: $bad');
        expect(r.number, '09462215965');
      }
    });

    test('survives the round trip through the phone cache', () {
      // The list is cached in SharedPreferences as JSON, because the moment it
      // is needed is the moment there is no network to re-fetch it.
      const original = SmsRecipient(
        label: 'Officer Santos',
        number: '09985986224',
        uid: 'guard-1',
        photoUrl: 'https://example.com/a.jpg',
      );
      final back = SmsRecipient.fromJson(original.toJson());
      expect(back, isNotNull);
      expect(back!.label, original.label);
      expect(back.number, original.number);
      expect(back.uid, original.uid);
      expect(back.photoUrl, original.photoUrl);
    });

    test('and a recipient with no photo writes no empty keys', () {
      const plain = SmsRecipient(label: 'Main gate', number: '09512801347');
      expect(plain.toJson().containsKey('photoUrl'), isFalse);
      expect(plain.toJson().containsKey('uid'), isFalse);
    });
  });
}
