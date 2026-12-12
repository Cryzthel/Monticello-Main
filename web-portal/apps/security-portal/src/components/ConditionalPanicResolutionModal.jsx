import { useEffect, useRef, useState } from 'react'
import { AlertTriangle, ArrowLeft, ArrowRight, CheckCircle2, Clock, Loader2, MapPin, MapPinOff, Navigation, ShieldCheck, Siren, X } from '@shared/icons'
import { formatDate, formatDateTime, formatTime, zonedDayNumber } from '@shared/lib/dates'
import { toast, describeError } from '@shared/lib/toast'
import { minutesWaiting } from '@shared/lib/wpda'
import { acknowledgePanicAlert, resolvePanicAlert } from '@shared/lib/panicAlerts'
import { settleWrite } from '@shared/lib/writeSync'
import EvidenceUploader from '@shared/components/EvidenceUploader'
import { useEvidenceUploads } from '@shared/hooks/useEvidenceUploads'
import { RESOLUTION_NOTES_MAX, RESOLUTION_PHOTOS_MAX, RESOLUTION_VIDEOS_MAX } from '@shared/lib/dispatchStage'
import { useAuth } from '@shared/auth/AuthContext'
import { useDialogFocus } from '@shared/hooks/useDialogFocus'
import { useSystemSettings } from '@shared/lib/systemSettingsStore'
import { isOutsideBoundary } from '@shared/lib/panicGeofence'

/** How long the exit runs; matches `.dialog-panel-out` in the shared CSS. */
const EXIT_MS = 150

function formatAgo(createdAt) {
  const minutes = minutesWaiting(createdAt)
  if (minutes < 1) return 'just now'
  if (minutes < 60) return `${Math.round(minutes)}m ago`
  return `${Math.round(minutes / 60)}h ago`
}

/**
 * "Phase 2 · Block 5 · Lot 11", from whichever of the three the alert carries.
 *
 * Separate from `address` (`propertyLabel`) rather than replacing it: the label
 * is what the resident typed and is what an officer navigates by, while these
 * three are the structured fields the estate is actually indexed on. Returns
 * null when none is present, so the row is dropped instead of printing
 * "Phase — · Block — · Lot —".
 */
function propertyLine(alert) {
  const parts = [
    alert.phase ? `Phase ${alert.phase}` : null,
    alert.block ? `Block ${alert.block}` : null,
    alert.lot ? `Lot ${alert.lot}` : null,
  ].filter(Boolean)
  return parts.length ? parts.join(' · ') : null
}

/**
 * The resolve step's summary: four facts, three lines, no boxes.
 *
 * This WAS a labelled two-column list — "RESIDENT  Maria Dela Cruz" and so on,
 * one row each on hairline dividers. It read beautifully and it defeated the
 * point of the whole change: at 191px it was taller than the alert card it
 * replaced, so the resolve step still scrolled on a 768px-tall screen, which
 * is what a guardhouse desk and a landscape tablet both are. Measured, not
 * guessed — see the step note above.
 *
 * So the labels are gone and the hierarchy is type: the resident is the
 * heading, the address sits under it, and the two timestamps share the last
 * line. Same four facts the brief asks for (resident, location with
 * phase/block/lot, when it was raised, acknowledged status), ~90px instead of
 * ~191px, and the step now fits with no scroll at all.
 */
function sameZonedDay(a, b) {
  const left = zonedDayNumber(a)
  const right = zonedDayNumber(b)
  return Number.isFinite(left) && left === right
}

