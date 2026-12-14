import { statusStyle } from '@shared/theme/statusStyles'
import {
  BADGE_ICON_SIZES,
  BADGE_SIZES,
  BADGE_TONES,
  SEVERITY_TONES,
} from '@shared/theme/badgeStyles'

/**
 * The portal's ONE status badge.
 *
 * Before this, five surfaces each drew their own pill: PriorityBadge (category
 * tags), StatusControl's inline badge, IncidentHistoryCard's private
 * StatusBadge, AdminHistoryPage's CategoryChip, and the announcement type
 * chip. They used four different type sizes (10/11/12px), three paddings, and
 * two different vertical rhythms — so a Category tag and a Status tag sitting
 * in adjacent table cells were visibly different objects.
 *
 * Everything now renders through here, which makes the pill a design *rule*
 * rather than a per-file decision:
 *
 *   • NO CONTAINER. No fill, no ring, no radius, no inline padding — a
 *     status is a coloured word with a 6px dot beside it, sitting on the row.
 *
 *     ── HOW IT GOT HERE (2026-12-13) ──────────────────────────────────────
 *     It was a `rounded-full` pastel capsule with a filled glyph inside,
 *     which in the user's words is what makes a console "look like a
 *     literally AI" one. That went to a 6px rectangle with a tone dot, and
 *     then the rectangle went too: a table column of boxes is a row of
 *     stickers however tight the radius.
 *
 *     THIS COSTS SOMETHING, written down so nobody restores the box by
 *     accident: the capsule used to be how a STATE was told apart from a
 *     CONTROL here — capsules are read, `rounded-lg` fields are operated.
 *     Nothing in the shape says that now; a badge is known by having no
 *     hover state and no chevron. StatusControl, the Security portal's
 *     status DROPDOWN, is deliberately still a capsule — it is a control,
 *     and it is the one place the old distinction still speaks.
 *
 *     It also means a badge no longer separates itself from adjacent text.
 *     That is fine in a table cell of its own, which is where all 23 call
 *     sites put it. Dropping one inline, mid-sentence, would now read as
 *     coloured prose: give it its own cell or its own line.
 *   • Fixed heights (not py-*), so badges of different label lengths and
 *     different variants line up on a shared baseline inside a table row.
 *     This is the only geometry left, and it is the reason the component
 *     still exists as a box at all.
 *   • One fill / ring / label triplet per tone (shared/theme/badgeStyles.js).
 *   • A 6px TONE DOT, not an icon, on anything resolved from `status`. The
 *     dot says the same thing the glyph did — this row is in that state —
 *     without claiming to illustrate it, and it costs the same 6px whatever
 *     the status is, so a column of them lines up. A caller that passes an
 *     explicit `icon` still gets that icon: "Pinned" with a pin is a label
 *     with a mark, not a status.
 *   • Tone is resolved from meaning (status / severity), never passed as a
 *     colour by the caller — that is how "Dispatched" stays the same blue on
 *     every screen.
 *
 * Usage:
 *   <StatusBadge status="Dispatched" />                  // badge + tone dot
 *   <StatusBadge severity="high">Forced Entry</StatusBadge> // category tag
 *   <StatusBadge tone="brand" icon={Pin}>Pinned</StatusBadge>
 *   <StatusBadge as="button" tone="neutral" onClick={…}>All</StatusBadge>
 */

export default function StatusBadge({
  /** Display status ("Pending", "Dispatched", …). Resolves tone + icon. */
  status,
  /** Incident severity ("critical" | "high" | "medium" | "low"). */
  severity,
  /** Explicit tone key — wins over `severity`/`status`. */
  tone,
  /** Icon from @shared/icons, rendered leading. Overrides the status icon. */
  icon,
  /** Auto status icon. Off unless a caller passes `icon` or asks for it. */
  withIcon,
  /**
   * Leading 6px tone dot. Defaults ON for a `status` badge (see the note
   * above) and off for everything else; pass `dot={false}` to drop it.
   */
  dot,
  size = 'md',
  as: Component = 'span',
  className = '',
  children,
  ...rest
}) {
  const resolvedTone =
    tone ?? (severity ? SEVERITY_TONES[severity] : undefined) ?? (status ? statusStyle(status).tone : undefined)

  const toneClass = BADGE_TONES[resolvedTone] ?? BADGE_TONES.neutral
  const sizeClass = BADGE_SIZES[size] ?? BADGE_SIZES.md
  const iconSize = BADGE_ICON_SIZES[size] ?? BADGE_ICON_SIZES.md

  // An explicit `icon` is a caller's deliberate mark and still renders. A
  // `status` alone no longer pulls statusStyle's glyph: it gets the dot.
  const showIcon = withIcon ?? Boolean(icon)
  const Icon = icon ?? (withIcon && status ? statusStyle(status).icon : null)
  const showDot = dot ?? (Boolean(status) && !showIcon)

  // Falling back to the raw severity word ("critical") needs the capitalize;
  // an explicit label is rendered exactly as the caller wrote it.
  const label = children ?? status ?? severity ?? 'Unknown'
  const capitalize = children == null && !status && severity ? 'capitalize' : ''

  // Every pill sets in the body face, medium weight. Status labels were mono
  // until the 2026-09-22 redesign; the reference's capsules are the UI face,
  // and a mono label read as costume beside the sans figures around it.

  const interactive =
    Component === 'button'
      ? 'cursor-pointer transition-[filter] duration-150 hover:brightness-110 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-focus disabled:cursor-not-allowed disabled:opacity-50'
      : ''

  return (
    <Component
      className={`inline-flex shrink-0 select-none items-center whitespace-nowrap font-semibold leading-none ${sizeClass} ${toneClass} ${capitalize} ${interactive} ${className}`}
      {...rest}
    >
      {showDot ? <span className="h-1.5 w-1.5 shrink-0 rounded-full bg-current" aria-hidden="true" /> : null}
      {!showDot && showIcon && Icon ? <Icon size={iconSize} /> : null}
      {label}
    </Component>
  )
}
