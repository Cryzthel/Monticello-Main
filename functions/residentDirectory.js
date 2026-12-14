/**
 * THE RESIDENT DIRECTORY PROJECTION — least-privilege resident data for the
 * Guardhouse console.
 *
 * ── WHY THIS EXISTS ─────────────────────────────────────────────────────────
 *
 * The Guardhouse's "File a report" modal needs to pick a resident: a name and
 * a Phase/Block/Lot label, nothing more, until one is chosen. It used to get
 * that by streaming the WHOLE `residents` collection AND the whole `users`
 * collection into the officer's browser (`useResidentAddresses`), then
 * throwing away every field it did not need.
 *
 * That is a real exposure and not a theoretical one: Firestore has no
 * server-side field projection in the client SDKs — a client that may read a
 * document reads ALL of it. So every officer's browser held every resident's
 * phone number and email address, for verified and UNVERIFIED residents
 * alike, and every one of those documents was sitting in the Network tab and
 * in the offline cache. Narrowing the UI did nothing; the data had already
 * crossed the wire.
 *
 * The only fix that actually removes the data from the client is to put a
 * DIFFERENT, SMALLER DOCUMENT on the wire. That is this collection:
 *
 *   resident_directory/{uid}
 *     name      string   display name, already resolved across both sources
 *     phase     string   \
 *     block     string    >  the address the picker groups and labels by
 *     lot       string   /
 *     verified  boolean  whether the resident may be filed against
 *     updatedAt Timestamp when this projection was last rebuilt
 *
 * There is deliberately NO phone and NO email here. The modal does show the
 * contact details of the ONE resident an officer has selected, and that single
 * lookup goes through `getResidentContact` below — authenticated, staff-only,
 * one resident per call, and auditable in the function logs. A directory of
 * 400 phone numbers and a single lookup of the one you are filing about are
 * very different things to leave in a browser.
 *
 * ── WHY A TRIGGER AND NOT A QUERY ───────────────────────────────────────────
 *
 * The projection is derived from two documents that both change on their own
 * schedule (`residents/{uid}`, written by verification review, and
 * `users/{uid}`, written by the resident's own profile edits), so it is
 * rebuilt from BOTH whenever either one moves. Reading both inside the trigger
 * rather than merging deltas keeps the merge precedence in exactly one place —
 * it has to agree with what the Admin console shows, and two copies of that
 * precedence would drift the first time either side changed.
 *
 * The write is skipped when nothing the projection cares about actually
 * changed. Residents' documents are touched by fields this collection does not
 * carry (review notes, ID URLs, timestamps), and without that guard each of
 * those would fan out into a directory write and, from there, into a snapshot
 * delivered to every signed-in console.
 */

const functions = require("firebase-functions");
const admin = require("firebase-admin");

const db = admin.firestore();

const DIRECTORY_COLLECTION = "resident_directory";
const STAFF_COLLECTION = "staff_accounts";

/** Verification values that count as "may be filed against". */
const VERIFIED_VALUES = new Set(["verified", "approved", "accepted"]);

const norm = (value) => String(value === undefined || value === null ? "" : value).trim();

/**
 * The projection for one resident, or null if there is nothing to publish.
 *
 * FIELD PRECEDENCE MIRRORS THE CLIENT. `users/{uid}` is the resident's own
 * profile and wins on address, because that is the copy they maintain; the
 * verification record fills the gaps and is the only authority on whether the
 * account is verified. This is the same order `useResidentAddresses` applied
 * when it did the merge in the browser.
 */
function project(residentData, profileData) {
  const r = residentData || {};
  const p = profileData || {};

  // Nothing to publish for a uid that has neither record.
  if (!residentData && !profileData) return null;

  const phase = norm(p.phase) || norm(r.phase) || norm(r.propertyPhase);
  const block = norm(p.block) || norm(r.block) || norm(r.propertyBlock);
  const lot = norm(p.lot) || norm(r.lot) || norm(r.propertyLot);

  const name =
    norm(r.name) || norm(r.fullName) || norm(p.fullName) || norm(p.name) || "Unnamed resident";

  const state = norm(r.verificationStatus) || norm(r.status);

  return {
    name,
    phase,
    block,
    lot,
    verified: VERIFIED_VALUES.has(state.toLowerCase()),
  };
}

