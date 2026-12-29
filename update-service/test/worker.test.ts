import assert from "node:assert/strict";
import { createHash, timingSafeEqual } from "node:crypto";
import test, { describe } from "node:test";

import worker from "../src/index.ts";
import type { Env } from "../src/env.d.ts";
import type { FeedResponse, ReleaseEntry } from "../src/schema.ts";

// Cloudflare Workers exposes crypto.subtle.timingSafeEqual; Node.js exposes it
// on node:crypto instead. Polyfill it here so the worker runs unmodified under
// Node's native test runner.
const subtle = globalThis.crypto.subtle as SubtleCrypto & {
  timingSafeEqual?: (a: ArrayBuffer | ArrayBufferView, b: ArrayBuffer | ArrayBufferView) => boolean;
};
if (typeof subtle.timingSafeEqual !== "function") {
  subtle.timingSafeEqual = (a, b) => {
    const viewA = ArrayBuffer.isView(a)
      ? new Uint8Array(a.buffer, a.byteOffset, a.byteLength)
      : new Uint8Array(a);
    const viewB = ArrayBuffer.isView(b)
      ? new Uint8Array(b.buffer, b.byteOffset, b.byteLength)
      : new Uint8Array(b);
    return timingSafeEqual(viewA, viewB);
  };
}

interface StoredObject {
  bytes: Uint8Array;
  etag: string;
  uploaded: Date;
  contentType?: string;
}

class FakeR2Bucket {
  private readonly store = new Map<string, StoredObject>();
  private etagCounter = 0;

  seed(key: string, data: string | Uint8Array, contentType?: string): StoredObject {
    const bytes = typeof data === "string" ? new TextEncoder().encode(data) : new Uint8Array(data);
    this.etagCounter += 1;
    const etag = createHash("sha256")
      .update(bytes)
      .update(`:${this.etagCounter}`)
      .digest("hex")
      .slice(0, 32);
    const obj: StoredObject = {
      bytes,
      etag,
      uploaded: new Date("2026-12-29T10:00:00.000Z"),
      contentType,
    };
    this.store.set(key, obj);
    return obj;
  }

  private toR2Object(key: string, obj: StoredObject, range?: { offset: number; length: number }) {
    return {
      key,
      size: obj.bytes.byteLength,
      etag: obj.etag,
      httpEtag: `"${obj.etag}"`,
      uploaded: obj.uploaded,
      httpMetadata: obj.contentType ? { contentType: obj.contentType } : {},
      range,
    };
  }

  async head(key: string) {
    const obj = this.store.get(key);
    if (!obj) return null;
    return this.toR2Object(key, obj);
  }

  async get(key: string, options?: { range?: { offset?: number; length?: number; suffix?: number } }) {
    const obj = this.store.get(key);
    if (!obj) return null;

    let slice = obj.bytes;
    let appliedRange: { offset: number; length: number } | undefined;

    if (options?.range) {
      const total = obj.bytes.byteLength;
      if (options.range.suffix !== undefined) {
        const offset = Math.max(0, total - options.range.suffix);
        const length = total - offset;
        slice = obj.bytes.slice(offset, offset + length);
        appliedRange = { offset, length };
      } else {
        const offset = options.range.offset ?? 0;
        const length =
          options.range.length !== undefined
            ? Math.min(options.range.length, total - offset)
            : total - offset;
        slice = obj.bytes.slice(offset, offset + length);
        appliedRange = { offset, length };
      }
    }

    const body = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(slice);
        controller.close();
      },
    });

    return {
      ...this.toR2Object(key, obj, appliedRange),
      body,
      async text() {
        return new TextDecoder().decode(slice);
      },
      async json() {
        return JSON.parse(new TextDecoder().decode(slice));
      },
      async arrayBuffer() {
        return slice.buffer.slice(slice.byteOffset, slice.byteOffset + slice.byteLength);
      },
    };
  }

  async put(
    key: string,
    value: string | ArrayBuffer | ArrayBufferView | ReadableStream<Uint8Array> | null,
    options?: {
      httpMetadata?: { contentType?: string };
      onlyIf?: { etagMatches?: string };
    },
  ) {
    if (options?.onlyIf?.etagMatches !== undefined) {
      const existing = this.store.get(key);
      if (!existing || existing.etag !== options.onlyIf.etagMatches) {
        return null;
      }
    }
    let bytes: Uint8Array;
    if (value === null) {
      bytes = new Uint8Array(0);
    } else if (typeof value === "string") {
      bytes = new TextEncoder().encode(value);
    } else if (value instanceof ArrayBuffer) {
      bytes = new Uint8Array(value);
    } else if (ArrayBuffer.isView(value)) {
      bytes = new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
    } else {
      const reader = value.getReader();
      const chunks: Uint8Array[] = [];
      let total = 0;
      while (true) {
        const { done, value: chunk } = await reader.read();
        if (done) break;
        chunks.push(chunk);
        total += chunk.byteLength;
      }
      bytes = new Uint8Array(total);
      let offset = 0;
      for (const chunk of chunks) {
        bytes.set(chunk, offset);
        offset += chunk.byteLength;
      }
    }
    const stored = this.seed(key, bytes, options?.httpMetadata?.contentType);
    return this.toR2Object(key, stored);
  }
}

