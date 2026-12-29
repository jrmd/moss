# Moss Update Service (MOSS-58)

Cloudflare Worker + R2 update distribution service for Moss.

## Provisioned Infrastructure

- **Account ID:** `c28941f1a78d6b75a3f5d8852a4338fd`
- **Zone:** `mosseditor.app` (`browser_cache_ttl: 0` — Respect Existing Headers)
- **Production:**
  - Worker: `moss-updates`
  - Domain: `https://updates.mosseditor.app`
  - R2 Bucket: `moss-releases`
- **Staging:**
  - Worker: `moss-updates-staging`
  - Domain: `https://updates-staging.mosseditor.app`
  - R2 Bucket: `moss-releases-staging`

## Endpoints

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/health` | Public | Health check (`{ ok, service, env }`). |
| `GET` | `/v1/feed/:platform/:arch/:channel.json` | Public | Canonical JSON feed of non-yanked releases sorted by `build` desc (`no-cache`). |
| `GET` | `/v1/appcast/macos/:arch.xml` | Public | Sparkle 2 RSS 2.0 XML appcast for macOS `<arch>`. Omits `<sparkle:channel>` for `stable`; emits it for `beta`/`nightly`. Returns valid empty `<channel>` if no releases exist. |
| `GET` | `/appcast.xml` | Public | Alias for `/v1/appcast/macos/arm64.xml`. |
| `POST` | `/v1/releases` | Bearer `PUBLISH_TOKEN` | Validates release schema, verifies R2 object existence + exact size, enforces strictly monotonic `build` across all channels for `(platform, arch)`, appends to `meta/releases.json` with `yanked: false` (`201 Created`). |
| `POST` | `/v1/releases/:platform/:arch/:build/yank` | Bearer `PUBLISH_TOKEN` | Marks release yanked (or unyanks with `{ "yanked": false }`). Optional `{ "reason": "..." }`. |
| `GET` / `HEAD` | `/:objectKey` | Public | Streams artifacts directly from R2 with `Range` support, `ETag`, `Accept-Ranges: bytes`, and `X-Content-Type-Options: nosniff`. Blocks `meta/*` and path traversal (`404`). |

### Cache-Control Policy

- Versioned archives (`Moss-<version>-<build>.(zip|dmg|tar.gz|tar.xz|AppImage|exe|msi)`): `public, max-age=31536000, immutable`
- Rolling latest (`Moss-latest.*`, `Moss-<channel>-latest.*`): `no-cache, max-age=0, must-revalidate`
- Feeds, appcast XML, and all other artifacts: `no-cache, max-age=0, must-revalidate`
- `/health`: `no-store`

## Secrets

Set `PUBLISH_TOKEN` as a Wrangler secret (never commit tokens to `wrangler.jsonc`):

```bash
# Staging
npx wrangler secret put PUBLISH_TOKEN --env staging

# Production
npx wrangler secret put PUBLISH_TOKEN
```

For local development, create `.dev.vars` (gitignored):

```env
PUBLISH_TOKEN=dev-local-token
```

## Development, Testing, and Deployment

```bash
cd update-service
npm install

# Run unit tests (zero runtime deps; runs directly with Node's TS stripping)
npm test

# Type-check
npm run types      # optional: generates worker-configuration.d.ts from wrangler.jsonc
npm run typecheck

# Local dev server
npm run dev:staging
npm run dev

# Deploy
npm run deploy:staging
npm run deploy:production
```

> **Note on `worker-configuration.d.ts`:** After running `npm run types`, `wrangler types` generates `worker-configuration.d.ts` directly from `wrangler.jsonc`. If you include that file in `tsconfig.json`, keep only `PUBLISH_TOKEN?: string` in `src/env.d.ts` (avoiding duplicate global declarations).

## Release Publishing Flow

1. Upload signed archive to R2 (e.g. `Moss-0.1.0-1.zip` in `moss-releases`).
2. `POST /v1/releases` with `Authorization: Bearer $PUBLISH_TOKEN` and the canonical JSON payload matching `src/schema.ts`.
3. Concurrent writes to `meta/releases.json` use R2 conditional `put` (`onlyIf: { etagMatches }`) and return `409 Conflict` if the index changed concurrently—retry safely.
