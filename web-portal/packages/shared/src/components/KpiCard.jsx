/**
 * One headline figure, as a layered card (2026-09-22 redesign):
 *
 *   ┌ shell ─────────────────────────┐
 *   │ ┌ face ──────────────────────┐ │
 *   │ │ Total incidents            │ │   white, hairline, soft shadow
 *   │ │ 12,847                     │ │
 *   │ └────────────────────────────┘ │
 *   │  Reports filed in this period  │   the shell's own strip
 *   └────────────────────────────────┘
 *
 * The face carries the two things a strip of four exists to show, the label
 * and the number; the strip under it says what the number means. Reading down
 * the row, every figure sits at the same height whatever its footnote says.
 *
 * ── THE TREND CHIP IS GONE (2026-12-01) ─────────────────────────────────────
 *
 * There was a `delta` prop here that rendered a coloured `+12%` / `-100%` pill
 * with an arrow, in the strip and — under `compact` — beside the number. The
 * Admin Overview was its only caller and no longer asks for it, so the prop,
 * its `deltaDirection` / `deltaTone` companions and the arrow icons are
 * removed rather than left as an unused branch. `formatDelta`, which was the
 * only thing that produced the shape it took, is gone from overviewMetrics
 * with it; the reasoning is recorded at the call site in DashboardPage.
 *
 * The value is the UI face with tabular figures, not mono: equal-width digits
 * are what keep "12,847" and "11,846" aligned, and the UI face does that
 * without reading as code. Named by role, not family, so the body-font swap
 * (Inter to Geist, 2026-12-12) left this comment true.
 *
 * `compact` drops the strip entirely, for places where the row sits directly
 * above a map and every pixel is taken from it.
 */
export default function KpiCard({
  label,
  value,
  helpText,
  density = 'default',
  tone = 'neutral',
  className = '',
}) {
  const compact = density === 'compact'
  // `Number(value) > 0`, not `value`. Both danger callers pass a count, and one
  // of them passes the string '—' while it is still loading — which is truthy,
  // so the card used to paint a RED DASH: it signalled an emergency at the one
  // moment it knew nothing, then went quiet when the count resolved to a real
  // 0 (falsy, so correct only by accident). A danger tone has to mean "there is
  // something", and NaN > 0 and 0 > 0 are both false, which is the whole rule.
  const valueTone =
    tone === 'danger' && Number(value) > 0
      ? 'text-danger'
      : tone === 'success'
        ? 'text-success'
        : 'text-text-primary'

  return (
    <div className={`kpi-shell ${className}`}>
      <div className={`kpi-face ${compact ? 'px-3 py-2.5' : 'px-4 py-3.5'}`}>
        <p className={`truncate font-medium text-text-secondary ${compact ? 'text-small' : 'text-body'}`}>{label}</p>
        {/* The value was in a `justify-between` row so the compact
            trend chip could sit opposite it. With the chip gone the row has
            one child, and a flex row of one is just the paragraph — but the
            wrapper keeps its margin, which is what holds the gap under the
            label. */}
        <p className={`tabular-nums ${compact ? 'mt-1 type-h3' : 'mt-1.5 type-h2'} ${valueTone}`}>
          {value}
        </p>
      </div>
      {/* `min-h-9` keeps the strip a fixed height whether or not a card has
          help text, so a row of cards stays level — that was true when the
          strip could also hold a chip and is why it is a minimum rather than
          padding.

          ── THE STRIP WRAPS; IT DOES NOT TRUNCATE (2026-12-04) ──────────────
          This line was `truncate`, which on a four-up row meant the sentence
          explaining the number was the first thing to go: "Residents with
          documents pending review" measured 18px over its cell at 1440px and
          58px over at 1280px, so the card said "Residents with documents
          pending r…" — a caption that stops mid-word tells the reader less
          than no caption at all, and there is no tooltip to recover it from.

          Wrapping is free here because `min-h-9` is a MINIMUM: a strip that
          takes two lines grows its own shell, and `.kpi-grid` stretches every
          card in the row to match, so the faces — and therefore the numbers —
          stay on one line. That is the alignment the fixed height was
          protecting, and it still holds. */}
      {!compact && helpText ? (
        <div className="flex min-h-9 min-w-0 items-center px-3 py-2">
          <p className="min-w-0 text-pretty text-small text-text-muted">{helpText}</p>
        </div>
      ) : null}
    </div>
  )
}