const TEST_TOKEN = "test-publish-token-secret-value";
const TEST_BASE_URL = "https://updates.mosseditor.app";
const VALID_SHA256 = "a".repeat(64);
const VALID_SIG = Buffer.alloc(64, 7).toString("base64");

function makeEnv(bucket: FakeR2Bucket, overrides: Partial<Env> = {}): Env {
  return {
    RELEASES: bucket as unknown as R2Bucket,
    ENV_NAME: "staging",
    PUBLIC_BASE_URL: TEST_BASE_URL,
    PUBLISH_TOKEN: TEST_TOKEN,
    ...overrides,
  };
}

const fakeCtx = {
  waitUntil() {},
  passThroughOnException() {
    throw new Error("passThroughOnException must not be called");
  },
} as unknown as ExecutionContext;

function makeReleasePayload(overrides: Partial<ReleaseEntry> = {}): Record<string, unknown> {
  const version = overrides.version ?? "0.1.0";
  const build = overrides.build ?? 1;
  const objectKey = overrides.objectKey ?? `Moss-${version}-${build}.zip`;
  return {
    version,
    build,
    channel: "stable",
    platform: "macos",
    arch: "arm64",
    minOsVersion: "14.0",
    objectKey,
    url: `${TEST_BASE_URL}/${objectKey}`,
    sha256: VALID_SHA256,
    ed25519Signature: VALID_SIG,
    size: 1024,
    publishedAt: "2026-12-29T10:00:00Z",
    releaseNotesMd: "## Changes\n- Initial release",
    releaseNotesHtml: "<h2>Changes</h2><ul><li>Initial release</li></ul>",
    ...overrides,
  };
}

async function callWorker(
  env: Env,
  path: string,
  init?: RequestInit,
): Promise<Response> {
  return worker.fetch(new Request(`${TEST_BASE_URL}${path}`, init), env, fakeCtx);
}

describe("health and empty state", () => {
  test("GET /health returns service metadata", async () => {
    const bucket = new FakeR2Bucket();
    const res = await callWorker(makeEnv(bucket), "/health");
    assert.equal(res.status, 200);
    const json = (await res.json()) as { ok: boolean; service: string; env: string };
    assert.deepEqual(json, { ok: true, service: "moss-updates", env: "staging" });
  });

  test("GET /appcast.xml returns valid empty RSS 2.0 when no releases exist", async () => {
    const bucket = new FakeR2Bucket();
    const res = await callWorker(makeEnv(bucket), "/appcast.xml");
    assert.equal(res.status, 200);
    assert.equal(res.headers.get("Content-Type"), "application/xml; charset=utf-8");
    assert.equal(res.headers.get("Cache-Control"), "no-cache, max-age=0, must-revalidate");
    const xml = await res.text();
    assert.match(xml, /^<\?xml version="1\.0" encoding="utf-8"\?>/);
    assert.match(xml, /<rss version="2\.0"/);
    assert.match(xml, /<channel>/);
    assert.match(xml, /<\/channel>\s*<\/rss>/);
    assert.doesNotMatch(xml, /<item>/);
  });

  test("GET /v1/feed/macos/arm64/stable.json returns empty feed when no releases exist", async () => {
    const bucket = new FakeR2Bucket();
    const res = await callWorker(makeEnv(bucket), "/v1/feed/macos/arm64/stable.json");
    assert.equal(res.status, 200);
    assert.equal(res.headers.get("Cache-Control"), "no-cache, max-age=0, must-revalidate");
    const feed = (await res.json()) as FeedResponse;
    assert.equal(feed.latest, null);
    assert.deepEqual(feed.releases, []);
    assert.equal(feed.platform, "macos");
    assert.equal(feed.arch, "arm64");
    assert.equal(feed.channel, "stable");
  });
});

