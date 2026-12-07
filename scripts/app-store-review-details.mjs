// Create or update the App Review contact details for Roam's editable version. Never submits for review.
// The demo account comes from ignored .env.review (scripts/create-review-account.py).
import { readFile } from 'node:fs/promises';
import { existsSync, readFileSync } from 'node:fs';
import { createPrivateKey, sign } from 'node:crypto';

const appID = '6822982847';
const enc = v => Buffer.from(JSON.stringify(v)).toString('base64url');
const now = Math.floor(Date.now() / 1000);
const m = `${enc({ alg: 'ES256', kid: process.env.ROAM_ASC_KEY_ID ?? '2W7C5ZMNHA', typ: 'JWT' })}.${enc({ iss: process.env.ROAM_ASC_ISSUER_ID ?? '1b06d6de-7ee5-409f-9a2f-e21fbd621fee', iat: now, exp: now + 600, aud: 'appstoreconnect-v1' })}`;
const key = createPrivateKey(await readFile(process.env.ROAM_ASC_KEY_PATH ?? '/Users/daniellarkin/Downloads/AuthKey_2W7C5ZMNHA.p8'));
const jwt = `${m}.${sign('sha256', Buffer.from(m), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url')}`;
async function api(route, method = 'GET', body) {
  const r = await fetch(`https://api.appstoreconnect.apple.com/v1${route}`, { method,
    headers: { Authorization: `Bearer ${jwt}`, 'Content-Type': 'application/json' }, body: body ? JSON.stringify(body) : undefined });
  const t = await r.text(); const j = t ? JSON.parse(t) : {};
  if (!r.ok) throw new Error(`Apple API ${method} ${route} ${r.status}: ${JSON.stringify(j.errors)}`);
  return j;
}

const contact = {
  contactFirstName: 'Daniel',
  contactLastName: 'Larkin',
  contactPhone: '+1 780 381 5182',
  contactEmail: 'dxxxx441@gmail.com',
};

const review = existsSync('.env.review') ? Object.fromEntries(readFileSync('.env.review', 'utf8').split('\n')
  .filter(l => l.includes('=') && !l.startsWith('#')).map(l => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1)])) : {};
if (review.ROAM_REVIEW_EMAIL && review.ROAM_REVIEW_PASSWORD) {
  Object.assign(contact, { demoAccountRequired: true, demoAccountName: review.ROAM_REVIEW_EMAIL, demoAccountPassword: review.ROAM_REVIEW_PASSWORD });
}
contact.notes = `Roam is a social travel log: people log places they've been, rank them, plan trips, and share their visits with friends.

SIGNING IN
Tap "Sign in with email" and use the demo account above. It's already set up and has friends with shared visits. "Continue with Apple" also works with any Apple Account; new accounts are made that way, and email is for existing accounts.

THINGS TO TRY
- Discover: search for any place or city (e.g. "Eiffel Tower"), open it and tap Log to record a visit with a date, note, photos and who can see it (Only me, Friends or Everyone). Roam then asks you to compare it with a few of your other places to rank it.
- Friends: your friends' visits, newest first, to like and comment on. "+ Log" logs a place; "Search for friends" finds people to add.
- Profile: a globe of the places you've been, with your friends, lists, passport and trips below. The cog opens Settings.

USER-GENERATED CONTENT AND SAFETY
- Report: places, visits, comments, photos and people can all be reported (long-press a comment, or use More on a profile). The developer reviews reports and acts within 24 hours.
- Block and mute: More on any profile. Settings > Safety lists blocked and muted people (undo there) and the status of your reports.
- Continuing past the welcome screen agrees to the Terms of Use, which prohibit objectionable content and abusive users. They're linked there, in Settings > Terms of use, and at https://larkindaniel.github.io/roam-site/terms.html.
- Contact: Settings > Support emails ${contact.contactEmail}.

BUG BUTTON
The red bug button at the top of every screen sends us a bug report with a screenshot. Reports are posted as issues in our public GitHub repository without the sender's name or email; the report sheet and the privacy policy say so.

ACCOUNT DELETION
Profile > cog > Delete account. The profile is hidden and every device is signed out at once; a server job then deletes all of the account's data. Sign in with Apple accounts sign in with Apple again so Roam can revoke its Apple access.

OTHER
- Location is optional and used only to search and sort near you.
- Maps and place search use Apple MapKit; some place photos come from Google Places (through our server) and Wikipedia.
- No ads, purchases or tracking. App activity and crash reports go only to our own server, as the privacy policy describes.`;

const [version] = (await api(`/apps/${appID}/appStoreVersions?filter[platform]=IOS&filter[appStoreState]=PREPARE_FOR_SUBMISSION`)).data;
const existing = await api(`/appStoreVersions/${version.id}/appStoreReviewDetail`).catch(() => ({ data: null }));
let detail;
if (existing.data) {
  detail = (await api(`/appStoreReviewDetails/${existing.data.id}`, 'PATCH', { data: { type: 'appStoreReviewDetails', id: existing.data.id, attributes: contact } })).data;
} else {
  detail = (await api('/appStoreReviewDetails', 'POST', { data: { type: 'appStoreReviewDetails', attributes: contact,
    relationships: { appStoreVersion: { data: { type: 'appStoreVersions', id: version.id } } } } })).data;
}
const { demoAccountPassword, notes, ...shown } = detail.attributes;
console.log(JSON.stringify({ ...shown, demoAccountPassword: demoAccountPassword ? '(set)' : null, notes: notes ? `${notes.length} chars` : null }, null, 1));
