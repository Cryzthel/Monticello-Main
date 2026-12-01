# Portal security audit — client exposure and data access

**Date:** 2026-11-24
**Scope:** Admin Portal and Guardhouse Portal (React 19 / Vite 8 / Tailwind 4),
`firestore.rules`, `storage.rules`, Cloud Functions.
**Prompted by:** a thesis panel's finding that DevTools (Network, Sources,
bundles) exposes internal endpoints, API keys and database payloads.

This follows [SECURITY_AUDIT.md](SECURITY_AUDIT.md) (2026-10-20), which covered
authorization, injection, rate limiting, uploads and mobile. That audit's
findings are not repeated here; this one re-tests its conclusions against the
panel's specific claims and goes after what it did not cover: **what a signed-in
user's own browser receives.**

---

## The panel's three claims, tested

| Claim | Verdict |
|---|---|
| "Inspecting the browser exposes **API keys / secrets**" | **Not a vulnerability.** One key is in each bundle — the Firebase browser key (`AIza…`) — and it is a public identifier, not a secret. See below. |
| "Inspecting the browser exposes **internal API endpoints**" | **Not a vulnerability, and unavoidable by design.** Corrected below. |
| "Inspecting the browser exposes **sensitive database payloads**" | **Partly correct, and it was the real finding.** Fixed — see #1. |

### Why the first two are not findings

This matters for the defense, so it is worth stating precisely.

**The Firebase web API key is not a credential.** It identifies the project to
Google's endpoints; it grants nothing. Every Firebase web app ships it, Google
documents it as public, and it is in `firebase-config.js` on every Firebase site
on the internet. Authorization is decided by the user's ID token against
`firestore.rules` and the callables' own checks — never by possession of this
key. A scan of both production bundles found **no private key, no service
account, no `sk.` Mapbox token, no mail credential**:

```
admin bundle:  sk.* 0 | PRIVATE KEY 0 | AIza… 1 | re_* 0 | service_account 0
guard bundle:  sk.* 0 | PRIVATE KEY 0 | AIza… 1 | re_* 0 | service_account 0
```

The Mapbox token is a `pk.` publishable token. Mail credentials live in Secret
Manager and never reach a build. The one genuine action here is **restricting**
the public keys by HTTP referrer, which is a console task (see Ops).

**Endpoints are visible because the browser is the client.** This is a Firebase
SPA: the browser talks to `firestore.googleapis.com` directly. Hiding those
calls is not possible and would not help — the security boundary is the rules
engine evaluating each request against the caller's token, not the secrecy of
the URL. The same is true of the callables' names. An attacker who knows every
endpoint still cannot read a document the rules deny.

**What the panel was right about** is the third claim, and it was right for a
reason neither of the first two touch: a client that is *allowed* to read a
document reads **all** of it. That is finding #1.

---

## Findings

| # | Severity | Finding | Status |
|---|----------|---------|--------|
| 1 | **High** | Every guard console streamed every resident's full record — contact details, verified and unverified alike | ✅ fixed in code · 🔧 needs deploy + backfill |
| 2 | Medium | Production bundles shipped debug output; source maps were off only by default | ✅ fixed |
| 3 | Medium | Raw Firebase error objects and Firestore error codes rendered in the UI | ✅ fixed |
| 4 | Medium | No App Check: the endpoints accept any caller holding a valid ID token | ✅ wired, off until a key is set · 🔧 console |
| 5 | Low | Callables respond to any origin (CORS `*`) | ℹ️ documented — not exploitable, see below |
| 6 | Info | Route guards, pre-auth listeners, backend RBAC | ℹ️ checked, no issue |

---

### 1. Resident PII streamed to every guard console — **High** ✅🔧

**What was wrong.** The Guardhouse's "File a report" modal needs to pick a
resident by name and address. `useResidentAddresses` got that by subscribing to
the **entire `residents` collection and the entire `users` collection**, merging
them in the browser, and rendering two fields.

