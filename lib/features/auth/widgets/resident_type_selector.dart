import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:phosphor_flutter/phosphor_flutter.dart';

import 'package:monticello_villas_app/core/theme/app_theme.dart';
import 'package:monticello_villas_app/features/auth/widgets/auth_controls.dart';
import 'package:monticello_villas_app/features/settings/services/account_approval_service.dart';

/// Homeowner, tenant or family member, as stacked rows of one panel.
///
/// The rows come from [ResidentType.all], so a type added there appears here
/// with no change to this file beyond its sentence and its glyph.
///
/// ── IT WAS TWO TILES SIDE BY SIDE, AND THAT WAS THE PROBLEM ───────────────
/// Before this it was two cards in a row, each 56pt, each holding a radio, a
/// name and a three-word gloss ("Owns the unit"). Half a phone's width is
/// about 165pt, and after the radio and the padding that left ~120pt for the
/// description — which is why the descriptions were three words long, and why
/// they had to be an abbreviation of a sentence rather than the sentence.
/// "Owns the unit" is not something a person says; it is what fits.
///
/// Stacking them gives each option the full measure, so the gloss can be the
/// plain sentence that answers the question the resident is actually asking —
/// *which one am I?* — and it puts both options on a single left edge, where
/// comparing them is reading down rather than across.
///
/// ── ONE PANEL, LIKE THE PROPERTY CONTROL ──────────────────────────────────
/// Same outline, radius, fill and inner hairline as [PropertySelectorGroup]
/// directly above it. These two are the only controls on the step that are not
/// text fields, and drawing them as one family is what keeps the step from
/// reading as a pile of unrelated boxes. A choice among N options is ONE
/// control, so it gets one border.
///
/// ── STATE IS DRAWN THREE WAYS, NOT ONE ────────────────────────────────────
/// The selected row gets a 5% brand wash, a filled radio AND its name in brand
/// ink, so the selection still reads for someone who cannot tell emerald from
/// slate — or who is looking at a greyscale screenshot.
class ResidentTypeSelector extends StatelessWidget {
  const ResidentTypeSelector({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final bool enabled;

  /// What each option means, as a sentence rather than a label.
  ///
  /// Written in the second person and about the PROPERTY, not about the
  /// person: "You own this property" is checkable against something the
  /// resident knows for certain, where "Owner" asks them to classify
  /// themselves. It matters because this field decides what the HOA office
  /// verifies the claim against — a title for an owner, a lease for a tenant,
  /// and for a family member the word of whoever holds one of those — so a
  /// resident who picks the wrong one is sent back for the wrong document.
  ///
  /// The family sentence names the other two rather than the relationship,
  /// because "You live here with the owner or tenant" is answerable by someone
  /// who has just read those words directly above, where "You are a relative
  /// of the registered occupant" asks them to hold a definition in their head.
  static String _description(String type) {
    switch (type) {
      case ResidentType.homeowner:
        return 'You own this property';
      case ResidentType.tenant:
        return 'You rent or lease it from the owner';
      case ResidentType.family:
        return 'You live here with the owner or tenant';
      default:
        return '';
    }
  }

  /// A glyph per option, and the reason it earns its place here while the
  /// terms sheet's gavel did not: these two are a CHOICE, and the mark is what
  /// makes each row findable as its own thing at a glance rather than as the
  /// next line of the row above it.
  static IconData _icon(String type) {
    switch (type) {
      case ResidentType.homeowner:
        return PhosphorIconsFill.house;
      case ResidentType.tenant:
        return PhosphorIconsFill.key;
      case ResidentType.family:
        return PhosphorIconsFill.usersThree;
      default:
        return PhosphorIconsFill.user;
    }
  }

  @override
  Widget build(BuildContext context) {
    final types = ResidentType.all;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AuthTokens.fill,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AuthTokens.border),
      ),
      child: ClipRRect(
        // The selected row's wash runs edge to edge, so it has to be clipped
        // to the panel's corners.
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Column(
          children: [
            for (var i = 0; i < types.length; i++) ...[
              if (i > 0)
                // Inset to the content's left edge rather than run full width:
                // a rule that starts under the radio lines the rows up with
                // each other instead of cutting the panel in half.
                const Padding(
                  padding: EdgeInsets.only(left: 14),
                  child: Divider(
                      height: 1, thickness: 1, color: AuthTokens.border),
                ),
              _ResidentTypeRow(
                title: ResidentType.label(types[i]),
                description: _description(types[i]),
                icon: _icon(types[i]),
                selected: value == types[i],
                enabled: enabled,
                onTap: () {
                  if (value == types[i]) return;
                  HapticFeedback.selectionClick();
                  onChanged(types[i]);
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ResidentTypeRow extends StatefulWidget {
  const _ResidentTypeRow({
    required this.title,
    required this.description,
    required this.icon,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String title;
  final String description;
  final IconData icon;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  /// Comfortably past the 44pt touch minimum, and tall enough that the name
  /// and its sentence are not crowded against each other.
  static const double minHeight = 62;

  /// The brand rule on the chosen row's leading edge. Taken out of that row's
  /// leading padding, so choosing a row moves nothing inside it.
  static const double activeEdge = 3;

  @override
  State<_ResidentTypeRow> createState() => _ResidentTypeRowState();
}

class _ResidentTypeRowState extends State<_ResidentTypeRow> {
  bool _pressed = false;

  void _setPressed(bool v) {
    if (_pressed != v) setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    const duration = Duration(milliseconds: 180);

    return Semantics(
      button: true,
      inMutuallyExclusiveGroup: true,
      checked: selected,
      enabled: widget.enabled,
      label: '${widget.title}. ${widget.description}',
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.enabled ? (_) => _setPressed(true) : null,
        onTapUp: widget.enabled ? (_) => _setPressed(false) : null,
        onTapCancel: widget.enabled ? () => _setPressed(false) : null,
        onTap: widget.enabled ? widget.onTap : null,
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOut,
          constraints:
              const BoxConstraints(minHeight: _ResidentTypeRow.minHeight),
          // Fixed, and deliberately NOT reduced on the chosen row to make
          // room for the active edge: the edge paints inside this padding, in
          // the gutter, leaving 11pt between it and the radio. Taking the 3pt
          // out of the padding instead would slide every row's contents 3pt
          // left the moment it was chosen.
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          // No scale press here, unlike the sheet's choice tiles: a row inside
          // a bordered panel cannot shrink without lifting away from the
          // border it shares with its neighbour. The wash IS the press.
          color: selected
              ? AuthTokens.brand.withValues(alpha: _pressed ? 0.10 : 0.07)
              : _pressed
                  ? const Color(0xFFF1F5F9)
                  : const Color(0x00000000),
          // ── THE ACTIVE EDGE ────────────────────────────────────────────
          // A 3pt brand rule down the leading side of the chosen row.
          //
          // Selection was carried by three soft cues at once — a 5% wash, the
          // title turning brand-green, and the radio dot — and the first two
          // are differences of a few percent in luminance that a resident
          // outdoors, on a phone at half brightness, cannot see. The radio was
          // doing the work alone, at 18pt, in the corner.
          //
          // A solid edge is the one cue that reads at arm's length, and it is
          // the LEADING edge because these rows stack: the eye runs down the
          // left side of a list, so that is where a marker is found without
          // being looked for. (The property segments sit side by side and take
          // the same marker on the bottom edge, for the same reason read the
          // other way round.)
          foregroundDecoration: selected
              ? const BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      color: AuthTokens.brand,
                      width: _ResidentTypeRow.activeEdge,
                    ),
                  ),
                )
              : null,
          child: Row(
            children: [
              _RadioDot(selected: selected),
              const SizedBox(width: 12),
              Icon(
                widget.icon,
                size: AppIconSize.sm,
                color: selected ? AuthTokens.brand : AppColors.textMuted,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      style: sfPro(
                        fontSize: AppFontSize.body,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                        color:
                            selected ? AuthTokens.brand : AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      widget.description,
                      style: sfPro(
                        fontSize: AppFontSize.footnote,
                        color: AppColors.textSecondary,
                        height: 1.35,
                      ),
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

/// An 18pt radio, the same size as AuthCheckbox. The inner dot scales in
/// rather than appearing, so the change of state is seen happening.
class _RadioDot extends StatelessWidget {
  const _RadioDot({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? AuthTokens.brand : Colors.transparent,
        border: Border.all(
          color: selected ? AuthTokens.brand : AuthTokens.checkboxBorder,
        ),
      ),
      child: Center(
        child: AnimatedScale(
          scale: selected ? 1 : 0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutBack,
          child: Container(
            width: 6,
            height: 6,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: AuthTokens.onBrand,
            ),
          ),
        ),
      ),
    );
  }
}
