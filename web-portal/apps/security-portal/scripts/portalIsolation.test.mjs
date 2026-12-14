/**
 * The two portals' role allowlists must be DISJOINT.
 *
 *   node scripts/portalIsolation.test.mjs      (from apps/security-portal)
 *
 * ── WHAT THIS EXISTS TO CATCH ───────────────────────────────────────────────
 * On 2026-12-13 the administrator account could sign into the Guardhouse
 * Portal. Every part of the login flow was correct: the role was read from
 * staff_accounts before the app reported itself authenticated, a rejected
 * credential was signed straight back out at the provider, and the route guard
 * never saw a session it should not have. Nothing was missing. The guardhouse
 * allowlist simply contained `super_admin`, so the check was asked about an
 * administrator and correctly answered yes.
 *
 * That class of bug is invisible to a test of the login MECHANISM, because the
 * mechanism never misbehaved. The only thing that can catch it is a test of
 * the POLICY: an assertion about the lists themselves.
 *
 * ── WHY THIS FILE REACHES ACROSS INTO THE ADMIN APP ─────────────────────────
 * The whole design of config/portal.js is that neither bundle knows the
 * other's allowlist — see the note at the top of either file. That decoupling
 * is a property of the SHIPPED CODE, and it is worth keeping: one shared table
 * is one careless edit away from widening access to an app the editor was not
 * thinking about.
 *
 * But it also means nothing in either bundle can notice an overlap. So the
 * check lives here, in a test, which is the one place allowed to look at both:
 * it runs on a developer's machine and in CI, is never bundled, and cannot
 * give either app a path to the other's policy. The isolation stays structural
 * at runtime and becomes verifiable at build time.
 *
 * If this fails, do not relax it. An overlapping role means some account holds
 * a live session in both consoles, which is the bug above.
 */

import assert from 'assert'
import path from 'path'
import { pathToFileURL, fileURLToPath } from 'url'

const here = path.dirname(fileURLToPath(import.meta.url))
const app = path.resolve(here, '..')

const load = (p) => import(pathToFileURL(p).href)

const security = await load(path.join(app, 'src/config/portal.js'))
const admin = await load(path.resolve(app, '../admin-portal/src/config/portal.js'))

// ── 1. NO ROLE MAY ENTER BOTH CONSOLES ────────────────────────────────────
const both = security.ALLOWED_ROLES.filter((role) => admin.ALLOWED_ROLES.includes(role))
assert.deepStrictEqual(
  both,
  [],
  `These roles hold a session in BOTH portals: ${both.join(', ')}. ` +
    'The allowlists must be disjoint — see the note in security-portal/src/config/portal.js.',
)

// ── 2. THE ACCOUNT FROM THE BUG, BY NAME ──────────────────────────────────
// `super_admin` is the administrator role, and it is the one that was on the
// guardhouse list. Named explicitly so a future edit that re-adds it fails
// with the history rather than a generic overlap message.
assert.ok(
  !security.ALLOWED_ROLES.includes('super_admin'),
  'super_admin is back on the Guardhouse allowlist. That is the 2026-12-13 bug: ' +
    'the administrator account could sign into the Guardhouse Portal.',
)
assert.ok(
  admin.ALLOWED_ROLES.includes('super_admin'),
  'super_admin must still hold a session in the Admin Portal — it is the role ' +
    'that administers the system.',
)

// ── 3. THE INVERSE DIRECTION, WHICH ALREADY WORKED ────────────────────────
// Guardhouse roles must not reach the admin console either. This half was
// never broken; it is asserted so that fixing one direction cannot quietly
// break the other.
for (const role of ['security_head', 'security_officer']) {
  assert.ok(
    security.ALLOWED_ROLES.includes(role),
    `${role} must be able to sign into the Guardhouse Portal.`,
  )
  assert.ok(
    !admin.ALLOWED_ROLES.includes(role),
    `${role} must NOT be able to sign into the Admin Portal.`,
  )
}

// ── 4. NEITHER LIST MAY BE EMPTY OR CARRY AN UNKNOWN ROLE ─────────────────
// An empty list locks everyone out of a console; a typo'd role name is an
// allowlist entry that silently matches nobody. Both read as "login is
// broken" rather than as a policy mistake.
const KNOWN = ['super_admin', 'hoa_admin', 'security_head', 'security_officer']
for (const [name, list] of [['Guardhouse', security.ALLOWED_ROLES], ['Admin', admin.ALLOWED_ROLES]]) {
  assert.ok(list.length > 0, `The ${name} allowlist is empty — nobody could sign in.`)
  for (const role of list) {
    assert.ok(KNOWN.includes(role), `The ${name} allowlist names an unknown role: ${role}`)
  }
}

// ── 5. THE REJECTION MESSAGE IS THE SANITIZED ONE ─────────────────────────
// It is printed verbatim by LoginForm, so it must say what portal refused and
// nothing else — never which of "no such account", "not approved" or "wrong
// role" it was, which would tell an anonymous visitor what the account is for.
assert.strictEqual(
  security.UNAUTHORIZED_MESSAGE,
  'This account is not authorized for the Guardhouse Portal.',
)
assert.strictEqual(
  admin.UNAUTHORIZED_MESSAGE,
  'This account is not authorized for the Admin Portal.',
)

console.log('portalIsolation: ok — allowlists are disjoint')
