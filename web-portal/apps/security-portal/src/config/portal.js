/**
 * Guardhouse (Security) Portal — access policy and route table.
 *
 * The admin console has its own copy of this shape, and the two are
 * deliberately NOT a common module: "which roles may enter" and "where do they
 * land" are policies belonging to the portal that enforces them. One shared
 * table is a single edit that can widen access to an app the editor was not
 * thinking about.
 *
 * Nothing here names the admin portal — no origin, no login path, no role list.
 * The guardhouse bundle cannot link to it, redirect to it, or reason about it.
 */

/**
 * Roles this portal will hold a session for.
 *
 * Consumed by AuthProvider, which signs out anything not on this list BEFORE
 * the app reports itself authenticated — an authentication-time allowlist, not
 * a display filter.
 *
 * ── WHY super_admin IS NOT ON THIS LIST ─────────────────────────────
 * It used to be. That was the whole of the "admin can sign into the
 * Guardhouse" bug (2026-12-13): nothing was missing from the login flow — no
 * `user != null` shortcut, no absent role read — the administrator account
 * simply held a role this portal said yes to. The check worked perfectly and
 * approved an account it should never have been asked about.
 *
 * The product rule is one line of operational authority: the people who
 * physically respond are the only ones who record what happened (the same
 * reasoning that took SOS updates off administrators — see
 * firestore.rules#panic_alerts). A super admin who can enter the guardhouse
 * can acknowledge an alert they are not attending, and an acknowledgement
 * stamped by someone who is not on their way stops the alert looking like it
 * still needs a response. "Can do everything" is not the same claim as
 * "belongs in the guardhouse", and conflating them is how the one account that
 * exists to administer the system ended up on the duty roster.
 *
 * So the two portals now have DISJOINT allowlists, and that is a property to
 * preserve, not an accident to tidy up: no role holds a session in both
 * consoles. Adding a role here that also appears in the admin portal's list
 * re-opens this bug. See scripts/portalIsolation.test.mjs, which fails if one
 * does.
 *
 * This does NOT narrow the server. firestore.rules#isSecurityStaff and
 * functions/index.js#SECURITY_STAFF_ROLES still include super_admin, so a
 * super admin keeps dispatch authority at the rules layer for recovery and
 * support work. What changed is that the Guardhouse UI will not hold a session
 * for one — which is the thing that was actually wrong.
 *
 * Mirrors firestore.rules#isSecurityStaff and
 * functions/index.js#SECURITY_STAFF_ROLES. Those are the enforcement; this list
 * only decides whether the console will keep a session.
 */
export const ALLOWED_ROLES = ['security_head', 'security_officer']

/** Shown when a credential resolves to a role that is not on the list above. */
export const UNAUTHORIZED_MESSAGE = 'This account is not authorized for the Guardhouse Portal.'

/**
 * Routes, without a `/security` prefix — this app IS the guardhouse portal,
 * served from its own port, so the prefix said it twice. See the equivalent
 * note in the admin app for the full reasoning.
 */
export const ROUTES = {
  login: '/login',
  /**
   * Where Firebase's password-reset email lands. PUBLIC, like `login` — the
   * whole point is that it is reachable by someone who cannot sign in.
   *
   * Reaching it needs one setting in the Firebase console: Authentication →
   * Templates → Password reset → Customize action URL → this path on this
   * portal's domain. Without it Firebase's own hosted page handles the code and
   * this route is simply never visited; nothing breaks, it just does not look
   * like the product. See ResetPasswordPage.
   */
  resetPassword: '/reset-password',
  home: '/dashboard',
  dashboard: '/dashboard',
  tickets: '/tickets',
  sos: '/sos',
  report: '/report',
  history: '/history',
  performance: '/performance',
  settings: '/settings',
}
