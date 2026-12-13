import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:phosphor_flutter/phosphor_flutter.dart';

import 'package:monticello_villas_app/core/theme/app_icons.dart';
import 'package:monticello_villas_app/core/theme/app_theme.dart';
import 'package:monticello_villas_app/features/auth/widgets/auth_controls.dart';

// ── WHY THESE REPLACED THE SEARCHABLE DROPDOWNS ──────────────────────────────
//
// Phase, Block and Lot were text fields that unfolded a 160pt list INSIDE the
// registration form's scroll view. Two scrollables nested on one axis, and the
// outer one had `keyboardDismissBehavior: onDrag` — which listens to scroll
// notifications bubbling up from its descendants too. So the first drag on the
// option list counted as dragging the FORM: the field lost focus, the list
// collapsed under the finger, and nobody could scroll past the first few lots.
// Phase 3 Block 1 has 106 of them. Each field now opens a bottom sheet whose
// grid is the ONLY scrollable in it.
//
// ── ONE CONTROL FOR ALL THREE ────────────────────────────────────────────────
// Phase was a row of four pill tiles and Block / Lot were two text capsules
// below it: two shapes, two radii, two type treatments for three answers to
// the same question. Then they became three identical outlined capsules, each
// with its own floating label, sitting in a row with 10pt gaps.
//
// ── AND NOW ONE CONTROL, LITERALLY (2026-12-13) ──────────────────────────────
// Three capsules in a row was three objects where the resident is giving ONE
// answer: an address. The gaps and the three separate outlines were the only
// thing on the form drawing attention to a division the resident does not care
// about, and each capsule's floating label had to animate out of the way of
// its own value — so a filled row showed three labels in three places at two
// different sizes, and a half-filled one showed them at both.
//
// [PropertySelectorGroup] is a single panel — one outline, one radius, one
// fill — divided by two hairlines into three segments, read left to right the
// way the address is said aloud. Each segment states its name ONCE, above,
// permanently, in the same place whether it is empty or filled; the answer
// sits under it at [AppFontSize.title], the largest thing in the group,
// because the answer is what the resident came to give and what they check
// before they submit.
//
// What that buys, concretely:
//   * the labels stop moving — nothing animates on selection but the value
//     and the segment's own state colour;
//   * the three answers sit on one baseline, so "Phase 3 Block 1 Lot 42"
//     reads as an address rather than as three filled-in fields;
//   * the segment waiting for input is TINTED (see `_Segment`), which turns
//     "which of these do I do next" from something to work out into
//     something to look at;
//   * ~20pt of width that was gaps and duplicate borders goes back to the
//     numbers, which is what decides whether Lot 111 fits on a 360pt phone.

/// The whole "Property" control: Phase, Block and Lot as three segments of one
/// panel, each opening a sheet of real numbers.
///
/// Dependent by design — Block needs a Phase, Lot needs a Block — and the
/// control says so without a word of instruction: a segment with nothing to
/// offer yet is dimmed and carries no chevron, the next one to fill is tinted,
/// and the ones already answered are plain. Tapping a dimmed segment still
/// answers, with the sentence its `disabledHint` gives.
class PropertySelectorGroup extends StatelessWidget {
  const PropertySelectorGroup({
    super.key,
    required this.phase,
    required this.block,
    required this.lot,
    required this.phases,
    required this.blocks,
    required this.lots,
    required this.onPhaseChanged,
    required this.onBlockChanged,
    required this.onLotChanged,
    this.enabled = true,
  });

  final String? phase;
  final String? block;
  final String? lot;

  /// Real numbers only, in order — the gaps in the site-plan schedule are
  /// simply absent, never shown as disabled tiles.
  final List<String> phases;
  final List<String> blocks;
  final List<String> lots;

  final ValueChanged<String> onPhaseChanged;
  final ValueChanged<String> onBlockChanged;
  final ValueChanged<String> onLotChanged;

