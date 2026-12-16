// Starts the workspace dashboard's hourly build (optivem/home#135).
//
// GitHub's `schedule` trigger is best-effort and dropped ~34 of ~36 hourly runs of
// .github/workflows/dashboard.yml; a workflow_dispatch sent through the API is not dropped.
// This Worker runs on a Cloudflare Cron Trigger (wrangler.toml) and sends that dispatch.
//
// Auth: it mints an installation token for the dashboard GitHub App (id in DASHBOARD_APP_ID)
// from the App's private key (Worker secret DASHBOARD_APP_KEY) with a WebCrypto-signed JWT,
// asking only for actions: write on this repo.
//
// Fail fast: any non-2xx answer throws, so the failure shows in the Worker's logs and its
// Cron Events as an error, never as a silent skip.

const OWNER = "optivem";
const REPO = "home";
const WORKFLOW = "dashboard.yml";
const REF = "main";
const API = "https://api.github.com";

export default {
  async scheduled(_controller, env, _ctx) {
    await dispatchDashboard(env);
  },
};

export async function dispatchDashboard(env, fetchFn = fetch) {
  if (!env.DASHBOARD_APP_ID) {
    throw new Error("DASHBOARD_APP_ID is not set: add it under [vars] in dashboard-cron/wrangler.toml.");
  }
  if (!env.DASHBOARD_APP_KEY) {
    throw new Error(
      "Worker secret DASHBOARD_APP_KEY is missing: the dashboard workflow's deploy-cron job sets it " +
        "from the repo secret DASHBOARD_APP_KEY (optivem/home#135).",
    );
  }
  const jwt = await appJwt(env.DASHBOARD_APP_ID, env.DASHBOARD_APP_KEY);
  const installation = await github(fetchFn, "GET", `/repos/${OWNER}/${REPO}/installation`, `Bearer ${jwt}`);
  const token = await github(
    fetchFn,
    "POST",
    `/app/installations/${installation.id}/access_tokens`,
    `Bearer ${jwt}`,
    { repositories: [REPO], permissions: { actions: "write" } },
  );
  await github(
    fetchFn,
    "POST",
    `/repos/${OWNER}/${REPO}/actions/workflows/${WORKFLOW}/dispatches`,
    `token ${token.token}`,
    { ref: REF },
  );
  console.log(`Dispatched ${WORKFLOW} on ${OWNER}/${REPO}@${REF}`);
}

async function github(fetchFn, method, path, authorization, body) {
  const res = await fetchFn(API + path, {
    method,
    headers: {
      Accept: "application/vnd.github+json",
      Authorization: authorization,
      "User-Agent": "optivem-dashboard-cron",
      "X-GitHub-Api-Version": "2022-11-28",
      ...(body ? { "Content-Type": "application/json" } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  if (!res.ok) {
    throw new Error(`GitHub ${method} ${path} answered HTTP ${res.status}: ${text.slice(0, 500)}`);
  }
  return text ? JSON.parse(text) : null;
}

// A GitHub App JWT: RS256, issued 60 s in the past (clock drift), valid for 9 minutes (max 10).
export async function appJwt(appId, pem, nowSeconds = Math.floor(Date.now() / 1000)) {
  const header = { alg: "RS256", typ: "JWT" };
  const payload = { iat: nowSeconds - 60, exp: nowSeconds + 540, iss: String(appId) };
  const signingInput = `${b64url(JSON.stringify(header))}.${b64url(JSON.stringify(payload))}`;
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToPkcs8(pem),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(signingInput));
  return `${signingInput}.${b64url(new Uint8Array(signature))}`;
}

// GitHub hands out App keys as PKCS#1 ("BEGIN RSA PRIVATE KEY"); WebCrypto imports only PKCS#8,
// so a PKCS#1 key is wrapped in a PKCS#8 PrivateKeyInfo. A PKCS#8 key is used as it is.
export function pemToPkcs8(pem) {
  const match = /-----BEGIN (RSA )?PRIVATE KEY-----([\s\S]+?)-----END (RSA )?PRIVATE KEY-----/.exec(pem);
  if (!match) {
    throw new Error("DASHBOARD_APP_KEY is not a PEM private key (expected BEGIN RSA PRIVATE KEY or BEGIN PRIVATE KEY).");
  }
  const der = Uint8Array.from(atob(match[2].replace(/\s+/g, "")), (c) => c.charCodeAt(0));
  if (!match[1]) return der;
  // AlgorithmIdentifier { rsaEncryption (1.2.840.113549.1.1.1), NULL }
  const algorithm = [0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00];
  const inner = [0x02, 0x01, 0x00, ...algorithm, 0x04, ...derLength(der.length)];
  const outer = [0x30, ...derLength(inner.length + der.length)];
  const out = new Uint8Array(outer.length + inner.length + der.length);
  out.set(outer, 0);
  out.set(inner, outer.length);
  out.set(der, outer.length + inner.length);
  return out;
}

function derLength(n) {
  if (n < 0x80) return [n];
  const bytes = [];
  while (n > 0) {
    bytes.unshift(n & 0xff);
    n >>= 8;
  }
  return [0x80 | bytes.length, ...bytes];
}

function b64url(input) {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : input;
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