function ResolveSummary({ alert }) {
  const property = propertyLine(alert)
  return (
    <div className="space-y-1 border-b border-zinc-800/60 pb-4">
      <div className="flex items-baseline justify-between gap-3">
        <h3 className="type-h3 min-w-0 truncate text-zinc-100">{alert.residentName}</h3>
        <span className="inline-flex min-w-0 shrink items-center gap-1.5 text-small font-semibold text-emerald-400">
          <ShieldCheck size={12} className="shrink-0" aria-hidden="true" />
          <span className="truncate">{alert.acknowledgedByName || 'Acknowledged'}</span>
        </span>
      </div>
      <p className="flex items-start gap-1.5 text-body text-zinc-300">
        <MapPin size={14} className="mt-0.5 shrink-0 text-zinc-500" aria-hidden="true" />
        <span className="min-w-0">
          {alert.address}
          {property ? <span className="mt-0.5 block font-mono text-small text-zinc-500">{property}</span> : null}
        </span>
      </p>
      {/* Both stamps in the admin-set zone, like every other displayed date in
          either console — never the browser's. */}
      {/* One line, and it has to stay one line: a second line here was what
          put this step back into scroll. Times first, the date once at the
          end — unless the answer landed on another day, which is rare enough
          to be worth the wrap when it happens. */}
      <p className="font-mono text-small text-zinc-500">
        Raised {formatTime(alert.createdAt)}
        {alert.acknowledgedAt
          ? sameZonedDay(alert.createdAt, alert.acknowledgedAt)
            ? ` · answered ${formatTime(alert.acknowledgedAt)}`
            : ` · answered ${formatDateTime(alert.acknowledgedAt)}`
          : ''}
        {` · ${formatDate(alert.createdAt)}`}
      </p>
    </div>
  )
}

/**
 * THE SOS RESOLUTION MODAL, driven by the alert's state (2026-10-19, by
 * request; replaces PanicAlertModal, which showed Respond, Acknowledge and the
 * whole resolve form at once — so "Respond to SOS" and "Submit & confirm
 * resolve" sat on screen together for an alert nobody had answered yet).
 *
 * One state, one action — the machine in lib/panicAlerts:
 *
 *   active        "Awaiting acknowledgement". The ONLY action is Respond to
 *                 SOS (acknowledges and starts navigation), or Acknowledge for
 *                 an alert with no GPS fix, which cannot be navigated to.
 *                 No notes, no photos, no resolve.
 *   acknowledged  "Acknowledged by Security · Name". Offers Proceed to
 *                 resolve, which opens the resolution STEP (see below).
 *   resolved      The live list drops resolved alerts, so the modal closes
 *                 itself; it never offers an action on one.
 *
 * ── TWO STEPS, NOT ONE LONG SCROLL (2026-12-12, by request) ────────────────
 *
 *   details ──Proceed to resolve──▶ resolve ──Back──▶ details
 *
 * The notes field and the evidence uploader used to be APPENDED BELOW the
 * alert details the moment the state flipped to acknowledged, so an officer
 * closing a call scrolled past the header, the status pill, the resident, the
 * address and the geofence warning to reach the one field they came to fill
 * in — on a guardhouse screen, during an emergency.
 *
 * They are now a second step inside the same dialog. `view` is LOCAL and the
 * form state lives above it, so Back is free: notes typed and photos already
 * uploaded survive going back and forward (which is what "without losing
 * state" has to mean — an officer who steps back to re-read the address must
 * not lose the paragraph they just wrote).
 *
 * It is a step rather than a route deliberately. A route would put an alert id
 * in the address bar and make this dialog's state bookmarkable, reloadable and
 * shareable — none of which is wanted for a live emergency, and all of which
 * is a stale-state bug waiting to happen when the alert resolves from another
 * console. The dialog already closes itself when the live alert leaves the
 * list; a URL would survive that.
 *
 * Read from the LIVE alert, never from a click this console remembers: the
 * state flips because the document did, so a second console sees the form
 * unlock the moment the first guard acknowledges.
 *
 * Layout from the "Panic Alert Resolution Modal — Pro Max" reference: a dark
 * glass panel in BOTH themes (`.dark` scopes every token inside), sticky
 * header and footer, and the form chunked into labelled sections.
 */
export default function ConditionalPanicResolutionModal({ alert, ...rest }) {
  // Held through the exit so the panel leaves rather than vanishes — the same
  // presence pattern as the report modal (DispatchDetailDrawer).
  const [held, setHeld] = useState(alert)
  const [closing, setClosing] = useState(false)
  if (alert && held !== alert) {
    setHeld(alert)
    setClosing(false)
  } else if (!alert && held && !closing) {
    setClosing(true)
  }
  useEffect(() => {
    if (!closing) return undefined
    const timer = setTimeout(() => {
      setHeld(null)
      setClosing(false)
    }, EXIT_MS)
    return () => clearTimeout(timer)
  }, [closing])

  if (!held) return null
  return <PanicResolutionPanel alert={held} closing={closing} {...rest} />
}