Firestore's client SDKs have no server-side field projection: *a document you
may read is a document you read in full.* So every officer's browser held every
resident's phone number and email address — for unverified registrations as well
as verified ones — and each document sat in the Network tab, in memory, and in
the offline IndexedDB cache. The rules permitted it: `residents` and `users` were
both readable by `isStaff()`, which includes every guard.

This is the panel's demonstration, and narrowing the UI would not have changed
it. The only fix is to **put a smaller document on the wire.**

**What changed.**

- **`functions/residentDirectory.js`** (new) maintains
  `resident_directory/{uid}` from triggers on both source documents:
  `{ name, phase, block, lot, verified }` — **no phone, no email**. Staff
  accounts are excluded, so staff no longer appear in the picker as nameless
  residents.
- **`getResidentContact`** (new callable) returns the phone and email of **one**
  resident, to an approved staff caller, re-checked against `staff_accounts` on
  every call. The modal fires it only when a guard actually selects someone.
- **`firestore.rules`**: `resident_directory` is staff-read, Admin-SDK-write.
  `residents.read` and `users.read` narrowed from `isStaff()` to
  **`isAdminStaff()`** — verification review is an administrator's job, and
  nothing in the Guardhouse reads either collection for anyone but the signed-in
  officer any more.
- **`useResidentAddresses`** reads the projection and exposes `loadContact`.
  **`FileReportModal`** holds one resident's details at a time, and none until a
  report is being written.

**Residual exposure, stated honestly.** An administrator still legitimately
reads whole resident records — that is their job, and no projection changes it.
What is gone is the standing broadcast of all of it to every guardhouse machine.

**This one is not live.** It needs a functions deploy, a rules deploy and the
backfill (see Ops) — the picker is empty until the directory is populated.

### 2. Debug output and source maps in production — **Medium** ✅

Source maps were off only because that is Vite's default — nothing stated it,
and nothing would have caught a change. Both configs now set
`build.sourcemap: false` explicitly, and the production minifier drops
`console.*` and `debugger`.

**A trap worth recording.** The obvious spelling — a top-level
`esbuild: { pure: ['console.log', …] }` — does **nothing** on this project.
Vite 8 bundles with Rolldown/Oxc, prints *"esbuild options will be ignored"* in
the build noise, and emits every call. `oxc: { pure: [...] }` does not work
either. Only the minifier's own `compress` options do, reached through
`build.rollupOptions.output.minify`. Verified by building with a canary
`console.log` in shared source and grepping `dist`:

| | before | after |
|---|---|---|
| `console.log` | 20 | 2 |
| `console.warn` | 47 | 3 |
| `console.error` | 29 | 7 |
| `.map` files | 0 | 0 |

(The residue is inside third-party code, reached dynamically and not
statically removable. **Our own source contained no `console.log` or
`console.debug` at all** — all 59 call sites were `warn`/`error` diagnostics
passing error codes, never payloads.)

**A trade-off you may want to reverse.** Rolldown's `dropConsole` is
all-or-nothing, so this removes `console.warn` and `console.error` too — and
those are currently the only field diagnostics this product has. Deleting the
`minify` line in both `vite.config.js` restores them and changes nothing else.

### 3. Raw error objects in the UI — **Medium** ✅

Five tables rendered ``Firestore error: ${error.code}``, and the global
`ErrorBoundary` and the Guardhouse's `PageErrorFallback` rendered
`error.message` — which, for an uncaught render error, is a string built from
our own source and routinely names a component or a document path.

New **`@shared/lib/safeError`** maps the codes that mean something different to
a *reader* ("You do not have access to this", "Your session has ended") and
collapses everything else. The code is still logged; it is no longer painted on
the screen. Applied to all seven sites.

**The sign-in path already did this correctly** and was the model: `AuthContext`
maps every Firebase auth code to a written sentence, and no raw SDK string can
reach the login form. Left untouched.

### 4. App Check — **Medium** ✅🔧

