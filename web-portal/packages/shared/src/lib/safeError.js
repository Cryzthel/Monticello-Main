/**
 * What a person is allowed to read when something fails.
 *
 * ── WHY THIS EXISTS (audit, 2026-11-24) ─────────────────────────────────────
 *
 * Several screens rendered the error object itself — `error.message`, or
 * `Firestore error: ${error.code}` in four table bodies. That puts SDK
 * internals in front of whoever is looking at the screen: the name of the
 * failing API, sometimes a document path, and on an uncaught render error a
 * message built from our own source. None of it is actionable by the reader,
 * and all of it describes the shape of the system to someone who should not
 * be learning it from an error card.
 *
 * The sign-in path already worked this way and is the model for it:
 * `describeAuthError` in AuthContext maps every Firebase auth code to a
 * written sentence and no raw string can reach the form. This is the same
 * idea for everything that is not sign-in.
 *
 * ── A MAP, NOT A BLANKET "SOMETHING WENT WRONG" ─────────────────────────────
 *
 * A single generic string would be safe and useless. The distinction that
 * matters to the person reading is not which API failed — it is whether they
 * should retry, call someone, or stop. So the codes that mean something
 * different to a HUMAN get their own sentence, and everything else collapses.
 *
 * The code is not lost: callers still log it (`console.warn(..., err?.code)`),
 * which is where an operator diagnosing a guardhouse machine should be
 * reading it from.
 */

/** Sentences for the failures a reader can actually do something about. */
const BY_CODE = {
  'permission-denied': 'You do not have access to this.',
  unauthenticated: 'Your session has ended. Sign in again.',
  unavailable: 'No connection to the server. Check the network and try again.',
  'deadline-exceeded': 'That took too long. Try again.',
  'resource-exhausted': 'The service is busy. Try again shortly.',
  'not-found': 'That record no longer exists.',
  'already-exists': 'That record already exists.',
  'failed-precondition': 'That could not be done in the current state. Reload and try again.',
  aborted: 'Someone else changed this first. Reload and try again.',
  cancelled: 'That was cancelled.',
}

/** The same failures as they arrive from Firebase Storage. */
const BY_STORAGE_CODE = {
  'storage/unauthorized': 'You do not have access to this file.',
  'storage/canceled': 'That upload was cancelled.',
  'storage/retry-limit-exceeded': 'The upload kept failing. Check the network and try again.',
  'storage/quota-exceeded': 'There is no room left for new uploads. Contact an administrator.',
}

const GENERIC = 'Something went wrong. Try again.'

/**
 * A sentence safe to render, for any thrown value.
 *
 * `fallback` lets a caller phrase the unknown case for its own screen ("This
 * page failed to load."), which reads better than a general apology in a
 * place that already has a heading.
 */
export function safeErrorMessage(error, fallback = GENERIC) {
  if (!error) return fallback

  const code = String(error.code ?? '')
  if (code) {
    if (BY_STORAGE_CODE[code]) return BY_STORAGE_CODE[code]
    // Callable functions report `functions/permission-denied`; Firestore
    // reports a bare `permission-denied`. Both mean the same thing here.
    const bare = code.includes('/') ? code.slice(code.indexOf('/') + 1) : code
    if (BY_CODE[bare]) return BY_CODE[bare]
  }

  return fallback
}

export default safeErrorMessage
