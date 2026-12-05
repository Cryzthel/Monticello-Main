import { useEffect, useId, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { CheckCircle2, Loader2, TriangleAlert, X } from '@shared/icons'
import {
  RESOLUTION_NOTES_MAX,
  RESOLUTION_NOTES_MIN,
  RESOLUTION_PHOTOS_MAX,
  RESOLUTION_VIDEOS_MAX,
} from '@shared/lib/dispatchStage'
import { GUARD_STAGE_LABELS, incidentReference } from '@/lib/dispatch'
import { useEvidenceUploads } from '@shared/hooks/useEvidenceUploads'
import { useDialogFocus } from '@shared/hooks/useDialogFocus'
import EvidenceUploader from '@shared/components/EvidenceUploader'
import { categoryLabel } from '@shared/lib/incidentCategories'
import { incidentAddress } from '@shared/lib/incidentDetail'
import { formatDateTime } from '@shared/lib/dates'
import { displayPersonName } from '@shared/lib/identity'

/**
 * Resolve Incident: a summary of the call, then the two things the rules will
 * not close it without.
 *
 *   Notes     10–1000 characters
 *   Photos    1–6 photos of the scene as it was left
 *
 * ── WHAT THIS FORM USED TO ASK (removed 2026-12-04) ───────────────────────
 * Two pick-lists stood in front of the notes: "What happened?", a required
 * single choice from eight outcome categories, and "What was done?", an
 * optional multi-select of eight investigation tags. Both are gone.
 *
 * They were a second, coarser account of what the notes already say, and
 * they were asked of a person standing at a scene with a phone in one hand.
 * The outcome in particular was REQUIRED, so a call could not be closed
 * until an officer had read eight options and decided which of them this
 * was — a decision with no operational consequence, since nothing downstream
 * branches on the value. What the record actually needs is the officer's own
 * sentence and a photograph of the scene, and those are what it still
 * demands.
 *
 * firestore.rules was relaxed to match (`validResolution`): the vocabulary
 * check still applies to an outcome that IS present, so the resolutions
 * already in the history remain valid and reinstating the field would need
 * no rules change.
 *
 * ── AND WHAT IT NOW SHOWS ─────────────────────────────────────────────────
 * The modal opened with nothing but a reference code, so an officer writing
 * the closing note had the call's own details behind the scrim. The summary
 * card states the five things worth re-reading at that moment — category,
 * resident, address, when it came in, where it stands — so the note can be
 * written against the facts rather than from memory.
 *
 * `onSubmit({ notes, photoUrls, videoUrls, videoMeta })` must resolve true
 * once the write has landed. The modal closes only then. On false it stays
 * open, with everything the officer entered intact, and the drawer's receipt
 * says why.
 */
export default function ResolveIncidentModal({ open, report, busy, onSubmit, onCancel }) {
  const [notes, setNotes] = useState('')
  const [touched, setTouched] = useState(false)
  const photos = useEvidenceUploads({ maxPhotos: RESOLUTION_PHOTOS_MAX, maxVideos: RESOLUTION_VIDEOS_MAX })
  const notesId = useId()
  const cancelRef = useRef(onCancel)
  cancelRef.current = onCancel
  const busyRef = useRef(busy)
  busyRef.current = busy
  const { reset } = photos

  useEffect(() => {
    if (!open) return undefined
    setNotes('')
    setTouched(false)
    reset()
    const onKeyDown = (event) => {
      if (event.key === 'Escape' && !busyRef.current) cancelRef.current()
    }
    document.addEventListener('keydown', onKeyDown)
    return () => {
      document.removeEventListener('keydown', onKeyDown)
      // Closing cancels what is still uploading. The hook outlives the
      // dialog (this component stays mounted), so without this a cancelled
      // resolve kept uploading and landed files nothing would reference.
      reset()
    }
  }, [open, reset])

  const panelRef = useRef(null)
  useDialogFocus({ open: open && Boolean(report), containerRef: panelRef })

  if (!open || !report) return null

  // The stage this call is at as the officer closes it — "Arrived on scene"
  // in the ordinary case, "En route" when they are resolving from the road.
  // `onSceneAt` is what distinguishes the two, exactly as StageStepper reads
  // it, so the summary cannot claim an arrival the console never saw.
  const stage = report.onSceneAt ? 'on_site' : report.dispatchStage || 'none'
  const trimmed = notes.trim()
  const notesOk = trimmed.length >= RESOLUTION_NOTES_MIN && trimmed.length <= RESOLUTION_NOTES_MAX
  const photosOk = photos.photoUrls.length >= 1 && !photos.busy && !photos.failed
  const ready = notesOk && photosOk

  const missing = [
    !notesOk && `notes of at least ${RESOLUTION_NOTES_MIN} characters`,
    photos.photoUrls.length < 1 && 'at least one photo',
    photos.failed && 'the failed upload retried or removed',
  ].filter(Boolean)

  const submit = (event) => {
    event.preventDefault()
    setTouched(true)
    if (!ready || busy) return
    onSubmit({
      notes: trimmed,
      photoUrls: photos.photoUrls,
      videoUrls: photos.videoUrls,
      videoMeta: photos.videoMeta,
    })
  }

  return createPortal(
    <div
      className="dialog-scrim fixed inset-0 z-[calc(var(--z-modal)_+_1)] flex items-end justify-center bg-scrim sm:items-center sm:p-4"
      onClick={() => !busy && onCancel()}
      role="presentation"
    >
      <form
        ref={panelRef}
        role="dialog"
        aria-modal="true"
        aria-labelledby="resolve-title"
        onClick={(event) => event.stopPropagation()}
        onSubmit={submit}
        className="card dialog-panel flex max-h-[80dvh] w-full max-w-lg flex-col overflow-hidden rounded-b-none bg-base-900 shadow-modal sm:rounded-b-xl"
      >
        <header className="flex shrink-0 items-start gap-3 border-b border-hairline px-6 py-3.5">
          <span className="flex h-9 w-9 shrink-0 items-center justify-center rounded-lg bg-success/15 text-success ring-1 ring-inset ring-success/30">
            <CheckCircle2 size="md" aria-hidden="true" />
          </span>
          <div className="min-w-0 flex-1">
            <h2 id="resolve-title" className="type-h3 text-text-primary">
              Resolve incident
            </h2>
            <p className="font-mono text-small text-text-muted">{incidentReference(report.id)}</p>
          </div>
          <button
            type="button"
            onClick={onCancel}
            disabled={busy}
            aria-label="Close"
            className="icon-btn icon-btn-sm -mr-1.5"
          >
            <X size="sm" />
          </button>
        </header>

        <div className="custom-scrollbar flex min-h-0 flex-1 flex-col gap-5 overflow-y-auto p-6">
          {/* ── CLOSING A CALL NOBODY ARRIVED AT ──────────────────────────
              Arrival is stamped automatically when the officer's own
              position reaches the pin, so an absent `onSceneAt` means the
              console never saw them get there — they resolved from the road,
              or their GPS never came good.

              It does NOT block the resolve. An officer standing at a scene
              with a bad fix must still be able to close the call, and a
              console that refuses would be choosing a tidy record over a
              finished job. But the record should not imply an arrival that
              was never observed, so it says so here, where the person
              writing the record can see it. */}
          {report && !report.onSceneAt ? (
            <p className="flex items-start gap-2 rounded-xl border border-warning/25 bg-warning/10 p-3 text-small leading-snug text-warning">
              <TriangleAlert size="sm" aria-hidden="true" className="mt-px shrink-0" />
              <span>
                No arrival was recorded for this call — your position never reached the pin. You can
                still resolve it; the record will show that nobody was logged on scene.
              </span>
            </p>
          ) : null}
          {/* ── THE CALL, IN FIVE LINES ───────────────────────────────────
              What used to sit here was the pair of pick-lists; what sits
              here now is the information an officer needs in front of them
              to write the closing note. The modal is a scrim over the
              drawer, so before this the only thing on screen from the call
              itself was its reference code in the header.

              FIVE FIELDS, chosen as the ones a closing note is written
              against: what was reported, who reported it, where, when it
              came in, and where the call stands. Everything else the drawer
              shows — the telemetry, the arrival fix, the stage timeline, the
              resident's own photos — is behind the scrim and stays there.

              A definition list, not a card of chips: these are label/value
              pairs being read, and `dl`/`dt`/`dd` is what that is. Two
              columns from `sm`, one below it, with the address spanning
              both because it is the longest and the one that must not wrap
              into a column half its length. */}
          <section className="rounded-xl border border-hairline bg-base-950/60 p-4">
            <dl className="grid grid-cols-1 gap-x-4 gap-y-3 sm:grid-cols-2">
              <SummaryField label="Category">{categoryLabel(report.category)}</SummaryField>
              <SummaryField label="Status">{GUARD_STAGE_LABELS[stage] ?? 'In progress'}</SummaryField>
              <SummaryField label="Resident">
                {displayPersonName(report.reportedByName, 'Resident')}
              </SummaryField>
              <SummaryField label="Reported">{formatDateTime(report.reportedAt)}</SummaryField>
              <SummaryField label="Location" className="sm:col-span-2">
                {incidentAddress(report)}
              </SummaryField>
            </dl>
          </section>

          <div>
            <div className="flex items-baseline justify-between gap-3">
              <label htmlFor={notesId} className="text-small font-semibold text-text-secondary">
                Notes
              </label>
              <span
                className={`font-mono text-small tabular-nums ${
                  trimmed.length > RESOLUTION_NOTES_MAX ? 'text-danger' : 'text-text-muted'
                }`}
              >
                {trimmed.length}/{RESOLUTION_NOTES_MAX}
              </span>
            </div>
            <textarea
              id={notesId}
              rows={4}
              value={notes}
              onChange={(event) => setNotes(event.target.value)}
              aria-invalid={touched && !notesOk}
              placeholder="What was found, what was done, and the state it was left in."
              className="field-textarea mt-1.5 resize-none leading-relaxed"
            />
          </div>

          <div>
            {/* THE SAME FIELD THE ANNOUNCEMENT COMPOSER USES.
                This was a bespoke grid of square tiles with a small "Add
                photo" cell wedged in among them — a different upload affordance
                from the one the rest of the product teaches, and the only one
                with no drop target, on the surface most likely to be used from
                a laptop at the gate.

                `EvidenceUploader` is the one uploader in both portals, so
                drag-and-drop, the progress ring, retry and the per-item remove
                all come with it. */}
            <EvidenceUploader
              uploads={photos}
              heading="Photos & video"
              hint={`At least one photo · up to ${RESOLUTION_PHOTOS_MAX} photos and ${RESOLUTION_VIDEOS_MAX} videos (MP4, MOV, WebM, AVI). Clips over 25 MB are compressed.`}
              disabled={busy}
              capture="environment"
              inputLabel="Add scene photos or video"
            />
          </div>
        </div>

        <footer className="flex shrink-0 flex-col gap-2 border-t border-hairline px-6 py-3 sm:flex-row sm:items-center sm:justify-between">
          <p className="flex min-w-0 items-center gap-1.5 text-small text-text-muted" aria-live="polite">
            {touched && missing.length ? (
              <>
                <TriangleAlert size="sm" className="shrink-0 text-warning" aria-hidden="true" />
                <span>Still needs {missing.join(', ')}.</span>
              </>
            ) : photos.busy ? (
              'Uploading evidence…'
            ) : (
              'The resident is asked to rate the response.'
            )}
          </p>
          <div className="flex shrink-0 gap-2">
            <button type="button" onClick={onCancel} disabled={busy} className="btn btn-sm btn-outline flex-1 sm:flex-none">
              Cancel
            </button>
            <button
              type="submit"
              disabled={busy || (touched && !ready) || photos.busy}
              className="btn btn-sm btn-brand flex-1 sm:flex-none"
            >
              {busy ? <Loader2 size="sm" className="animate-spin" aria-hidden="true" /> : <CheckCircle2 size="sm" aria-hidden="true" />}
              Submit & complete
            </button>
          </div>
        </footer>
      </form>
    </div>,
    document.body,
  )
}

/**
 * One label/value pair in the summary. `dt`/`dd` rather than two spans: the
 * card is a definition list, and a screen reader reading it as one is the
 * whole reason to use the element.
 */
function SummaryField({ label, children, className = '' }) {
  return (
    <div className={`min-w-0 ${className}`}>
      <dt className="text-small text-text-muted">{label}</dt>
      <dd className="mt-0.5 break-words text-body font-medium text-text-primary">{children}</dd>
    </div>
  )
}