describe("authentication", () => {
  test("POST /v1/releases rejects missing and wrong tokens", async () => {
    const bucket = new FakeR2Bucket();
    const env = makeEnv(bucket);
    const body = JSON.stringify(makeReleasePayload());

    const noAuth = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body,
    });
    assert.equal(noAuth.status, 401);

    const wrongAuth = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: "Bearer wrong-token",
      },
      body,
    });
    assert.equal(wrongAuth.status, 401);

    const badScheme = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Basic ${TEST_TOKEN}`,
      },
      body,
    });
    assert.equal(badScheme.status, 401);
  });

  test("POST /v1/releases fails closed when PUBLISH_TOKEN is unset", async () => {
    const bucket = new FakeR2Bucket();
    const env = makeEnv(bucket, { PUBLISH_TOKEN: undefined });
    const res = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${TEST_TOKEN}`,
      },
      body: JSON.stringify(makeReleasePayload()),
    });
    assert.equal(res.status, 500);
  });

  test("POST yank endpoint rejects missing and wrong tokens", async () => {
    const bucket = new FakeR2Bucket();
    const env = makeEnv(bucket);

    const noAuth = await callWorker(env, "/v1/releases/macos/arm64/1/yank", {
      method: "POST",
    });
    assert.equal(noAuth.status, 401);

    const wrongAuth = await callWorker(env, "/v1/releases/macos/arm64/1/yank", {
      method: "POST",
      headers: { Authorization: "Bearer nope" },
    });
    assert.equal(wrongAuth.status, 401);
  });
});

describe("schema validation and R2 checks", () => {
  test("rejects bad sha256, invalid version for channel, and reserved meta/ keys", async () => {
    const bucket = new FakeR2Bucket();
    const env = makeEnv(bucket);
    const headers = {
      "Content-Type": "application/json",
      Authorization: `Bearer ${TEST_TOKEN}`,
    };

    const badSha = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers,
      body: JSON.stringify(makeReleasePayload({ sha256: "ABCDEF" })),
    });
    assert.equal(badSha.status, 400);

    const badStableVersion = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers,
      body: JSON.stringify(makeReleasePayload({ channel: "stable", version: "0.1.0-beta.1" })),
    });
    assert.equal(badStableVersion.status, 400);

    const badBetaVersion = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers,
      body: JSON.stringify(makeReleasePayload({ channel: "beta", version: "0.1.0" })),
    });
    assert.equal(badBetaVersion.status, 400);

    const badNightlyDate = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers,
      body: JSON.stringify(
        makeReleasePayload({ channel: "nightly", version: "0.1.0-nightly.20261345" }),
      ),
    });
    assert.equal(badNightlyDate.status, 400);

    const reservedKey = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers,
      body: JSON.stringify(makeReleasePayload({ objectKey: "meta/releases.json" })),
    });
    assert.equal(reservedKey.status, 400);

    const traversalKey = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers,
      body: JSON.stringify(makeReleasePayload({ objectKey: "../secret.zip" })),
    });
    assert.equal(traversalKey.status, 400);
  });

  test("rejects missing R2 object and size mismatch", async () => {
    const bucket = new FakeR2Bucket();
    const env = makeEnv(bucket);
    const headers = {
      "Content-Type": "application/json",
      Authorization: `Bearer ${TEST_TOKEN}`,
    };

    const missing = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers,
      body: JSON.stringify(makeReleasePayload()),
    });
    assert.equal(missing.status, 400);
    const missingJson = (await missing.json()) as { error: string };
    assert.match(missingJson.error, /not found/i);

    bucket.seed("Moss-0.1.0-1.zip", new Uint8Array(512), "application/zip");
    const mismatch = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers,
      body: JSON.stringify(makeReleasePayload({ size: 1024 })),
    });
    assert.equal(mismatch.status, 400);
    const mismatchJson = (await mismatch.json()) as { error: string };
    assert.match(mismatchJson.error, /size mismatch/i);
  });
});

