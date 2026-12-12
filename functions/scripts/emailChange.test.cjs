/**
 * The OTP-verified email change, end to end against in-memory fakes.
 *
 *   node scripts/emailChange.test.cjs      (from functions/)
 *
 * firebase-admin, firebase-functions and ./mailer are replaced in the module
 * cache before ../emailChange is loaded, so the REAL handlers run: the
 * re-auth window, the code hash, the attempt budget, and above all the rule
 * that Firebase Auth's email does not change until the right code arrives.
 */
const assert = require("assert");
const path = require("path");
const Module = require("module");

// ── fakes ────────────────────────────────────────────────────────────────────
class HttpsError extends Error {
  constructor(code, message, details) {
    super(message);
    this.code = code;
    this.details = details;
  }
}
const store = new Map(); // "collection/id" -> data
const logs = [];
const users = new Map(); // uid -> { email, emailVerified }
const mail = [];

const ts = (ms) => ({ toMillis: () => ms });
function docRef(col, id) {
  const key = `${col}/${id}`;
  return {
    // A SNAPSHOT, taken when the read happens.
    //
    // `data: () => store.get(key)` read the live store every time it was
    // called, which is not what a DocumentSnapshot is — and it quietly
    // defeated the parallel-guess test below: twelve bodies that had each
    // already read the document still saw one another's increments, so an
    // unserialised transaction behaved like a serialised one and the test
    // passed against the very defect it exists to catch. Copying here is what
    // makes "this caller read the budget before the others spent it" possible
    // to express at all.
    get: async () => {
      const snapshot = store.has(key) ? { ...store.get(key) } : undefined;
      return { exists: snapshot !== undefined, data: () => snapshot };
    },
    set: async (data, opts) => store.set(key, opts && opts.merge ? { ...(store.get(key) || {}), ...data } : data),
    update: async (patch) => store.set(key, { ...store.get(key), ...patch }),
    delete: async () => store.delete(key),
  };
}
/**
 * Transactions, and the ONE property the parallel-guess test needs from them.
 *
 * Real Firestore serialises concurrent transactions on the same document: a
 * writer that lost the race is retried against the committed state, so each
 * attempt sees what the others spent. That is the whole reason
 * `confirmEmailChange` counts a guess inside one, so a fake that ran the
 * callbacks concurrently would pass a test the production defect also passed.
 *
 * Chaining every transaction onto a single promise gives exactly that
 * guarantee — stricter than Firestore's (which only serialises on contention),
 * which is fine here: no test depends on two transactions overlapping.
 */
let txChain = Promise.resolve();
function runTransaction(body) {
  const result = txChain.then(() =>
    body({
      get: async (ref) => ref.get(),
      update: (ref, patch) => ref.update(patch),
      set: (ref, data, opts) => ref.set(data, opts),
    }),
  );
  // The chain must advance even when the body throws, or one refusal wedges
  // every later transaction in the process.
  txChain = result.then(() => {}, () => {});
  return result;
}

const fakeAdmin = {
  firestore: Object.assign(
    () => ({
      collection: (col) => ({
        doc: (id) => docRef(col, id),
        add: async (data) => (col === "provisioning_logs" ? logs.push(data) : null),
      }),
      runTransaction,
    }),
    { Timestamp: { fromMillis: ts }, FieldValue: { serverTimestamp: () => "SERVER_TS" } },
  ),
  auth: () => ({
    getUser: async (uid) => ({ uid, ...users.get(uid) }),
    getUserByEmail: async (email) => {
      for (const [uid, u] of users) if (u.email === email) return { uid, ...u };
      const err = new Error("no user");
      err.code = "auth/user-not-found";
      throw err;
    },
    updateUser: async (uid, patch) => users.set(uid, { ...users.get(uid), ...patch }),
  }),
};
const fakeFunctions = {
  https: { HttpsError, onCall: (fn) => fn },
  runWith: () => ({ https: { onCall: (fn) => fn } }),
};
const fakeMailer = {
  sendMail: async (m) => mail.push(m),
  mailSecrets: () => [],
  buildEmailChangeCodeEmail: (code) => ({ subject: "code", text: `${code} is your code`, html: "" }),
  buildEmailChangedNotice: (from, to) => ({ subject: "changed", text: `${from} -> ${to}`, html: "" }),
};
const resolve = Module._resolveFilename;
Module._resolveFilename = function (request, parent, ...rest) {
  if (request === "firebase-admin" || request === "firebase-functions" || request === "./mailer") return request;
  return resolve.call(this, request, parent, ...rest);
};
require.cache["firebase-admin"] = { id: "firebase-admin", loaded: true, exports: fakeAdmin };
require.cache["firebase-functions"] = { id: "firebase-functions", loaded: true, exports: fakeFunctions };
require.cache["./mailer"] = { id: "./mailer", loaded: true, exports: fakeMailer };
const { requestEmailChange, confirmEmailChange } = require(path.join(__dirname, "..", "emailChange.js"));

