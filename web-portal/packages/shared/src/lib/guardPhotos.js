import { collection, doc, getDoc, getDocs } from 'firebase/firestore'
import { db } from '@shared/lib/firebase'

/** Digits only, last 10 kept: the comparable part of a Philippine number. */
export function phoneKey(value) {
  const digits = String(value ?? '').replace(/\D/g, '')
  return digits.length > 10 ? digits.slice(-10) : digits
}

/**
 * Adds `uid` and `photoUrl` to each guardhouse number that belongs to a
 * security account, so the resident app can show the guard's face.
 *
 * ── WHY THE PHOTO IS COPIED AND NOT LOOKED UP ─────────────────────────────
 *
 * A resident may not read `users/{uid}` — firestore.rules makes a staff
 * account owner-or-admin — so the mobile app cannot fetch a guard's photo
 * itself. And the screen that needs it is the offline SOS fallback, which
 * runs when the phone has no connection at all. Copying the URL into
 * `system_settings/resident_sos`, which residents may read and the app
 * caches, answers both at once.
 *
 * Matching is by the last 10 digits, because an admin types "0998 598 6224"
 * where the account holds "+639985986224" and both are the same handset.
 * A number no account claims — "Main gate", a landline on a desk — simply
 * keeps its label and initials, which is the common case and not a failure.
 *
 * Never throws: a lookup that fails leaves the numbers exactly as the admin
 * typed them, because a missing photo must not cost a resident the number.
 */
export async function attachGuardPhotos(hotlines) {
  const rows = hotlines.map(({ label, number }) => ({ label, number }))
  try {
    const accounts = await getDocs(collection(db, 'staff_accounts'))
    const byPhone = new Map()
    accounts.forEach((snap) => {
      const data = snap.data() ?? {}
      const key = phoneKey(data.phone)
      // First match wins: two accounts on one handset is a data problem, not
      // something to resolve silently by picking the later one.
      if (key && data.uid && !byPhone.has(key)) byPhone.set(key, data.uid)
    })
    if (byPhone.size === 0) return rows

    return await Promise.all(
      rows.map(async (row) => {
        const uid = byPhone.get(phoneKey(row.number))
        if (!uid) return row
        try {
          const profile = await getDoc(doc(db, 'users', uid))
          const photoUrl = profile.data()?.photoUrl
          return photoUrl ? { ...row, uid, photoUrl } : { ...row, uid }
        } catch {
          return { ...row, uid }
        }
      }),
    )
  } catch {
    return rows
  }
}