describe("publishing, channels, appcast, and yanking", () => {
  test("publishes stable, beta, and nightly; enforces monotonic build across channels; isolates feeds; projects appcast; escapes CDATA", async () => {
    const bucket = new FakeR2Bucket();
    const env = makeEnv(bucket);
    const authHeaders = {
      "Content-Type": "application/json",
      Authorization: `Bearer ${TEST_TOKEN}`,
    };

    // Seed three archives
    bucket.seed("Moss-0.1.0-1.zip", new Uint8Array(100), "application/zip");
    bucket.seed("Moss-0.2.0-beta.1-2.zip", new Uint8Array(200), "application/zip");
    bucket.seed("Moss-0.2.0-nightly.20261229.1-3.zip", new Uint8Array(300), "application/zip");

    // Publish stable build 1
    const r1 = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers: authHeaders,
      body: JSON.stringify(
        makeReleasePayload({
          version: "0.1.0",
          build: 1,
          channel: "stable",
          size: 100,
          publishedAt: "2026-12-27T10:00:00Z",
          releaseNotesHtml: "<p>Stable release with ]]> literal marker</p>",
          yanked: true, // Must be ignored and stored as false
        }),
      ),
    });
    assert.equal(r1.status, 201);
    const r1Json = (await r1.json()) as ReleaseEntry;
    assert.equal(r1Json.yanked, false);

    // Publish beta build 2
    const r2 = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers: authHeaders,
      body: JSON.stringify(
        makeReleasePayload({
          version: "0.2.0-beta.1",
          build: 2,
          channel: "beta",
          size: 200,
          publishedAt: "2026-12-28T10:00:00Z",
          releaseNotesHtml: "<p>Beta release</p>",
        }),
      ),
    });
    assert.equal(r2.status, 201);

    // Reject non-monotonic build on nightly (build 2 already exists on beta)
    const nonMonotonic = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers: authHeaders,
      body: JSON.stringify(
        makeReleasePayload({
          version: "0.2.0-nightly.20261229.1",
          build: 2,
          channel: "nightly",
          objectKey: "Moss-0.2.0-nightly.20261229.1-3.zip",
          size: 300,
        }),
      ),
    });
    assert.equal(nonMonotonic.status, 409);

    // Publish nightly build 3
    const r3 = await callWorker(env, "/v1/releases", {
      method: "POST",
      headers: authHeaders,
      body: JSON.stringify(
        makeReleasePayload({
          version: "0.2.0-nightly.20261229.1",
          build: 3,
          channel: "nightly",
          size: 300,
          publishedAt: "2026-12-29T10:00:00Z",
          releaseNotesHtml: "<p>Nightly release</p>",
        }),
      ),
    });
    assert.equal(r3.status, 201);

    // Channel feed isolation
    const stableFeed = (await (
      await callWorker(env, "/v1/feed/macos/arm64/stable.json")
    ).json()) as FeedResponse;
    assert.equal(stableFeed.releases.length, 1);
    assert.equal(stableFeed.latest?.build, 1);

    const betaFeed = (await (
      await callWorker(env, "/v1/feed/macos/arm64/beta.json")
    ).json()) as FeedResponse;
    assert.equal(betaFeed.releases.length, 1);
    assert.equal(betaFeed.latest?.build, 2);

    const nightlyFeed = (await (
      await callWorker(env, "/v1/feed/macos/arm64/nightly.json")
    ).json()) as FeedResponse;
    assert.equal(nightlyFeed.releases.length, 1);
    assert.equal(nightlyFeed.latest?.build, 3);

    // Appcast XML verification
    const appcastXml = await (await callWorker(env, "/appcast.xml")).text();
    const items = [...appcastXml.matchAll(/<item>([\s\S]*?)<\/item>/g)].map((m) => m[1]!);
    assert.equal(items.length, 3);

    // Sorted desc: build 3 (nightly), build 2 (beta), build 1 (stable)
    assert.match(items[0]!, /<sparkle:version>3<\/sparkle:version>/);
    assert.match(items[0]!, /<sparkle:channel>nightly<\/sparkle:channel>/);
    assert.match(items[1]!, /<sparkle:version>2<\/sparkle:version>/);
    assert.match(items[1]!, /<sparkle:channel>beta<\/sparkle:channel>/);
    assert.match(items[2]!, /<sparkle:version>1<\/sparkle:version>/);
    assert.doesNotMatch(items[2]!, /<sparkle:channel>/);
    assert.match(items[2]!, /<sparkle:hardwareRequirements>arm64<\/sparkle:hardwareRequirements>/);
    assert.match(items[2]!, /sparkle:edSignature="/);
    // CDATA escaping of ]]>
    assert.ok(items[2]!.includes("]]]]><![CDATA[>"));
    assert.ok(!items[2]!.includes("with ]]> literal"));

    // Yank build 2 (beta)
    const yankRes = await callWorker(env, "/v1/releases/macos/arm64/2/yank", {
      method: "POST",
      headers: authHeaders,
      body: JSON.stringify({ reason: "Regression in editor scroll" }),
    });
    assert.equal(yankRes.status, 200);
    const yankedEntry = (await yankRes.json()) as ReleaseEntry;
    assert.equal(yankedEntry.yanked, true);
    assert.equal(yankedEntry.yankReason, "Regression in editor scroll");

    const betaAfterYank = (await (
      await callWorker(env, "/v1/feed/macos/arm64/beta.json")
    ).json()) as FeedResponse;
    assert.equal(betaAfterYank.releases.length, 0);
    assert.equal(betaAfterYank.latest, null);

    const appcastAfterYank = await (await callWorker(env, "/appcast.xml")).text();
    assert.doesNotMatch(appcastAfterYank, /<sparkle:version>2<\/sparkle:version>/);

    // Unyank build 2
    const unyankRes = await callWorker(env, "/v1/releases/macos/arm64/2/yank", {
      method: "POST",
      headers: authHeaders,
      body: JSON.stringify({ yanked: false }),
    });
    assert.equal(unyankRes.status, 200);
    const unyankedEntry = (await unyankRes.json()) as ReleaseEntry;
    assert.equal(unyankedEntry.yanked, false);
    assert.equal(unyankedEntry.yankReason, undefined);

    const betaAfterUnyank = (await (
      await callWorker(env, "/v1/feed/macos/arm64/beta.json")
    ).json()) as FeedResponse;
    assert.equal(betaAfterUnyank.releases.length, 1);
    assert.equal(betaAfterUnyank.latest?.build, 2);

    const appcastAfterUnyank = await (await callWorker(env, "/appcast.xml")).text();
    assert.match(appcastAfterUnyank, /<sparkle:version>2<\/sparkle:version>/);
  });
});

