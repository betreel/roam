// Looks places up on Google Places (New) for their photo and star rating, and saves them on the place.
// The Google key stays here on the server. Places checked in the last week are skipped, so each place costs
// one search and one photo request about once a week, however often it is viewed.
// Sent { country, name } instead, it returns that country's Google photo, kept the same way; with a region too
// ({ country, region, name }), that state or province's; sent { city, name }, that town or city's. Sent { areas: [...] }
// with up to 40 of those, it returns { photos: [...] } in the same order, so a screen of cards is one request.
// Every answer carries a Server-Timing header (db and google time), which the app logs with the request.

import { AsyncLocalStorage } from "node:async_hooks";

const url = Deno.env.get("SUPABASE_URL")!;
const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const googleKey = Deno.env.get("GOOGLE_PLACES_KEY");
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
/// A Google result further than this from our place is a different place with the same name...
const matchMeters = 750;
/// ...unless its name matches ours: parks, mountains and other big places have centres kilometres from our pin.
const sameNameMeters = 25_000;
const normalize = (text: string) => text.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
function sameName(ours: string, theirs: string | undefined) {
  if (!theirs) return false;
  const a = normalize(ours), b = normalize(theirs);
  return a === b || a.includes(b) || b.includes(a);
}

type Target = { experienceID: string; name: string; locality: string | null; latitude: number; longitude: number; fresh: boolean };
type Lookup = { googlePlaceID: string | null; rating: number | null; ratingCount: number | null; photoURL: string | null; photoCredit: string | null };

function metersBetween(a: { latitude: number; longitude: number }, b: { latitude: number; longitude: number }) {
  const r = 6_371_000, rad = Math.PI / 180;
  const dLat = (b.latitude - a.latitude) * rad, dLon = (b.longitude - a.longitude) * rad;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a.latitude * rad) * Math.cos(b.latitude * rad) * Math.sin(dLon / 2) ** 2;
  return 2 * r * Math.asin(Math.sqrt(h));
}

/// Time spent on the database and on Google for the request being answered (requests overlap, so it's kept per request).
type Clock = { db: number; dbCalls: number; google: number; googleCalls: number };
const clock = new AsyncLocalStorage<Clock>();

/// A request to Google Places, timed.
async function google(input: string, init: RequestInit) {
  const started = performance.now();
  try { return await fetch(input, init); } finally {
    const store = clock.getStore();
    if (store) { store.google += performance.now() - started; store.googleCalls += 1; }
  }
}

/// Supabase already checked the token's signature and expiry before this runs (verify_jwt), but the app's public key
/// passes that too; only a signed-in member's token may spend Google requests. Reading the verified token here saves
/// asking the Auth server on every lookup.
function signedIn(authorization: string | null) {
  if (!authorization?.startsWith("Bearer ")) return false;
  try {
    const payload = authorization.slice(7).split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    const claims = JSON.parse(atob(payload.padEnd(payload.length + (4 - payload.length % 4) % 4, "=")));
    return claims.role === "authenticated" && typeof claims.sub === "string" && uuid.test(claims.sub)
      && typeof claims.exp === "number" && claims.exp * 1000 > Date.now();
  } catch {
    return false;
  }
}

async function rpc(name: string, body: unknown) {
  const started = performance.now();
  try { return await rpcCall(name, body); } finally {
    const store = clock.getStore();
    if (store) { store.db += performance.now() - started; store.dbCalls += 1; }
  }
}

async function rpcCall(name: string, body: unknown) {
  const response = await fetch(`${url}/rest/v1/rpc/${name}`, {
    method: "POST", headers: { apikey: service, Authorization: `Bearer ${service}`, "Content-Type": "application/json" },
    body: JSON.stringify(body), signal: AbortSignal.timeout(15_000),
  });
  if (!response.ok) throw new Error(`${name} failed: ${response.status}`);
  return response.status === 204 ? null : await response.json();
}

/// The best Google match for the place: by name and town first, then by name alone (the town can steer Google to
/// something else, like a viewpoint named after it).
async function find(target: Target) {
  for (const query of [[target.name, target.locality].filter(Boolean).join(", "), target.name]) {
    const place = await search(target, query);
    const distance = place?.location ? metersBetween(target, place.location) : Infinity;
    if (place && (distance <= matchMeters || (distance <= sameNameMeters && sameName(target.name, place.displayName?.text)))) return place;
    if (!target.locality) break;
  }
  return null;
}

