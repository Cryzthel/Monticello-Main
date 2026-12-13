import { useEffect, useRef, useState } from 'react'
import { AlertTriangle, Loader2, MapPin, MapPinOff, Navigation, ShieldCheck, Siren, X } from '@shared/icons'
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

/**
 * "just now", "4m ago", "2h ago", "46d ago".
 *
 * The days arm is not cosmetic: without it a six-week-old alert read
 * "1093h ago", which is a number nobody converts in their head and which
 * looks like a bug in the clock rather than an old record. Hours stop at two
 * days, where counting them stops being how anyone thinks about elapsed time.
 */
function formatAgo(createdAt) {
  const minutes = minutesWaiting(createdAt)
  if (minutes < 1) return 'just now'
  if (minutes < 60) return `${Math.round(minutes)}m ago`
  const hours = minutes / 60
  if (hours < 48) return `${Math.round(hours)}h ago`
  return `${Math.round(hours / 24)}d ago`
}

/**
 * "Phase 2 · Block 5 · Lot 11", from whichever of the three the alert carries.
 *
 * Separate from `address` (`propertyLabel`) rather than replacing it: the label
 * is what the resident typed and is what an officer navigates by, while these
 * three are the structured fields the estate is actually indexed on. Returns
 * null when none is present, so the row is dropped instead of printing
 * "Phase — · Block — · Lot —".
 *
 * AND null when the address ALREADY SAYS IT (2026-12-13, by request). For a
 * resident whose `propertyLabel` is their phase/block/lot — which is most of
 * them — printing both put the same location on screen twice, one line under
 * the other. Compared on letters and digits alone, so "Phase 2 Block 5 Lot 02"
 * and "Phase 2 · Block 5 · Lot 02" count as the same sentence.
 */
const squash = (value) => String(value ?? '').toLowerCase().replace(/[^a-z0-9]/g, '')

function propertyLine(alert) {
  const parts = [
    alert.phase ? `Phase ${alert.phase}` : null,
    alert.block ? `Block ${alert.block}` : null,
    alert.lot ? `Lot ${alert.lot}` : null,
  ].filter(Boolean)
  if (!parts.length) return null
  const line = parts.join(' · ')
  return squash(alert.address).includes(squash(line)) ? null : line
}

/**
 * The resolution view's summary — THREE FIELDS, and deliberately only three
 * (2026-12-13, by request): who raised it, where they are, and who answered.
 *
 * This WAS a labelled two-column list — "RESIDENT  Maria Dela Cruz" and so on,
 * one row each on hairline dividers. It read beautifully and it defeated the
 * point of the whole change: at 191px it was taller than the alert card it
 * replaced, so the resolve step still scrolled on a 768px-tall screen, which
 * is what a guardhouse desk and a landscape tablet both are. Measured, not
 * guessed.
 *
 * So the labels are gone and the hierarchy is position: the resident and the
 * location share the first row — the heading in Space Grotesk (`type-h3`),
 * the address beside it in Geist Sans — and the officer who answered sits in
 * the top-right corner, labelled once. Three facts, one row, read left to
 * right: who, where, and who is on it.
 *
 * The raised/answered timestamps used to be a fourth line here. They are gone
 * from this view: the header already says how long ago the alert came in, and
 * a guard filling in what they found does not need the clock to the minute —
 * the server stamps the resolution itself. The full history is on the SOS
 * record, which is where a time is read back from.
 *
 * ── AND IT IS PRINTED ONCE (2026-12-13, by request) ───────────────────────
 * The dialog header used to repeat the resident's name under the title and
 * the acknowledgement had its own emerald chip off to the right, so a guard
 * closing a call read the same name twice and the same answer in two places.
 * The header now carries only the title and the alert's age; everything about
 * WHO and WHERE lives here, on one divider, in no box at all.
 */
