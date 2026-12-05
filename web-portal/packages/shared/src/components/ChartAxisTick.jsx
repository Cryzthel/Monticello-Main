import { useLayoutEffect, useRef, useState } from 'react'

/**
 * An x-axis tick label that cannot fall off the end of its own chart, and
 * cannot barge into the label beside it to stay on.
 *
 * ── THE BUG THIS REPLACES ──────────────────────────────────────────────────
 * Recharts centres every tick label on its tick. On a CATEGORY axis that is
 * harmless — band ticks sit at band centres, half a band in from each edge.
 * On a NUMERIC axis (the Overview's "Report volume", whose dataKey is the
 * bucket's epoch ms) the first tick sits exactly ON the left edge of the plot
 * area and the last exactly on the right, so a centred label hangs half its
 * width past the edge — and an `<svg>` root clips its overflow, so the hanging
 * half is simply cut away. Measured on the Overview at 1440px, the first label
 * started ~3px outside the surface and lost its leading stroke; a chart whose
 * counts stay below 10 reserves only a 20px Y gutter and loses ~12px of it.
 *
 * ── AND THE ONE THE FIRST ATTEMPT INTRODUCED ───────────────────────────────
 * The first fix anchored the edge labels inward — `textAnchor: start` on the
 * first, `end` on the last. That does stop the clipping, and it moves each
 * edge label by a FULL half-width, whether or not that much was needed. The
 * last label therefore slid ~35px left into its neighbour and the axis read
 * "Wed, Nov 25Mon, Nov 30": one clipped label traded for two overlapping ones.
 * Measured gaps at the last pair across all four timeframes: -31, -22, -22,
 * -28px.
 *
 * So the shift has to be the MINIMUM that clears the edge, not a whole anchor
 * change — and it has to be measured, because the amount depends on the text,
 * the font and the Y gutter, none of which this component is told. The label
 * renders centred, `getBBox()` says where it actually landed, and the only
 * correction applied is the overhang itself. A label that already fits is not
 * moved at all.
 *
 * That still spends a few pixels of a neighbour's gap at the edges, so it is
 * only half the fix: the caller must also let Recharts DROP labels that do
 * not fit, with `interval="preserveStartEnd"` and a `minTickGap` wide enough
 * to absorb the clamp. See the call site in AnalyticsPanel.
 *
 * Use it as the `tick` of an `<XAxis>`, keeping `tickFormatter` as well:
 *
 *   <XAxis
 *     dataKey="day"
 *     tickFormatter={formatChartTick}
 *     interval="preserveStartEnd"
 *     minTickGap={40}
 *     tick={<EdgeAwareTick format={formatChartTick} />}
 *   />
 *
 * Both the formatter and `format` are needed, and they are not redundant:
 * Recharts does not apply `tickFormatter` to a custom tick ELEMENT, so
 * `format` is what puts text on screen — but `tickFormatter` is what Recharts
 * measures when it decides which ticks survive `minTickGap`, and without it
 * the axis sizes its gaps against a raw epoch number.
 *
 * Recharts clones the element per tick and supplies `x`, `y`, `payload`,
 * `index` and `visibleTicksCount`; `format`, `fill` and `fontSize` are ours.
 */
export default function EdgeAwareTick({
  x,
  y,
  payload,
  format,
  fill = 'var(--color-chart-axis)',
  fontSize = 12,
}) {
  const ref = useRef(null)
  const [dx, setDx] = useState(0)

  const value = payload?.value
  const label = format ? format(value) : String(value ?? '')

  useLayoutEffect(() => {
    const node = ref.current
    if (!node) return
    const svg = node.ownerSVGElement
    if (!svg) return

    // Measured with the correction already applied, so `dx` has to come back
    // out to find where the label would sit on its own. Comparing against the
    // uncorrected position is what keeps this from oscillating: the effect
    // re-runs when `dx` changes, and a label that is already inside resolves
    // to 0 on the next pass rather than creeping further each time.
    let box
    try {
      box = node.getBBox()
    } catch {
      // getBBox throws on a node that is not being rendered (jsdom, a
      // display:none ancestor). Nothing to correct in that case.
      return
    }
    const left = box.x - dx
    const right = box.x + box.width - dx

    // `width` on the <svg> is the surface Recharts sized; the plot's own
    // margins are inside it, so this is the real clipping boundary.
    const surface = svg.width?.baseVal?.value ?? svg.getBoundingClientRect().width
    let next = 0
    if (left < 0) next = -left
    else if (right > surface) next = surface - right

    // Sub-pixel differences are not worth a re-render, and rounding keeps the
    // text on whole pixels.
    const rounded = Math.round(next)
    if (rounded !== dx) setDx(rounded)
  }, [dx, label, x, y])

  return (
    // `dy` matches the baseline Recharts' own bottom-axis tick uses (0.71em
    // below the y it hands us), so swapping this in moves nothing vertically.
    <text
      ref={ref}
      x={x + dx}
      y={y}
      dy="0.71em"
      textAnchor="middle"
      fill={fill}
      fontSize={fontSize}
    >
      {label}
    </text>
  )
}