/** True when two projections would render identically. */
function same(a, b) {
  if (!a || !b) return a === b;
  return (
    a.name === b.name &&
    a.phase === b.phase &&
    a.block === b.block &&
    a.lot === b.lot &&
    a.verified === b.verified
  );
}

/**
 * Rebuilds `resident_directory/{uid}` from both source documents.
 *
 * Staff accounts are skipped: `staff_accounts/{uid}` and `users/{uid}` share a
 * uid, so without this a guard or administrator would appear in the resident
 * picker as an "Unnamed resident" with no address — which is exactly how they
 * used to appear before the client-side filter that this replaces.
 */
async function rebuild(uid) {
  const [residentSnap, profileSnap, staffSnap] = await Promise.all([
    db.collection("residents").doc(uid).get(),
    db.collection("users").doc(uid).get(),
    db.collection(STAFF_COLLECTION).doc(uid).get(),
  ]);

  const target = db.collection(DIRECTORY_COLLECTION).doc(uid);

  // A member of staff is not a resident, and a resident record that has been
  // deleted should not linger in the picker.
  const next = staffSnap.exists
    ? null
    : project(residentSnap.exists ? residentSnap.data() : null, profileSnap.exists ? profileSnap.data() : null);

  if (!next) {
    const existing = await target.get();
    if (existing.exists) await target.delete();
    return null;
  }

  const existing = await target.get();
  if (existing.exists && same(existing.data(), next)) return null;

  await target.set(
    { ...next, updatedAt: admin.firestore.FieldValue.serverTimestamp() },
    { merge: true },
  );
  return next;
}

exports.onResidentWrite = functions.firestore
  .document("residents/{uid}")
  .onWrite((_change, context) => rebuild(context.params.uid));

exports.onResidentProfileWrite = functions.firestore
  .document("users/{uid}")
  .onWrite((_change, context) => rebuild(context.params.uid));

/**
 * ONE resident's contact details, for a signed-in member of staff.
 *
 * This is the endpoint half of the change above: the directory carries no
 * phone or email, so the console asks for them here, for the single resident
 * an officer has actually selected.
 *
 * The caller is re-checked against `staff_accounts` on every call rather than
 * trusted from a custom claim, for the same reason the rest of this codebase
 * does: a suspended account's ID token stays valid for up to an hour, and a
 * claim would keep answering for that hour.
 */
exports.getResidentContact = functions.https.onCall(async (data, context) => {
  const callerUid = context.auth && context.auth.uid;
  if (!callerUid) {
    throw new functions.https.HttpsError("unauthenticated", "Sign in required.");
  }

  const staffSnap = await db.collection(STAFF_COLLECTION).doc(callerUid).get();
  const staff = staffSnap.data();
  if (!staffSnap.exists || staff.status !== "approved") {
    throw new functions.https.HttpsError("permission-denied", "Not an approved staff account.");
  }

  const uid = norm(data && data.uid);
  if (!uid) {
    throw new functions.https.HttpsError("invalid-argument", "A resident is required.");
  }

  const [residentSnap, profileSnap] = await Promise.all([
    db.collection("residents").doc(uid).get(),
    db.collection("users").doc(uid).get(),
  ]);

  if (!residentSnap.exists && !profileSnap.exists) {
    throw new functions.https.HttpsError("not-found", "No such resident.");
  }

  const r = residentSnap.exists ? residentSnap.data() : {};
  const p = profileSnap.exists ? profileSnap.data() : {};

  // Exactly the two fields the report modal renders. Returning the documents
  // and letting the caller pick would reintroduce the problem this file fixes.
  return {
    phone: norm(r.phone) || norm(p.phone),
    email: norm(r.email) || norm(p.email),
  };
});

exports._internals = { project, same, rebuild, DIRECTORY_COLLECTION };