  /// False while the form is submitting: the panel stops answering.
  final bool enabled;

  /// The panel's height. Fixed, and fixed for the same reason the capsules
  /// were: nothing below the control may move when a number lands in it.
  static const double height = _Segment.verticalPadding * 2 +
      _Segment.labelBox +
      _Segment.labelGap +
      _Segment.valueBox;

  @override
  Widget build(BuildContext context) {
    // Which segment is next. The FIRST one that is open and still empty — not
    // merely "the first empty one", or a resident going back to change their
    // Phase would see Lot highlighted while Block sat empty.
    final int awaiting;
    if (phase == null) {
      awaiting = 0;
    } else if (block == null) {
      awaiting = 1;
    } else if (lot == null) {
      awaiting = 2;
    } else {
      awaiting = -1; // all three answered; nothing is highlighted
    }

    return SizedBox(
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AuthTokens.fill,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: AuthTokens.border),
        ),
        child: ClipRRect(
          // The segments paint their tint and their press state edge to edge,
          // so they have to be clipped to the panel's corners — otherwise a
          // tinted first segment squares off the two left-hand ones.
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: PropertyNumberField(
                  label: 'Phase',
                  options: phases,
                  value: phase,
                  enabled: enabled,
                  awaiting: awaiting == 0,
                  disabledHint: 'No phases are available.',
                  onChanged: onPhaseChanged,
                ),
              ),
              const _SegmentDivider(),
              Expanded(
                child: PropertyNumberField(
                  label: 'Block',
                  options: blocks,
                  value: block,
                  enabled: enabled,
                  awaiting: awaiting == 1,
                  disabledHint: 'Choose a phase first.',
                  onChanged: onBlockChanged,
                ),
              ),
              const _SegmentDivider(),
              Expanded(
                child: PropertyNumberField(
                  label: 'Lot',
                  options: lots,
                  value: lot,
                  enabled: enabled,
                  awaiting: awaiting == 2,
                  disabledHint: 'Choose a block first.',
                  onChanged: onLotChanged,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The hairline between two segments.
///
/// Inset top and bottom rather than run full height: a rule that touches the
/// panel's own border reads as the panel being three boxes after all, which is
/// what the group exists to stop. Pulled in by 10pt it reads as a division
/// inside one object.
class _SegmentDivider extends StatelessWidget {
  const _SegmentDivider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Container(width: 1, color: AuthTokens.border),
    );
  }
}

/// One segment of [PropertySelectorGroup]: the name above, the choice below,
/// and a sheet of real numbers behind it.
class PropertyNumberField extends StatelessWidget {
  const PropertyNumberField({
    super.key,
    required this.label,
    required this.options,
    required this.value,
    required this.onChanged,
    required this.disabledHint,
    this.enabled = true,
    this.awaiting = false,
  });

  /// "Phase", "Block" or "Lot".
  final String label;

  /// Real numbers only, in order.
  final List<String> options;
  final String? value;
  final ValueChanged<String> onChanged;

  /// Said when the segment is tapped while [options] is empty — "Choose a
  /// phase first." A tap on a control that cannot open answers with this
  /// rather than with nothing.
  final String disabledHint;
  final bool enabled;

  /// This is the segment the resident should fill next: it takes a brand tint
  /// and a brand label. At most one segment in a group has it.
  final bool awaiting;

  /// The control's height — the group's, since a segment fills it.
  static const double height = PropertySelectorGroup.height;

  bool get _available => enabled && options.isNotEmpty;

  Future<void> _open(BuildContext context) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final picked = await showNumberPickerSheet(
      context: context,
      title: label,
      options: options,
      selected: value,
    );
    if (picked != null && picked != value) onChanged(picked);
  }

