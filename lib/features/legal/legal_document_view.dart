import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:monticello_villas_app/core/theme/app_theme.dart';
import 'package:monticello_villas_app/core/widgets/page_title_bar.dart';
import 'package:monticello_villas_app/features/legal/legal_content.dart';

/// One legal document laid out for reading on a phone: the "Last Updated"
/// date, then the clauses as plain running text — a heading, its paragraphs,
/// air, the next heading.
///
/// ── NO BOXES, NO BADGES, NO WELCOME ───────────────────────────────────────
/// Every clause used to sit in its own outlined card, and the document opened
/// with a tinted panel carrying a shield mark and a "Please read carefully"
/// label over a welcome paragraph. All three are gone (2026-12-13, by
/// request), and what replaced them is nothing: spacing and weight.
///
/// The reason that reads better rather than merely plainer: a card is a
/// container, and a container says "this is a separate object you may consider
/// on its own". Twenty-odd of them in a row said it twenty-odd times about
/// clauses that are one continuous agreement, and each one spent 32pt of a
/// phone's width on padding and a hairline that carried no information. A
/// heading at [AppFontSize.headline] over body at [AppFontSize.callout]
/// separates the same clauses using the thing the eye reads anyway, and the
/// full measure goes back to the text.
///
/// ── IT DOES NOT NAME ITSELF, AND IT DOES NOT DATE ITSELF ─────────────────
/// The body drew the document's title and a "Last Updated: September 2, 2026"
/// line above the first clause. Both are gone (2026-12-13, by request), and
/// in both of the two places this is hosted something directly above had
/// already said it: the Settings reader puts the title in its own header bar,
/// and the sign-up sheet is headed "Terms & Privacy Policy". So a resident
/// opening the Terms read the words "Terms and Conditions" twice, eighty
/// pixels apart, before reaching a single clause.
///
/// The date was the quieter waste. It is metadata about the document, aimed
/// at someone comparing versions; a resident mid-registration is not that
/// person, and it sat between them and the terms they had to scroll to the
/// end of. `lastUpdated` stays in the model as the record of which text this
/// is — it is simply not printed on the way in.
///
/// Not scrollable by itself, so the Settings reader and the sign-up sheet
/// (which needs its own scroll controller for the read-to-the-end gate) can
/// both host it.
class LegalDocumentBody extends StatelessWidget {
  const LegalDocumentBody({
    super.key,
    required this.document,
  });

  final LegalDocument document;

  /// 15 / 1.65. The app's one piece of long-form reading, so it takes the
  /// scale's reading step rather than its default: [AppFontSize.body] is right
  /// for a row or a label glanced at once and too tight for forty consecutive
  /// paragraphs. The leading does most of the work now that no card is holding
  /// the clauses apart.
  static TextStyle get _bodyStyle => sfPro(
        fontSize: AppFontSize.callout,
        color: AppColors.textSecondary,
        height: 1.65,
      );

  /// Headings stay left-aligned: they are labels, and justifying a one-line
  /// heading does nothing but space it out. Body is left-aligned too
  /// (2026-10-29) — justification opened rivers of space between words.
  static const TextAlign bodyAlign = TextAlign.start;

  /// Between the last line of one clause and the next clause's heading.
  ///
  /// This is the number the cards used to stand in for, so it is the one that
  /// has to be right. 28 is twice the gap INSIDE a clause (14, between its own
  /// paragraphs), which is the proportion that makes a heading read as
  /// belonging to the text below it rather than floating between two blocks.
  static const double _sectionGap = 28;

