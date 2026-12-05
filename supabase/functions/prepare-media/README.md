# Local photo inspection

The Edge function checks the caller's signed-in token (already verified by Supabase), downloads only the caller's
immutable upload-attempt path with the caller's own token, inspects JPEG markers/dimensions/size, rejects
APP1/APP13/COM and unknown application metadata, requires image data after every scan, and computes SHA256.
Only its server credential can finalize measured media; mobile clients cannot bypass inspection.
Uploaded bytes remain unchanged, preserving client metadata removal.

There is no full pixel decode any more (DECISIONS, 2026-12-06): it was most of each upload's server time, and the app
re-encodes every photo before uploading. Frame headers are checked for a maximum side of 2,048 and encoded uploads
cannot exceed 3 MiB. Each answer carries a `Server-Timing` header (storage, download, inspect, db, total).

Test dependency: `jpeg-js` **0.4.4**, pinned in `deno.json`, only to make sample photos in `inspector_test.ts`. It
derives from jpgjs under Apache-2.0; its encoder carries Adobe's redistribution terms. Primary sources:
[versioned README and license notices](https://github.com/jpeg-js/jpeg-js/blob/v0.4.4/README.md),
[package license](https://github.com/jpeg-js/jpeg-js/blob/v0.4.4/LICENSE).

Lead commands (local only): `supabase functions serve prepare-media`; `deno task test` from this
directory. Deno should generate its resolution lock during the lead's first dependency resolution;
no fabricated lock hashes are checked in. Runtime Supabase credentials remain server environment
variables; no secrets belong in source or mobile configuration.
