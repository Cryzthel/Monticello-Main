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

  group('the token reaches a development build', () {
    // ── THE FOUR-ROUND BUG ──────────────────────────────────────
    //
    // The Mapbox token is build-time: String.fromEnvironment, baked in at
    // compile time, reachable only through --dart-define-from-file.
    // scripts/deploy-apk.sh and codemagic.yaml passed it. Nothing else did
    // — not the README, which said plain `flutter run`, and not an IDE
    // configuration, because there was none.
    //
    // So every build made at a desk had an empty token, setAccessToken('')
    // succeeded silently, and the maps never drew. The app looked broken
    // four separate times and was correct every time.
    const flag = '--dart-define-from-file=dart_defines.json';

    test('the README tells you to pass the flag', () {
      final readme = File('README.md').readAsStringSync();
      final run = RegExp(r'flutter run[^\n]*').firstMatch(readme)?.group(0);
      expect(run, isNotNull, reason: 'the README must show how to run it');
      expect(run, contains(flag),
          reason: 'a bare `flutter run` in the README is the instruction '
              'that produced a token-less build four times');
    });

    test('and every VS Code configuration passes it', () {
      final raw = File('.vscode/launch.json').readAsStringSync();
      // Strip // comments; launch.json is JSONC, which jsonDecode rejects.
      final stripped =
          raw.replaceAll(RegExp(r'^\s*//.*$', multiLine: true), '');
      final configs = (jsonDecode(stripped)
          as Map<String, dynamic>)['configurations'] as List<dynamic>;
      expect(configs, isNotEmpty);
      for (final c in configs.cast<Map<String, dynamic>>()) {
        final name = c['name'];
        final args = (c['toolArgs'] as List<dynamic>).cast<String>();
        expect(args, contains(flag),
            reason: 'configuration $name would launch without the token, '
                'which is the whole failure this file documents');
      }
    });
  });

  group('the Mapbox token never enters git', () {
    // The token now has two homes, and NEITHER is a tracked file:
    // dart_defines.json (the dart-define) and assets/secrets/mapbox_token.txt
    // (read at startup when the dart-define is absent). Both are gitignored.
    //
    // This matters more than the usual tidiness argument. GitHub push
    // protection blocked this exact token once before, and unpicking it cost
    // a filter-branch across 43 commits.

    test('the asset holding it is gitignored', () {
      final ignore = File('.gitignore').readAsStringSync();
      expect(ignore, contains('assets/secrets/mapbox_token.txt'));
      expect(ignore, contains('dart_defines.json'));
    });

    test('and no tracked file carries one', () {
      // `pk.` followed by a long run is the shape of a Mapbox public token.
      // 60+, not 20+. A real Mapbox public token is ~89 characters, while
      // `pk.your-public-mapbox-token` in dart_defines.example.json and the
      // fake in mapbox_token_resolve_test.dart are both under 45 — and
      // both SHOULD be committed. A threshold no placeholder can reach
      // keeps this test about real leaks instead of about spelling.
      final tokenish = RegExp(r'pk\.[A-Za-z0-9_-]{60,}');
      final roots = <String>['lib', 'test', 'android', 'ios', 'tool'];
      final offenders = <String>[];

      for (final root in roots) {
        final dir = Directory(root);
        if (!dir.existsSync()) continue;
        for (final entity in dir.listSync(recursive: true)) {
          if (entity is! File) continue;
          if (!RegExp(r'\.(dart|yaml|json|xml|plist|gradle|kts|txt)$')
              .hasMatch(entity.path)) {
            continue;
          }
          if (tokenish.hasMatch(entity.readAsStringSync())) {
            offenders.add(entity.path);
          }
        }
      }
      for (final f in const ['pubspec.yaml', 'README.md', 'firebase.json']) {
        if (File(f).existsSync() &&
            tokenish.hasMatch(File(f).readAsStringSync())) {
          offenders.add(f);
        }
      }

      final named = offenders.join(', ');
      expect(offenders, isEmpty,
          reason: 'these tracked files look like they contain a Mapbox '
              'token: $named');
    });

    test('and the example file still holds only a placeholder', () {
      // It is committed and SHOULD contain `pk.something` — that is what
      // tells whoever copies it what shape the value takes. What it must not
      // contain is a token long enough to be real.
      final example = File('dart_defines.example.json');
      expect(example.existsSync(), isTrue);
      final body = example.readAsStringSync();
      expect(body, contains('pk.'));
      expect(body, isNot(matches(r'pk\.[A-Za-z0-9_-]{60,}')));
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
