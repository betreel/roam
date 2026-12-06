// node --test supabase/functions/bug-report-issue/github-app.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync, createVerify } from "node:crypto";
import { appJWT, githubToken } from "./github-app.mjs";

const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
const pkcs1 = privateKey.export({ type: "pkcs1", format: "pem" });

function verify(jwt) {
  const [header, payload, signature] = jwt.split(".");
  const ok = createVerify("RSA-SHA256").update(`${header}.${payload}`).verify(publicKey, Buffer.from(signature, "base64url"));
  return { ok, claims: JSON.parse(Buffer.from(payload, "base64url")) };
}

test("signs a JWT with GitHub's PKCS#1 key, however it was pasted", async () => {
  for (const pem of [pkcs1, pkcs1.replace(/\n/g, "\\n"), Buffer.from(pkcs1).toString("base64")]) {
    const { ok, claims } = verify(await appJWT(123, pem, 1_000_000));
    assert.ok(ok);
    assert.deepEqual(claims, { iat: 999_940, exp: 1_000_540, iss: "123" });
  }
});

test("reads a PKCS#8 key too", async () => {
  assert.ok(verify(await appJWT(1, privateKey.export({ type: "pkcs8", format: "pem" }))).ok);
});

test("swaps the JWT for an installation token, and falls back to a personal token", async () => {
  const calls = [];
  const fake = async (url, init) => {
    calls.push([url, init?.method ?? "GET", verify(init.headers.Authorization.slice(7)).ok]);
    return new Response(JSON.stringify(url.endsWith("/installation") ? { id: 42 }
      : { token: "ghs_x", expires_at: new Date(Date.now() + 3600_000).toISOString() }));
  };
  const options = { appId: 7, privateKey: pkcs1, repo: "betreel/roam", fetch: fake };
  assert.equal(await githubToken(options), "ghs_x");
  assert.equal(await githubToken(options), "ghs_x");
  assert.deepEqual(calls, [["https://api.github.com/repos/betreel/roam/installation", "GET", true],
                           ["https://api.github.com/app/installations/42/access_tokens", "POST", true]]);
  assert.equal(await githubToken({ personalToken: "pat", repo: "betreel/roam" }), "pat");
  assert.equal(await githubToken({ repo: "betreel/roam" }), null);
});