describe("artifact streaming and cache headers", () => {
  test("serves versioned archives as immutable, latest as no-cache, supports Range, blocks meta/* and missing", async () => {
    const bucket = new FakeR2Bucket();
    const env = makeEnv(bucket);
    bucket.seed("Moss-0.1.0-1.zip", "0123456789abcdef", "application/zip");
    bucket.seed("Moss-latest.zip", "latest-bytes", "application/zip");
    bucket.seed("Moss-beta-latest.dmg", "beta-latest", "application/x-apple-diskimage");
    bucket.seed("meta/releases.json", JSON.stringify({ schemaVersion: 1, updatedAt: "", releases: [] }));

    // Versioned archive -> immutable
    const versioned = await callWorker(env, "/Moss-0.1.0-1.zip");
    assert.equal(versioned.status, 200);
    assert.equal(versioned.headers.get("Cache-Control"), "public, max-age=31536000, immutable");
    assert.equal(versioned.headers.get("X-Content-Type-Options"), "nosniff");
    assert.equal(versioned.headers.get("Accept-Ranges"), "bytes");
    assert.ok(versioned.headers.get("ETag"));
    assert.equal(await versioned.text(), "0123456789abcdef");

    // HEAD request
    const head = await callWorker(env, "/Moss-0.1.0-1.zip", { method: "HEAD" });
    assert.equal(head.status, 200);
    assert.equal(head.headers.get("Content-Length"), "16");
    assert.equal(await head.text(), "");

    // Range request
    const ranged = await callWorker(env, "/Moss-0.1.0-1.zip", {
      headers: { Range: "bytes=2-5" },
    });
    assert.equal(ranged.status, 206);
    assert.equal(ranged.headers.get("Content-Range"), "bytes 2-5/16");
    assert.equal(ranged.headers.get("Content-Length"), "4");
    assert.equal(await ranged.text(), "2345");

    // Unsatisfiable range
    const badRange = await callWorker(env, "/Moss-0.1.0-1.zip", {
      headers: { Range: "bytes=999-1000" },
    });
    assert.equal(badRange.status, 416);
    assert.equal(badRange.headers.get("Content-Range"), "bytes */16");

    // Rolling latest -> no-cache
    const latest = await callWorker(env, "/Moss-latest.zip");
    assert.equal(latest.status, 200);
    assert.equal(latest.headers.get("Cache-Control"), "no-cache, max-age=0, must-revalidate");

    const betaLatest = await callWorker(env, "/Moss-beta-latest.dmg");
    assert.equal(betaLatest.status, 200);
    assert.equal(betaLatest.headers.get("Cache-Control"), "no-cache, max-age=0, must-revalidate");

    // Block meta/*
    const meta = await callWorker(env, "/meta/releases.json");
    assert.equal(meta.status, 404);

    // Block encoded traversal
    const traversal = await callWorker(env, "/%2e%2e/meta/releases.json");
    assert.equal(traversal.status, 404);

    // Missing artifact
    const missing = await callWorker(env, "/Moss-9.9.9-999.zip");
    assert.equal(missing.status, 404);
  });
});
