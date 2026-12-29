# Releasing Moss

This guide covers versioning, code signing, notarization, Sparkle 2 EdDSA signing, R2 publishing, rollback/yanking, and optional CI releases for **Moss** (macOS `arm64`).

## Credentials & Infrastructure

Moss reuses the existing Developer ID certificate and notarytool Keychain profile alongside its own dedicated Sparkle 2 EdDSA keypair:

| Setting | Value |
|---|---|
| Apple Team ID | `DQG6RVCCWV` |
| Signing Identity | `Developer ID Application: Jerome Duncan (DQG6RVCCWV)` |
| Notarytool Keychain profile | `murmur` |
| Sparkle version | `2.11.0` (vendored in `vendor/sparkle/`) |
| Sparkle EdDSA Keychain account | `moss` |
| Sparkle EdDSA public key (`SUPublicEDKey`) | `RLhwbAUNp1OzoVnlk9cY5p/acYxXpP1v/rr7BHdz84M=` |
| Publish token Keychain service | `moss-publish-token` (accounts: `moss` for prod, `moss-staging` for staging; matches Worker secret `PUBLISH_TOKEN`) |
| R2 bucket (production) | `moss-releases` |
| R2 bucket (staging) | `moss-releases-staging` |
| Update service (production) | `https://updates.mosseditor.app` |
| Update service (staging) | `https://updates-staging.mosseditor.app` |
| Default appcast feed URL | `https://updates.mosseditor.app/appcast.xml` |

## Offline Sparkle Keychain Backup

The Sparkle Ed25519 private key lives in the macOS login Keychain under account `moss`. Never commit it to git.

Back it up offline (e.g. to a password manager or encrypted drive):

```sh
./vendor/sparkle/bin/generate_keys --account moss -x /path/to/secure-backup/moss-sparkle-ed25519.key
```

To verify your Keychain profile and Sparkle tools before releasing:

```sh
xcrun notarytool history --keychain-profile murmur
./vendor/sparkle/bin/generate_keys --account moss -p
```

## Versioning

[`VERSION`](../VERSION) is the single source of truth for release version and build number:

```sh
MOSS_VERSION=0.1.0
MOSS_BUILD=1
```

- **Channel version formats:**
  - `stable`: `X.Y.Z` (e.g. `0.1.0`)
  - `beta`: `X.Y.Z-beta.N` (e.g. `0.2.0-beta.1`)
  - `nightly`: `X.Y.Z-nightly.YYYYMMDD` or `X.Y.Z-nightly.YYYYMMDD.N` (e.g. `0.2.0-nightly.20261229`)
- **Monotonic build number (`MOSS_BUILD`):** Must be a strictly increasing positive integer across **all** channels (`stable`, `beta`, `nightly`). Sparkle 2 compares `<sparkle:version>` numerically. `scripts/release.sh` checks the live appcast before building and aborts if `MOSS_BUILD` is not strictly higher than every published build.
- **CLI sync:** Keep `pub const VERSION: str` in [`src/cli.blood`](../src/cli.blood) in sync with `MOSS_VERSION` for stable releases. Run `scripts/bundle-app.sh --check-version-sync` to verify (`scripts/release.sh` enforces this automatically for `stable` releases).

## Local Development Bundling

Ad-hoc dev builds keep working without any Developer ID certs or notary profile:

```sh
blood build -o moss
scripts/bundle-app.sh
```

Override defaults with environment variables (`MOSS_VERSION`, `MOSS_BUILD`, `SU_FEED_URL`, `SU_PUBLIC_ED_KEY`, `SU_ENABLE_AUTO_CHECKS`, `SU_CHECK_INTERVAL`, `CODESIGN_IDENTITY`, `ENTITLEMENTS`, `APP_OUT`). By default, ad-hoc builds set `SU_ENABLE_AUTO_CHECKS=false` and omit `SUFeedURL`.

## Release Commands

`scripts/release.sh` builds, tests (`blood check` + `blood test`), bundles `Sparkle.framework`, signs inside-out (`XPCServices/*.xpc` -> `Updater.app` -> `Autoupdate` -> `Sparkle.framework` -> `Moss.app`) with Hardened Runtime + timestamp + [`scripts/Moss.entitlements`](../scripts/Moss.entitlements), notarizes, staples, verifies Gatekeeper (`spctl`), creates `Moss-<version>-<build>.zip`, signs it with Sparkle EdDSA, and writes `build/releases/<version>-<build>/release-metadata.json`.

### Dry run (build, sign, notarize, verify only — no upload)

```sh
scripts/release.sh --channel stable
```

### Publish to staging

```sh
export MOSS_PUBLISH_TOKEN="$(security find-generic-password -a moss-staging -s moss-publish-token -w)"
scripts/release.sh --channel beta --staging --publish
```

### Publish to production

