/**
 * Canonical release schema and validation for Moss updates (MOSS-58).
 */

export const RELEASES_INDEX_KEY = "meta/releases.json";

export const KNOWN_PLATFORMS = ["macos", "linux", "windows"] as const;
export const KNOWN_ARCHES = ["arm64", "x64"] as const;
export const CHANNELS = ["stable", "beta", "nightly"] as const;

export type KnownPlatform = (typeof KNOWN_PLATFORMS)[number];
export type KnownArch = (typeof KNOWN_ARCHES)[number];
export type Channel = (typeof CHANNELS)[number];

export interface DeltaUpdate {
  fromBuild: number;
  url: string;
  objectKey?: string;
  sha256?: string;
  ed25519Signature?: string;
  size: number;
}

export interface ReleaseEntry {
  version: string;
  build: number;
  channel: Channel;
  platform: string;
  arch: string;
  minOsVersion: string;
  objectKey: string;
  url: string;
  sha256: string;
  ed25519Signature: string;
  size: number;
  publishedAt: string;
  releaseNotesMd: string;
  releaseNotesHtml: string;
  deltaFrom?: DeltaUpdate[];
  yanked: boolean;
  yankedAt?: string;
  yankReason?: string;
}

export interface ReleaseIndex {
  schemaVersion: 1;
  updatedAt: string;
  releases: ReleaseEntry[];
}

export interface FeedResponse {
  platform: string;
  arch: string;
  channel: Channel;
  latest: ReleaseEntry | null;
  releases: ReleaseEntry[];
  generatedAt: string;
}

export interface ValidationFailure {
  ok: false;
  errors: string[];
}

export interface ValidationSuccess<T> {
  ok: true;
  value: T;
}

export type ValidationResult<T> = ValidationSuccess<T> | ValidationFailure;

const IDENTIFIER_PATTERN = /^[a-z0-9_-]{2,24}$/;
const MIN_OS_PATTERN = /^[0-9A-Za-z._-]{1,32}$/;
const SHA256_PATTERN = /^[a-f0-9]{64}$/;
const BASE64_PATTERN = /^[A-Za-z0-9+/]+={0,2}$/;
const ISO_UTC_PATTERN = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d{1,9})?Z$/;
const STABLE_VERSION_PATTERN = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/;
const BETA_VERSION_PATTERN = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)-beta\.(0|[1-9]\d*)$/;
const NIGHTLY_VERSION_PATTERN =
  /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)-nightly\.(\d{4})(\d{2})(\d{2})(?:\.(0|[1-9]\d*))?$/;
const OBJECT_KEY_SEGMENT_PATTERN = /^[A-Za-z0-9._-]+$/;

const MAX_OBJECT_KEY_LENGTH = 256;
const MAX_NOTES_MD_LENGTH = 100_000;
const MAX_NOTES_HTML_LENGTH = 200_000;
const MAX_YANK_REASON_LENGTH = 500;
const MAX_DELTAS = 32;

export function isValidIdentifier(value: unknown): value is string {
  return typeof value === "string" && IDENTIFIER_PATTERN.test(value);
}

export function isValidChannel(value: unknown): value is Channel {
  return typeof value === "string" && (CHANNELS as readonly string[]).includes(value);
}

export function isValidVersionForChannel(version: string, channel: Channel): boolean {
  if (channel === "stable") {
    return STABLE_VERSION_PATTERN.test(version);
  }
  if (channel === "beta") {
    return BETA_VERSION_PATTERN.test(version);
  }
  const match = NIGHTLY_VERSION_PATTERN.exec(version);
  if (!match) {
    return false;
  }
  const year = Number(match[4]);
  const month = Number(match[5]);
  const day = Number(match[6]);
  return isValidCalendarDate(year, month, day);
}

function isValidCalendarDate(year: number, month: number, day: number): boolean {
  if (month < 1 || month > 12 || day < 1 || day > 31) {
    return false;
  }
  const date = new Date(Date.UTC(year, month - 1, day));
  return (
    date.getUTCFullYear() === year &&
    date.getUTCMonth() === month - 1 &&
    date.getUTCDate() === day
  );
}

export function isValidIsoUtcTimestamp(value: string): boolean {
  const match = ISO_UTC_PATTERN.exec(value);
  if (!match) {
    return false;
  }
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = Number(match[4]);
  const minute = Number(match[5]);
  const second = Number(match[6]);
  if (!isValidCalendarDate(year, month, day)) {
    return false;
  }
  if (hour > 23 || minute > 59 || second > 59) {
    return false;
  }
  return !Number.isNaN(Date.parse(value));
}

export function isValidBase64(value: string): boolean {
  if (value.length < 4 || value.length % 4 !== 0 || !BASE64_PATTERN.test(value)) {
    return false;
  }
  try {
    const decoded = atob(value);
    return decoded.length > 0;
  } catch {
    return false;
  }
}

export function isValidHttpsUrl(value: string): boolean {
  let parsed: URL;
  try {
    parsed = new URL(value);
  } catch {
    return false;
  }
  return parsed.protocol === "https:";
}

