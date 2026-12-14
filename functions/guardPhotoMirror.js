/**
 * KEEPING A GUARD'S PHOTO IN THE RESIDENT-READABLE MIRROR.
 *
 * ── THE PROBLEM THIS SOLVES ────────────────────────────────────────────────
 *
 * The resident app's offline SOS screen lists the guardhouse numbers to text
 * and shows each guard's photo. It cannot read that photo itself: a resident
 * is not allowed to read `users/{uid}` (firestore.rules makes a staff account
 * owner-or-admin), and the screen exists for the moment the phone has no
 * connection, when no listener could deliver anything anyway.
 *
 * So the photo is COPIED into `system_settings/resident_sos`, which residents
 * may read and the app caches on the handset. The Admin portal writes that
 * copy whenever settings are saved — but a guard changes their own photo from
 * the Guardhouse console, long after the last settings save, and until this
 * trigger existed the copy simply went stale.
 *
 * This watches every staff account's `users/{uid}.photoUrl` and rewrites the
 * matching entries in the mirror. That is what makes the mobile list live:
 * the guard presses Save in their console, and the next resident phone to
 * sync has the new face.
 *
 * ── WHY IT MATCHES ON THE PHONE NUMBER ─────────────────────────────────────
 *
 * The mirror's entries were typed by an administrator as a label and a
 * number; `uid` is attached only when the number matched a security account.
 * Entries written before that existed have no uid, so both are handled: a
 * uid when there is one, the last ten digits of the number otherwise.
 */

const functions = require("firebase-functions");
const admin = require("firebase-admin");

const db = admin.firestore();

const MIRROR = "system_settings/resident_sos";
const SECURITY_ROLES = ["security_head", "security_officer"];

/** Digits only, last ten kept: the comparable part of a Philippine number. */
function phoneKey(value) {
  const digits = String(value || "").replace(/\D/g, "");
  return digits.length > 10 ? digits.slice(-10) : digits;
}

exports.onStaffPhotoWrite = functions.firestore
    .document("users/{uid}")
    .onWrite(async (change, context) => {
      const uid = context.params.uid;
      const before = change.before.exists ? change.before.data() : {};
      const after = change.after.exists ? change.after.data() : {};

      // Only a photo change matters here. Every other field written on a user
      // document — and there are many, on every sign-in — must not cost a
      // read of the staff account and the mirror.
      if ((before.photoUrl || null) === (after.photoUrl || null)) return;

      const staff = await db.collection("staff_accounts").doc(uid).get();
      if (!staff.exists || !SECURITY_ROLES.includes(staff.data().role)) return;

      const staffPhone = phoneKey(staff.data().phone);
      const photoUrl = after.photoUrl || null;

      // A transaction, because the Admin portal writes this same document
      // when settings are saved. Without one, a save landing between the
      // read and the write would be overwritten with the older list.
      await db.runTransaction(async (tx) => {
        const ref = db.doc(MIRROR);
        const snap = await tx.get(ref);
        if (!snap.exists) return;

        const recipients = snap.data().smsRecipients;
        if (!Array.isArray(recipients)) return;

        let touched = false;
        const next = recipients.map((row) => {
          if (!row || typeof row !== "object") return row;
          const mine = row.uid
            ? row.uid === uid
            : staffPhone && phoneKey(row.number) === staffPhone;
          if (!mine) return row;
          touched = true;
          const updated = {...row, uid};
          if (photoUrl) {
            updated.photoUrl = photoUrl;
          } else {
            delete updated.photoUrl;
          }
          return updated;
        });

        // Nothing addressed to this guard: leave the document alone rather
        // than rewriting it with an identical list and waking every phone.
        if (!touched) return;
        tx.update(ref, {smsRecipients: next});
      });
    });