function PanicResolutionPanel({ alert, closing, onClose, onRespond, respondingId = null }) {
  const geofenceAlert = useSystemSettings((state) => state.values.sos.geofenceAlert)
  const { user } = useAuth()
  const [busy, setBusy] = useState(null)
  const [notice, setNotice] = useState(null)
  const [notes, setNotes] = useState('')
  // 'details' | 'resolve'. See the step note in the component docs: local, so
  // the form state above it survives Back.
  const [view, setView] = useState('details')
  const photos = useEvidenceUploads({ maxPhotos: RESOLUTION_PHOTOS_MAX, maxVideos: RESOLUTION_VIDEOS_MAX })

  const panelRef = useRef(null)
  useDialogFocus({ open: !closing, containerRef: panelRef })

  // The form belongs to ONE alert: switching alerts clears the notes and
  // cancels uploads still in flight, so proof never lands on the wrong SOS.
  const { reset } = photos
  useEffect(() => {
    setNotes('')
    setNotice(null)
    // A different alert starts at its own details, never on the previous
    // alert's resolve step.
    setView('details')
    reset()
  }, [alert.id, reset])

  useEffect(() => {
    if (closing) return undefined
    const onKeyDown = (event) => {
      if (event.key === 'Escape') onClose?.()
    }
    document.addEventListener('keydown', onKeyDown)
    return () => document.removeEventListener('keydown', onKeyDown)
  }, [closing, onClose])

  const acknowledged = alert.status === 'acknowledged'

  /**
   * The resolve step exists only while the LIVE alert is acknowledged.
   *
   * Not defensive padding: `alert` is the document as the server has it, so it
   * can move under an open dialog. If another console resolves this alert, or
   * it somehow reads un-acknowledged, an officer sitting on the resolve step
   * would be looking at a form whose write the state machine (and
   * firestore.rules) will refuse. Derived rather than corrected in an effect,
   * so there is no frame on which the wrong step is painted.
   */
  const resolving = view === 'resolve' && acknowledged
  useEffect(() => {
    if (view === 'resolve' && !acknowledged) setView('details')
  }, [view, acknowledged])

  const canNavigate = Number.isFinite(alert.lat) && Number.isFinite(alert.lng)
  const outside = geofenceAlert && isOutsideBoundary(alert)
  const mine = acknowledged && alert.acknowledgedBy && alert.acknowledgedBy === user?.uid
  const responding = respondingId === alert.id

  /**
   * One write, settled with `settleWrite` so a stalled connection releases
   * the button with "will sync". A lost race (another officer acted first) is
   * news, not an error: an info line naming who, and the live alert redraws.
   */
  async function run(key, write, success, after) {
    setBusy(key)
    setNotice(null)
    try {
      const outcome = await settleWrite(write(), { onLateError: (err) => toast.error(describeError(err)) })
      if (outcome === 'queued') toast.warning(success, { description: 'Saved on this device. It will sync when the connection returns.' })
      else toast.success(success)
      after?.()
    } catch (err) {
      if (err?.code === 'sos-conflict') setNotice({ tone: 'info', text: err.message })
      else {
        console.error('Panic alert action failed', err)
        setNotice({ tone: 'danger', text: describeError(err) })
      }
    } finally {
      setBusy(null)
    }
  }

  /**
   * Respond to SOS: acknowledge AND go. Navigation does not wait on the
   * write — getting to a person in trouble must not hang on a gate's signal —
   * but the acknowledgement is real and its outcome is reported: if another
   * officer got there first, this one is told they are responding as backup.
   */
  function respond() {
    acknowledgePanicAlert(alert.id, user?.displayName).catch((err) => {
      if (err?.code === 'sos-conflict') toast.info(`${err.message} You are responding as backup.`)
      else console.warn('Could not acknowledge before responding', err)
    })
    onRespond?.(alert)
  }

  const submitting = busy === 'resolve'

  return (
    <div className={`fixed inset-0 z-[var(--z-modal)] flex items-center justify-center p-4 ${closing ? 'pointer-events-none' : ''}`}>
      <div
        className={`${closing ? 'dialog-scrim-out' : 'dialog-scrim'} absolute inset-0 bg-black/80 backdrop-blur-md`}
        onClick={onClose}
        role="presentation"
      />

      <section
        ref={panelRef}
        role="dialog"
        aria-modal="true"
        aria-label={`Panic alert from ${alert.residentName}`}
        className={`dark ${closing ? 'dialog-panel-out' : 'dialog-panel'} relative flex max-h-[92dvh] w-full max-w-md flex-col overflow-hidden rounded-2xl border border-zinc-800/80 bg-zinc-950 text-zinc-100 shadow-2xl`}
      >
        {/* ══ STICKY HEADER ══ */}
        <header className="flex shrink-0 items-start justify-between gap-4 border-b border-zinc-800/80 bg-zinc-950/80 px-6 py-5 backdrop-blur-xl">
          <div className="flex min-w-0 items-center gap-3">
            {/* On the resolve step the badge becomes the way back. One control
                in one place: an officer looks to the top-left to leave a step,
                and the siren has nothing to say about a call already answered. */}
            {resolving ? (
              <button
                type="button"
                onClick={() => setView('details')}
                disabled={submitting}
                aria-label="Back to alert details"
                className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl text-zinc-400 ring-1 ring-inset ring-zinc-700 transition-colors duration-150 hover:bg-zinc-800 hover:text-zinc-100 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-zinc-500 disabled:cursor-not-allowed disabled:opacity-60"
              >
                <ArrowLeft size={18} aria-hidden="true" />
              </button>
            ) : (
              <span className="relative flex h-10 w-10 shrink-0 items-center justify-center rounded-xl border border-red-500/20 bg-red-500/10 text-red-400">
                {/* Pulses only while nobody has answered — a live alarm, not a record. */}
                {!acknowledged ? (
                  <span aria-hidden="true" className="absolute inset-0 animate-ping rounded-xl bg-red-500/20 motion-reduce:hidden" />
                ) : null}
                <Siren size={20} className="relative" aria-hidden="true" />
              </span>
            )}
            <div className="min-w-0">
              <h2 className="type-h3 text-zinc-100">{resolving ? 'Confirm to resolve' : 'Panic alert'}</h2>
              <p className="flex items-center gap-1.5 font-mono text-small text-zinc-400">
                <Clock size={12} aria-hidden="true" />
                {resolving ? (
                  <span className="truncate">{alert.residentName}</span>
                ) : (
                  <>
                    {formatAgo(alert.createdAt)} · {acknowledged ? 'Responding' : 'Active emergency'}
                  </>
                )}
              </p>
            </div>
          </div>
          <button
            type="button"
            onClick={onClose}
            aria-label="Close panic alert"
            className="shrink-0 rounded-full bg-zinc-900/50 p-2 text-zinc-400 transition-colors duration-150 hover:bg-zinc-800 hover:text-zinc-100 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-zinc-500"
          >
            <X size={16} />
          </button>
        </header>

        {/* ══ BODY — ONE STEP AT A TIME ══ */}
        <div className="custom-scrollbar min-h-0 flex-1 space-y-5 overflow-y-auto overscroll-contain px-6 py-5">
          {resolving ? (
            /* ══ STEP 2: CONFIRM TO RESOLVE ══
               Summary first, as plain rows on dividers, then the one container
               on the step: the record the officer is here to write. */
            <div className="step-enter space-y-4">
              <ResolveSummary alert={alert} />

              {/* THE ONE CONTAINER ON THIS STEP. */}
              <div className="space-y-4 rounded-xl border border-zinc-800/60 bg-zinc-900/30 p-4">
                <div className="space-y-2">
                  {/* "Notes", matching the incident resolve modal. This read
                      "What happened?", which named the same field differently
                      on the two surfaces an officer closes a call from.
                      OPTIONAL HERE, AND DELIBERATELY SO: an incident resolve
                      demands notes and a photo, but an SOS is a person in
                      trouble, and a console that refuses to close one until
                      the officer has written a paragraph is choosing a tidy
                      record over an answered emergency. */}
                  <div className="flex items-center justify-between">
                    <label htmlFor="sos-resolution-notes" className="text-small font-semibold uppercase tracking-[0.14em] text-zinc-400">
                      Notes
                    </label>
                    <span className="text-small text-zinc-500">Optional</span>
                  </div>
                  <textarea
                    id="sos-resolution-notes"
                    rows={3}
                    value={notes}
                    disabled={submitting}
                    onChange={(event) => setNotes(event.target.value.slice(0, RESOLUTION_NOTES_MAX))}
                    placeholder="What was found, what was done, and the state it was left in."
                    className="w-full resize-none rounded-xl border border-zinc-800/80 bg-zinc-950/60 p-3 text-body text-zinc-200 placeholder-zinc-500 transition-colors duration-150 focus:border-zinc-600 focus:outline-none disabled:opacity-60"
                  />
                </div>

                {/* Tagged, not burned in: the server's resolution time is the
                    stamp, rendered over the photo wherever it is shown. */}
                <EvidenceUploader
                  uploads={photos}
                  heading="Photo & video proof"
                  hint={`Up to ${RESOLUTION_PHOTOS_MAX} photos and ${RESOLUTION_VIDEOS_MAX} videos. Clips over 25 MB are compressed.`}
                  disabled={submitting}
                  inputLabel="Add photo or video proof"
                />
              </div>
            </div>
          ) : (
          /* ══ STEP 1: ALERT DETAILS ══ */
          <>
          {/* STATUS & RESIDENT — on dividers, not in a card (2026-12-12). */}
          <div className="space-y-3">
            {acknowledged ? (
              <span className="inline-flex max-w-full items-center gap-1.5 rounded-full border border-emerald-500/20 bg-emerald-500/10 px-2.5 py-0.5 text-small font-semibold text-emerald-400">
                <ShieldCheck size={12} aria-hidden="true" />
                <span className="truncate">
                  Acknowledged by Security{alert.acknowledgedByName ? ` · ${alert.acknowledgedByName}` : ''}
                </span>
              </span>
            ) : (
              <span className="inline-flex items-center gap-1.5 rounded-full border border-red-500/20 bg-red-500/10 px-2.5 py-0.5 text-small font-semibold text-red-400">
                <span aria-hidden="true" className="h-1.5 w-1.5 animate-pulse rounded-full bg-current motion-reduce:animate-none" />
                Awaiting acknowledgement
              </span>
            )}
            <div>
              <h3 className="text-body font-semibold text-zinc-100">{alert.residentName}</h3>
              <p className="mt-0.5 flex items-center gap-1.5 text-small text-zinc-400">
                <MapPin size={14} className="shrink-0 text-zinc-500" aria-hidden="true" />
                <span className="min-w-0 flex-1 truncate">{alert.address}</span>
                {/* The acknowledging officer can still get directions after
                    acknowledging from the rail — a location tool, not a second
                    stage action. */}
                {mine && canNavigate && !responding ? (
                  <button
                    type="button"
                    onClick={() => onRespond?.(alert)}
                    className="inline-flex shrink-0 items-center gap-1 rounded-full px-2 py-0.5 text-small font-medium text-zinc-300 ring-1 ring-inset ring-zinc-700 transition-colors duration-150 hover:bg-zinc-800 hover:text-zinc-100"
                  >
                    <Navigation size={12} aria-hidden="true" />
                    Directions
                  </button>
                ) : null}
              </p>
            </div>
            {outside ? (
              <p className="flex items-start gap-2 rounded-lg border border-amber-500/25 bg-amber-500/10 p-2.5 text-small leading-relaxed text-zinc-200">
                <MapPinOff size={14} aria-hidden="true" className="mt-0.5 shrink-0 text-amber-400" />
                <span>
                  <span className="font-semibold text-amber-300">Outside the subdivision.</span> This SOS reported a
                  position beyond the registered boundary — confirm the location before dispatching.
                </span>
              </p>
            ) : null}
          </div>

          {/* What happens next, for an alert nobody has answered yet. Once it
              is acknowledged the footer's Proceed to resolve says it instead,
              so this line would only repeat a button. */}
          {!acknowledged ? (
            <p className="text-small leading-relaxed text-zinc-500">
              {canNavigate
                ? 'Respond to acknowledge this SOS and start navigation. Resolving it is the next step, once Security has acknowledged.'
                : 'This SOS has no GPS fix — go by the address above. Acknowledge it so every console knows it is being handled.'}
            </p>
          ) : null}
          </>
          )}
        </div>

        {/* ══ STICKY FOOTER — the ONE action for this state ══ */}
        <footer className="flex shrink-0 flex-col gap-2.5 border-t border-zinc-800/80 bg-zinc-950/80 px-6 py-4 backdrop-blur-xl">
          {notice ? (
            <p
              role="status"
              className={`flex items-start gap-2 text-small leading-snug ${notice.tone === 'danger' ? 'text-red-400' : 'text-zinc-300'}`}
            >
              {notice.tone === 'danger' ? (
                <AlertTriangle size={14} className="mt-px shrink-0" aria-hidden="true" />
              ) : (
                <ShieldCheck size={14} className="mt-px shrink-0 text-emerald-400" aria-hidden="true" />
              )}
              {notice.text}
            </p>
          ) : null}

          {resolving ? (
            <button
              type="button"
              disabled={Boolean(busy) || photos.busy || photos.failed}
              onClick={() =>
                run('resolve', () => resolvePanicAlert(alert.id, { notes, photoUrls: photos.photoUrls, videoUrls: photos.videoUrls, videoMeta: photos.videoMeta }), 'SOS alert resolved', () => onClose?.())
              }
              className="flex w-full items-center justify-center gap-2 rounded-full bg-zinc-100 py-2.5 text-small font-semibold text-zinc-950 shadow-sm transition-[background-color,transform] duration-150 ease-out hover:bg-white active:scale-[0.97] disabled:cursor-not-allowed disabled:opacity-60"
            >
              {submitting || photos.busy ? (
                <Loader2 size={16} className="animate-spin" aria-hidden="true" />
              ) : (
                <CheckCircle2 size={16} aria-hidden="true" />
              )}
              {submitting
                ? 'Submitting…'
                : photos.busy
                  ? 'Uploading evidence…'
                  : photos.failed
                    ? 'Retry or remove the failed file'
                    : 'Submit & confirm resolve'}
            </button>
          ) : acknowledged ? (
            <button
              type="button"
              disabled={Boolean(busy)}
              onClick={() => setView('resolve')}
              className="flex w-full items-center justify-center gap-2 rounded-full bg-zinc-100 py-2.5 text-small font-semibold text-zinc-950 shadow-sm transition-[background-color,transform] duration-150 ease-out hover:bg-white active:scale-[0.97] disabled:cursor-not-allowed disabled:opacity-60"
            >
              Proceed to resolve
              <ArrowRight size={16} aria-hidden="true" />
            </button>
          ) : canNavigate ? (
            <button
              type="button"
              disabled={Boolean(busy)}
              onClick={respond}
              className="flex w-full items-center justify-center gap-2 rounded-full bg-red-500 py-2.5 text-small font-semibold text-white shadow-sm transition-[background-color,transform] duration-150 ease-out hover:bg-red-400 active:scale-[0.97] disabled:cursor-not-allowed disabled:opacity-60"
            >
              <Navigation size={16} aria-hidden="true" />
              Respond to SOS
            </button>
          ) : (
            <button
              type="button"
              disabled={Boolean(busy)}
              onClick={() => run('ack', () => acknowledgePanicAlert(alert.id, user?.displayName), 'SOS acknowledged by Security')}
              className="flex w-full items-center justify-center gap-2 rounded-full bg-red-500 py-2.5 text-small font-semibold text-white shadow-sm transition-[background-color,transform] duration-150 ease-out hover:bg-red-400 active:scale-[0.97] disabled:cursor-not-allowed disabled:opacity-60"
            >
              {busy === 'ack' ? <Loader2 size={16} className="animate-spin" aria-hidden="true" /> : <ShieldCheck size={16} aria-hidden="true" />}
              {busy === 'ack' ? 'Acknowledging…' : 'Acknowledge'}
            </button>
          )}
        </footer>
      </section>
    </div>
  )
}