// ── the run ──────────────────────────────────────────────────────────────────
let passed = 0;
async function check(name, fn) {
  try {
    await fn();
    passed += 1;
  } catch (err) {
    console.error(`FAIL  ${name}\n      ${err.message}`);
    process.exitCode = 1;
  }
}
async function rejects(promise, reason) {
  try {
    await promise;
  } catch (err) {
    if (reason && err.details?.reason !== reason) throw new Error(`expected ${reason}, got ${err.details?.reason ?? err.code}`);
    return err;
  }
  throw new Error(`expected a refusal (${reason})`);
}
const now = () => Math.floor(Date.now() / 1000);
const ctx = (uid, authAgeS = 5) => ({ auth: { uid, token: { auth_time: now() - authAgeS } } });
const lastCode = () => mail.filter((m) => m.subject === "code").pop().text.slice(0, 6);

(async () => {
  users.set("admin1", { email: "villanueva.kristine@example.com", emailVerified: true });
  users.set("other", { email: "taken@example.com", emailVerified: true });
  store.set("staff_accounts/admin1", { status: "approved", name: "Admin", email: "villanueva.kristine@example.com" });
  store.set("staff_accounts/gone", { status: "suspended" });

  await check("signed-out callers are refused", async () => {
    await assert.rejects(requestEmailChange({ newEmail: "a@b.co" }, {}), /Sign in required/);
  });
  await check("a stale sign-in must re-authenticate first", async () => {
    await rejects(requestEmailChange({ newEmail: "adminmonticellov@gmail.com" }, ctx("admin1", 3600)), "reauth-required");
  });
  await check("a suspended staff account is refused", async () => {
    await assert.rejects(requestEmailChange({ newEmail: "a@b.co" }, ctx("gone")), /active staff/);
  });
  await check("invalid, same and taken addresses are refused with their reason", async () => {
    await rejects(requestEmailChange({ newEmail: "villanueva.kristine" }, ctx("admin1")), "invalid-email");
    await rejects(requestEmailChange({ newEmail: "Villanueva.Kristine@example.com " }, ctx("admin1")), "same-email");
    await rejects(requestEmailChange({ newEmail: "taken@example.com" }, ctx("admin1")), "email-in-use");
  });

  await check("a request mails a 6-digit code to the NEW address and changes nothing", async () => {
    const res = await requestEmailChange({ newEmail: " AdminMonticelloV@gmail.com " }, ctx("admin1"));
    assert.strictEqual(res.sentTo, "adminmonticellov@gmail.com");
    assert.strictEqual(mail.at(-1).to, "adminmonticellov@gmail.com");
    assert.match(lastCode(), /^\d{6}$/);
    assert.strictEqual(users.get("admin1").email, "villanueva.kristine@example.com");
    const record = store.get("email_change_otps/admin1");
    assert.ok(record.hash && record.salt && !JSON.stringify(record).includes(lastCode()), "code stored hashed only");
  });

  await check("a wrong code is refused and counted; the account is untouched", async () => {
    const wrong = lastCode() === "000000" ? "111111" : "000000";
    await rejects(confirmEmailChange({ otp: wrong }, ctx("admin1")), "wrong-code");
    assert.strictEqual(store.get("email_change_otps/admin1").attempts, 1);
    assert.strictEqual(users.get("admin1").email, "villanueva.kristine@example.com");
  });

  await check("the right code from a stale session still needs re-auth", async () => {
    await rejects(confirmEmailChange({ otp: lastCode() }, ctx("admin1", 3600)), "reauth-required");
  });

  await check("the right code commits: Auth, staff record, audit log, old-address notice", async () => {
    const code = lastCode();
    const res = await confirmEmailChange({ otp: code }, ctx("admin1"));
    assert.deepStrictEqual(res, { ok: true, email: "adminmonticellov@gmail.com" });
    assert.deepStrictEqual(users.get("admin1"), { email: "adminmonticellov@gmail.com", emailVerified: true });
    assert.strictEqual(store.get("staff_accounts/admin1").email, "adminmonticellov@gmail.com");
    assert.strictEqual(logs.at(-1).action, "staff.email.changed");
    assert.deepStrictEqual(logs.at(-1).metadata, {
      from: "villanueva.kristine@example.com",
      to: "adminmonticellov@gmail.com",
      emailVerified: true,
      method: "otp",
    });
    assert.strictEqual(mail.at(-1).to, "villanueva.kristine@example.com");
    assert.ok(!store.has("email_change_otps/admin1"), "the code is single-use");
  });

  await check("a used code cannot be replayed", async () => {
    await rejects(confirmEmailChange({ otp: "123456" }, ctx("admin1")), "no-request");
  });

  await check("five wrong codes lock the request, and a resend keeps the count", async () => {
    await requestEmailChange({ newEmail: "next@example.com" }, ctx("admin1"));
    for (let i = 0; i < 5; i += 1) {
      await rejects(confirmEmailChange({ otp: "999999" === lastCode() ? "888888" : "999999" }, ctx("admin1")));
    }
    await rejects(confirmEmailChange({ otp: lastCode() }, ctx("admin1")), "locked");
    // Different address: a fresh send, but the window's attempts carry over.
    await requestEmailChange({ newEmail: "next2@example.com" }, ctx("admin1"));
    await rejects(confirmEmailChange({ otp: lastCode() }, ctx("admin1")), "locked");
    assert.strictEqual(users.get("admin1").email, "adminmonticellov@gmail.com");
  });

  // ── THE PARALLEL GUESS (security audit, 2026-12-12) ───────────────────────
  //
  // The budget used to be read, compared and written back in three steps, so
  // twelve guesses fired at once all read "fewer than five" before any
  // increment landed: twelve guesses were spent and five were counted. This
  // asserts the opposite — five counted, seven refused outright, and the
  // request locked afterwards even though the correct code was never tried.
  await check("twelve simultaneous guesses still only spend five", async () => {
    store.delete("email_change_otps/admin1");
    await requestEmailChange({ newEmail: "parallel@example.com" }, ctx("admin1"));
    const wrong = lastCode() === "000000" ? "111111" : "000000";

    const settled = await Promise.allSettled(
      Array.from({ length: 12 }, () => confirmEmailChange({ otp: wrong }, ctx("admin1"))),
    );
    assert.ok(
      settled.every((r) => r.status === "rejected"),
      "a wrong code must never be accepted, however many arrive at once",
    );

    const reasons = settled.map((r) => r.reason.details.reason);
    const counted = reasons.filter((r) => r === "wrong-code" || r === "locked").length;
    const refused = reasons.filter((r) => r === "locked").length;
    assert.strictEqual(store.get("email_change_otps/admin1").attempts, 5, "exactly five guesses counted");
    assert.strictEqual(counted, 12);
    assert.ok(refused >= 7, `at least seven refused without being counted, got ${refused}`);

    // And the correct code is now locked out, which is what the budget is for.
    await rejects(confirmEmailChange({ otp: lastCode() }, ctx("admin1")), "locked");
    assert.strictEqual(users.get("admin1").email, "adminmonticellov@gmail.com");
  });

  console.log(`\n${passed} passed, ${process.exitCode ? "failures above" : "0 failed"}`);
})();
