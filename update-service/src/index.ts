/**
 * Moss update service Cloudflare Worker (MOSS-58).
 *
 * Serves canonical JSON update feeds, Sparkle 2 RSS appcasts, authenticated
 * release publishing / yanking, and streamed R2 release artifacts.
 */

import { buildAppcastXml } from "./appcast.ts";
import type { Env } from "./env.d.ts";
import {
  RELEASES_INDEX_KEY,
  isValidChannel,
  isValidIdentifier,
  validateObjectKey,
  validateReleaseInput,
  validateYankInput,
  type FeedResponse,
  type ReleaseIndex,
} from "./schema.ts";

const NO_CACHE_CONTROL = "no-cache, max-age=0, must-revalidate";
const IMMUTABLE_CACHE_CONTROL = "public, max-age=31536000, immutable";
const MAX_JSON_BODY_BYTES = 512 * 1024;
const MAX_CONCURRENT_PUBLISH_MESSAGE =
  "Release index was modified concurrently; please retry";

const VERSIONED_ARCHIVE_PATTERN =
  /^Moss-[0-9A-Za-z._-]+-[0-9]+\.(zip|dmg|tar\.gz|tar\.xz|AppImage|exe|msi)$/;
const ROLLING_LATEST_PATTERN = /^Moss-(?:(?:stable|beta|nightly)-)?latest\..+$/;

const FEED_ROUTE_PATTERN = /^\/v1\/feed\/([^/]+)\/([^/]+)\/([^/]+)\.json$/;
const APPCAST_ROUTE_PATTERN = /^\/v1\/appcast\/macos\/([^/]+)\.xml$/;
const YANK_ROUTE_PATTERN = /^\/v1\/releases\/([^/]+)\/([^/]+)\/([0-9]+)\/yank$/;

interface LogFields {
  requestId: string;
  method: string;
  path: string;
  status: number;
  durationMs: number;
  event?: string;
  error?: string;
  detail?: Record<string, string | number | boolean | null>;
}

function logEvent(fields: LogFields, isError = false): void {
  const payload = JSON.stringify({
    level: isError ? "error" : "info",
    ts: new Date().toISOString(),
    ...fields,
  });
  if (isError) {
    console.error(payload);
  } else {
    console.log(payload);
  }
}

function jsonResponse(
  data: unknown,
  status = 200,
  extraHeaders?: Record<string, string>,
): Response {
  const headers = new Headers({
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": NO_CACHE_CONTROL,
    "X-Content-Type-Options": "nosniff",
  });
  if (extraHeaders) {
    for (const [key, value] of Object.entries(extraHeaders)) {
      headers.set(key, value);
    }
  }
  return new Response(JSON.stringify(data), { status, headers });
}

function methodNotAllowed(allowed: readonly string[]): Response {
  return jsonResponse(
    { error: "Method not allowed" },
    405,
    { Allow: allowed.join(", ") },
  );
}

/**
 * Timing-safe secret comparison using SHA-256 digests so comparison time does
 * not leak either token contents or token length.
 */
async function timingSafeTokenEqual(provided: string, expected: string): Promise<boolean> {
  const encoder = new TextEncoder();
  const [providedDigest, expectedDigest] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(provided)),
    crypto.subtle.digest("SHA-256", encoder.encode(expected)),
  ]);
  return crypto.subtle.timingSafeEqual(providedDigest, expectedDigest);
}

