import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:monticello_villas_app/features/incidents/screens/report_incident_screen.dart';

/// Guards the two client-side limits that a release build cannot be trusted to
/// keep on its own: what the app is allowed to SAY in a log, and how much a
/// resident is allowed to WRITE into a report.
///
/// Both are the kind of rule that holds until someone writes one more line, so
/// they are pinned here rather than left to review.
void main() {
  group('release builds do not talk', () {
    // ── WHY THIS IS A TEST AND NOT A CODE REVIEW NOTE ────────────────────────
    //
    // main.dart reassigns `debugPrint` to a no-op under kReleaseMode, which
    // covers all 34 of today's call sites and every future one in a single
    // line. That is the right shape of fix, and it has exactly one blind spot:
    // `print` is a dart:core function, not a reassignable hook, so it is NOT
    // covered. One `print('token: $t')` would ship straight to logcat.
    //
    // `avoid_print` is now a warning in analysis_options.yaml, so the analyzer
    // catches that case first. This test is the second lock, because an
    // analyzer rule can be switched off in one line — as this one had been.

    test('main.dart still silences debugPrint in release', () {
      final source = File('lib/main.dart').readAsStringSync();
      expect(source, contains('kReleaseMode'));
      expect(
        source.replaceAll(RegExp(r'\s+'), ' '),
        contains('debugPrint = (String? message, {int? wrapWidth}) {}'),
        reason: 'the release log silencer is the only thing standing between '
            'a shipped APK and 34 lines of reconnaissance in logcat',
      );
    });

    test('and nothing in lib/ calls print directly', () {
      // `print` preceded by anything but an identifier char, a dot or a $, so
      // `debugPrint(`, `sprint(` and '$print' do not count as hits.
      final barePrint = RegExp(r'(^|[^A-Za-z0-9_.$])print\s*\(');
      final offenders = <String>[];

      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = entity.readAsStringSync();
        for (final line in const LineSplitter().convert(source).indexed) {
          if (barePrint.hasMatch(line.$2)) {
            offenders.add('${entity.path}:${line.$1 + 1}');
          }
        }
      }

      expect(offenders, isEmpty,
          reason: 'debugPrint is silenced in release builds; print is not, so '
              'these would reach logcat on a resident handset');
    });

    test('and the analyzer is set to catch the next one', () {
      final options = File('analysis_options.yaml').readAsStringSync();
      expect(options, isNot(contains('avoid_print: ignore')),
          reason: 'this was ignored once; the silencer in main.dart does not '
              'reach print, so the rule is load-bearing');
      expect(options, contains('avoid_print: warning'));
    });
  });

  group('the incident description is capped', () {
    // The submit path checked `isEmpty` and `length < 10` and no ceiling, and
    // the field is `maxLines: null`, so the only limit was Firestore's 1 MB
    // document. Every other free-text field the app writes already had one.

    test('at the figure the rest of the rules use for long free text', () {
      expect(kIncidentDescriptionMax, 1000);
    });

    test('and firestore.rules enforces the same number on create', () {
      // The client cap is a courtesy: it stops the typing instead of losing
      // the report at submit. The rule is the enforcement, because a cap that
      // lives only in the app is a cap only honest clients keep.
      final rules = File('firestore.rules').readAsStringSync();
      expect(
        rules,
        contains("request.resource.data.get('description', '').size() <= "
            '$kIncidentDescriptionMax'),
        reason: 'the client constant and the rule must not drift apart',
      );
    });

    test('and the field itself stops at it', () {
      final source =
          File('lib/features/incidents/screens/report_incident_screen.dart')
              .readAsStringSync();
      expect(source, contains('maxLength: kIncidentDescriptionMax'),
          reason: 'the description field must pass the constant, not a '
              'literal that can drift from the rule');
    });
  });
}
