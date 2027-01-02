---
name: moss-release
description: >-
  Ship a Moss editor release end-to-end (version bump, signing, notarization,
  Sparkle EdDSA publish to R2, and moss-site docs/release-notes deployment).
  Use when the user asks to bump, ship, publish, or release a new Moss version,
  or update moss-site release notes and downloads.
---

# Shipping a Moss Release

## 1. Bump Version in Sync (`bled`)
Update all three locations together (matching the previous release-bump commit) and commit as `chore(release): bump version to <X.Y.Z> (build <N>)`:
- `VERSION`: `MOSS_VERSION=<X.Y.Z>`, `MOSS_BUILD=<N>`
- `src/cli.blood`: `pub const VERSION: str = "<X.Y.Z>"`
- `src/app_frame.blood`: `updater_build: "<N>"`

Verify:
- `blood test src/project_config_tests.blood`
- `blood build -o moss && ./moss --version`

> Do **not** run `scripts/bundle-app.sh --check-version-sync` expecting a dry check — it re-bundles `build/Moss.app`.

## 2. Build, Sign, Notarize & Publish
Read `docs/RELEASING.md` if flags or credentials changed, draft concise release notes from `git log <prev-release>..HEAD`, and run:
- `scripts/release.sh --channel stable --publish`

If Keychain, notarization, Sparkle EdDSA, or Cloudflare auth fails, stop and report the exact error without bypassing credentials.

Confirm **all** live endpoints before updating `moss-site` (so the download button never 404s):
- `https://updates.mosseditor.app/Moss-<X.Y.Z>-<N>.zip` returns `HTTP/2 200` (`immutable`)
- `https://updates.mosseditor.app/appcast.xml` lists `<X.Y.Z>` / build `<N>` at the top
- `https://updates.mosseditor.app/v1/feed/macos/arm64/stable.json` matches `<X.Y.Z>` / `<N>`

## 3. Update & Deploy `moss-site`
Note: `/Users/jerome/Work/moss-site` is **not** a git repository.
1. Update `src/components/ReleaseNotes.tsx` — check for any missing prior versions and backfill them, then prepend `<X.Y.Z>` (`Build <N>`) matching the existing `ReleaseEntry` format and grounded in git history / `build/releases/<X.Y.Z>-<N>/release-metadata.json`.
2. Update `src/data/release.ts` (`MOSS_VERSION = "<X.Y.Z>"`, `MOSS_BUILD = <N>`).
3. Update `src/data/docs.ts` if any user-facing CLI flags, config keys, keybindings, LSPs, or plugin APIs changed.
4. Deploy **directly** (do not hand the command to the user):
   - `npm --prefix /Users/jerome/Work/moss-site run deploy`
   (Runs `tsc -b && vite build && wrangler pages deploy dist --project-name=moss-site --branch=main`.)

## 4. Wrap Up
- Mark completed Tern tickets `done` if all acceptance criteria are verified live.
- Do **not** `git push` or push tags unless the user asks.
- Report archive path, SHA-256, notary submission ID, live update URLs, and Cloudflare Pages deploy URL.
