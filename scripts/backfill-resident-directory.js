#!/usr/bin/env node
/**
 * Fills `resident_directory/{uid}` for residents who already exist.
 *
 * The triggers in functions/residentDirectory.js only fire on a WRITE, so on
 * the day they deploy the collection is empty and the Guardhouse's report
 * picker is empty with it. This walks the existing residents once and builds
 * the projection for each. Run it immediately after deploying the functions,
 * and again only if the projection is ever suspected of having drifted — it
 * is idempotent, and it skips documents that are already correct.
 *
 * Usage, from the repository root:
 *
 *   node scripts/backfill-resident-directory.js            # report only
 *   node scripts/backfill-resident-directory.js --write    # actually write
 *
 * Credentials come from GOOGLE_APPLICATION_CREDENTIALS or from an active
 * `gcloud auth application-default login`, the same as the other scripts here.
 * Nothing in this file holds a key.
 */

// RESOLVED FROM functions/, NOT scripts/.
//
// This script reuses the projection logic from functions/residentDirectory.js
// rather than copying it, and that module requires `firebase-admin` from
// functions/node_modules. Requiring it from scripts/node_modules here would
// load a SECOND, independent copy of the SDK: the app initialised below would
// be invisible to the functions module, which fails at import with "The
// default Firebase app does not exist". One instance, shared by both.
const admin = require('../functions/node_modules/firebase-admin')

const WRITE = process.argv.includes('--write')
const PROJECT_ID = process.env.GCLOUD_PROJECT || process.env.FIREBASE_PROJECT || undefined

// Credentials, in the order the other scripts here use them:
// scripts/serviceAccountKey.json (see grant-access.js) first, then whatever
// the environment provides (GOOGLE_APPLICATION_CREDENTIALS, or an active
// application-default login). Resolved through `path` rather than a bare
// string so this works from a POSIX-style shell on Windows, where a
// `/c/Users/...` path handed to Node resolves to nothing.
const path = require('path')
const fs = require('fs')

const KEY_PATH = path.join(__dirname, 'serviceAccountKey.json')
let credential
let projectId = PROJECT_ID
if (fs.existsSync(KEY_PATH)) {
  const key = require(KEY_PATH)
  credential = admin.credential.cert(key)
  projectId = projectId || key.project_id
} else {
  credential = admin.credential.applicationDefault()
}

admin.initializeApp({ credential, projectId })
const db = admin.firestore()

// The projection logic itself is NOT duplicated here — it is required from the
// functions module, so a change to the field precedence cannot be applied to
// live writes and missed by the backfill.
const { _internals } = require('../functions/residentDirectory')
const { project, same, DIRECTORY_COLLECTION } = _internals

async function main() {
  const [residents, users, staff, existing] = await Promise.all([
    db.collection('residents').get(),
    db.collection('users').get(),
    db.collection('staff_accounts').get(),
    db.collection(DIRECTORY_COLLECTION).get(),
  ])

  const usersById = new Map(users.docs.map((d) => [d.id, d.data()]))
  const residentsById = new Map(residents.docs.map((d) => [d.id, d.data()]))
  const staffIds = new Set(staff.docs.map((d) => d.id))
  const existingById = new Map(existing.docs.map((d) => [d.id, d.data()]))

  // Every uid that has either source document, minus staff.
  const uids = new Set([...residentsById.keys(), ...usersById.keys()])
  staffIds.forEach((id) => uids.delete(id))

  let written = 0
  let unchanged = 0
  let removed = 0

  // Chunked batches: Firestore caps a batch at 500 operations.
  let batch = db.batch()
  let pending = 0
  const flush = async () => {
    if (!pending) return
    if (WRITE) await batch.commit()
    batch = db.batch()
    pending = 0
  }

  for (const uid of uids) {
    const next = project(residentsById.get(uid) || null, usersById.get(uid) || null)
    if (!next) continue
    if (existingById.has(uid) && same(existingById.get(uid), next)) {
      unchanged += 1
      continue
    }
    batch.set(
      db.collection(DIRECTORY_COLLECTION).doc(uid),
      { ...next, updatedAt: admin.firestore.FieldValue.serverTimestamp() },
      { merge: true },
    )
    written += 1
    if ((pending += 1) >= 400) await flush()
  }

  // Anything in the directory that is no longer a resident — a deleted
  // account, or a uid that has since become staff.
  for (const uid of existingById.keys()) {
    if (uids.has(uid)) continue
    batch.delete(db.collection(DIRECTORY_COLLECTION).doc(uid))
    removed += 1
    if ((pending += 1) >= 400) await flush()
  }

  await flush()

  console.log(
    `${WRITE ? 'Wrote' : 'Would write'} ${written}, ${WRITE ? 'removed' : 'would remove'} ${removed}, ` +
      `left ${unchanged} unchanged (${uids.size} residents, ${staffIds.size} staff skipped).`,
  )
  if (!WRITE) console.log('Dry run. Re-run with --write to apply.')
}

main().then(
  () => process.exit(0),
  (err) => {
    console.error('Backfill failed:', err && err.message ? err.message : err)
    process.exit(1)
  },
)
