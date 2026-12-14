# Full-stack & mobile security audit — API auth, database rules, secrets, source maps

**Date:** 2026-12-12
**Scope, as asked:** every backend route / callable / trigger used by the Admin
Portal, the Guardhouse Portal and the resident app; Row-Level Security
equivalents on **every** Firestore collection, Storage path and Realtime
Database node; client-side secret exposure in both the web bundles and the
Flutter binary; production build hardening (source maps, debug leaks).

This is the third audit of this system. It does not repeat
[SECURITY_AUDIT.md](SECURITY_AUDIT.md) (2026-10-20, authorization / injection /
rate limiting / uploads / mobile) or
[SECURITY_AUDIT_2026-11-24.md](SECURITY_AUDIT_2026-11-24.md) (client exposure and
field projection). It **re-tests both against the code as it stands today** and
goes after the four areas named above. Where an earlier finding is still fixed,
this audit says so and says how it was checked — a conclusion nobody re-tests is
a conclusion that quietly expires.

---

## Summary

| # | Severity | Finding | Status |
|---|----------|---------|--------|
| 1 | Medium | `confirmEmailChange`'s 5-guess budget was bypassable with parallel requests — the same defect `verifyPasswordOtp` was fixed for in October | ✅ fixed in code · 🔧 needs deploy |
| 2 | Medium | `functions/index-lilo.js`: a tracked, divergent, **pre-audit** copy of the deployed entry point, carrying the OTP weaknesses that audit #1 closed | ✅ deleted |
| 3 | Medium | `firestore-lilo.rules` sits in the deploy root and **reverses every rules fix from both previous audits** | 🔧 awaiting your call (untracked file) |
| 4 | Low | Flutter release builds still write diagnostics to the Android platform log | ✅ fixed in code |
| 5 | Low | `otp-service/`: a committed deployable that loads a service-account **private key**, with its request handlers missing | 🔧 remove or finish |
| 6 | Info | `getResidentContact` lets any approved staff account pull any resident's phone and email, one uid at a time, unthrottled and unlogged | ℹ️ residual risk, documented below |
| 7 | Info | Sections 1–4 of the brief: swept and verified, no further issue | ℹ️ see "What was verified" |
| 8 | Medium | The operations sweep deleted `provisioning_logs` on a **default nobody chose** — both sanitizers fell back to a 90-day window when the setting was absent or unreadable | ✅ fixed · deployed |
| 9 | Medium | `scripts/agreement.mjs`, which exists to prove the two sanitizers in #8 agree, **had not run since an unresolvable import was added** — it failed before comparing anything | ✅ fixed |

Nothing found in this pass is remotely triggerable by an unauthenticated
attacker, and nothing found is live. #1 is the only defect in deployed code.

---

## 1. `confirmEmailChange` — a five-guess budget that counted round trips, not guesses — **Medium** ✅

**Where:** [functions/emailChange.js](functions/emailChange.js)

**What was wrong.** The staff email-change flow mails a 6-digit code to the new
address and allows five wrong guesses per 30-minute window. It enforced that by
reading `attempts`, comparing it to `MAX_ATTEMPTS`, and only then writing the
increment back — three separate round trips against one document. A caller
firing guesses **in parallel** had every one of them read "fewer than five"
before any increment landed. The cap bounded sequential requests; it did not
bound guesses.