async function authorizePublish(
  request: Request,
  env: Env,
): Promise<{ ok: true } | { ok: false; response: Response }> {
  const expectedToken = env.PUBLISH_TOKEN;
  if (!expectedToken || expectedToken.length === 0) {
    return {
      ok: false,
      response: jsonResponse({ error: "Publish token is not configured" }, 500),
    };
  }

  const header = request.headers.get("Authorization");
  if (!header) {
    return {
      ok: false,
      response: jsonResponse(
        { error: "Unauthorized" },
        401,
        { "WWW-Authenticate": 'Bearer realm="moss-updates"' },
      ),
    };
  }

  const match = /^Bearer\s+(\S+)$/i.exec(header.trim());
  const providedToken = match?.[1];
  if (!providedToken) {
    return {
      ok: false,
      response: jsonResponse(
        { error: "Unauthorized" },
        401,
        { "WWW-Authenticate": 'Bearer realm="moss-updates"' },
      ),
    };
  }

  const equal = await timingSafeTokenEqual(providedToken, expectedToken);
  if (!equal) {
    return {
      ok: false,
      response: jsonResponse(
        { error: "Unauthorized" },
        401,
        { "WWW-Authenticate": 'Bearer realm="moss-updates"' },
      ),
    };
  }

  return { ok: true };
}

async function readBoundedJson(
  request: Request,
  options: { allowEmpty?: boolean } = {},
): Promise<{ ok: true; value: unknown } | { ok: false; response: Response }> {
  const contentLengthHeader = request.headers.get("Content-Length");
  if (contentLengthHeader !== null) {
    const contentLength = Number(contentLengthHeader);
    if (Number.isFinite(contentLength) && contentLength > MAX_JSON_BODY_BYTES) {
      return {
        ok: false,
        response: jsonResponse({ error: "Request body too large" }, 413),
      };
    }
  }

  if (!request.body) {
    if (options.allowEmpty) {
      return { ok: true, value: undefined };
    }
    return { ok: false, response: jsonResponse({ error: "Request body is required" }, 400) };
  }

  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let totalBytes = 0;

  while (true) {
    const { done, value } = await reader.read();
    if (done) {
      break;
    }
    totalBytes += value.byteLength;
    if (totalBytes > MAX_JSON_BODY_BYTES) {
      await reader.cancel();
      return {
        ok: false,
        response: jsonResponse({ error: "Request body too large" }, 413),
      };
    }
    chunks.push(value);
  }

  if (totalBytes === 0) {
    if (options.allowEmpty) {
      return { ok: true, value: undefined };
    }
    return { ok: false, response: jsonResponse({ error: "Request body is required" }, 400) };
  }

  const combined = new Uint8Array(totalBytes);
  let offset = 0;
  for (const chunk of chunks) {
    combined.set(chunk, offset);
    offset += chunk.byteLength;
  }

  const text = new TextDecoder("utf-8", { fatal: false, ignoreBOM: false }).decode(combined).trim();
  if (text.length === 0) {
    if (options.allowEmpty) {
      return { ok: true, value: undefined };
    }
    return { ok: false, response: jsonResponse({ error: "Request body is required" }, 400) };
  }

  try {
    return { ok: true, value: JSON.parse(text) };
  } catch {
    return { ok: false, response: jsonResponse({ error: "Invalid JSON body" }, 400) };
  }
}

interface LoadedIndex {
  index: ReleaseIndex;
  etag: string | null;
}

async function loadReleaseIndex(bucket: R2Bucket): Promise<LoadedIndex> {
  const object = await bucket.get(RELEASES_INDEX_KEY);
  if (object === null) {
    return {
      index: {
        schemaVersion: 1,
        updatedAt: new Date().toISOString(),
        releases: [],
      },
      etag: null,
    };
  }
  const text = await object.text();
  const parsed = JSON.parse(text) as Partial<ReleaseIndex>;
  const releases = Array.isArray(parsed.releases) ? parsed.releases : [];
  return {
    index: {
      schemaVersion: 1,
      updatedAt: typeof parsed.updatedAt === "string" ? parsed.updatedAt : new Date().toISOString(),
      releases,
    },
    etag: object.etag,
  };
}

async function saveReleaseIndex(
  bucket: R2Bucket,
  index: ReleaseIndex,
  previousEtag: string | null,
): Promise<boolean> {
  const body = JSON.stringify(index, null, 2);
  const options: R2PutOptions = {
    httpMetadata: {
      contentType: "application/json; charset=utf-8",
    },
  };
  if (previousEtag !== null) {
    options.onlyIf = { etagMatches: previousEtag };
  }
  const result = await bucket.put(RELEASES_INDEX_KEY, body, options);
  return result !== null;
}

