import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monticello_villas_app/features/incidents/widgets/location_selector_panel.dart';
import 'package:monticello_villas_app/features/property/data/subdivision_directory.dart';

/// The Phase/Block/Lot field: does a tap actually reach the form?
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// SharedPreferences, but it never answers. This is the whole point of the
  /// test: the recents store sits on a platform channel, and the selection
  /// used to be committed only AFTER that channel replied.
  void stallPreferences() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/shared_preferences'),
      (call) async {
        // Never completes.
        return await Completer<Map<String, Object>>().future;
      },
    );
  }

  void freePreferences() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/shared_preferences'),
      (call) async => call.method == 'getAll' ? <String, Object>{} : null,
    );
  }

  tearDown(freePreferences);

  testWidgets('a pick reaches the form even when the recents store stalls',
      (tester) async {
    stallPreferences();

    SubdivisionAddress? received;
    var calls = 0;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: LocationSearchField(
          address: null,
          onAddressChanged: (a) {
            received = a;
            calls++;
          },
        ),
      ),
    ));

    // Open the dropdown and type something the estate actually has.
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Phase 1');
    await tester.pump();

    final rows = find.byType(InkWell);
    expect(rows, findsWidgets,
        reason: 'typing a real phase should offer at least one lot');

    await tester.tap(rows.first, warnIfMissed: false);
    // ONE frame. Not a settle, not a delay: the commit must not be waiting
    // on anything, because the store it used to wait on never answers here.
    await tester.pump();

    expect(calls, greaterThan(0),
        reason: 'the form was never told about the selection');
    expect(received, isNotNull,
        reason: 'the tap produced no address while the store was stalled');

    // And the box shows what was picked, not an empty field.
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, isNotEmpty);
    expect(field.controller!.text, received!.label);
  });

  testWidgets('typing over a committed address un-commits it', (tester) async {
    freePreferences();

    SubdivisionAddress? received = _anyAddress();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: LocationSearchField(
          address: received,
          onAddressChanged: (a) => received = a,
        ),
      ),
    ));

    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Phase 2');
    await tester.pump();

    expect(received, isNull,
        reason: 'the form must not keep an address the box no longer shows');
  });
}

SubdivisionAddress _anyAddress() =>
    SubdivisionDirectory.search('Phase 1').first;