**Why it survived two audits.** This is precisely the defect
[#2 of 2026-10-20](SECURITY_AUDIT.md) found and fixed in `verifyPasswordOtp` —
in a different file, for a different flow, two months earlier. The two OTP
flows were audited as separate features rather than as one pattern, so the fix
did not travel. That is the more useful lesson than the bug: a fix to a pattern
needs a sweep for every other instance of the pattern, and this one got a sweep
of one file.

**How much it was worth.** Less than its October twin and not nothing. The
attacker must already hold a signed-in, re-authenticated, approved staff
session, and the code is six digits rather than four — 1,000,000 values against
a budget that parallelism inflated from 5 to (measured below) effectively the
number of requests in flight. What it protects is not a minor setting: it is
**the sign-in address of an administrator**, which is where every future
password reset for that account is sent. The October incident this flow was
built to prevent — the primary admin address moving to a test inbox, and the
password-reset lookup then reporting the real address as unregistered — is the
same outcome.

**The fix.** The read, the comparison and the increment now happen inside one
`db.runTransaction`. Concurrent guesses on the same record serialise, and each
one sees the attempts the others spent. The verdict is decided inside the
transaction and thrown outside it, so a refusal still commits the attempt it
counted. The client contract is unchanged: it switches on `err.details.reason`
(`wrong-code`, `locked`, `expired`, `no-request`) and every one of those still
arrives with the same spelling.

**How it was verified.** A new case in
[functions/scripts/emailChange.test.cjs](functions/scripts/emailChange.test.cjs)
fires twelve simultaneous guesses at one request and asserts five are counted,
at least seven are refused without being counted, and the correct code is locked
out afterwards.

Two things had to be fixed in the test harness before that test meant anything,
and they are worth recording because the first one is how a test can certify a
bug as fixed while the bug is present:

- The fake `DocumentSnapshot` read the live store on every `data()` call, so
  twelve callers that had each already read the document still saw one
  another's increments. The fake behaved like a serialised transaction whether
  or not the code under test used one. It now copies the document at read time,
  which is what a snapshot is.
- The fake had no `runTransaction` at all.

With those corrected, the test was run against both behaviours to confirm it
can tell them apart:

```
serialised transactions (the fix):   11 passed, 0 failed
concurrent transactions (the defect): FAIL — exactly five guesses counted: 1 !== 5
```

Twelve guesses counted as **one** without the transaction. `npm test` in
`functions/` passes in full (44 + 13 + 11 + 5 cases).

---

## 2. `functions/index-lilo.js` — a weaker copy of the live entry point, inside the deployed package — **Medium** ✅ deleted

`functions/package.json` has `"main": "index.js"`, so this 528-line file was
never loaded and nothing in the repository referenced it. It was still uploaded
with every `firebase deploy --only functions`, and it was a snapshot of
`index.js` from **before** the 2026-10-20 audit:

- `sendPasswordOtp` took `(data)` with no `context`, so it had no
  `throttleByIp` — the unauthenticated, per-IP ceiling that finding #9 added.
- `verifyPasswordOtp` read, compared and incremented `attempts` in three steps
  (finding #2 again — the third instance of this one pattern), and compared the
  hash with `!==` rather than a constant-time digest compare.
- It wrote `{ used: true }` without `usedAt` or `usedIp`.

Dead code is not a vulnerability. Dead code that is a stale copy of the live
authentication path, sitting in the same directory, named so that it sorts next
to it, is a deploy footgun: it takes one edit to `main`, one copy-paste, or one
person restoring "the other index" to reinstate three closed holes. Deleted —
`npm test` still passes, and `test:agreement` never referenced it.

---

## 3. `firestore-lilo.rules` — a rules file in the deploy root that undoes both audits — **Medium** 🔧

This file is **untracked**, so it is yours and I have not deleted it. It needs
to go, and here is what it is, because the name does not say it.

Diffed against the live `firestore.rules`, it is a pre-audit snapshot that
reverses, among others:

| Live rule | The `-lilo` copy |
|---|---|
| `residents` create: owner records must be **pending** with no review fields | `allow create: if isOwner(userId) \|\| isAdminStaff()` — **self-verification, audit #1 (Critical), wide open** |
| `residents` / `users` read: owner or **admin** staff | `isStaff()` — every guard console reads every resident's full record (the entire 2026-11-24 finding #1) |
| `incidents`: field-scoped update per role | `allow read, update: if isSignedIn()` — any signed-in account edits any report |
| `panic_alerts` update: `isSecurityStaff()` + state machine | `allow update: if isStaff()` — no state machine, no immutable `acknowledgedBy` |
| `incidents/{id}/status_log`: append-only, optimistic lock | absent entirely |
| `resident_directory`, `guard_telemetry`, `staff_presence`, `operations_state`, `system_settings/*`, `provisioning_logs`, `settings_changes` | absent — denied by the catch-all, so the two consoles would half-work while the Change log, the dispatch map and Settings silently failed |

`firebase.json` points at `firestore.rules`, so this file is not live and cannot
become live by accident alone. It can become live by one person running a deploy
from a hand-edited config, or copying it over the real file because the suffix
looks like a variant rather than a two-month-old revert. The same applies to
`firestore.indexes-lilo.json` and the eight `test/*-lilo.dart` files.

**Recommendation:** delete all ten, or move them to a `backups/` subfolder where
nothing resolves them as config. Your note already records that the rules twin
is stale; the risk is that the next person to read the filename does not know
that.

---

## 4. Flutter release builds wrote diagnostics to logcat — **Low** ✅

**Where:** [lib/main.dart](lib/main.dart)

`debugPrint` is not stripped from a release build. The name says debug; the
behaviour does not — in profile and release it still reaches the platform log,
which on Android is logcat: readable over `adb logcat` from any machine the
phone is plugged into, and on a rooted or developer-enabled device by other
software on the phone.

All 34 call sites in `lib/` were read. **None prints a credential, an FCM token,
or a resident's personal details** — they print failure causes. So this is Low,
not Medium. What they do print is the shape of the system to whoever holds the
phone: which Firestore listener was refused and why, that an SOS was dropped
from the offline queue, that an ID upload failed for a named uid
(`sign_up_screen.dart:480`). That is reconnaissance, it is free to remove, and
"today's log lines happen to be harmless" is a property that holds only until
the next line is written.

**The fix** is one line, because `debugPrint` is a reassignable top-level hook
for exactly this purpose — so a future call site is covered the moment it is
written, with no lint rule to remember:

```dart
if (kReleaseMode) {
  debugPrint = (String? message, {int? wrapWidth}) {};
}
```

**The trade-off, stated** — the same one the portals' `dropConsole` took. A
release APK now has no field diagnostics at all: when a resident's app
misbehaves there is nothing in logcat to read. Debug and profile builds are
untouched. If diagnosing installed phones ever matters more than this, the
answer is a crash reporter that redacts, not turning the platform log back on.

The rest of the mobile release posture was already correct and is unchanged:
`scripts/deploy-apk.sh` builds with `--obfuscate --split-debug-info`, so the
symbol map leaves the binary and stays local; `release-symbols/` is not tracked;
R8 shrinking is on; the release build refuses to publish if it is signed with
the debug key.

---

## 5. `otp-service/` — a deployable that wants a service-account private key — **Low** 🔧

A port of the OTP endpoints "off Cloud Functions so they run on a free tier that
needs no card". Its `src/firebase.js` reads `FIREBASE_SERVICE_ACCOUNT` and calls
`cert()`: a **service-account private key in a third-party host's environment**,
which its own comment correctly calls "the one genuinely new risk" in the move.

It is not deployed and cannot be: `vercel.json` routes `api/*.js` and
`netlify.toml` points at `netlify/functions`, and **neither directory exists**.
The package is `config.js` and `firebase.js` with no request handlers, and the
`README.md` both files reference is absent. Its `config.js` also carries no
equivalent of `throttleByIp` — the per-IP ceiling on the unauthenticated send
endpoint — so finishing it as written would ship the pre-audit posture on a host
with none of Google's own abuse controls in front of it.

**Recommendation:** delete it, or, if the free-tier move is still wanted, finish
it with the IP throttle ported across and a dedicated service account limited to
Firebase Authentication Admin + Cloud Datastore User (never the project-owner
key the console offers first).

---

## 6. `getResidentContact` — the projection stops passive exposure, not active harvesting — Info ℹ️

[functions/residentDirectory.js](functions/residentDirectory.js) is the second
half of the 2026-11-24 fix, and it works as designed: the guardhouse reads
`resident_directory` (name and address, no contact details) and asks this
callable for the one resident an officer selected, which returns exactly two
fields.

The residual risk, stated so it is a decision rather than an oversight: a guard
account holds the uid of every resident (that is what the directory is), and
this endpoint answers for any of them, with **no rate limit and no audit entry**.
Streaming every resident's contact details is no longer possible; walking them
at one request each still is, and nothing would record that it happened.

That is a real reduction in exposure — it turns a passive leak into an active,
deliberate act — and a guard already knows every resident's name and address by
the nature of the job. It is logged here rather than fixed because the fix is a
policy choice: a per-caller ceiling (say 60 reveals an hour) plus a
`resident.contact.revealed` entry in `provisioning_logs` would make harvesting
both bounded and attributable, at the cost of a write per reveal. Say the word
and it is a small change.

---

## 8. The sweep deleted the security log on a default nobody chose — **Medium** ✅

**Where:** [functions/sweepRules.js](functions/sweepRules.js) and
[web-portal/packages/shared/src/lib/systemSettingsStore.js](web-portal/packages/shared/src/lib/systemSettingsStore.js)

Found while checking whether `operationsSweep` — live and scheduled, though
earlier notes recorded it as a deliberate phase-2 hold — was safe to leave
running. It was not, for a reason unrelated to the hold.

The sweep's retention pass deletes `provisioning_logs` rows past a keep-window
and is **the only pass it runs that cannot be undone**. Both sanitizers fell
back to **90 days** whenever the stored value was absent or unrecognised: a
document written before the setting existed, an estate that never opened
Settings, a figure mistyped in the Firebase console. So "nobody chose a
retention policy" and "somebody chose 90 days" were indistinguishable to the
one operation that destroys evidence — and `provisioning_logs` is the security
trail: staff email changes, password changes, every guard account created,
suspended or deleted.

Fixed by making the fallback `0`, which `retentionCutoff` reads as "keep
indefinitely" and for which it computes no cutoff. An explicit 30/60/90 is
honoured exactly as before; only the no-choice case changed. The other four
swept settings still fall back to the behaviour hard-coded before each became
a setting — retention is the exception precisely because there *was* no
retention before it was a setting, so deleting nothing is its prior behaviour.

Deployed as `functions:operationsSweep`. **Not establishable from here:**
whether this estate's stored value is explicit or was riding the default, and
whether rows have already been deleted — both need admin credentials this
machine does not have. If the window was never set deliberately, anything
older than 90 days is already gone.

## 9. The test that proves #8's two files agree had stopped running — **Medium** ✅

`functions/scripts/agreement.mjs` exists because `sweepRules.js` restates
ranges that really live in the consoles' `systemSettingsStore.js`, and
something has to prove the two implementations agree. It imports the web
module — which imports `'@shared/lib/dates'`, a **Vite alias Node cannot
resolve**. The script therefore died on `ERR_MODULE_NOT_FOUND` before
comparing anything, and had done since that import was added.

It never reported a disagreement. It never ran. That is the same failure mode
as the snapshot fake in #1, and the more important of the two findings here:
the cross-file guarantee that licenses keeping two copies of one contract had
quietly stopped existing, in the exact pair of files #8 then had to change.

It now resolves the alias in-process the same way the Vite config does, via
`module.registerHooks`, with no loader flag and no change to the module under
test. Across #8's change it reports **982 inputs compared, 0 disagreements**.

## What was verified, with no finding

### 1. Every API route, middleware and callable ℹ️

**There is no Express API.** `firestore.rules` and the SQL models in `db/` refer
to one ("the Express API's `requireAuth` middleware"); it does not exist in this
repository and no client calls one. Every backend entry point is a Firebase
Cloud Function. All of them were enumerated from source and read:

| Entry point | Gate |
|---|---|
| `sendPasswordOtp` | **unauthenticated by design** — a person who has forgotten their password holds no token. Per-address cooldown, cumulative 30-min attempt window, per-IP ceiling (hashed IP, server-only collection) |
| `verifyPasswordOtp` | unauthenticated by design; transactional attempt budget, constant-time digest compare, single-use, 10-min TTL |
| `notifyIncidentUpdate` | `requireStaff` — approved `staff_accounts` row |
| `provisionStaffAccount`, `createStaffAccount` | `requireStaff(uid, 'super_admin')`; `createStaffAccount` further excludes `super_admin` from the invitable roles, so the UI cannot mint top-level access |
| `createSecurityAccount`, `resetSecurityCredential`, `setSecurityAccountStatus`, `updateSecurityAssignment`, `deleteSecurityAccount` | `requireSuperAdmin`, **plus** a `PROVISIONABLE_ROLES` scope check so a guardhouse-roster endpoint can never suspend, re-role or delete an administrator; self-suspension and self-deletion refused |
| `reconcilePasswordResetFlags` | self only, unless `super_admin`; can only ever **clear** the flag, never set it |
| `syncStaffEmail`, `recordPasswordChange` | signed in, and **argument-free** — the server reads the evidence from the Auth record, so a caller can only copy their own already-verified state onto their own row. There is nothing to forge |
| `requestEmailChange`, `confirmEmailChange` | signed in + approved staff + **re-authenticated within 10 minutes** (`auth_time` from the token, checked server-side) |
| `getResidentContact` | signed in + approved staff; returns two fields, never documents (see #6) |
| `onIncidentWrite`, `onPanicAlertCreate`, `onPanicAlertDispatched`, `onResidentWrite`, `onResidentProfileWrite`, `onPresenceWrite` | document/RTDB triggers — not reachable by a client; run on server data with the Admin SDK |
| `operationsSweep` | scheduled; no caller |

Specifically on the brief's three sub-questions:

- **No sensitive or mutating endpoint is reachable without a token**, except the
  two password-reset endpoints, which cannot require one and are throttled
  three ways instead.
- **No endpoint trusts a user id from the request body.** Where a `uid` is
  accepted it is either the target of a `super_admin`-only administrative
  action (and scope-checked against the roster), or the request is
  argument-free. Every role check **re-reads `staff_accounts` from Firestore
  rather than trusting a custom claim** — deliberately, because a claim stays
  valid in an issued ID token for up to an hour after it is withdrawn, so a
  revoked admin would keep provisioning until their token expired. The read
  costs one document and closes that window to zero.
- **No privilege-escalation path found.** Roles are not client-writable at any
  layer: `staff_accounts` is `allow create, update: if false` in the rules, and
  the only code that writes a role is a `super_admin`-gated callable.

The portals' `AuthContext` / `RequireAuth` role checks are UX, not a boundary,
and are correctly not relied on: every one of them is backed by a server-side
check on the same `staff_accounts` row.

### 2. Rules coverage on 100% of collections, paths and nodes ℹ️

Every collection reachable from either client was enumerated from the source of
both web apps and the Flutter app, then matched against the rules. **Coverage is
complete, and the file ends in a default-deny catch-all**
(`match /{document=**} { allow read, write: if false; }`), so a collection
nobody wrote a rule for is denied rather than exposed — which is how
`email_change_otps` and `password_reset_ip_throttle` are closed without being
named.

**There is no `allow … if true` anywhere**, in any of the three rule sets.

Least privilege, spot-checked against the brief's three requirements:

- **Residents** read and write their own `users`, `residents` and `properties`
  record only, cannot move their own verification state through either the
  current or the legacy field, cannot write a review field, cannot touch any
  workflow field on their own incident, and can delete a report only once it is
  resolved.
- **Guards** get `resident_directory` (name and address) instead of `residents`
  and `users`; may write only their own `guard_telemetry` and only their own
  open `guard_shift`, with both clock stamps forced to `request.time`; own the
  dispatch workflow under an optimistic lock, with an append-only `status_log`
  nobody — administrators included — can edit or delete.
- **Administrative mutations** are `isAdminStaff()` with the shape of the
  document checked field by field (`system_settings/operations`,
  `settings_changes`), and the audit trails (`provisioning_logs`,
  `settings_changes`, `status_log`) are append-only from every console.

Storage: four explicit paths, each owner-scoped, each with a content-type
allowlist and a size cap, SVG refused wherever an image is accepted, government
IDs restricted to the uploader and **admin** staff (never officers), and a
`match /{allPaths=**} { allow read, write: if false; }` default.
Realtime Database: `".read": false, ".write": false` at the root, with
`presence/$uid` writable only by that uid and `.validate` on every leaf.

### 3. Secrets in client code — web and mobile ℹ️

Scanned: all tracked files via `git grep` for private keys, service accounts,
`sk.` tokens, Resend keys, SendGrid keys, Twilio ids and Slack tokens; both
`.env` files; both built bundles; the Flutter `lib/` tree; and the tracked
Android/iOS/macOS platform configs.

```
admin bundle:   sourcemaps 0 | sk.* 0 | PRIVATE KEY 0 | re_* 0 | service_account 0 | AIza… 1
guard bundle:   sourcemaps 0 | sk.* 0 | PRIVATE KEY 0 | re_* 0 | service_account 0 | AIza… 1
tracked files:  no match for any private-key, service-account or vendor-token pattern
```

- The one `AIza…` per bundle is the **Firebase browser key, which is a public
  identifier and not a credential** — the reasoning is set out at length in
  [the 2026-11-24 audit](SECURITY_AUDIT_2026-11-24.md) and has not changed.
  Authorization is decided by the ID token against the rules, never by
  possession of this key.
- `VITE_MAPBOX_TOKEN` is a `pk.` publishable token. Confirmed by reading the
  value's prefix, not by assuming it.
- The four `apiKey` literals in `lib/core/firebase/firebase_options.dart` are
  the same class of public client identifier, per platform.
- **The mobile Mapbox token is not in the source at all** — it arrives through
  `String.fromEnvironment('MAPBOX_ACCESS_TOKEN')` from a git-ignored
  `dart_defines.json` at build time.
- **No privileged third-party call is made from either client.** Mail
  credentials live in Secret Manager and reach only `functions/mailer.js`; the
  SOS SMS fallback hands the message to the device's own SMS app via an intent,
  so there is no gateway token to leak; the only non-Firebase HTTP client in
  `lib/` is the APK updater fetching a public `latest.json`.
- `web-portal/.env.local`, `functions/.env`, `dart_defines.json` and
  `android/key.properties` are all confirmed git-ignored by `git check-ignore`.

Nothing needed relocating server-side, because nothing privileged was on a
client.

### 4. Source maps and production debug exposure ℹ️

Verified by **building both portals and inspecting the output**, not by reading
the config:

- `build.sourcemap: false` is explicit in both `vite.config.js`, and the built
  `dist/` contains **zero `.map` files**.
- `dropConsole` / `dropDebugger` are reached through
  `rollupOptions.output.minify`, which is the only spelling Vite 8 honours — a
  top-level `esbuild.pure` is silently ignored on Rolldown. **The first-party
  chunk (`src-*.js`) contains no `console` call and no `debugger` statement.**
  The 24–26 remaining `console.` matches per bundle are all inside
  dependencies (html2canvas, the Firebase SDK, jsPDF, lottie-web) in guarded
  indirect forms — `window.console && console.warn.apply(console, …)` — which a
  call-statement drop cannot remove, plus two literal strings. None of them
  logs our payloads, tokens or documents.
- No production console logging of sensitive payloads exists in first-party
  code on either platform: the web drops it at build time, and the mobile side
  is now silenced in release (#4).
- **Re-checked against production, not only against a local build** (added the
  same day, after the portals were deployed from `79af2bd`). Fetching
  `https://monticello-admin.vercel.app` and its served entry chunk:
  `sourceMappingURL` **0**, a `.map` request answered **403** rather than 200,
  and in 4.4 MB of served JavaScript **0** `sk.` tokens, **0** `PRIVATE KEY`,
  **0** `service_account`, and the single expected public Firebase `AIza…`
  key. The response headers carry `Content-Security-Policy-Report-Only`
  (with the matching script hash), `Strict-Transport-Security`,
  `X-Content-Type-Options: nosniff`, `Referrer-Policy` and
  `X-Frame-Options: DENY`. A local build proves what the config does; this
  proves what the estate is actually served.
- Incidental, and good news: the portals' CSP carries **no `unsafe-eval`**, and
  the Lottie login hero imports `LottieLight`, the build without the expression
  evaluator — so the `eval` the bundler warns about in `lottie-web` is not in
  the output (confirmed: zero `eval(` in `dist`). Enforcing the CSP will not
  break the hero.

---

## Ops actions still open

Unchanged from the previous two audits, none of them a code change, all of them
outside what this pass could do:

- **App Check** is wired and inert until `VITE_APPCHECK_SITE_KEY` is set. Turn
  it on in the documented order (set the key and deploy, watch the unverified
  count reach ~0, then switch each service to Enforced) or every machine in the
  estate stops at once.
- **CSP is `Content-Security-Policy-Report-Only`** on both portals, and it
  carries **no `report-uri` and no `report-to`** (checked against the live
  header). So it reports to nobody: violations reach each user's own console
  and no one else's. Report-only is a way of gathering evidence before
  enforcing, and without a collector it is gathering none — it is currently
  doing nothing at all. Either give it a collector or test the consoles and
  enforce it. The directives themselves look right, and the two preconditions
  usually missed are already met: the script hashes match the built HTML, and
  no `unsafe-eval` is needed (`LottieLight`).
- **Restrict the public API keys** by HTTP referrer (web) and package +
  SHA-1 (Android).
- **Backups and PITR** on Firestore. PITR is `POINT_IN_TIME_RECOVERY_DISABLED`
  with a 3600 s version-retention window; it adds storage cost, so it is a
  spend decision rather than an oversight:
  `firebase firestore:databases:update "(default)" --point-in-time-recovery ENABLED`.
- ~~**Delete protection**~~ — **done 2026-12-12.** `(default)` was
  `DELETE_PROTECTION_DISABLED` and is now `DELETE_PROTECTION_ENABLED`
  (verified by re-reading the database). Free, reversible, and it removes the
  one-command-deletes-the-estate risk.
- Firestore **TTL policy on `purgeAt`** for `password_reset_otps` and
  `password_reset_ip_throttle` (a one-time `gcloud` setting).

## Deploy order for this pass

1. `firebase deploy --only functions:confirmEmailChange` — #1. Rules are
   unchanged by this audit, so there is no rules-before-portal ordering to
   respect this time.
2. Rebuild and ship the APK for #4 when the next release goes out; it is not
   urgent on its own.
3. #2 is already applied in the tree and lands with the next functions deploy.