export function cacheControlForArtifact(objectKey: string): string {
  const filename = objectKey.slice(objectKey.lastIndexOf("/") + 1);
  if (VERSIONED_ARCHIVE_PATTERN.test(filename)) {
    return IMMUTABLE_CACHE_CONTROL;
  }
  if (ROLLING_LATEST_PATTERN.test(filename)) {
    return NO_CACHE_CONTROL;
  }
  return NO_CACHE_CONTROL;
}

function contentTypeForArtifact(objectKey: string, stored?: string): string {
  if (stored && stored.length > 0) {
    return stored;
  }
  const lower = objectKey.toLowerCase();
  if (lower.endsWith(".zip")) return "application/zip";
  if (lower.endsWith(".dmg")) return "application/x-apple-diskimage";
  if (lower.endsWith(".tar.gz") || lower.endsWith(".tgz")) return "application/gzip";
  if (lower.endsWith(".tar.xz")) return "application/x-xz";
  if (lower.endsWith(".json")) return "application/json; charset=utf-8";
  if (lower.endsWith(".xml")) return "application/xml; charset=utf-8";
  if (lower.endsWith(".exe") || lower.endsWith(".msi")) return "application/octet-stream";
  if (lower.endsWith(".appimage")) return "application/octet-stream";
  return "application/octet-stream";
}

interface ParsedByteRange {
  start: number;
  end: number;
}

type RangeParseResult =
  | { kind: "none" }
  | { kind: "invalid" }
  | { kind: "range"; value: ParsedByteRange };

function parseRangeHeader(header: string | null, totalSize: number): RangeParseResult {
  if (!header) {
    return { kind: "none" };
  }
  const trimmed = header.trim();
  if (!trimmed.startsWith("bytes=")) {
    return { kind: "none" };
  }
  const spec = trimmed.slice("bytes=".length);
  // Only handle single byte ranges; ignore multipart range requests per RFC 9110.
  if (spec.includes(",")) {
    return { kind: "none" };
  }
  const match = /^(\d*)-(\d*)$/.exec(spec);
  if (!match) {
    return { kind: "invalid" };
  }
  const startRaw = match[1] ?? "";
  const endRaw = match[2] ?? "";
  if (startRaw === "" && endRaw === "") {
    return { kind: "invalid" };
  }
  if (totalSize === 0) {
    return { kind: "invalid" };
  }

  if (startRaw === "") {
    const suffix = Number(endRaw);
    if (!Number.isSafeInteger(suffix) || suffix <= 0) {
      return { kind: "invalid" };
    }
    const start = Math.max(0, totalSize - suffix);
    return { kind: "range", value: { start, end: totalSize - 1 } };
  }

  const start = Number(startRaw);
  if (!Number.isSafeInteger(start) || start < 0 || start >= totalSize) {
    return { kind: "invalid" };
  }

  if (endRaw === "") {
    return { kind: "range", value: { start, end: totalSize - 1 } };
  }

  const end = Number(endRaw);
  if (!Number.isSafeInteger(end) || end < start) {
    return { kind: "invalid" };
  }
  return { kind: "range", value: { start, end: Math.min(end, totalSize - 1) } };
}

function artifactHeaders(
  objectKey: string,
  object: R2Object,
  contentLength: number,
  contentRange?: string,
): Headers {
  const headers = new Headers({
    "Content-Type": contentTypeForArtifact(objectKey, object.httpMetadata?.contentType),
    "Content-Length": String(contentLength),
    "Cache-Control": cacheControlForArtifact(objectKey),
    "X-Content-Type-Options": "nosniff",
    "Accept-Ranges": "bytes",
    ETag: object.httpEtag,
  });
  if (object.uploaded) {
    headers.set("Last-Modified", object.uploaded.toUTCString());
  }
  if (contentRange) {
    headers.set("Content-Range", contentRange);
  }
  return headers;
}