Nothing distinguished this console from a script written against the same public
project config. `packages/shared/src/lib/firebase.js` now initialises App Check
(reCAPTCHA Enterprise) **when `VITE_APPCHECK_SITE_KEY` is set**, before any
service is touched, with a debug token on localhost. Unset, it is a no-op.

Turn it on in this order or every machine stops at once: set the key and deploy,
watch the metrics until the unverified count is ~0, **then** switch each service
to Enforced in the console.

### 5. CORS on the callables — **Low** ℹ️

Every endpoint is an `onCall` callable — there are **no raw `onRequest`
endpoints** — and v1 callables answer any origin. This is not exploitable here:
authorization is a bearer ID token in the request body, not a cookie, so a
hostile page gets a CORS-permitted response to a request it could not
authenticate. Browsers will not attach another origin's Firebase token for it.

Pinning the origins means migrating to `firebase-functions/v2` `onCall({ cors:
[…] })`. That is a real change to every endpoint and is **not** done here;
App Check (#4) addresses the same worry more directly.

### 6. Checked, no issue ℹ️

- **Route guards.** Every data route in both portals sits inside `RequireAuth`,
  and `isAuthenticated` is `Boolean(user && role)` — the role is resolved from
  `staff_accounts` (approved + allowed for this portal), not from a claim, so a
  suspended account loses access immediately instead of at token expiry. A live
  listener on the signed-in user's own staff record ends the session on
  suspension.
- **No pre-auth reads.** Five providers mount outside `RequireAuth`
  (`SystemSettingsSync`, `ToastProvider`, `PanicAlertProvider`,
  `DispatchWatchdog`, `GuardTelemetryProvider`). Each was traced: all five gate
  their subscription on `isAuthenticated`/`uid`, and `useIncidentAlerts` only
  mounts inside `DashboardLayout`, which is itself behind the guard. **No
  Firestore listener attaches before authentication and role resolution.**
- **Backend RBAC.** Every privileged callable opens with `requireStaff` /
  `requireSuperAdmin`, which **re-reads `staff_accounts` server-side** rather
  than trusting a claim; email change additionally requires a fresh re-auth
  (`auth_time`). Forged or missing tokens are rejected by the platform before
  our code runs.
- **Rules shape.** `firestore.rules` ends in a default-deny catch-all, has no
  `allow … if true`, and the broad-looking `isSignedIn()` reads are all
  qualified by ownership (`incidents`, `panic_alerts`) or are deliberately
  estate-wide (`announcements`).

---

## Verification

- Both portals build clean; bundle counts and `.map` absence as tabled in #2.
- Guardhouse bundle now references `resident_directory` and
  `getResidentContact`, and no longer queries `residents`/`users` for the
  directory.
- `functions` unit tests: 13 + 10 + 5 pass.
- `firestore.rules`: braces and parens balanced, new block present, the two
  narrowed reads confirmed.
- **Not verified:** the rules changes were **not** run against the emulator —
  there is no `rules-unit-testing` harness committed in this repository (the
  33 checks cited in the 2026-10-20 audit were run ad hoc and not kept). The
  resident-directory trigger has not executed against live data.

## Ops actions

1. **Deploy, in this order.** `firebase deploy --only functions:onResidentWrite,functions:onResidentProfileWrite,functions:getResidentContact`, then
   `node scripts/backfill-resident-directory.js --write` (dry-run first — it
   prints what it would do), **then** `firebase deploy --only firestore:rules`.
   Rules last: narrowing `residents`/`users` before the directory exists leaves
   the Guardhouse picker empty.
   Note `functions/index-lilo.js` is a stale twin — do not deploy from it.
2. **Restrict the public keys** (carried over, still open): Google Cloud →
   Credentials → browser key → HTTP referrers = the two Vercel domains; Mapbox
   token → URL restrictions.
3. **App Check:** create the reCAPTCHA Enterprise key, set
   `VITE_APPCHECK_SITE_KEY`, deploy, monitor, then enforce.
4. Still open from 2026-10-20: Android upload keystore, Firestore backups/PITR,
   budget alerts, TTL policies on the OTP collections.
