/**
 * An x-axis tick label that cannot fall off the end of its own chart.
 *
 * ── THE BUG THIS REPLACES ──────────────────────────────────────────────────
 * Recharts centres every tick label on its tick. On a CATEGORY axis that is
 * harmless — band ticks sit at band centres, half a band in from each edge.
 * On a NUMERIC axis (the Overview's "Report volume", whose dataKey is the
 * bucket's epoch ms) the first tick sits exactly ON the left edge of the plot
 * area and the last exactly on the right, so a centred label hangs half its
 * width past the edge — and an `<svg>` root clips its overflow, so the hanging
 * half is simply cut away.
 *
 * Measured on the Overview at 1440px: "Fri, Oct 16" is ~63px wide and the plot
 * begins 28px in from the surface, so the label started ~3px outside the
 * surface and lost its leading stroke. It gets worse, not better, as the chart
 * narrows or the counts shrink: the gutter [yAxisWidth] reserves is a function
 * of the Y-axis digits, so a chart peaking below 10 reserves only 20px and
 * loses ~12px of the date — "ri, Oct 16".
 *
 * ── WHY ANCHORING AND NOT A WIDER MARGIN ───────────────────────────────────
 * A left margin of half a label would also stop the clipping, and would spend
 * that width on every chart forever, on both edges, whatever the labels say —
 * which is the same bargain the negative margin in [chartAxis] was invented to
 * dodge and is the reason the axis clipped its numbers for months. Anchoring
 * costs nothing: the first label starts at its tick and runs inward, the last
 * ends at its tick and runs inward, and the ones between stay centred. Nothing
 * moves except the two labels that were falling off.
 *
 * Use it as the `tick` of an `<XAxis>`, in place of a `tickFormatter`:
 *
 *   <XAxis dataKey="day" tick={<EdgeAwareTick format={formatChartTick} />} />
 *
 * Recharts clones the element per tick and supplies `x`, `y`, `payload`,
 * `index` and `visibleTicksCount`; `format`, `fill` and `fontSize` are ours.
 * A `tickFormatter` is NOT applied to a custom tick element, which is why the
 * formatter is passed here instead.
 */
export default function EdgeAwareTick({
  x,
  y,
  payload,
  index = 0,
  visibleTicksCount = 1,
  format,
  fill = 'var(--color-chart-axis)',
  fontSize = 12,
}) {
  const value = payload?.value
  const label = format ? format(value) : String(value ?? '')

  // `start` runs the text rightward from the tick, `end` leftward — in both
  // cases into the plot, which is the one direction with room. A single tick
  // is both the first and the last, so it stays centred rather than being
  // shoved to one side of a chart that has space on both.
  const anchor =
    visibleTicksCount <= 1 ? 'middle' : index === 0 ? 'start' : index === visibleTicksCount - 1 ? 'end' : 'middle'

  return (
    // `dy` matches the baseline Recharts' own bottom-axis tick uses (0.71em
    // below the y it hands us), so swapping this in moves nothing vertically.
    <text x={x} y={y} dy="0.71em" textAnchor={anchor} fill={fill} fontSize={fontSize}>
      {label}
    </text>
  )
}