async function handleArtifactRequest(
  request: Request,
  env: Env,
  rawPathname: string,
): Promise<Response> {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return methodNotAllowed(["GET", "HEAD"]);
  }

  // Reject raw path traversal markers and duplicate slashes before decoding.
  if (rawPathname.includes("//") || rawPathname.includes("\\")) {
    return jsonResponse({ error: "Not found" }, 404);
  }

  let decoded: string;
  try {
    decoded = decodeURIComponent(rawPathname);
  } catch {
    return jsonResponse({ error: "Invalid path encoding" }, 400);
  }

  if (!decoded.startsWith("/")) {
    return jsonResponse({ error: "Not found" }, 404);
  }
  const key = decoded.slice(1);
  if (key.length === 0 || key.startsWith("/") || key.includes("//")) {
    return jsonResponse({ error: "Not found" }, 404);
  }

  const keyValidation = validateObjectKey(key);
  if (!keyValidation.ok) {
    return jsonResponse({ error: "Not found" }, 404);
  }

  const objectKey = keyValidation.value;
  const rangeHeader = request.headers.get("Range");

  if (request.method === "HEAD") {
    const head = await env.RELEASES.head(objectKey);
    if (head === null) {
      return jsonResponse({ error: "Not found" }, 404);
    }
    return new Response(null, {
      status: 200,
      headers: artifactHeaders(objectKey, head, head.size),
    });
  }

  if (rangeHeader) {
    const head = await env.RELEASES.head(objectKey);
    if (head === null) {
      return jsonResponse({ error: "Not found" }, 404);
    }
    const parsedRange = parseRangeHeader(rangeHeader, head.size);
    if (parsedRange.kind === "invalid") {
      return new Response(null, {
        status: 416,
        headers: {
          "Content-Range": `bytes */${head.size}`,
          "Accept-Ranges": "bytes",
          "X-Content-Type-Options": "nosniff",
        },
      });
    }
    if (parsedRange.kind === "range") {
      const { start, end } = parsedRange.value;
      const length = end - start + 1;
      const ranged = await env.RELEASES.get(objectKey, {
        range: { offset: start, length },
      });
      if (ranged === null) {
        return jsonResponse({ error: "Not found" }, 404);
      }
      return new Response(ranged.body, {
        status: 206,
        headers: artifactHeaders(
          objectKey,
          ranged,
          length,
          `bytes ${start}-${end}/${head.size}`,
        ),
      });
    }
  }

  const object = await env.RELEASES.get(objectKey);
  if (object === null) {
    return jsonResponse({ error: "Not found" }, 404);
  }
  return new Response(object.body, {
    status: 200,
    headers: artifactHeaders(objectKey, object, object.size),
  });
}

async function handlePublishRelease(request: Request, env: Env): Promise<Response> {
  if (request.method !== "POST") {
    return methodNotAllowed(["POST"]);
  }

  const auth = await authorizePublish(request, env);
  if (!auth.ok) {
    return auth.response;
  }

  const bodyResult = await readBoundedJson(request);
  if (!bodyResult.ok) {
    return bodyResult.response;
  }

  const validation = validateReleaseInput(bodyResult.value);
  if (!validation.ok) {
    return jsonResponse(
      { error: "Invalid release payload", details: validation.errors },
      400,
    );
  }

  const release = validation.value;

  const head = await env.RELEASES.head(release.objectKey);
  if (head === null) {
    return jsonResponse(
      { error: "Artifact object not found in R2", objectKey: release.objectKey },
      400,
    );
  }
  if (head.size !== release.size) {
    return jsonResponse(
      {
        error: "Artifact size mismatch",
        objectKey: release.objectKey,
        expected: head.size,
        provided: release.size,
      },
      400,
    );
  }

  if (release.deltaFrom) {
    for (const delta of release.deltaFrom) {
      if (!delta.objectKey) {
        continue;
      }
      const deltaHead = await env.RELEASES.head(delta.objectKey);
      if (deltaHead === null) {
        return jsonResponse(
          { error: "Delta artifact object not found in R2", objectKey: delta.objectKey },
          400,
        );
      }
      if (deltaHead.size !== delta.size) {
        return jsonResponse(
          {
            error: "Delta artifact size mismatch",
            objectKey: delta.objectKey,
            expected: deltaHead.size,
            provided: delta.size,
          },
          400,
        );
      }
    }
  }

  const { index, etag } = await loadReleaseIndex(env.RELEASES);

  let maxBuild = 0;
  for (const existing of index.releases) {
    if (existing.platform === release.platform && existing.arch === release.arch) {
      if (existing.build > maxBuild) {
        maxBuild = existing.build;
      }
    }
  }

  if (release.build <= maxBuild) {
    return jsonResponse(
      {
        error: "build must be strictly greater than existing max build for platform/arch",
        platform: release.platform,
        arch: release.arch,
        maxBuild,
        provided: release.build,
      },
      409,
    );
  }

  const updatedIndex: ReleaseIndex = {
    schemaVersion: 1,
    updatedAt: new Date().toISOString(),
    releases: [...index.releases, release],
  };

  const saved = await saveReleaseIndex(env.RELEASES, updatedIndex, etag);
  if (!saved) {
    return jsonResponse({ error: MAX_CONCURRENT_PUBLISH_MESSAGE }, 409);
  }

  return jsonResponse(release, 201);
}