function ResolveSummary({ alert }) {
  const property = propertyLine(alert)
  return (
    <div className="flex items-start justify-between gap-4 border-b border-zinc-800/60 pb-4">
      {/* WHO AND WHERE, ON ONE ROW. `flex-wrap` rather than a fixed pair:
          at 512px a long street name plus a long resident name will not sit
          on one line, and a truncated address is worse than a wrapped one
          when it is what an officer navigates by. */}
      <div className="flex min-w-0 flex-1 flex-wrap items-baseline gap-x-3 gap-y-1">
        <h3 className="type-h3 text-zinc-100">{alert.residentName}</h3>
        <p className="flex min-w-0 items-baseline gap-1.5 text-body text-zinc-300">
          <MapPin size={14} className="shrink-0 translate-y-0.5 text-zinc-500" aria-hidden="true" />
          <span className="min-w-0">{alert.address}</span>
        </p>
        {/* The structured fields only when the address does not already say
            them (see propertyLine). */}
        {property ? <span className="font-mono text-small text-zinc-500">{property}</span> : null}
      </div>

      {/* WHO ANSWERED — top-right, labelled once. Emerald is the one accent
          on this block: it is the field that says the call has an officer. */}
      {alert.acknowledgedByName ? (
        <p className="min-w-0 shrink-0 text-right">
          <span className="block text-small text-zinc-500">Responding</span>
          <span className="block truncate text-small font-medium text-emerald-400">{alert.acknowledgedByName}</span>
        </p>
      ) : null}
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
 *   acknowledged  THE RESOLUTION FORM ITSELF: the summary, Notes, and photo
 *                 and video proof, under the title "Confirm to resolve".
 *   resolved      The live list drops resolved alerts, so the modal closes
 *                 itself; it never offers an action on one.
 *
 * ── NO STEP IN BETWEEN (2026-12-13, by request) ───────────────────────────
 * This dialog had two steps for an acknowledged alert: details, then a
 * "Proceed to resolve" button, then the form. Before that the form was
 * APPENDED BELOW the details and the officer scrolled to it. Both versions
 * put something between an officer closing a call and the two fields they
 * came to fill in.
 *
 * So for an acknowledged alert the dialog IS the form. "Confirm to resolve",
 * pressed in the SOS feed's pinned footer or on the alert's own row, opens
 * Notes and the uploader directly; there is no intermediate screen and no
 * second confirmation. The details that step used to carry are not lost —
 * resident, location, phase/block/lot and both stamps are the summary at the
 * top of the form (see `ResolveSummary`), printed once.
 *
 * The details view is what an UNANSWERED alert opens to, because its actions
 * are Respond and Acknowledge, and a form whose write `firestore.rules` would
 * refuse has no business being on screen.
 *
 * ── TWO VIEWS, EACH ENTERED FROM THE LIST (2026-12-13, by request) ────────
 *
 *   alerts list ──row──▶ details ──Back/close──▶ alerts list
 *   alerts list ──Confirm to resolve──▶ resolve ──Back──▶ alerts list
 *
 * `intent` chooses which view the dialog opens on and nothing switches
 * between them afterwards: Back on the resolution view returns to the
 * acknowledged reports, not to the alert's details. The details view
 * therefore carries no "Confirm to resolve" button — the list is where that
 * press lives, and a second copy of it here was a duplicate trigger.
 *
 * The two never share a scroll: the resolution form is not appended below the
 * alert details anywhere, and neither view scrolls on a guardhouse screen.
 *
 * ── WHICH VIEW IS THE CALLER'S DECISION, NOT THE DOCUMENT'S ───────────────
 * `intent` says what the officer pressed — "Confirm to resolve" or anything
 * else — and the form needs BOTH that and an acknowledged alert.
 *
 * Deriving it from the document alone was a trap on a live surface: an alert
 * acknowledged from another console while this dialog sat open on the details
 * view would swap "Respond to SOS" for "Submit & confirm resolve" in the same
 * place, under a finger already on its way down. Resolving an SOS is terminal
 * and its notes are optional, so that misclick closes a live emergency with
 * an empty record. With the intent gate the dialog stays where the officer
 * put it, and the resolution form is only ever something they asked for.
 *
 * Read from the LIVE alert, never from a click this console remembers: the
 * state flips because the document did, so a second console sees the form
 * unlock the moment the first guard acknowledges.
 *
 * Layout from the "Panic Alert Resolution Modal — Pro Max" reference: a dark
 * glass panel in BOTH themes (`.dark` scopes every token inside), with a
 * sticky header and a sticky footer holding the one action.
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

function PanicResolutionPanel({ alert, closing, onClose, onRespond, respondingId = null, intent = 'details' }) {
  const geofenceAlert = useSystemSettings((state) => state.values.sos.geofenceAlert)
  const { user } = useAuth()
  const [busy, setBusy] = useState(null)
  const [notice, setNotice] = useState(null)
  const [notes, setNotes] = useState('')
  const photos = useEvidenceUploads({ maxPhotos: RESOLUTION_PHOTOS_MAX, maxVideos: RESOLUTION_VIDEOS_MAX })

  const panelRef = useRef(null)
  useDialogFocus({ open: !closing, containerRef: panelRef })

  // The form belongs to ONE alert: switching alerts clears the notes and
  // cancels uploads still in flight, so proof never lands on the wrong SOS.
  const { reset } = photos
  useEffect(() => {
    setNotes('')
    setNotice(null)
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
   * The resolution form: asked for by the caller AND allowed by the live
   * document.
   *
   * The `acknowledged` half is read from the document, not from a click this
   * console remembers — `alert` is the document as the server has it, so it
   * can move under an open dialog, and an officer must never be left filling
   * in a form whose write the state machine (and firestore.rules) will
   * refuse. Derived rather than corrected in an effect, so there is no frame
   * on which the wrong view is painted.
   */
  const resolving = acknowledged && intent === 'resolve'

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

  /**
   * The submit gate: an SOS resolution needs WRITTEN NOTES AND EVIDENCE
   * (2026-12-13, by request — evidence joined notes as required).
   *
   * Notes are checked on the TRIMMED value, because a box holding three
   * spaces is an empty record with extra steps. Evidence is counted from the
   * UPLOADED urls, not from the tiles on screen: a file still compressing or
   * still in flight is not evidence yet, and a failed one never will be. So
   * `photoUrls`/`videoUrls`, which the hook only fills once storage has the
   * object — the same test the incident resolve modal makes.
   *
   * Either kind counts. The field is photo AND video evidence, and an
   * officer who filmed a scene has not documented it less than one who
   * photographed it.
   *
   * The button is disabled rather than allowed-then-rejected, and what is
   * missing is named under it: a control that does nothing when pressed and
   * says nothing about why is the worst of the three options.
   */
  const notesOk = notes.trim().length > 0
  const evidenceOk = photos.photoUrls.length + photos.videoUrls.length > 0
  const missing = [
    !notesOk && 'resolution notes',
    !evidenceOk && 'a photo or video',
    photos.failed && 'the failed upload retried or removed',
  ].filter(Boolean)
  const blocked = Boolean(busy) || photos.busy || missing.length > 0

  // The footer holds an action on the resolve view and on an UNANSWERED
  // alert; an answered one has none, and then only a notice can keep it.
  const footerHasContent = resolving || !acknowledged || Boolean(notice)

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
        /* The resolution view is a PAGE, not a dialog squeezed into a
           phone's width: wider, so the summary, the notes and the evidence
           grid each get a full line and the whole flow fits a guardhouse
           screen without scrolling. The alert view stays narrow — it is a
           handful of facts and one action. */
        className={`dark ${closing ? 'dialog-panel-out' : 'dialog-panel'} relative flex max-h-[92dvh] w-full flex-col overflow-hidden rounded-2xl border border-zinc-800/80 bg-zinc-950 text-zinc-100 shadow-2xl ${
          resolving ? 'max-w-lg' : 'max-w-md'
        }`}
      >
        {/* ══ STICKY HEADER ══ */}
        <header className="flex shrink-0 items-start justify-between gap-4 border-b border-zinc-800/80 bg-zinc-950/80 px-6 py-4 backdrop-blur-xl">
          <div className="flex min-w-0 items-center gap-3">
            {/* NO LEADING ICON ON THE RESOLVE VIEW (2026-12-13, by request):
                the title sits on its own, as plain type. The siren badge
                stays on the details view, where it is not decoration — it
                pulses while an alarm is unanswered and stops when it is
                not. */}
            {resolving ? null : (
              <span className="relative flex h-10 w-10 shrink-0 items-center justify-center rounded-xl border border-red-500/20 bg-red-500/10 text-red-400">
                {!acknowledged ? (
                  <span aria-hidden="true" className="absolute inset-0 animate-ping rounded-xl bg-red-500/20 motion-reduce:hidden" />
                ) : null}
                <Siren size={20} className="relative" aria-hidden="true" />
              </span>
            )}
            <div className="min-w-0">
              <h2 className="type-h3 text-zinc-100">{resolving ? 'Confirm to resolve' : 'Panic alert'}</h2>
              {/* The age and nothing else. The resident, the address and the
                  acknowledgement are the summary below — printed once. */}
              {/* On the resolve view this is the age ALONE — the summary
                  below names the responding officer, and saying "Responding"
                  here as well printed the same word twice. The details view
                  keeps the state, where it is the only thing saying it. */}
              <p className="font-mono text-small text-zinc-400">
                {resolving
                  ? formatAgo(alert.createdAt)
                  : `${formatAgo(alert.createdAt)} · ${acknowledged ? 'Responding' : 'Active emergency'}`}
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
        <div className="custom-scrollbar min-h-0 flex-1 space-y-5 overflow-y-auto overscroll-contain px-6 py-4">
          {resolving ? (
            /* ══ CONFIRM TO RESOLVE ══
               Summary on a divider, then the record the officer is here to
               write. No wrapper card around the fields: the dialog is the
               container, and a box inside a box inside a modal was three
               frames deep for two inputs. */
            <div className="step-enter space-y-4">
              <ResolveSummary alert={alert} />

              <div className="space-y-4">
                <div className="space-y-2">
                  {/* "Notes", matching the incident resolve modal, and
                      REQUIRED since 2026-12-13 by request.
                      It was optional, deliberately: an SOS is a person in
                      trouble, and a console that will not close one until
                      the officer has written a paragraph is choosing a tidy
                      record over an answered emergency. The estate has
                      decided the opposite — an SOS resolution is now a
                      written record or it is not a resolution, and since
                      the same day a photographed or filmed one too. Note
                      what that costs: an officer who cannot type, or whose
                      camera or connection will not cooperate, cannot close
                      the call at all, and the alert stays open until they
                      can. That is the trade the estate chose — a complete
                      record over a closable one. */}
                  {/* STEP LABELS — the same shape for both fields, so the
                      view reads top to bottom as: this is the call, write
                      what happened, attach the proof, submit. */}
                  <div className="flex items-baseline justify-between gap-3">
                    <label htmlFor="sos-resolution-notes" className="flex min-w-0 items-baseline gap-2">
                      <span className="font-mono text-small font-semibold text-zinc-500">1</span>
                      <span className="font-heading truncate text-body font-bold text-zinc-200">Notes</span>
                    </label>
                    <span className="shrink-0 text-small text-zinc-500">Required</span>
                  </div>
                  <textarea
                    id="sos-resolution-notes"
                    rows={2}
                    value={notes}
                    disabled={submitting}
                    onChange={(event) => setNotes(event.target.value.slice(0, RESOLUTION_NOTES_MAX))}
                    required
                    aria-required="true"
                    placeholder="What was found, what was done, and the state it was left in."
                    className="w-full resize-none rounded-xl border border-zinc-800/80 bg-zinc-950/60 p-3 text-body text-zinc-200 placeholder-zinc-500 transition-colors duration-150 focus:border-zinc-600 focus:outline-none disabled:opacity-60"
                  />
                </div>

                {/* Tagged, not burned in: the server's resolution time is the
                    stamp, rendered over the photo wherever it is shown. */}
                <div className="space-y-2">
                  <p className="flex items-baseline justify-between gap-3">
                    <span className="flex min-w-0 items-baseline gap-2">
                      <span className="font-mono text-small font-semibold text-zinc-500">2</span>
                      <span className="font-heading text-body font-bold text-zinc-200">Photo &amp; video evidence</span>
                    </span>
                    <span className="shrink-0 text-small text-zinc-500">Required</span>
                  </p>
                  <EvidenceUploader
                    uploads={photos}
                    heading={null}
                    compact
                    disabled={submitting}
                    inputLabel="Add photo or video proof"
                  />
                </div>
              </div>
            </div>
          ) : (
          /* ══ STEP 1: ALERT DETAILS ══ */
          <>
          {/* STATUS & RESIDENT — inline type on dividers, not pills in a
              card. Normally an unanswered alert; acknowledged only when
              another console answered it while this dialog was open, and the
              line has to say so rather than keep claiming nobody has. */}
          <div className="space-y-3">
            {acknowledged ? (
              <p className="flex items-center gap-1.5 text-small font-semibold text-emerald-400">
                <ShieldCheck size={12} aria-hidden="true" />
                <span className="truncate">
                  Acknowledged by Security{alert.acknowledgedByName ? ` · ${alert.acknowledgedByName}` : ''}
                </span>
              </p>
            ) : (
              <p className="flex items-center gap-1.5 text-small font-semibold text-red-400">
                <span aria-hidden="true" className="h-1.5 w-1.5 animate-pulse rounded-full bg-current motion-reduce:animate-none" />
                Awaiting acknowledgement
              </p>
            )}
            <div>
              <h3 className="type-h3 text-zinc-100">{alert.residentName}</h3>
              <p className="mt-0.5 flex items-center gap-1.5 text-small text-zinc-400">
                <MapPin size={14} className="shrink-0 text-zinc-500" aria-hidden="true" />
                <span className="min-w-0 flex-1 truncate">{alert.address}</span>
                {/* A location tool, not a stage action: the officer who
                    acknowledged can still get directions from here. */}
                {mine && canNavigate && !responding ? (
                  <button
                    type="button"
                    onClick={() => onRespond?.(alert)}
                    className="inline-flex shrink-0 items-center gap-1 text-small font-medium text-zinc-300 transition-colors duration-150 hover:text-zinc-100 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-zinc-500"
                  >
                    <Navigation size={12} aria-hidden="true" />
                    Directions
                  </button>
                ) : null}
              </p>
              {propertyLine(alert) ? (
                <p className="mt-0.5 pl-[19px] font-mono text-small text-zinc-500">{propertyLine(alert)}</p>
              ) : null}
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

          {/* What happens next. The footer's one action answers the alert;
              resolving it is a separate press, on the SOS panel, later. */}
          <p className="text-small leading-relaxed text-zinc-500">
            {acknowledged
              ? 'This SOS has been answered. Close it with Confirm to resolve, on the alerts list.'
              : canNavigate
                ? 'Respond to acknowledge this SOS and start navigation. Resolving it is the next step, once Security has acknowledged.'
                : 'This SOS has no GPS fix — go by the address above. Acknowledge it so every console knows it is being handled.'}
          </p>
          </>
          )}
        </div>

        {/* ══ STICKY FOOTER — the ONE action for this state ══
            Rendered only when it HAS something. An acknowledged alert's
            details view has no action left (its resolution is reached from
            the alerts list), and an empty bar with a top border and padding
            is a strip of furniture that says nothing. */}
        {footerHasContent ? (
        <footer className="flex shrink-0 flex-col gap-2.5 border-t border-zinc-800/80 bg-zinc-950/80 px-6 py-4 backdrop-blur-xl">
          {/* Why the button will not press — named, not implied. Not while an
              upload is still running or a submit is in flight: the button's
              own label says that, and two messages about one control
              disagree the moment one of them lags. */}
          {resolving && missing.length > 0 && !photos.busy && !submitting ? (
            <p className="text-small leading-snug text-zinc-500">Still needs {missing.join(' and ')}.</p>
          ) : null}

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
            /* ONE control (2026-12-13, by request): submit. Back is gone —
               the X in the header is this view's way out, and a second
               leave-without-saving control beside the only action that saves
               was a choice nobody needed to be offered twice. */
            <button
              type="button"
              disabled={blocked}
              aria-disabled={blocked}
              onClick={() =>
                run('resolve', () => resolvePanicAlert(alert.id, { notes, photoUrls: photos.photoUrls, videoUrls: photos.videoUrls, videoMeta: photos.videoMeta }), 'SOS alert resolved', () => onClose?.())
              }
              className="flex w-full items-center justify-center gap-2 rounded-full bg-zinc-100 py-2.5 text-small font-semibold text-zinc-950 shadow-sm transition-[background-color,transform] duration-150 ease-out hover:bg-white active:scale-[0.97] disabled:cursor-not-allowed disabled:opacity-60"
            >
              {submitting || photos.busy ? <Loader2 size={16} className="animate-spin" aria-hidden="true" /> : null}
              {submitting
                ? 'Submitting…'
                : photos.busy
                  ? 'Uploading evidence…'
                  : photos.failed
                    ? 'Retry or remove the failed file'
                    : 'Submit & confirm resolve'}
            </button>
          ) : acknowledged ? null : canNavigate ? (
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
        ) : null}
      </section>
    </div>
  )
}