async function search(target: Target, query: string) {
  const search = await google("https://places.googleapis.com/v1/places:searchText", {
    method: "POST",
    headers: {
      "Content-Type": "application/json", "X-Goog-Api-Key": googleKey!,
      "X-Goog-FieldMask": "places.id,places.displayName,places.location,places.rating,places.userRatingCount,places.photos",
    },
    body: JSON.stringify({
      textQuery: query,
      pageSize: 1,
      locationBias: { circle: { center: { latitude: target.latitude, longitude: target.longitude }, radius: 500 } },
    }),
    signal: AbortSignal.timeout(15_000),
  });
  if (!search.ok) throw new Error(`Google search failed: ${search.status} ${await search.text()}`);
  return (await search.json()).places?.[0] ?? null;
}

async function lookUp(target: Target): Promise<Lookup> {
  const place = await find(target);
  if (!place) {
    return { googlePlaceID: null, rating: null, ratingCount: null, photoURL: null, photoCredit: null };
  }
  let photoURL: string | null = null, photoCredit: string | null = null;
  const photo = place.photos?.[0];
  if (photo?.name) {
    const media = await google(`https://places.googleapis.com/v1/${photo.name}/media?maxWidthPx=1200&skipHttpRedirect=true`, {
      headers: { "X-Goog-Api-Key": googleKey! }, signal: AbortSignal.timeout(15_000),
    });
    if (media.ok) {
      photoURL = (await media.json()).photoUri ?? null;
      photoCredit = photo.authorAttributions?.[0]?.displayName ?? null;
    }
  }
  return {
    googlePlaceID: place.id ?? null,
    rating: typeof place.rating === "number" ? Math.round(place.rating * 10) / 10 : null,
    ratingCount: typeof place.userRatingCount === "number" ? place.userRatingCount : null,
    photoURL, photoCredit: photoCredit ? `${photoCredit} via Google` : null,
  };
}

/// A country's, state's or city's photo: the first landscape-shaped one on its own Google entry. A country needs
/// Google's country entry; a state or city any political area (Tokyo comes back as a prefecture), never a business.
async function areaPhoto(code: string | null, name: string, region: string | null, cityKey: string | null = null, force = false) {
  const key = cityKey ?? (region ? `${code}|${region}` : code!);
  const isCountry = !cityKey && !region;
  const cached = isCountry ? await rpc("country_photo", { p_code: code }) : await rpc("area_photo", { p_key: key });
  if (cached?.fresh && !force) return { photoURL: cached.photoURL ?? null, photoCredit: cached.photoCredit ?? null };
  const search = await google("https://places.googleapis.com/v1/places:searchText", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Goog-Api-Key": googleKey!, "X-Goog-FieldMask": "places.types,places.photos" },
    body: JSON.stringify({ textQuery: name, pageSize: 1 }),
    signal: AbortSignal.timeout(15_000),
  });
  if (!search.ok) throw new Error(`Google search failed: ${search.status} ${await search.text()}`);
  const place = (await search.json()).places?.[0];
  let photoURL: string | null = null, photoCredit: string | null = null;
  if (place?.types?.includes(isCountry ? "country" : "political")) {
    const photos: { name?: string; widthPx?: number; heightPx?: number; authorAttributions?: { displayName?: string }[] }[] = place.photos ?? [];
    const photo = photos.find(p => (p.widthPx ?? 0) > (p.heightPx ?? 0)) ?? photos[0];
    if (photo?.name) {
      // 1,300 pixels covers a full-width card on the largest phone (440 points at 3x) with less to download than 1,600.
      const media = await google(`https://places.googleapis.com/v1/${photo.name}/media?maxWidthPx=1300&skipHttpRedirect=true`, {
        headers: { "X-Goog-Api-Key": googleKey! }, signal: AbortSignal.timeout(15_000),
      });
      if (media.ok) {
        photoURL = (await media.json()).photoUri ?? null;
        const author = photo.authorAttributions?.[0]?.displayName;
        photoCredit = author ? `${author} via Google` : null;
      }
    }
  }
  if (isCountry) await rpc("save_country_photo", { p_code: code, p_name: name, p_url: photoURL, p_credit: photoCredit });
  else await rpc("save_area_photo", { p_key: key, p_url: photoURL, p_credit: photoCredit });
  return { photoURL, photoCredit };
}

/// One city, state or country from a request ({ city, name } or { country, name, region? }): its photo, or a message
/// saying what's wrong with it.
function areaRequest(item: any): Promise<{ photoURL: string | null; photoCredit: string | null }> | string {
  if (typeof item?.city === "string") {
    if (!item.city.trim() || typeof item.name !== "string" || !item.name.trim()) return "Send a city and its full name.";
    const cityKey = `city|${normalize(item.name)}`.slice(0, 200);
    return areaPhoto(null, item.name.trim().slice(0, 200), null, cityKey);
  }
  const code = typeof item?.country === "string" ? item.country.toUpperCase() : "";
  if (!/^[A-Z]{2}$/.test(code) || typeof item.name !== "string" || !item.name.trim()) return "Send a country code and name.";
  const region = typeof item.region === "string" && item.region.trim() ? item.region.trim().slice(0, 80) : null;
  return areaPhoto(code, item.name.trim(), region);
}

