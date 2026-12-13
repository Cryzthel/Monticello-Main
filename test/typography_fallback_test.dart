import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:monticello_villas_app/core/theme/app_theme.dart';

/// Guards the app's typography: the face it renders in, the chain behind it,
/// and the scale its sizes come from.
///
/// ── WHAT THIS FILE USED TO GUARD, AND WHY IT CHANGED ──────────────────────
/// The body face used to be a Google font fetched at runtime
/// (`GoogleFonts.nunitoSans()`, and Urbanist before that). Nothing bundled it,
/// so on an offline or throttled device the family never registered, and a
/// TextStyle naming ONLY that family gave the engine no metrics to lay out
/// against: panels and borders painted, their text rendered as nothing. These
/// tests pinned down the mitigation — a fallback family that is guaranteed
/// present.
///
/// Geist is bundled now (`fonts:` in pubspec.yaml), so the failure mode is
/// gone rather than mitigated, and there is no asynchronous font load to drain
/// an error from. What is worth pinning has moved with it: that every style
/// the app builds actually NAMES the bundled family (a style that silently
/// forgets it renders in Roboto, beside screens that do not), that the chain
/// behind it is still there for the glyphs Geist does not carry, and that the
/// nine-step scale is the only source of font sizes in lib/.
void main() {
  group('the bundled body face', () {
    test('sfPro names Geist, first', () {
      final style = sfPro(fontSize: AppFontSize.body);
      expect(style.fontFamily, kBodyFontFamily);
      expect(kBodyFontFamily, 'Geist');
    });

    test('and names a resolvable fallback behind it', () {
      final style = sfPro(fontSize: AppFontSize.body);
      expect(style.fontFamilyFallback, isNotNull);
      expect(style.fontFamilyFallback, contains('sans-serif'));
    });

    test('a caller cannot smuggle another family in through textStyle', () {
      // The trap this closes: `sfPro(textStyle: someOtherStyle)` is how a
      // screen takes a colour or a weight from an existing style — and it is
      // also how that style's font family would have come along with it.
      final style = sfPro(
        fontSize: AppFontSize.body,
        textStyle: const TextStyle(fontFamily: 'Comic Sans MS'),
      );
      expect(style.fontFamily, kBodyFontFamily);
    });

    test('carries through the caller’s own properties', () {
      const color = Color(0xFF63E6BE);
      final style = sfPro(
          fontSize: AppFontSize.title, fontWeight: FontWeight.w700, color: color);

      expect(style.fontSize, AppFontSize.title);
      expect(style.fontWeight, FontWeight.w700);
      expect(style.color, color);
    });

    test('the Material text theme is Geist too, with the same fallback', () {
      // Everything nobody styled by hand — a dialog's body, a picker's day
      // numbers, a TextField's counter — renders through these.
      final theme = AppTheme.darkTheme;
      for (final style in [
        theme.textTheme.bodySmall,
        theme.textTheme.bodyMedium,
        theme.textTheme.bodyLarge,
        theme.textTheme.titleMedium,
        theme.textTheme.titleLarge,
        theme.textTheme.labelLarge,
      ]) {
        expect(style?.fontFamily, kBodyFontFamily);
        expect(style?.fontFamilyFallback, contains('sans-serif'));
      }
    });

    testWidgets('text laid out with sfPro occupies real space',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Text(
                'Account Pending Verification',
                style: sfPro(
                    fontSize: AppFontSize.title, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
      );

      // The regression signature was text collapsing to nothing inside an
      // otherwise correctly-sized card.
      final size = tester.getSize(find.byType(Text));
      expect(size.width, greaterThan(0));
      expect(size.height, greaterThan(0));
    });
  });

  group('the type scale is the only source of sizes', () {
    /// The two places a glyph is sized to the SHAPE around it rather than
    /// ranked against other text, and is therefore allowed off the scale: the
    /// SOS countdown numeral inside its 132pt ring, and the initials inside
    /// the edit-profile avatar disc. Both are commented as such at the call
    /// site. Anything else is a size somebody typed instead of choosing a
    /// rank.
    const allowed = <String, Set<String>>{
      'lib/features/panic_button/widgets/sos_countdown_sheet.dart': {'54'},
      'lib/features/profile/screens/edit_profile_screen.dart': {'36'},
    };

    test('no literal font size is set anywhere in lib/', () {
      // Matches both ways a size is written in this codebase: `fontSize:` on a
      // TextStyle, and the `size:` argument of the private `_t()` / `_sf()`
      // style helpers eleven screens declare for themselves.
      final fontSize = RegExp(r'fontSize:\s*(\d+(?:\.\d+)?)\b');
      final helperCall = RegExp(r'\b(?:_t|_sf)\(');
      final helperSize = RegExp(r'\bsize:\s*(\d+(?:\.\d+)?)\b');

      final offenders = <String>[];

      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final path = entity.path.replaceAll(r'\', '/');
        final source = entity.readAsStringSync();
        final exempt = allowed[path] ?? const <String>{};

        for (final m in fontSize.allMatches(source)) {
          if (!exempt.contains(m.group(1))) {
            offenders.add('$path: fontSize: ${m.group(1)}');
          }
        }

        // Only `size:` INSIDE a helper call: `size:` is also Icon's parameter
        // and several painters', and those are real dimensions.
        for (final call in helperCall.allMatches(source)) {
          var i = call.end;
          var depth = 1;
          while (i < source.length && depth > 0) {
            if (source[i] == '(') {
              depth++;
            } else if (source[i] == ')') {
              depth--;
            }
            i++;
          }
          for (final m in helperSize.allMatches(source.substring(call.end, i))) {
            if (!exempt.contains(m.group(1))) {
              offenders.add('$path: size: ${m.group(1)}');
            }
          }
        }
      }

      expect(
        offenders,
        isEmpty,
        reason: 'Use a step of AppFontSize rather than a number. '
            'Twenty-three different literal sizes — six of them half-steps — '
            'is what this scale replaced.\n${offenders.join('\n')}',
      );
    });

    test('the scale is nine steps, ascending, with no half-points', () {
      const steps = <double>[
        AppFontSize.micro,
        AppFontSize.caption,
        AppFontSize.footnote,
        AppFontSize.body,
        AppFontSize.callout,
        AppFontSize.headline,
        AppFontSize.title,
        AppFontSize.display,
        AppFontSize.hero,
      ];
      expect(steps, hasLength(9));
      for (var i = 1; i < steps.length; i++) {
        expect(steps[i], greaterThan(steps[i - 1]));
      }
      for (final step in steps) {
        expect(step, step.roundToDouble(),
            reason: 'a half-point step is a difference nobody can see');
      }
      // The floor. Below this, text on a phone in daylight is decoration.
      expect(steps.first, greaterThanOrEqualTo(11));
    });

    test('the named styles are all steps of the scale', () {
      // Not `const`: a const Set<double> is rejected outright, because
      // doubles have no primitive equality. A set because what is being
      // asked here is membership.
      final steps = <double>{
        AppFontSize.micro,
        AppFontSize.caption,
        AppFontSize.footnote,
        AppFontSize.body,
        AppFontSize.callout,
        AppFontSize.headline,
        AppFontSize.title,
        AppFontSize.display,
        AppFontSize.hero,
      };
      for (final style in [
        AppText.display,
        AppText.headline,
        AppText.title,
        AppText.subtitle,
        AppText.body,
        AppText.bodyStrong,
        AppText.caption,
        AppText.overline,
        AppText.button,
      ]) {
        expect(steps, contains(style.fontSize));
      }
    });
  });
}
