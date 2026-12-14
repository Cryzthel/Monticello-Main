import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:monticello_villas_app/features/auth/widgets/verification_lock.dart';
import 'package:monticello_villas_app/features/panic_button/models/sos_payload.dart';
import 'package:monticello_villas_app/features/panic_button/services/panic_alert_service.dart';
import 'package:monticello_villas_app/features/panic_button/services/sos_alert_status.dart';
import 'package:monticello_villas_app/features/panic_button/services/sos_sms_recipients.dart';
import 'package:monticello_villas_app/features/panic_button/widgets/sos_countdown_sheet.dart';

/// The guard picker is new and has never been seen on a handset. These check
/// the thing a screenshot would have caught: that it fits.
///
/// A RenderFlex overflow does not throw in release — it paints a yellow-and-
/// black band and carries on — so nothing but a test like this will catch it
/// before a resident does, in the dark, during an emergency.
void main() {
  tearDown(() => SosSmsRecipients.debugSet(const []));

  /// The narrowest phone still worth supporting, and a long-name roster:
  /// a guard's full name with a rank is far longer than "Main gate".
  Future<void> openPicker(
    WidgetTester tester, {
    required Size size,
    required List<SmsRecipient> guards,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    SosSmsRecipients.debugSet(guards);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showSosCountdown(
                context,
                dispatcher: () async => SosDispatchReceipt(
                  outcome: SosDispatchOutcome.queued,
                  payload: SosPayload(
                    alertId: 'uid_1756300000000',
                    residentUid: 'uid',
                    residentName: 'Ana Cruz',
                    residentPhone: '',
                    propertyPhase: '1',
                    propertyBlock: '4',
                    propertyLot: '12',
                    propertyLabel: null,
                    capturedAt: DateTime(2026, 8, 27, 21, 5),
                    emergencyType: 'general',
                  ),
                ),
                statusStream: (_) => const Stream<SosAlertStatus>.empty(),
                verification: () => ResidentVerification.verified,
                offlineCheck: () async => true,
                singleComposer: (_, __) async => true,
                groupComposer: (_, __) async => true,
              ),
              child: const Text('SOS'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('SOS'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.tap(find.text('Send SMS Alert'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  testWidgets('the guard picker fits a narrow phone', (tester) async {
    await openPicker(
      tester,
      size: const Size(320, 568), // iPhone SE 1st gen, the narrowest in use
      guards: const [
        SmsRecipient(label: 'Main gate', number: '09512801347'),
        SmsRecipient(label: 'Back gate', number: '09078970640'),
      ],
    );
    expect(find.text('Text the guardhouse'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('and fits when every guard has a long name and a full roster',
      (tester) async {
    // Three is SosSmsRecipients.max, and these labels are as long as the
    // Admin portal's 60-character cap allows.
    await openPicker(
      tester,
      size: const Size(320, 568),
      guards: const [
        SmsRecipient(
          label: 'Senior Officer Bartolome Villanueva-Santiago',
          number: '+63 998 598 6224',
          photoUrl: 'https://example.com/a.jpg',
        ),
        SmsRecipient(
          label: 'Officer-in-Charge Maria Concepcion Dimaculangan',
          number: '+63 946 221 5965',
        ),
        SmsRecipient(
          label: 'Guardhouse Supervisor Reynaldo Macapagal',
          number: '+63 910 618 1660',
        ),
      ],
    );
    expect(find.text('Text the guardhouse'), findsOneWidget);
    expect(find.text('Select all'), findsOneWidget);
    expect(tester.takeException(), isNull,
        reason: 'a RenderFlex overflow would surface here');
  });
}