```sh
export MOSS_PUBLISH_TOKEN="$(security find-generic-password -a moss -s moss-publish-token -w)"

# Stable (requires `main` branch unless ALLOW_ANY_BRANCH=1)
RELEASE_NOTES_FILE=/path/to/notes.md scripts/release.sh --channel stable --publish

# Beta (does not overwrite Moss-latest.zip or affect stable users)
MOSS_VERSION=0.2.0-beta.1 MOSS_BUILD=2 RELEASE_NOTES_FILE=/path/to/notes.md \
  scripts/release.sh --channel beta --publish

# Nightly (does not overwrite Moss-latest.zip or affect stable users)
MOSS_VERSION=0.2.0-nightly.20261229 MOSS_BUILD=3 \
  scripts/release.sh --channel nightly --publish
```

Optional flags: `--skip-tests` (skips `blood check` + `blood test`), `--staging` (defaults `R2_BUCKET` to `moss-releases-staging` and `RELEASE_BASE_URL` to `https://updates-staging.mosseditor.app`).

Each channel updates only its own rolling latest archive:
- `stable` -> `Moss-latest.zip`
- `beta` -> `Moss-beta-latest.zip`
- `nightly` -> `Moss-nightly-latest.zip`

After publishing, update `moss-site` download links to the printed **immutable versioned URL** (`https://updates.mosseditor.app/Moss-<version>-<build>.zip`).

## Yank / Rollback

To pull a bad release without deleting historical binaries or re-uploading:

```sh
curl -sS -X POST \
  -H "Authorization: Bearer $MOSS_PUBLISH_TOKEN" \
  "https://updates.mosseditor.app/v1/releases/macos/arm64/<build>/yank"
```

Replace `updates.mosseditor.app` with `updates-staging.mosseditor.app` for staging. The update service excludes yanked builds from `/appcast.xml` and `/v1/feed/...json`.

If users have already installed the bad build, bump `MOSS_BUILD` and publish a fixed release on the same channel (Sparkle only upgrades forward numerically).

## Cloudflare Caching Gotchas

- **Blood symlink rule**: `package.blood` sets `src: "src"` so `blood check` / `blood test` / `blood lint` / `blood build` only walk `src/` and ignore symlinks in `build/` (such as `Sparkle.framework` inside `Moss.app` bundles) and `vendor/`. `Sparkle.framework` is still kept archived at `vendor/sparkle/Sparkle.framework.tar.gz` for clean git history/portability, and `scripts/bundle-app.sh` extracts it into the `.app` bundle automatically.

1. **Browser Cache TTL:** Set to *Respect Existing Headers* on `mosseditor.app` (already configured) so `Cache-Control: no-cache, max-age=0, must-revalidate` on rolling latest archives and feeds is never overridden by a longer browser TTL.
2. **404 preflight before upload:** `scripts/release.sh --publish` sends a cache-busted request (`$RELEASE_BASE_URL/$ZIP?preflight=<ts>-<pid>`) and aborts if it does not return `404`. This prevents overwriting an existing versioned archive or polluting the edge cache.
3. **Never overwrite versioned archives:** `Moss-<version>-<build>.zip` is served with `public, max-age=31536000, immutable`. Always bump `MOSS_BUILD` (and `MOSS_VERSION` as needed) for every new release.
4. **Keep historical archives in R2:** Older appcast items (and delta generation) reference prior versioned zips; do not delete them when shipping a new release.
5. **Point `moss-site` at versioned URLs:** Website download buttons should link directly to `Moss-<version>-<build>.zip` rather than `Moss-latest.zip` so browsers and CDNs never serve a stale archive.

## Phase 2: GitHub Actions CI

[`.github/workflows/release.yml`](../.github/workflows/release.yml) provides a macOS `arm64` workflow for tagged `v*` releases, manual `workflow_dispatch` runs, and scheduled nightly builds. It is guarded to skip gracefully when CI secrets are not yet configured.

Required repository secrets to enable CI publishing:

| Secret | Description |
|---|---|
| `APPLE_CERT_P12` | Base64-encoded Developer ID Application `.p12` certificate |
| `APPLE_CERT_PASSWORD` | Password for `APPLE_CERT_P12` |
| `ASC_KEY_ID` | App Store Connect API Key ID (for `notarytool`) |
| `ASC_ISSUER_ID` | App Store Connect API Issuer ID |
| `ASC_PRIVATE_KEY` | App Store Connect API `.p8` private key contents |
| `SPARKLE_PRIVATE_KEY` | Base64 EdDSA private key exported from Keychain (`moss`) |
| `CLOUDFLARE_API_TOKEN` | Cloudflare API token with R2 write access |
| `CLOUDFLARE_ACCOUNT_ID` | Cloudflare Account ID owning `moss-releases` |
| `MOSS_PUBLISH_TOKEN` | Bearer token accepted by `POST /v1/releases` |