  void _explainUnavailable(BuildContext context) {
    HapticFeedback.lightImpact();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.sm)),
        content: Text(
          disabledHint,
          style: sfPro(
              fontSize: AppFontSize.body,
              fontWeight: FontWeight.w600,
              color: Colors.white),
        ),
      ));
  }

  @override
  Widget build(BuildContext context) {
    return _Segment(
      label: label,
      value: value,
      available: _available,
      awaiting: awaiting && _available,
      semanticLabel: value != null
          ? '$label $value. Change'
          : _available
              ? 'Choose $label'
              : '$label. $disabledHint',
      // Waiting on the choice before it: still tappable, to say why.
      // While the form is submitting: silent.
      onTap: _available
          ? () => _open(context)
          : enabled
              ? () => _explainUnavailable(context)
              : null,
    );
  }
}

/// The segment's surface and type. Split out from [PropertyNumberField] so the
/// geometry constants sit next to the layout that spends them.
class _Segment extends StatefulWidget {
  const _Segment({
    required this.label,
    required this.value,
    required this.available,
    required this.awaiting,
    required this.semanticLabel,
    required this.onTap,
  });

  final String label;
  final String? value;
  final bool available;
  final bool awaiting;
  final String semanticLabel;
  final VoidCallback? onTap;

  static const double verticalPadding = 11;

  /// The label's line box: [AppFontSize.micro] at 1.2.
  static const double labelBox = AppFontSize.micro * 1.2;

  static const double labelGap = 5;

  /// The value's line box: [AppFontSize.title] at 1.15. The placeholder dash
  /// and a real number share it, so an empty segment is exactly as tall as a
  /// filled one — which is the whole reason [PropertySelectorGroup.height] can
  /// be a constant.
  static const double valueBox = AppFontSize.title * 1.15;

  /// What an unanswered segment shows. An EM DASH, not "Select" and not an
  /// empty space: it holds the value's line visibly open, so the group reads
  /// as three slots of which two are still blank rather than as a control that
  /// has lost its bottom half.
  static const String emptyMark = '—';

  @override
  State<_Segment> createState() => _SegmentState();
}

class _SegmentState extends State<_Segment> {
  bool _pressed = false;