  @override
  Widget build(BuildContext context) {
    final doc = document;
    // Straight into clause 1. There is no title here and no "Last Updated"
    // line: see the note on the class.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < doc.sections.length; i++) ...[
          if (i > 0) const SizedBox(height: _sectionGap),
          _Section(section: doc.sections[i], bodyStyle: _bodyStyle),
        ],
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.section, required this.bodyStyle});

  final LegalSection section;
  final TextStyle bodyStyle;

  /// Between a clause's own paragraphs, and between its heading and its first
  /// one. Half [LegalDocumentBody._sectionGap].
  static const double _blockGap = 14;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // "1. Acceptance of Terms" — the number is part of the heading's own
        // text, as the HOA wrote it. It is deliberately NOT lifted out into a
        // numbered chip beside the heading: that was the badge this pass
        // removed, and it turned a legal reference a resident can quote
        // ("clause 3") into decoration sitting outside the sentence.
        Text(
          section.heading,
          style: sfPro(
            fontSize: AppFontSize.headline,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.25,
            color: AppColors.textPrimary,
            height: 1.35,
          ),
        ),
        for (final block in section.blocks) ...[
          const SizedBox(height: _blockGap),
          if (block.bullets != null)
            _Bullets(items: block.bullets!, style: bodyStyle)
          else
            _Paragraph(text: block.text!, style: bodyStyle),
        ],
      ],
    );
  }
}

class _Bullets extends StatelessWidget {
  const _Bullets({required this.items, required this.style});

  final List<String> items;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < items.length; i++)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Centred on the first line: 15px text at 1.65 leading is a
                  // 24.75px line, so a 5px dot sits ~9.9px down.
                  //
                  // Slate, not emerald. The dots used to be the brand colour;
                  // with the cards gone there is nothing else tinted on the
                  // page, and twenty green dots down a policy were the
                  // loudest thing on a screen of grey text.
                  Container(
                    width: 5,
                    height: 5,
                    margin: const EdgeInsets.only(top: 9.9, right: 12),
                    decoration: const BoxDecoration(
                      color: AppColors.textMuted,
                      shape: BoxShape.circle,
                    ),
                  ),
                  Expanded(
                    child: Text(items[i],
                        style: style,
                        textAlign: LegalDocumentBody.bodyAlign),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// A paragraph; the privacy address inside it becomes a mailto link.
class _Paragraph extends StatefulWidget {
  const _Paragraph({required this.text, required this.style});

  final String text;
  final TextStyle style;

  @override
  State<_Paragraph> createState() => _ParagraphState();
}

class _ParagraphState extends State<_Paragraph> {
  TapGestureRecognizer? _mail;

  @override
  void dispose() {
    _mail?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final at = widget.text.indexOf(kPrivacyEmail);
    if (at < 0) {
      return Text(widget.text,
          style: widget.style, textAlign: LegalDocumentBody.bodyAlign);
    }

    _mail ??= TapGestureRecognizer()
      ..onTap = () => launchUrl(Uri(scheme: 'mailto', path: kPrivacyEmail));
    return Text.rich(
      textAlign: LegalDocumentBody.bodyAlign,
      TextSpan(
        style: widget.style,
        children: [
          TextSpan(text: widget.text.substring(0, at)),
          TextSpan(
            text: kPrivacyEmail,
            recognizer: _mail,
            style: const TextStyle(
              color: AppColors.accentPrimary,
              fontWeight: FontWeight.w600,
              decoration: TextDecoration.underline,
              decorationColor: AppColors.accentPrimary,
            ),
          ),
          TextSpan(text: widget.text.substring(at + kPrivacyEmail.length)),
        ],
      ),
    );
  }
}

/// The full-screen reader Settings opens for either document.
class LegalDocumentScreen extends StatelessWidget {
  const LegalDocumentScreen({super.key, required this.document});

  final LegalDocument document;

  @override
  Widget build(BuildContext context) {
    // Opaque white rather than the glass shell: long-form legal text stays
    // maximally readable.
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            // The app's shared title bar (as on Settings and History) rather
            // than a hand-built copy of it.
            PageTitleBar(title: document.title),
            const Divider(height: 1, color: AppColors.borderNeutral),
            Expanded(
              child: SingleChildScrollView(
                // 20pt side gutters rather than the app's 16: with the clause
                // cards gone nothing insets the text any more, and a 15px line
                // run edge to edge on a 390pt phone is past the measure that
                // stays comfortable to read.
                padding: EdgeInsets.fromLTRB(
                    20, 20, 20, MediaQuery.paddingOf(context).bottom + 48),
                child: LegalDocumentBody(document: document),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