async function handleYankRelease(
  request: Request,
  env: Env,
  platform: string,
  arch: string,
  buildRaw: string,
): Promise<Response> {
  if (request.method !== "POST") {
    return methodNotAllowed(["POST"]);
  }

  const auth = await authorizePublish(request, env);
  if (!auth.ok) {
    return auth.response;
  }

  if (!isValidIdentifier(platform) || !isValidIdentifier(arch)) {
    return jsonResponse({ error: "Invalid platform or arch" }, 400);
  }

  const build = Number(buildRaw);
  if (!Number.isSafeInteger(build) || build <= 0) {
    return jsonResponse({ error: "build must be a positive integer" }, 400);
  }

  const bodyResult = await readBoundedJson(request, { allowEmpty: true });
  if (!bodyResult.ok) {
    return bodyResult.response;
  }

  const yankValidation = validateYankInput(bodyResult.value);
  if (!yankValidation.ok) {
    return jsonResponse(
      { error: "Invalid yank payload", details: yankValidation.errors },
      400,
    );
  }

  const { index, etag } = await loadReleaseIndex(env.RELEASES);
  const idx = index.releases.findIndex(
    (entry) => entry.platform === platform && entry.arch === arch && entry.build === build,
  );
  if (idx === -1) {
    return jsonResponse({ error: "Release not found" }, 404);
  }

  const current = index.releases[idx]!;
  const updated = { ...current, yanked: yankValidation.value.yanked };
  if (yankValidation.value.yanked) {
    updated.yankedAt = new Date().toISOString();
    if (yankValidation.value.reason !== undefined) {
      updated.yankReason = yankValidation.value.reason;
    } else {
      delete updated.yankReason;
    }
  } else {
    delete updated.yankedAt;
    delete updated.yankReason;
  }

  const nextReleases = index.releases.slice();
  nextReleases[idx] = updated;
  const updatedIndex: ReleaseIndex = {
    schemaVersion: 1,
    updatedAt: new Date().toISOString(),
    releases: nextReleases,
  };

  const saved = await saveReleaseIndex(env.RELEASES, updatedIndex, etag);
  if (!saved) {
    return jsonResponse({ error: MAX_CONCURRENT_PUBLISH_MESSAGE }, 409);
  }

  return jsonResponse(updated, 200);
}