Deno.serve(async request => {
  if (request.method !== "POST") return json({ message: "Use POST." }, 405);
  const started = performance.now();
  const timing: Clock = { db: 0, dbCalls: 0, google: 0, googleCalls: 0 };
  const response = await clock.run(timing, () => answer(request));
  // What the time went on, for the app's event trail: database and Google time (with how many calls), and the total.
  response.headers.set("Server-Timing", [
    `db;dur=${Math.round(timing.db)};desc="${timing.dbCalls} calls"`,
    `google;dur=${Math.round(timing.google)};desc="${timing.googleCalls} calls"`,
    `total;dur=${Math.round(performance.now() - started)}`,
  ].join(", "));
  return response;
});

async function answer(request: Request): Promise<Response> {
  try {
    if (!signedIn(request.headers.get("authorization"))) return json({ message: "roam:not_signed_in" }, 401);
    // Without a key there's nothing to look up; the app keeps showing visit photos and maps.
    if (!googleKey) return json({ updated: [], photoURL: null });

    let input;
    try { input = await request.json(); } catch { return json({ message: "roam:validation:Send experienceIDs." }, 400); }
    // A photo link the app couldn't load (Google's links expire): look up what it belongs to again and send back a fresh
    // link, saved for everyone.
    if (typeof input?.photoURL === "string") {
      const link = input.photoURL;
      if (!link.startsWith("https://") || link.length > 2000) return json({ message: "roam:validation:Send a photo link." }, 400);
      const owner = await rpc("google_photo_owner", { p_photo_url: link });
      if (!owner) return json({ photoURL: null });
      if (owner.kind === "place") {
        const found = await lookUp(owner);
        await rpc("save_google_lookup", {
          p_experience_id: owner.experienceID, p_google_place_id: found.googlePlaceID, p_rating: found.rating,
          p_rating_count: found.ratingCount, p_photo_url: found.photoURL, p_photo_credit: found.photoCredit,
        });
        return json({ photoURL: found.photoURL });
      }
      if (owner.kind === "country") return json(await areaPhoto(owner.code.trim(), owner.name, null, null, true));
      const key: string = owner.key;
      if (key.startsWith("city|")) return json(await areaPhoto(null, key.slice(5), null, key, true));
      const [code, region] = key.split("|");
      return json(await areaPhoto(code, region, region, null, true));
    }
    // Many cities, states and countries at once (a screen of cards): each looked up as on its own, in parallel; one that
    // fails or is malformed comes back as null without failing the rest.
    if (Array.isArray(input?.areas)) {
      if (input.areas.length === 0 || input.areas.length > 40) return json({ message: "roam:validation:Send 1 to 40 areas." }, 400);
      const photos = await Promise.all(input.areas.map(async (item: unknown) => {
        const lookup = areaRequest(item);
        if (typeof lookup === "string") return null;
        try { return await lookup; } catch (error) {
          console.error(error instanceof Error ? error.message : error);
          return null;
        }
      }));
      return json({ photos });
    }
    if (typeof input?.city === "string" || typeof input?.country === "string") {
      const lookup = areaRequest(input);
      if (typeof lookup === "string") return json({ message: `roam:validation:${lookup}` }, 400);
      return json(await lookup);
    }
    const ids: string[] = Array.isArray(input?.experienceIDs) ? input.experienceIDs.filter((id: unknown) => typeof id === "string" && uuid.test(id)) : [];
    if (ids.length === 0 || ids.length > 30) return json({ message: "roam:validation:Send 1 to 30 experienceIDs." }, 400);

    const targets: Target[] = await rpc("google_lookup_targets", { p_experience_ids: ids });
    const due = targets.filter(target => !target.fresh);
    const updated: string[] = [];
    await Promise.all(due.map(async target => {
      try {
        const found = await lookUp(target);
        await rpc("save_google_lookup", {
          p_experience_id: target.experienceID, p_google_place_id: found.googlePlaceID, p_rating: found.rating,
          p_rating_count: found.ratingCount, p_photo_url: found.photoURL, p_photo_credit: found.photoCredit,
        });
        if (found.googlePlaceID) updated.push(target.experienceID);
      } catch (error) {
        // One place failing doesn't stop the rest; it's tried again next time it's viewed.
        console.error(target.experienceID, error instanceof Error ? error.message : error);
      }
    }));
    return json({ updated });
  } catch (error) {
    console.error(error instanceof Error ? error.message : error);
    return json({ message: "Google details are unavailable right now." }, 503);
  }
}