  void _set(bool v) {
    if (_pressed != v) setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    final chosen = widget.value != null;
    final awaiting = widget.awaiting;

    // ── STATE IS DRAWN TWO WAYS, NOT ONE ─────────────────────────────────
    // The tint says "next" and the label's ink says it again, so the cue
    // survives for someone who cannot tell emerald from slate. "Answered" is
    // carried by the value's own weight, independently of both.
    final Color fill = _pressed
        ? const Color(0xFFF1F5F9)
        : awaiting
            ? AuthTokens.brand.withValues(alpha: 0.07)
            : const Color(0x00000000);

    final Color labelColor = !widget.available
        ? AppColors.textDisabled
        : awaiting
            ? AuthTokens.brand
            : AppColors.textMuted;

    final Color valueColor = !chosen
        ? (widget.available ? AppColors.textMuted : AppColors.textDisabled)
        : AppColors.textPrimary;

    return Semantics(
      button: true,
      enabled: widget.available,
      label: widget.semanticLabel,
      excludeSemantics: true,
      onTap: widget.onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.onTap != null ? (_) => _set(true) : null,
        onTapUp: widget.onTap != null ? (_) => _set(false) : null,
        onTapCancel: widget.onTap != null ? () => _set(false) : null,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: AuthTokens.transition,
          curve: Curves.easeOut,
          color: fill,
          // ── THE ACTIVE EDGE ──────────────────────────────────────────
          // The segment waiting for an answer carries a 2pt brand rule on
          // its bottom edge. The 7% wash alone was too quiet to do this
          // job: over a white panel it composites to about #F2F8F6, a
          // difference of roughly 3% luminance, which is visible when you
          // are told to look for it and invisible when you are filling in
          // a form. The rule is a solid brand line, so "this one next"
          // survives a glance, a bright room and a cheap screen.
          //
          // It sits INSIDE the panel on one segment's edge, so the
          // panel's own outline is untouched: the group is still one
          // object with one border, with a marker on the part of it that
          // is live. (The same decision is made the same way on the
          // resident-type rows, where the live edge is the leading one
          // because those rows stack.)
          foregroundDecoration: awaiting
              ? const BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: AuthTokens.brand, width: 2),
                  ),
                )
              : null,
          padding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: _Segment.verticalPadding,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: _Segment.labelBox,
                child: Text(
                  widget.label.toUpperCase(),
                  maxLines: 1,
                  // Caps at the scale's floor with open tracking: it is a
                  // field name, and at this size caps are what stop it
                  // reading as part of the answer below it.
                  style: sfPro(
                    fontSize: AppFontSize.micro,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.7,
                    height: 1.2,
                    color: labelColor,
                  ),
                ),
              ),
              const SizedBox(height: _Segment.labelGap),
              SizedBox(
                height: _Segment.valueBox,
                child: Row(
                  children: [
                    // The value takes the room and the caret is PINNED to the
                    // segment's trailing edge, rather than following the end
                    // of the value. Three carets at three different distances
                    // from the left — because "3", "12" and "111" are three
                    // different widths — were the one thing still making the
                    // panel look assembled rather than drawn. Pinned, they
                    // form a column, and each segment reads as the dropdown
                    // trigger it is: name, answer, caret.
                    Expanded(
                      child: Text(
                        widget.value ?? _Segment.emptyMark,
                        maxLines: 1,
                        overflow: TextOverflow.fade,
                        softWrap: false,
                        style: sfPro(
                          fontSize: AppFontSize.title,
                          fontWeight:
                              chosen ? FontWeight.w800 : FontWeight.w500,
                          height: 1.15,
                          letterSpacing: -0.4,
                          color: valueColor,
                        ),
                      ),
                    ),
                    if (widget.available)
                      Icon(
                        AppIcons.chevronDown,
                        size: 12,
                        color:
                            awaiting ? AuthTokens.brand : AppColors.textMuted,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A sheet of number tiles. Resolves to the tapped value, or null if the
/// sheet was dismissed.
Future<String?> showNumberPickerSheet({
  required BuildContext context,
  required String title,
  required List<String> options,
  String? selected,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _NumberPickerSheet(
      title: title,
      options: options,
      selected: selected,
    ),
  );
}

class _NumberPickerSheet extends StatefulWidget {
  const _NumberPickerSheet({
    required this.title,
    required this.options,
    required this.selected,
  });

  final String title;
  final List<String> options;
  final String? selected;

  @override
  State<_NumberPickerSheet> createState() => _NumberPickerSheetState();
}

/// How the number grid in the picker sheet is sized.
///
/// Its own class so the rule can be checked without pumping a modal route:
/// the thing worth testing is the arithmetic, and the arithmetic has two
/// jobs that pull against each other — keep the numbers close enough to scan
/// as a block, and keep every tile big enough to hit.
class NumberPickerGridMetrics {
  NumberPickerGridMetrics._();

  /// What a tile should be about, across. Columns are chosen to land near it.
  static const double tileTarget = 56;

  /// What a tile may never go under, across. Below this a thumb starts
  /// missing, and a resident picking Lot 112 from 1,444 taps a lot.
  static const double tileMinWidth = 44;

  static const int columnsMin = 5;
  static const int columnsMax = 7;

  /// Material's minimum target, and the axis a thumb is least accurate on
  /// while the list is scrolling.
  static const double tileHeight = 48;

  static const double gap = 6;
  static const double sideMargin = 20;

  /// Columns that fit [width], each at least [tileMinWidth] across.
  static int columnsFor(double width) {
    final usable = width - sideMargin * 2;
    if (usable <= 0) return columnsMin;
    var n = ((usable + gap) / (tileTarget + gap)).round();
    n = n.clamp(columnsMin, columnsMax);
    // Narrow phones: drop columns until the tiles can actually be hit.
    while (n > columnsMin && (usable - gap * (n - 1)) / n < tileMinWidth) {
      n--;
    }
    return n;
  }
}

class _NumberPickerSheetState extends State<_NumberPickerSheet> {
  // ── THE GRID WAS FIVE COLUMNS, FIXED, AND TOO AIRY ──────────────────────
  // Five columns with 8pt gaps inside 20pt margins makes each tile about
  // 64 x 48 on a 390pt phone. A tile that size holding "7" is mostly empty
  // space, and the whole sheet reads as a sparse scatter of numbers rather
  // than a block of them — which is the opposite of what it is for, since
  // the resident is scanning for one value among dozens and the eye does
  // that best when the targets are close together.
  //
  // So the columns are computed from the width instead of fixed, each tile
  // kept near [_tileTarget] wide: 6 columns on a 390pt phone (~53pt), 7 on a
  // 430pt one, and still 5 on a 320pt one, where 6 would push the tiles under
  // the 44pt that can be hit reliably. The gap comes down to 6 with them, so
  // the numbers group rather than float.
  //
  // Height stays 48: that is Material's minimum target and the axis a thumb
  // is least accurate on when scrolling.
  static const double _tileHeight = NumberPickerGridMetrics.tileHeight;
  static const double _gap = NumberPickerGridMetrics.gap;
  static const double _sideMargin = NumberPickerGridMetrics.sideMargin;

  /// Set once the sheet knows how wide it is, before the first paint.
  int _columns = NumberPickerGridMetrics.columnsMin;

  /// Past this many options the sheet offers a "jump to" field. Blocks never
  /// reach it (Phase 2 has twenty); most lot lists do.
  static const int _searchThreshold = 30;

  final _searchCtrl = TextEditingController();
  ScrollController? _scroll;
  String _query = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Here rather than initState, because the column count depends on the
    // width and MediaQuery is not available that early — and the initial
    // scroll offset is measured in ROWS, so it cannot be computed until the
    // columns are known. Guarded, since this runs again on a metrics change.
    if (_scroll != null) return;
    _columns =
        NumberPickerGridMetrics.columnsFor(MediaQuery.of(context).size.width);
    // Opens with the current choice in view rather than at Lot 1, so
    // changing Lot 87 to 88 is one tap, not a scroll.
    final index = widget.selected == null
        ? -1
        : widget.options.indexOf(widget.selected!);
    final row = index < 0 ? 0 : index ~/ _columns;
    _scroll = ScrollController(
      initialScrollOffset: row <= 1 ? 0 : (row - 1) * (_tileHeight + _gap),
    );
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _scroll?.dispose();
    super.dispose();
  }

  List<String> get _visible => _query.isEmpty
      ? widget.options
      : widget.options.where((o) => o.startsWith(_query)).toList();

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final visible = _visible;
    final showSearch = widget.options.length > _searchThreshold;

    return Padding(
      // Lifts the sheet above the keyboard while the jump field is in use.
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: media.size.height * 0.72),
        child: Container(
          decoration: const BoxDecoration(
            color: AppColors.background,
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(AppRadius.xl),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 10),
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AuthTokens.checkboxBorder,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    // Flexible rather than natural width: the count on
                    // the right must not be pushed off the sheet at a large
                    // system text size.
                    Flexible(
                      child: Text(
                        'Choose ${widget.title}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        // sfPro, not displayFont. The display face belongs
                        // to the single largest heading on a screen — the
                        // "Create your account" at 24pt — and its own token
                        // says that anything reaching for it on a screen full
                        // of 14pt text is using the wrong one. A 17pt sheet
                        // title is one of those: every other sheet title in
                        // the app is set in the body face, and this was the
                        // only one that was not.
                        style: sfPro(
                          fontSize: AppFontSize.headline,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textPrimary,
                          letterSpacing: -0.3,
                        ),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${widget.options.length} '
                      '${widget.title.toLowerCase()}${widget.options.length == 1 ? '' : 's'}',
                      style: sfPro(
                          fontSize: AppFontSize.caption,
                          color: AppColors.textMuted),
                    ),
                  ],
                ),
              ),
              if (showSearch)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                  child: AuthField(
                    controller: _searchCtrl,
                    label: 'Jump to ${widget.title.toLowerCase()}',
                    hint: 'Type a number',
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    textInputAction: TextInputAction.done,
                    onChanged: (v) => setState(() => _query = v.trim()),
                    onSubmitted: (_) {
                      // An exact match is a choice; Enter on "45" picks Lot 45.
                      if (widget.options.contains(_query)) {
                        Navigator.of(context).pop(_query);
                      }
                    },
                  ),
                ),
              const SizedBox(height: 14),
              Flexible(
                child: visible.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                        child: Text(
                          'No ${widget.title.toLowerCase()} $_query here. '
                          'The site plan skips some numbers.',
                          textAlign: TextAlign.center,
                          style: sfPro(
                              fontSize: AppFontSize.footnote,
                              color: AppColors.textMuted),
                        ),
                      )
                    : GridView.builder(
                        controller: _scroll,
                        padding: EdgeInsets.fromLTRB(_sideMargin, 0,
                            _sideMargin, 20 + media.padding.bottom),
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        // Not const: the column count is measured, not fixed.
                        gridDelegate:
                            SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: _columns,
                          mainAxisSpacing: _gap,
                          crossAxisSpacing: _gap,
                          mainAxisExtent: _tileHeight,
                        ),
                        itemCount: visible.length,
                        itemBuilder: (context, i) {
                          final option = visible[i];
                          return _ChoiceTile(
                            label: option,
                            semanticLabel: '${widget.title} $option',
                            selected: option == widget.selected,
                            height: _tileHeight,
                            radius: AppRadius.sm,
                            fontSize: AppFontSize.callout,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              Navigator.of(context).pop(option);
                            },
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One pressable choice in the sheet's grid.
class _ChoiceTile extends StatefulWidget {
  const _ChoiceTile({
    required this.label,
    required this.semanticLabel,
    required this.selected,
    required this.onTap,
    required this.height,
    required this.radius,
    required this.fontSize,
  });

  final String label;
  final String semanticLabel;
  final bool selected;
  final VoidCallback onTap;
  final double height;
  final double radius;
  final double fontSize;

  @override
  State<_ChoiceTile> createState() => _ChoiceTileState();
}

class _ChoiceTileState extends State<_ChoiceTile> {
  bool _pressed = false;

  void _setPressed(bool v) {
    if (_pressed != v) setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    return Semantics(
      button: true,
      inMutuallyExclusiveGroup: true,
      checked: selected,
      label: widget.semanticLabel,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _setPressed(true),
        onTapUp: (_) => _setPressed(false),
        onTapCancel: () => _setPressed(false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? 0.96 : 1,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            height: widget.height,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              // Selected is a FILL, not just an outline: in a grid of fifty
              // white tiles the chosen one has to be findable at a glance.
              color: selected
                  ? AuthTokens.brand
                  : _pressed
                      ? const Color(0xFFF1F5F9)
                      : AuthTokens.fill,
              borderRadius: BorderRadius.circular(widget.radius),
            ),
            foregroundDecoration: BoxDecoration(
              borderRadius: BorderRadius.circular(widget.radius),
              border: Border.all(
                color: selected ? AuthTokens.brand : AuthTokens.border,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected) ...[
                  const Icon(PhosphorIconsBold.check,
                      size: 13, color: AuthTokens.onBrand),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.fade,
                    softWrap: false,
                    style: sfPro(
                      fontSize: widget.fontSize,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: selected
                          ? AuthTokens.onBrand
                          : AppColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
