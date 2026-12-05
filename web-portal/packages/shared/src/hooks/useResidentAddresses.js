import { useCallback, useMemo } from 'react'
import { collection, query } from 'firebase/firestore'
import { httpsCallable } from 'firebase/functions'

import { useLiveCollection } from '@shared/hooks/useLiveCollection'
import { db, functions } from '@shared/lib/firebase'

/**
 * The resident picker's directory — names and addresses, and NOT contact
 * details.
 *
 * ── WHAT THIS USED TO DO, AND WHY IT CHANGED (audit, 2026-11-24) ────────────
 *
 * This hook used to stream the whole `residents` collection AND the whole
 * `users` collection and merge them here, then hand the component a list in
 * which every entry carried a phone number and an email address. The report
 * modal displays contact details for ONE selected resident, so all but one of
 * those were pure surplus — but they had already crossed the wire, so they sat
 * in the Network tab, in memory and in Firestore's offline cache on every
 * officer's machine. Unverified registrations were in there too.
 *
 * There is no way to narrow that from the client: the Firestore client SDKs
 * have no field projection, so a document you may read is a document you read
 * entirely. The fix had to put a smaller document on the wire, which is
 * `resident_directory/{uid}` — maintained server-side by the triggers in
 * functions/residentDirectory.js, carrying name, Phase/Block/Lot and a
 * verified flag, and nothing else.
 *
 * Contact details now come from `getResidentContact`, one resident per call,
 * staff-only, checked against `staff_accounts` on the server. `loadContact`
 * below is that call; the modal fires it when a resident is actually chosen.
 *
 * The merge precedence that used to live here now lives in the trigger, which
 * is the only place it can live if the projection and the Admin console are to
 * agree. Do not reintroduce a `users` read here to "fill in" a blank — a blank
 * means the projection is wrong and the trigger is where it gets fixed.
 */

export function addressLabel({ phase, block, lot }) {
  return [phase && `Phase ${phase}`, block && `Block ${block}`, lot && `Lot ${lot}`]
    .filter(Boolean)
    .join(' • ')
}

export function useResidentAddresses() {
  const directoryQuery = useMemo(() => query(collection(db, 'resident_directory')), [])
  const { data: rows, loading, error } = useLiveCollection(directoryQuery)

  const residents = useMemo(
    () =>
      rows
        .map((d) => {
          const phase = d.phase ?? ''
          const block = d.block ?? ''
          const lot = d.lot ?? ''
          return {
            uid: d.id,
            name: d.name || 'Unnamed resident',
            phase,
            block,
            lot,
            label: addressLabel({ phase, block, lot }),
            hasAddress: Boolean(phase && block && lot),
            verified: Boolean(d.verified),
          }
        })
        .sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: 'base' })),
    [rows],
  )

  /**
   * The selected resident's phone and email, fetched on demand.
   *
   * Resolves `{ phone: '', email: '' }` rather than throwing when the lookup
   * fails: contact details are a convenience on a form whose real job is to
   * file a report, and a guard who cannot see a phone number should still be
   * able to finish the report.
   */
  const loadContact = useCallback(async (uid) => {
    if (!uid) return { phone: '', email: '' }
    try {
      const call = httpsCallable(functions, 'getResidentContact')
      const { data } = await call({ uid })
      return { phone: data?.phone ?? '', email: data?.email ?? '' }
    } catch {
      return { phone: '', email: '' }
    }
  }, [])

  return { residents, loading, error: error ?? null, loadContact }
}

export default useResidentAddresses
