import { attachGuardPhotos } from '@shared/lib/guardPhotos'
import { doc, serverTimestamp, writeBatch } from 'firebase/firestore'
import { subscribeWithRetry } from '@shared/lib/liveSubscribe'
import { auth, db } from '@shared/lib/firebase'
import {
  SETTINGS_COLLECTION,
  SETTINGS_DOC,
  SMS_RECIPIENTS_MAX,
  commitSettings,
  readMeta,
  sanitizeSettings,
} from '@shared/lib/systemSettingsStore'

/**
 * The Firestore half of the notification preferences (schema and store:
 * systemSettingsStore.js).
 *
 * The read is live (`onSnapshot`), so a siren switched off in Admin ›
 * Settings reaches every open guardhouse console within a second.
 */

const settingsRef = () => doc(db, SETTINGS_COLLECTION, SETTINGS_DOC)

/** Subscribe the store to the settings document. Returns the unsubscribe. */
export function watchSettings() {
  commitSettings({ values: undefined, status: 'loading' })
  return subscribeWithRetry(
    settingsRef(),
    (snap) => {
      const raw = snap.exists() ? snap.data() : null
      commitSettings({
        values: sanitizeSettings(raw ?? {}),
        status: raw ? 'live' : 'default',
        meta: readMeta(raw),
      })
    },
    (error) => {
      // Denied (rules not yet deployed) or offline. Defaults are the original
      // behaviour, so this is a safe place to land — but it is recorded, and
      // the Settings page says so rather than pretending a save took effect.
      console.warn(`[settings] could not read ${SETTINGS_COLLECTION}/${SETTINGS_DOC}:`, error?.code ?? error)
      commitSettings({ values: sanitizeSettings({}), status: 'error', error: error?.code ?? 'unknown' })
    },
  )
}

function stamp() {
  const user = auth.currentUser
  return {
    updatedAt: serverTimestamp(),
    updatedBy: { uid: user?.uid ?? null, name: user?.displayName || user?.email || null },
  }
}

/**
 * Save one or more settings groups, stamped with who saved them.
 *
 * ── WHAT `merge: true` DOES AND DOES NOT MERGE ──────────────────────────────
 * Maps merge RECURSIVELY, so `{ sos: { sirenEnabled } }` leaves the rest of
 * `sos` alone — hotlines and the escalation window survive a switch being
 * flipped. Arrays do NOT merge: writing `hotlines` replaces the whole list,
 * which is what you want for a list the admin is editing as a list.
 *
 * Callers still hand over a whole sanitized group rather than a loose field,
 * for a different reason: `sanitizeSettings` is what clamps these values, and
 * writing a group that has been through it is what keeps a value the form
 * never validated — a pasted number, an old build's field — out of the
 * document the mobile app reads.
 *
 * ── THE RESIDENT MIRROR ─────────────────────────────────────────────────────
 * The first three `sos.hotlines` are the guardhouse numbers the resident app
 * texts when an SOS cannot reach the server. Residents may not read this
 * document, so a save that carries `sos` also writes them to
 * `system_settings/resident_sos`, in the same batch: the two can never
 * disagree, and a failed save changes neither.
 *
 * @param {object} groups e.g. `{ sos: {...} }` or several groups at once.
 */
export async function saveSettings(groups) {
  const batch = writeBatch(db)
  const stamped = stamp()
  batch.set(settingsRef(), { ...groups, ...stamped }, { merge: true })
  if (Array.isArray(groups?.sos?.hotlines)) {
    // Each number that belongs to a guard carries their uid and photo, so
    // the resident app can put a face on the row. Resolved BEFORE the batch
    // commits, and never throwing: a lookup that fails writes the numbers
    // exactly as they were typed. See attachGuardPhotos.
    const smsRecipients = await attachGuardPhotos(
      groups.sos.hotlines.slice(0, SMS_RECIPIENTS_MAX),
    )
    batch.set(doc(db, SETTINGS_COLLECTION, 'resident_sos'), {
      smsRecipients,
      ...stamped,
    })
  }
  return batch.commit()
}