async function handleGetFeed(
  request: Request,
  env: Env,
  platform: string,
  arch: string,
  channel: string,
): Promise<Response> {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return methodNotAllowed(["GET", "HEAD"]);
  }

  if (!isValidIdentifier(platform)) {
    return jsonResponse({ error: "Invalid platform" }, 400);
  }
  if (!isValidIdentifier(arch)) {
    return jsonResponse({ error: "Invalid arch" }, 400);
  }
  if (!isValidChannel(channel)) {
    return jsonResponse({ error: "Invalid channel; expected stable, beta, or nightly" }, 400);
  }

  const { index } = await loadReleaseIndex(env.RELEASES);
  const matching = index.releases
    .filter(
      (entry) =>
        !entry.yanked &&
        entry.platform === platform &&
        entry.arch === arch &&
        entry.channel === channel,
    )
    .sort((a, b) => b.build - a.build);

  const feed: FeedResponse = {
    platform,
    arch,
    channel,
    latest: matching[0] ?? null,
    releases: matching,
    generatedAt: new Date().toISOString(),
  };

  const response = jsonResponse(feed, 200);
  if (request.method === "HEAD") {
    return new Response(null, { status: response.status, headers: response.headers });
  }
  return response;
}

async function handleGetAppcast(
  request: Request,
  env: Env,
  arch: string,
): Promise<Response> {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return methodNotAllowed(["GET", "HEAD"]);
  }
  if (!isValidIdentifier(arch)) {
    return jsonResponse({ error: "Invalid arch" }, 400);
  }

  const { index } = await loadReleaseIndex(env.RELEASES);
  const xml = buildAppcastXml(index.releases, {
    arch,
    publicBaseUrl: env.PUBLIC_BASE_URL,
  });

  const headers = new Headers({
    "Content-Type": "application/xml; charset=utf-8",
    "Cache-Control": NO_CACHE_CONTROL,
    "X-Content-Type-Options": "nosniff",
  });

  return new Response(request.method === "HEAD" ? null : xml, {
    status: 200,
    headers,
  });
}

async function routeRequest(request: Request, env: Env): Promise<Response> {
  const url = new URL(request.url);
  const pathname = url.pathname;

  if (pathname === "/health") {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return methodNotAllowed(["GET", "HEAD"]);
    }
    const response = jsonResponse(
      { ok: true, service: "moss-updates", env: env.ENV_NAME },
      200,
      { "Cache-Control": "no-store" },
    );
    if (request.method === "HEAD") {
      return new Response(null, { status: response.status, headers: response.headers });
    }
    return response;
  }

  if (pathname === "/appcast.xml") {
    return handleGetAppcast(request, env, "arm64");
  }

  const appcastMatch = APPCAST_ROUTE_PATTERN.exec(pathname);
  if (appcastMatch) {
    return handleGetAppcast(request, env, appcastMatch[1]!);
  }

  const feedMatch = FEED_ROUTE_PATTERN.exec(pathname);
  if (feedMatch) {
    return handleGetFeed(request, env, feedMatch[1]!, feedMatch[2]!, feedMatch[3]!);
  }

  if (pathname === "/v1/releases") {
    return handlePublishRelease(request, env);
  }

  const yankMatch = YANK_ROUTE_PATTERN.exec(pathname);
  if (yankMatch) {
    return handleYankRelease(request, env, yankMatch[1]!, yankMatch[2]!, yankMatch[3]!);
  }

  return handleArtifactRequest(request, env, pathname);
}

export default {
  async fetch(request: Request, env: Env, _ctx: ExecutionContext): Promise<Response> {
    const startMs = Date.now();
    const requestId = request.headers.get("cf-ray") ?? crypto.randomUUID();
    let pathname = "/";
    try {
      pathname = new URL(request.url).pathname;
    } catch {
      return jsonResponse({ error: "Invalid request URL" }, 400);
    }

    try {
      const response = await routeRequest(request, env);
      logEvent({
        requestId,
        method: request.method,
        path: pathname,
        status: response.status,
        durationMs: Date.now() - startMs,
      });
      return response;
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      logEvent(
        {
          requestId,
          method: request.method,
          path: pathname,
          status: 500,
          durationMs: Date.now() - startMs,
          event: "unhandled_error",
          error: message,
        },
        true,
      );
      return jsonResponse({ error: "Internal server error" }, 500);
    }
  },
} satisfies ExportedHandler<Env>;