/**
 * Validates an R2 artifact object key, rejecting leading/trailing slashes,
 * path traversal (`..`, `.`), empty segments, control characters, backslashes,
 * and the reserved `meta/` prefix.
 */
export function validateObjectKey(key: unknown): ValidationResult<string> {
  if (typeof key !== "string" || key.length === 0) {
    return { ok: false, errors: ["objectKey must be a non-empty string"] };
  }
  if (key.length > MAX_OBJECT_KEY_LENGTH) {
    return { ok: false, errors: [`objectKey must be at most ${MAX_OBJECT_KEY_LENGTH} characters`] };
  }
  if (key.startsWith("/") || key.endsWith("/")) {
    return { ok: false, errors: ["objectKey must not start or end with '/'"] };
  }
  if (key.includes("\\") || key.includes("\0")) {
    return { ok: false, errors: ["objectKey contains invalid path characters"] };
  }
  const segments = key.split("/");
  for (const segment of segments) {
    if (segment.length === 0 || segment === "." || segment === "..") {
      return { ok: false, errors: ["objectKey must not contain empty or traversal segments"] };
    }
    if (!OBJECT_KEY_SEGMENT_PATTERN.test(segment)) {
      return { ok: false, errors: [`objectKey segment "${segment}" contains unsupported characters`] };
    }
  }
  if (segments[0] === "meta") {
    return { ok: false, errors: ["objectKey must not use the reserved 'meta/' prefix"] };
  }
  return { ok: true, value: key };
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isPositiveSafeInt(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value > 0;
}

export function validateReleaseInput(input: unknown): ValidationResult<ReleaseEntry> {
  if (!isPlainObject(input)) {
    return { ok: false, errors: ["Request body must be a JSON object"] };
  }

  const errors: string[] = [];

  const platform = input.platform;
  if (!isValidIdentifier(platform)) {
    errors.push("platform must match /^[a-z0-9_-]{2,24}$/");
  }

  const arch = input.arch;
  if (!isValidIdentifier(arch)) {
    errors.push("arch must match /^[a-z0-9_-]{2,24}$/");
  }

  const channel = input.channel;
  if (!isValidChannel(channel)) {
    errors.push("channel must be one of: stable, beta, nightly");
  }

  const version = input.version;
  if (typeof version !== "string" || version.length === 0) {
    errors.push("version must be a non-empty string");
  } else if (isValidChannel(channel) && !isValidVersionForChannel(version, channel)) {
    errors.push(`version "${version}" does not match required format for channel "${channel}"`);
  }

  const build = input.build;
  if (!isPositiveSafeInt(build)) {
    errors.push("build must be a positive safe integer");
  }

  const minOsVersion = input.minOsVersion;
  if (typeof minOsVersion !== "string" || !MIN_OS_PATTERN.test(minOsVersion)) {
    errors.push("minOsVersion must be a valid version string (e.g. '14.0')");
  }

  const objectKeyResult = validateObjectKey(input.objectKey);
  if (!objectKeyResult.ok) {
    errors.push(...objectKeyResult.errors);
  }

  const url = input.url;
  if (typeof url !== "string" || !isValidHttpsUrl(url)) {
    errors.push("url must be a valid https:// URL");
  }

  const sha256 = input.sha256;
  if (typeof sha256 !== "string" || !SHA256_PATTERN.test(sha256)) {
    errors.push("sha256 must be a 64-character lowercase hex string");
  }

  const ed25519Signature = input.ed25519Signature;
  if (typeof ed25519Signature !== "string" || !isValidBase64(ed25519Signature)) {
    errors.push("ed25519Signature must be a valid base64 string");
  }

  const size = input.size;
  if (!isPositiveSafeInt(size)) {
    errors.push("size must be a positive safe integer");
  }

  const publishedAt = input.publishedAt;
  if (typeof publishedAt !== "string" || !isValidIsoUtcTimestamp(publishedAt)) {
    errors.push("publishedAt must be an ISO-8601 UTC timestamp (ending in 'Z')");
  }

  const releaseNotesMd = input.releaseNotesMd;
  if (typeof releaseNotesMd !== "string") {
    errors.push("releaseNotesMd must be a string");
  } else if (releaseNotesMd.length > MAX_NOTES_MD_LENGTH) {
    errors.push(`releaseNotesMd must be at most ${MAX_NOTES_MD_LENGTH} characters`);
  }

  const releaseNotesHtml = input.releaseNotesHtml;
  if (typeof releaseNotesHtml !== "string") {
    errors.push("releaseNotesHtml must be a string");
  } else if (releaseNotesHtml.length > MAX_NOTES_HTML_LENGTH) {
    errors.push(`releaseNotesHtml must be at most ${MAX_NOTES_HTML_LENGTH} characters`);
  }

  if (input.yanked !== undefined && typeof input.yanked !== "boolean") {
    errors.push("yanked must be a boolean if provided");
  }

  let validatedDeltas: DeltaUpdate[] | undefined;
  if (input.deltaFrom !== undefined) {
    if (!Array.isArray(input.deltaFrom)) {
      errors.push("deltaFrom must be an array if provided");
    } else if (input.deltaFrom.length > MAX_DELTAS) {
      errors.push(`deltaFrom must contain at most ${MAX_DELTAS} entries`);
    } else {
      validatedDeltas = [];
      for (let i = 0; i < input.deltaFrom.length; i++) {
        const entry = input.deltaFrom[i];
        if (!isPlainObject(entry)) {
          errors.push(`deltaFrom[${i}] must be an object`);
          continue;
        }
        const fromBuild = entry.fromBuild;
        if (!isPositiveSafeInt(fromBuild)) {
          errors.push(`deltaFrom[${i}].fromBuild must be a positive safe integer`);
        } else if (isPositiveSafeInt(build) && fromBuild >= build) {
          errors.push(`deltaFrom[${i}].fromBuild must be less than build`);
        }
        const deltaUrl = entry.url;
        if (typeof deltaUrl !== "string" || !isValidHttpsUrl(deltaUrl)) {
          errors.push(`deltaFrom[${i}].url must be a valid https:// URL`);
        }
        const deltaSize = entry.size;
        if (!isPositiveSafeInt(deltaSize)) {
          errors.push(`deltaFrom[${i}].size must be a positive safe integer`);
        }
        let deltaObjectKey: string | undefined;
        if (entry.objectKey !== undefined) {
          const deltaKeyResult = validateObjectKey(entry.objectKey);
          if (!deltaKeyResult.ok) {
            for (const msg of deltaKeyResult.errors) {
              errors.push(`deltaFrom[${i}].${msg}`);
            }
          } else {
            deltaObjectKey = deltaKeyResult.value;
          }
        }
        let deltaSha256: string | undefined;
        if (entry.sha256 !== undefined) {
          if (typeof entry.sha256 !== "string" || !SHA256_PATTERN.test(entry.sha256)) {
            errors.push(`deltaFrom[${i}].sha256 must be a 64-character lowercase hex string`);
          } else {
            deltaSha256 = entry.sha256;
          }
        }
        let deltaSig: string | undefined;
        if (entry.ed25519Signature !== undefined) {
          if (typeof entry.ed25519Signature !== "string" || !isValidBase64(entry.ed25519Signature)) {
            errors.push(`deltaFrom[${i}].ed25519Signature must be a valid base64 string`);
          } else {
            deltaSig = entry.ed25519Signature;
          }
        }

        if (
          isPositiveSafeInt(fromBuild) &&
          typeof deltaUrl === "string" &&
          isPositiveSafeInt(deltaSize)
        ) {
          const delta: DeltaUpdate = {
            fromBuild,
            url: deltaUrl,
            size: deltaSize,
          };
          if (deltaObjectKey !== undefined) {
            delta.objectKey = deltaObjectKey;
          }
          if (deltaSha256 !== undefined) {
            delta.sha256 = deltaSha256;
          }
          if (deltaSig !== undefined) {
            delta.ed25519Signature = deltaSig;
          }
          validatedDeltas.push(delta);
        }
      }
    }
  }

  if (errors.length > 0) {
    return { ok: false, errors };
  }

  const release: ReleaseEntry = {
    version: version as string,
    build: build as number,
    channel: channel as Channel,
    platform: platform as string,
    arch: arch as string,
    minOsVersion: minOsVersion as string,
    objectKey: (objectKeyResult as ValidationSuccess<string>).value,
    url: url as string,
    sha256: sha256 as string,
    ed25519Signature: ed25519Signature as string,
    size: size as number,
    publishedAt: publishedAt as string,
    releaseNotesMd: releaseNotesMd as string,
    releaseNotesHtml: releaseNotesHtml as string,
    yanked: false,
  };

  if (validatedDeltas !== undefined && validatedDeltas.length > 0) {
    release.deltaFrom = validatedDeltas;
  }

  return { ok: true, value: release };
}

export interface YankInput {
  yanked: boolean;
  reason?: string;
}

export function validateYankInput(input: unknown): ValidationResult<YankInput> {
  if (input === undefined || input === null) {
    return { ok: true, value: { yanked: true } };
  }
  if (!isPlainObject(input)) {
    return { ok: false, errors: ["Request body must be a JSON object"] };
  }
  const errors: string[] = [];
  const yanked = input.yanked === undefined ? true : input.yanked;
  if (typeof yanked !== "boolean") {
    errors.push("yanked must be a boolean if provided");
  }
  let reason: string | undefined;
  if (input.reason !== undefined) {
    if (typeof input.reason !== "string") {
      errors.push("reason must be a string if provided");
    } else if (input.reason.length > MAX_YANK_REASON_LENGTH) {
      errors.push(`reason must be at most ${MAX_YANK_REASON_LENGTH} characters`);
    } else if (input.reason.trim().length > 0) {
      reason = input.reason.trim();
    }
  }
  if (errors.length > 0) {
    return { ok: false, errors };
  }
  const result: YankInput = { yanked: yanked as boolean };
  if (reason !== undefined) {
    result.reason = reason;
  }
  return { ok: true, value: result };
}
