// Signs in to GitHub as the Roam Bug Reporter app, so issues and attachment commits show as the bot rather than a
// person. The app's private key makes a short JWT, which GitHub swaps for an installation token that lasts an hour.
//
// Secrets: GITHUB_APP_ID and GITHUB_APP_PRIVATE_KEY (the .pem GitHub gives you, pasted as is, with \n for newlines, or
// base64-encoded). GITHUB_TOKEN, a personal access token, still works in its place for local testing.

const encoder = new TextEncoder();
const base64url = bytes => btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

function derLength(length) {
  if (length < 0x80) return [length];
  const bytes = [];
  for (let n = length; n > 0; n >>= 8) bytes.unshift(n & 0xff);
  return [0x80 | bytes.length, ...bytes];
}

const der = (tag, content) => new Uint8Array([tag, ...derLength(content.length), ...content]);

/// The key's DER bytes as PKCS#8, which is what WebCrypto reads. GitHub hands out PKCS#1 ("BEGIN RSA PRIVATE KEY").
export function pkcs8(pem) {
  let text = pem.trim().replace(/\\n/g, "\n");
  if (!text.includes("-----BEGIN")) text = atob(text);
  const isPkcs1 = text.includes("BEGIN RSA PRIVATE KEY");
  const body = Uint8Array.from(atob(text.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "")), c => c.charCodeAt(0));
  if (!isPkcs1) return body;
  // SEQUENCE { INTEGER 0, SEQUENCE { rsaEncryption OID, NULL }, OCTET STRING { the PKCS#1 key } }
  const version = [0x02, 0x01, 0x00];
  const algorithm = [0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00];
  return der(0x30, [...version, ...algorithm, ...der(0x04, body)]);
}

/// A JWT GitHub accepts as the app for up to ten minutes.
export async function appJWT(appId, pem, now = Math.floor(Date.now() / 1000)) {
  const key = await crypto.subtle.importKey("pkcs8", pkcs8(pem), { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const part = value => base64url(encoder.encode(JSON.stringify(value)));
  // Issued a minute early in case GitHub's clock is behind.
  const unsigned = `${part({ alg: "RS256", typ: "JWT" })}.${part({ iat: now - 60, exp: now + 540, iss: String(appId) })}`;
  const signature = new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, encoder.encode(unsigned)));
  return `${unsigned}.${base64url(signature)}`;
}

let cached = null;

/// A token for the repo: the app's installation token (reused until five minutes before it runs out), or GITHUB_TOKEN.
/// Null when neither is set up.
export async function githubToken({ appId, privateKey, personalToken, repo, fetch: get = fetch }) {
  if (!appId || !privateKey) return personalToken || null;
  if (cached && cached.expires - Date.now() > 5 * 60_000) return cached.token;
  const jwt = await appJWT(appId, privateKey);
  const headers = { Authorization: `Bearer ${jwt}`, Accept: "application/vnd.github+json", "User-Agent": "roam-bug-reports" };
  const installation = await get(`https://api.github.com/repos/${repo}/installation`, { headers, signal: AbortSignal.timeout(10_000) });
  if (!installation.ok) throw new Error(`the app isn't installed on ${repo} (${installation.status})`);
  const { id } = await installation.json();
  const minted = await get(`https://api.github.com/app/installations/${id}/access_tokens`,
    { method: "POST", headers, signal: AbortSignal.timeout(10_000) });
  if (!minted.ok) throw new Error(`GitHub wouldn't give the app a token (${minted.status})`);
  const { token, expires_at } = await minted.json();
  cached = { token, expires: Date.parse(expires_at) };
  return token;
}
