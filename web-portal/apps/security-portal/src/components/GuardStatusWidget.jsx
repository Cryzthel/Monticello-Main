import { LogIn, Loader2 } from '@shared/icons'
import ClockOutButton from '@/components/ClockOutButton'
import { useDutyStatus } from '@/hooks/useDutyStatus'
import { useNow } from '@shared/hooks/useNow'
import { shiftForTime, formatElapsed } from '@shared/lib/shiftTypes'

/**
 * On-duty pulse plus the clock in/out control.
 *
 * This is what populates the admin "Security On-Duty History" table — that view
 * reads `guard_shifts`, and nothing was writing to it before. The widget used to
 * display a hardcoded "On Duty" badge that was true regardless of whether the
 * guard had actually started a shift, which made the label decorative.
 *
 * The shift query itself moved to [useDutyStatus] once the duty lock started
 * asking the same question — see that hook for why one answer matters.
 *
 * ── CLOCKING OUT ASKS FIRST, AND ASKS FROM ClockOutButton ──────────────────
 * The control and both of its dialogs moved there so the duty panel on
 * Response Metrics ends a shift exactly the way this does. What follows is
 * why it asks at all.
 *
 * Clocking IN is immediate: it starts a shift, and starting one you did not
 * mean to costs a clock-out. Clocking OUT is not symmetrical. It closes the
 * `guard_shifts` row that the admin timesheet bills from, it drops the guard
 * off the live unit list on the dispatch map, and it is the state the duty lock
 * reads to decide whether the console is usable at all. This control sits in
 * the top bar, a thumb's width from the theme toggle, and it used to fire on a
 * single press with no way back.
 */
export default function GuardStatusWidget() {
  /**
   * ── `loading` IS READ HERE NOW, AND THAT IS THE POINT OF IT ──────────────
   * useDutyStatus returns `loading` as a deliberate third state, and says
   * why in its own header: "treating 'not yet known' as 'off duty' would
   * flash the lock screen at a guard who IS clocked in". DutyLockOverlay
   * honours it. This widget did not — it destructured only `openShift` — so
   * on every cold load (a fresh sign-in, a machine with no warm Firestore
   * cache) the top bar told an on-duty officer "Off duty" and offered them an
   * ENABLED "Clock in".
   *
   * The cost is not cosmetic. `clockIn` does not check for an existing open
   * shift — it cannot cheaply, and it has never needed to, because the only
   * thing that ever offered it was this button. Pressing it in that window
   * opens a SECOND concurrent shift for the same officer, on the
   * `guard_shifts` row the admin timesheet is billed from, and a closed shift
   * is immutable by rule, so the duplicate cannot be tidied away from either
   * console afterwards.
   *
   * So until the answer is in, the pill says it is checking and the control
   * is disabled. (audit, 2026-12-12)
   */
  const { openShift, loading, busy, error, toggle } = useDutyStatus()

  const onDuty = Boolean(openShift)

  // ── THE COUNTER TICKS ───────────────────────────────────────────────────
  // `durationMinutes` is computed when the shift SNAPSHOT changes, so a quiet
  // console showed a figure frozen at whatever minute the guard clocked in —
  // the one number on screen that is supposed to prove the console is live.
  // One second, and only while a shift is open: `useNow(0)` does not start an
  // interval, so an off-duty console pays nothing for this.
  const now = useNow(onDuty ? 1000 : 0)
  const elapsedMs = onDuty && openShift?.timeIn ? now - openShift.timeIn.getTime() : 0

  return (
    <div className="flex items-center gap-3">
      {/*
        NO CONTAINER (2026-12-13, by request), matching StatusBadge and the
        sidebar's counts: duty is the ink and the dot, with no box behind it.

        It was a solid `bg-pill-success` pill. This is a <span>, not a
        button — the control is the Clock in / Clock out button beside it —
        so it is a status like any other, and the last filled pill in either
        portal went with the rest. The wrapper's gap went 2 -> 3 to replace
        the breathing room the pill's own `px-3` was providing between this
        text and that button.

        `h-9` STAYS. It matches the button's height, and it is what keeps
        this text on the top bar's centre line now that no fill shows where
        the box would have been.
      */}
      <span
        className={`inline-flex h-9 shrink-0 items-center gap-2 text-small font-medium ${
          onDuty ? 'text-pill-success-fg' : 'text-text-secondary'
        }`}
        title={error || undefined}
      >
        {onDuty ? (
          <span className="relative flex h-2 w-2" aria-hidden="true">
            <span className="absolute inline-flex h-full w-full animate-ping rounded-full bg-success/60" />
            <span className="relative inline-flex h-2 w-2 rounded-full bg-success" />
          </span>
        ) : (
          <span className="h-2 w-2 rounded-full bg-text-muted" aria-hidden="true" />
        )}

        {/* "Checking…" rather than a confident "Off duty" while the shift
            query is still out. An unknown state named as unknown is the one
            honest reading of it, and it is also what stops the officer
            pressing the control beside it. */}
        <span>{loading ? 'Checking…' : onDuty ? 'On duty' : 'Off duty'}</span>

        {/*
          The running shift, at a size someone can actually read across a
          guardhouse desk — this was `text-small` in a mono face. `tabular-nums`
          is what stops the figures jittering as the minutes tick; a monospace
          face was never what did that, and the stylesheet refuses one used as
          costume. The divider is a character rather than a border: at this
          size a 1px rule between two short strings reads as a rendering
          artefact.
        */}
        {openShift?.durationMinutes != null ? (
          <>
            <span aria-hidden="true" className="opacity-40">
              ·
            </span>
            <span className="font-mono tabular-nums" aria-label="Time on shift">
              {formatElapsed(elapsedMs)}
            </span>
          </>
        ) : null}
      </span>

      {onDuty ? (
        <ClockOutButton className="btn btn-sm btn-outline" />
      ) : (
        <button
          type="button"
          onClick={() => toggle({ shift: shiftForTime() })}
          disabled={busy || loading}
          className="btn btn-sm btn-success"
        >
          {busy || loading ? (
            <Loader2 size="sm" className="animate-spin" aria-hidden="true" />
          ) : (
            <LogIn size="sm" aria-hidden="true" />
          )}
          Clock in
        </button>
      )}

    </div>
  )
}
