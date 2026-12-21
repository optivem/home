import { test } from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync, createPublicKey, createPrivateKey, createVerify } from "node:crypto";
import { pemToPkcs8, appJwt, dispatchDashboard } from "../src/index.js";

const { privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
const pkcs1Pem = privateKey.export({ type: "pkcs1", format: "pem" });
const pkcs8Pem = privateKey.export({ type: "pkcs8", format: "pem" });

async function importable(der) {
  return crypto.subtle.importKey("pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
}

test("pemToPkcs8 wraps a PKCS#1 key so WebCrypto imports it, and the wrapper is the same key", async () => {
  const der = pemToPkcs8(pkcs1Pem);
  await importable(der);
  assert.deepEqual(Buffer.from(der), Buffer.from(privateKey.export({ type: "pkcs8", format: "der" })));
});

test("pemToPkcs8 returns a PKCS#8 key as it is, and it imports with WebCrypto", async () => {
  const der = pemToPkcs8(pkcs8Pem);
  await importable(der);
  assert.deepEqual(Buffer.from(der), Buffer.from(privateKey.export({ type: "pkcs8", format: "der" })));
});

test("pemToPkcs8 rejects text that is not a PEM private key", () => {
  assert.throws(() => pemToPkcs8("not a key"), /not a PEM private key/);
});

test("appJwt is signed RS256 and verifies with the public key", async () => {
  const jwt = await appJwt(123, pkcs1Pem, 1000);
  const [h, p, sig] = jwt.split(".");
  assert.deepEqual(JSON.parse(Buffer.from(h, "base64url")), { alg: "RS256", typ: "JWT" });
  assert.deepEqual(JSON.parse(Buffer.from(p, "base64url")), { iat: 940, exp: 1540, iss: "123" });
  const verify = createVerify("RSA-SHA256").update(`${h}.${p}`);
  assert.ok(verify.verify(createPublicKey(createPrivateKey(pkcs8Pem)), Buffer.from(sig, "base64url")));
});

function fakeFetch(answers) {
  const calls = [];
  const fn = async (url, init) => {
    calls.push({ url, ...init });
    const a = answers[calls.length - 1] ?? { status: 204, body: "" };
    return { ok: a.status >= 200 && a.status < 300, status: a.status, text: async () => a.body };
  };
  return { fn, calls };
}

const env = { DASHBOARD_APP_ID: "6163840", DASHBOARD_APP_KEY: pkcs1Pem };

test("dispatchDashboard sends the installation lookup, the token request and the dispatch", async () => {
  const { fn, calls } = fakeFetch([
    { status: 200, body: JSON.stringify({ id: 42 }) },
    { status: 201, body: JSON.stringify({ token: "tok" }) },
    { status: 204, body: "" },
  ]);
  await dispatchDashboard(env, fn);
  assert.equal(calls.length, 3);
  assert.equal(calls[0].method, "GET");
  assert.match(calls[0].url, /\/repos\/optivem\/home\/installation$/);
  assert.match(calls[0].headers.Authorization, /^Bearer /);
  assert.equal(calls[1].method, "POST");
  assert.match(calls[1].url, /\/app\/installations\/42\/access_tokens$/);
  assert.deepEqual(JSON.parse(calls[1].body), { repositories: ["home"], permissions: { actions: "write" } });
  assert.equal(calls[2].method, "POST");
  assert.match(calls[2].url, /\/repos\/optivem\/home\/actions\/workflows\/dashboard\.yml\/dispatches$/);
  assert.equal(calls[2].headers.Authorization, "token tok");
  assert.deepEqual(JSON.parse(calls[2].body), { ref: "main" });
});

test("dispatchDashboard throws on a non-2xx answer", async () => {
  const { fn } = fakeFetch([{ status: 200, body: JSON.stringify({ id: 42 }) }, { status: 403, body: "denied" }]);
  await assert.rejects(dispatchDashboard(env, fn), /HTTP 403/);
});

test("dispatchDashboard throws when the App key or id is missing", async () => {
  await assert.rejects(dispatchDashboard({ DASHBOARD_APP_KEY: pkcs1Pem }, fakeFetch([]).fn), /DASHBOARD_APP_ID/);
  await assert.rejects(dispatchDashboard({ DASHBOARD_APP_ID: "1" }, fakeFetch([]).fn), /DASHBOARD_APP_KEY/);
});
