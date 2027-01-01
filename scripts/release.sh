#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

CHANNEL="stable"
PUBLISH=0
SKIP_TESTS=0
STAGING=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --channel)
      if [[ $# -lt 2 ]]; then
        echo "error: --channel requires a value (stable|beta|nightly)" >&2
        exit 1
      fi
      CHANNEL="$2"
      shift 2
      ;;
    --channel=*)
      CHANNEL="${1#--channel=}"
      shift
      ;;
    --publish)
      PUBLISH=1
      shift
      ;;
    --skip-tests)
      SKIP_TESTS=1
      shift
      ;;
    --staging)
      STAGING=1
      shift
      ;;
    -h|--help)
      cat <<'USAGE'
Usage: scripts/release.sh [--channel stable|beta|nightly] [--publish] [--skip-tests] [--staging]

Builds, signs (Developer ID + Hardened Runtime), notarizes, staples, archives,
and EdDSA-signs Moss.app. With --publish, uploads artifacts to Cloudflare R2 and
registers the release with the update service.

Options:
  --channel <ch>   Release channel: stable (default), beta, or nightly
  --publish        Run 404 preflight, upload to R2, and POST /v1/releases
  --skip-tests     Skip `blood check` and `blood test`
  --staging        Default R2_BUCKET/RELEASE_BASE_URL to staging environment

Environment overrides:
  DEVELOPMENT_TEAM     Apple Team ID (default: DQG6RVCCWV)
  DEVELOPER_ID         Developer ID signing identity
  NOTARY_PROFILE       notarytool Keychain profile (default: murmur)
  SPARKLE_ACCOUNT      Sparkle EdDSA Keychain account (default: moss)
  SPARKLE_PUBLIC_KEY   Sparkle EdDSA public key
  SPARKLE_PRIVATE_KEY  Optional EdDSA private key (passed via stdin for CI)
  R2_BUCKET            Cloudflare R2 bucket (prod: moss-releases, staging: moss-releases-staging)
  RELEASE_BASE_URL     Update service URL (prod: https://updates.mosseditor.app)
  ALLOW_ANY_BRANCH     Set to 1 to allow stable release from non-main branch
  MOSS_VERSION         Override VERSION file's MOSS_VERSION
  MOSS_BUILD           Override VERSION file's MOSS_BUILD
  MOSS_PUBLISH_TOKEN   Bearer token for POST /v1/releases (required with --publish)
  RELEASE_NOTES_FILE   Optional path to Markdown release notes file
USAGE
      exit 0
      ;;
    *)
      echo "error: unknown option: $1" >&2
      exit 1
      ;;
  esac
done

case "$CHANNEL" in
  stable|beta|nightly) ;;
  *)
    echo "error: invalid channel '$CHANNEL' (expected stable, beta, or nightly)" >&2
    exit 1
    ;;
esac

# Preserve explicit env overrides before reading VERSION
ENV_MOSS_VERSION="${MOSS_VERSION-}"
ENV_MOSS_BUILD="${MOSS_BUILD-}"
VERSION_OVERRIDDEN=0
if [[ -n "$ENV_MOSS_VERSION" ]]; then
  VERSION_OVERRIDDEN=1
fi

FILE_MOSS_VERSION=""
FILE_MOSS_BUILD=""
if [[ -f "$ROOT/VERSION" ]]; then
  while IFS= read -r _ver_line || [[ -n "$_ver_line" ]]; do
    _ver_line="${_ver_line%$'\r'}"
    [[ -z "$_ver_line" || "$_ver_line" =~ ^[[:space:]]*# ]] && continue
    if [[ "$_ver_line" =~ ^(MOSS_VERSION|MOSS_BUILD)=([A-Za-z0-9._-]+)$ ]]; then
      case "${BASH_REMATCH[1]}" in
        MOSS_VERSION) FILE_MOSS_VERSION="${BASH_REMATCH[2]}" ;;
        MOSS_BUILD)   FILE_MOSS_BUILD="${BASH_REMATCH[2]}" ;;
      esac
    else
      echo "error: invalid line in $ROOT/VERSION: $_ver_line" >&2
      exit 1
    fi
  done < "$ROOT/VERSION"
fi

MOSS_VERSION="${ENV_MOSS_VERSION:-${FILE_MOSS_VERSION:-}}"
MOSS_BUILD="${ENV_MOSS_BUILD:-${FILE_MOSS_BUILD:-}}"

DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-DQG6RVCCWV}"
DEVELOPER_ID="${DEVELOPER_ID:-Developer ID Application: Jerome Duncan (${DEVELOPMENT_TEAM})}"
NOTARY_PROFILE="${NOTARY_PROFILE:-murmur}"
SPARKLE_ACCOUNT="${SPARKLE_ACCOUNT:-moss}"
SPARKLE_PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-RLhwbAUNp1OzoVnlk9cY5p/acYxXpP1v/rr7BHdz84M=}"
SPARKLE_PRIVATE_KEY="${SPARKLE_PRIVATE_KEY:-}"
ALLOW_ANY_BRANCH="${ALLOW_ANY_BRANCH:-0}"
MOSS_PUBLISH_TOKEN="${MOSS_PUBLISH_TOKEN:-}"
RELEASE_NOTES_FILE="${RELEASE_NOTES_FILE:-}"
MIN_OS_VERSION="14.0"

if [[ "$STAGING" -eq 1 ]]; then
  R2_BUCKET="${R2_BUCKET:-moss-releases-staging}"
  RELEASE_BASE_URL="${RELEASE_BASE_URL:-https://updates-staging.mosseditor.app}"
else
  R2_BUCKET="${R2_BUCKET:-moss-releases}"
  RELEASE_BASE_URL="${RELEASE_BASE_URL:-https://updates.mosseditor.app}"
fi
RELEASE_BASE_URL="${RELEASE_BASE_URL%/}"

SIGN_UPDATE="$ROOT/vendor/sparkle/bin/sign_update"
ENTITLEMENTS="$ROOT/scripts/Moss.entitlements"
ZIP="Moss-${MOSS_VERSION}-${MOSS_BUILD}.zip"
case "$CHANNEL" in
  stable)  LATEST_ZIP="Moss-latest.zip" ;;
  beta)    LATEST_ZIP="Moss-beta-latest.zip" ;;
  nightly) LATEST_ZIP="Moss-nightly-latest.zip" ;;
esac
OUT="$ROOT/build/releases/${MOSS_VERSION}-${MOSS_BUILD}"
APP="$OUT/Moss.app"

# --- Pre-flight validation ---

if [[ -z "$MOSS_VERSION" ]]; then
  echo "error: MOSS_VERSION is empty (set in VERSION or env)" >&2
  exit 1
fi
if [[ ! "$MOSS_BUILD" =~ ^[0-9]+$ ]] || [[ "$MOSS_BUILD" -lt 1 ]]; then
  echo "error: MOSS_BUILD must be a positive integer, got: '$MOSS_BUILD'" >&2
  exit 1
fi

case "$CHANNEL" in
  stable)
    if [[ ! "$MOSS_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "error: stable version must match X.Y.Z, got: '$MOSS_VERSION'" >&2
      exit 1
    fi
    ;;
  beta)
    if [[ ! "$MOSS_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+-beta\.[0-9]+$ ]]; then
      echo "error: beta version must match X.Y.Z-beta.N, got: '$MOSS_VERSION'" >&2
      exit 1
    fi
    ;;
  nightly)
    if [[ ! "$MOSS_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+-nightly\.[0-9]{8}(\.[0-9]+)?$ ]]; then
      echo "error: nightly version must match X.Y.Z-nightly.YYYYMMDD[.N], got: '$MOSS_VERSION'" >&2
      exit 1
    fi
    ;;
esac

if [[ -n "$RELEASE_NOTES_FILE" && ! -f "$RELEASE_NOTES_FILE" ]]; then
  echo "error: RELEASE_NOTES_FILE not found: $RELEASE_NOTES_FILE" >&2
  exit 1
fi

REQUIRED_CMDS=(blood codesign ditto xcrun python3 curl shasum stat spctl git)
if [[ "$PUBLISH" -eq 1 ]]; then
  REQUIRED_CMDS+=(wrangler)
fi
for cmd in "${REQUIRED_CMDS[@]}"; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "error: required tool not found: $cmd" >&2
    exit 1
  fi
done
EXPECTED_SIGN_UPDATE_SHA256="43c249771bafc3aa581228abae00731a012d324691b8292860896635050be76b"
if [[ ! -f "$SIGN_UPDATE" || -L "$SIGN_UPDATE" || ! -x "$SIGN_UPDATE" ]]; then
  echo "error: Sparkle sign_update not found, symlinked, or not executable: $SIGN_UPDATE" >&2
  exit 1
fi
ACTUAL_SIGN_UPDATE_SHA256="$(shasum -a 256 "$SIGN_UPDATE" | awk '{print $1}')"
if [[ "$ACTUAL_SIGN_UPDATE_SHA256" != "$EXPECTED_SIGN_UPDATE_SHA256" ]]; then
  echo "error: Sparkle sign_update SHA-256 mismatch!" >&2
  echo "  expected: $EXPECTED_SIGN_UPDATE_SHA256" >&2
  echo "  actual:   $ACTUAL_SIGN_UPDATE_SHA256" >&2
  exit 1
fi
if [[ ! -f "$ENTITLEMENTS" ]]; then
  echo "error: entitlements file not found: $ENTITLEMENTS" >&2
  exit 1
fi
if [[ "$PUBLISH" -eq 1 && -z "$MOSS_PUBLISH_TOKEN" ]]; then
  echo "error: MOSS_PUBLISH_TOKEN is required when --publish is set" >&2
  exit 1
fi

# Branch guard: stable releases require main (or a detached tag/commit contained in main) unless ALLOW_ANY_BRANCH=1
if [[ "$CHANNEL" == "stable" && "$ALLOW_ANY_BRANCH" != "1" ]]; then
  CURRENT_BRANCH="$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)"
  if [[ "$CURRENT_BRANCH" != "main" ]]; then
    MAIN_REF=""
    if git -C "$ROOT" rev-parse --verify --quiet refs/remotes/origin/main >/dev/null; then
      MAIN_REF="refs/remotes/origin/main"
    elif git -C "$ROOT" rev-parse --verify --quiet refs/heads/main >/dev/null; then
      MAIN_REF="refs/heads/main"
    fi
    if [[ "$CURRENT_BRANCH" != "HEAD" || -z "$MAIN_REF" ]] || ! git -C "$ROOT" merge-base --is-ancestor HEAD "$MAIN_REF"; then
      echo "error: stable releases must be built from 'main' (current: '$CURRENT_BRANCH'; set ALLOW_ANY_BRANCH=1 to override)" >&2
      exit 1
    fi
  fi
fi

# Refuse to overwrite an existing release output directory
if [[ -e "$OUT" ]]; then
  echo "error: output directory already exists: $OUT" >&2
  echo "       Increment MOSS_BUILD (or remove the directory if retrying an unpublished build)." >&2
  exit 1
fi

# Verify MOSS_BUILD is strictly greater than highest sparkle:version across ALL channels in live feed
echo "==> Checking live appcast at $RELEASE_BASE_URL/appcast.xml..."
APPCAST_TMP="$(mktemp)"
trap 'rm -f "$APPCAST_TMP"' EXIT
APPCAST_CODE="$(curl -sS -L -o "$APPCAST_TMP" -w '%{http_code}' "$RELEASE_BASE_URL/appcast.xml?check=$(date +%s)-$$")"
if [[ "$APPCAST_CODE" == "404" ]]; then
  echo "    appcast returned 404 (treating as first release)."
elif [[ "$APPCAST_CODE" == "200" ]]; then
  MAX_BUILD="$(python3 - "$APPCAST_TMP" <<'PY'
import re, sys
xml = open(sys.argv[1], encoding="utf-8", errors="replace").read()
vals = [int(v) for v in re.findall(r'<sparkle:version>\s*(\d+)\s*</sparkle:version>', xml)]
vals += [int(v) for v in re.findall(r'sparkle:version="(\d+)"', xml)]
print(max(vals) if vals else 0)
PY
)"
  if [[ "$MOSS_BUILD" -le "$MAX_BUILD" ]]; then
    echo "error: MOSS_BUILD=$MOSS_BUILD must be strictly greater than live highest build ($MAX_BUILD) across all channels" >&2
    exit 1
  fi
  echo "    live highest build is $MAX_BUILD; MOSS_BUILD=$MOSS_BUILD is valid."
else
  echo "error: unexpected HTTP status $APPCAST_CODE fetching $RELEASE_BASE_URL/appcast.xml" >&2
  exit 1
fi
rm -f "$APPCAST_TMP"
trap - EXIT

# Verify notarytool profile before spending time building/archiving
echo "==> Verifying notarytool Keychain profile '$NOTARY_PROFILE'..."
if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  echo "error: notarytool profile '$NOTARY_PROFILE' check failed" >&2
  echo "       Verify with: xcrun notarytool history --keychain-profile \"$NOTARY_PROFILE\"" >&2
  exit 1
fi

# --- Build & test ---

if [[ "$SKIP_TESTS" -eq 0 ]]; then
  echo "==> Running blood check & blood test..."
  (cd "$ROOT" && blood check && blood test)
else
  echo "==> Skipping blood check & blood test (--skip-tests)"
fi

mkdir -p "$OUT"

echo "==> Building Moss binary ($MOSS_VERSION / build $MOSS_BUILD, channel=$CHANNEL)..."
(cd "$ROOT" && blood build -o "$OUT/moss")

echo "==> Bundling and signing Moss.app inside-out..."
BUNDLE_ARGS=("$OUT/moss")
if [[ "$CHANNEL" == "stable" && "$VERSION_OVERRIDDEN" -eq 0 ]]; then
  BUNDLE_ARGS=(--check-version-sync "$OUT/moss")
fi
env \
  MOSS_VERSION="$MOSS_VERSION" \
  MOSS_BUILD="$MOSS_BUILD" \
  SU_FEED_URL="$RELEASE_BASE_URL/appcast.xml" \
  SU_PUBLIC_ED_KEY="$SPARKLE_PUBLIC_KEY" \
  SU_ENABLE_AUTO_CHECKS="true" \
  CODESIGN_IDENTITY="$DEVELOPER_ID" \
  ENTITLEMENTS="$ENTITLEMENTS" \
  APP_OUT="$APP" \
  "$ROOT/scripts/bundle-app.sh" "${BUNDLE_ARGS[@]}"

# --- Verify, notarize, staple, archive ---

echo "==> Verifying signature before notarization..."
codesign --verify --deep --strict --verbose=2 "$APP"

echo "==> Creating notarization archive..."
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/notary.zip"

echo "==> Submitting to Apple notary service (profile: $NOTARY_PROFILE)..."
xcrun notarytool submit "$OUT/notary.zip" \
  --keychain-profile "$NOTARY_PROFILE" \
  --wait \
  --output-format json > "$OUT/notary-result.json"

python3 - "$OUT/notary-result.json" "$NOTARY_PROFILE" <<'PY'
import json, sys
result = json.load(open(sys.argv[1], encoding="utf-8"))
profile = sys.argv[2]
status = result.get("status")
sub_id = result.get("id", "<unknown>")
print(f"    notary submission {sub_id}: status={status}")
if status != "Accepted":
    print(f"error: notarization failed (status={status}). Inspect log with:", file=sys.stderr)
    print(f'  xcrun notarytool log "{sub_id}" --keychain-profile "{profile}"', file=sys.stderr)
    sys.exit(1)
PY

echo "==> Stapling and validating notarization ticket..."
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

echo "==> Re-verifying signature and Gatekeeper assessment..."
codesign --verify --deep --strict --verbose=2 "$APP"
spctl --assess --type execute --verbose "$APP"

echo "==> Creating final release archive $OUT/$ZIP..."
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/$ZIP"

SHA256="$(shasum -a 256 "$OUT/$ZIP" | awk '{print $1}')"
SIZE="$(stat -f%z "$OUT/$ZIP")"

echo "==> Signing archive with Sparkle EdDSA key..."
if [[ -n "$SPARKLE_PRIVATE_KEY" ]]; then
  SIGN_OUT="$(printf '%s' "$SPARKLE_PRIVATE_KEY" | "$SIGN_UPDATE" --ed-key-file - "$OUT/$ZIP")"
else
  SIGN_OUT="$("$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" "$OUT/$ZIP")"
fi

ED_SIGNATURE="$(python3 - "$SIGN_OUT" <<'PY'
import re, sys
text = sys.argv[1]
m = re.search(r'sparkle:edSignature="([^"]+)"', text)
if not m:
    print(f"error: failed to parse sparkle:edSignature from sign_update output: {text}", file=sys.stderr)
    sys.exit(1)
print(m.group(1))
PY
)"

PUBLISHED_AT="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
DOWNLOAD_URL="$RELEASE_BASE_URL/$ZIP"

echo "==> Writing $OUT/release-metadata.json..."
python3 - \
  "$OUT/release-metadata.json" \
  "$MOSS_VERSION" \
  "$MOSS_BUILD" \
  "$CHANNEL" \
  "$MIN_OS_VERSION" \
  "$DOWNLOAD_URL" \
  "$ZIP" \
  "$SHA256" \
  "$ED_SIGNATURE" \
  "$SIZE" \
  "$PUBLISHED_AT" \
  "$RELEASE_NOTES_FILE" <<'PY'
import html, json, re, sys

(
    out_path,
    version,
    build_str,
    channel,
    min_os,
    url,
    object_key,
    sha256,
    ed_sig,
    size_str,
    published_at,
    notes_file,
) = sys.argv[1:13]

if notes_file:
    notes_md = open(notes_file, encoding="utf-8").read().strip()
else:
    notes_md = f"Moss {version} (build {build_str})."

def format_inline(s: str) -> str:
    s = html.escape(s, quote=False)
    s = re.sub(r"`([^`]+)`", r"<code>\1</code>", s)
    s = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", s)
    s = re.sub(r"\*([^*]+)\*", r"<em>\1</em>", s)
    return s

def md_to_html(md: str) -> str:
    out = []
    in_list = False
    for raw in md.splitlines():
        line = raw.strip()
        if not line:
            if in_list:
                out.append("</ul>")
                in_list = False
            continue
        if line.startswith("### "):
            if in_list:
                out.append("</ul>")
                in_list = False
            out.append(f"<h3>{format_inline(line[4:])}</h3>")
        elif line.startswith("## "):
            if in_list:
                out.append("</ul>")
                in_list = False
            out.append(f"<h2>{format_inline(line[3:])}</h2>")
        elif line.startswith("# "):
            if in_list:
                out.append("</ul>")
                in_list = False
            out.append(f"<h1>{format_inline(line[2:])}</h1>")
        elif line.startswith("- ") or line.startswith("* "):
            if not in_list:
                out.append("<ul>")
                in_list = True
            out.append(f"<li>{format_inline(line[2:])}</li>")
        else:
            if in_list:
                out.append("</ul>")
                in_list = False
            out.append(f"<p>{format_inline(line)}</p>")
    if in_list:
        out.append("</ul>")
    return "\n".join(out)

metadata = {
    "version": version,
    "build": int(build_str),
    "channel": channel,
    "platform": "macos",
    "arch": "arm64",
    "minOsVersion": min_os,
    "objectKey": object_key,
    "url": url,
    "sha256": sha256,
    "ed25519Signature": ed_sig,
    "size": int(size_str),
    "publishedAt": published_at,
    "releaseNotesMd": notes_md,
    "releaseNotesHtml": md_to_html(notes_md),
    "deltaFrom": [],
    "yanked": False,
}

with open(out_path, "w", encoding="utf-8") as f:
    json.dump(metadata, f, indent=2)
    f.write("\n")
PY

echo "    archive:   $OUT/$ZIP"
echo "    size:      $SIZE bytes"
echo "    sha256:    $SHA256"
echo "    metadata:  $OUT/release-metadata.json"

# --- Publish ---

if [[ "$PUBLISH" -eq 0 ]]; then
  echo ""
  echo "Dry-run complete (not published). To publish, re-run with --publish."
  echo "Artifacts directory: $OUT"
  exit 0
fi

echo "==> Running cache-busted 404 preflight check for $RELEASE_BASE_URL/$ZIP..."
PREFLIGHT_URL="$RELEASE_BASE_URL/$ZIP?preflight=$(date +%s)-$$"
PREFLIGHT_CODE="$(curl -sS -L -o /dev/null -w '%{http_code}' "$PREFLIGHT_URL")"
if [[ "$PREFLIGHT_CODE" != "404" ]]; then
  echo "error: preflight expected HTTP 404 for '$PREFLIGHT_URL', got $PREFLIGHT_CODE" >&2
  echo "       Refusing to overwrite an existing or cached versioned archive." >&2
  exit 1
fi

echo "==> Uploading versioned archive to R2: $R2_BUCKET/$ZIP (immutable)..."
wrangler r2 object put "$R2_BUCKET/$ZIP" \
  --remote \
  --file "$OUT/$ZIP" \
  --content-type application/zip \
  --cache-control 'public, max-age=31536000, immutable'

echo "==> Updating channel latest archive in R2: $R2_BUCKET/$LATEST_ZIP (no-cache)..."
wrangler r2 object put "$R2_BUCKET/$LATEST_ZIP" \
  --remote \
  --file "$OUT/$ZIP" \
  --content-type application/zip \
  --cache-control 'no-cache, max-age=0, must-revalidate'

echo "==> Registering release with $RELEASE_BASE_URL/v1/releases..."
if [[ "$MOSS_PUBLISH_TOKEN" == *$'\n'* || "$MOSS_PUBLISH_TOKEN" == *$'\r'* || "$MOSS_PUBLISH_TOKEN" == *'"'* || "$MOSS_PUBLISH_TOKEN" == *'\'* ]]; then
  echo "error: MOSS_PUBLISH_TOKEN contains disallowed characters" >&2
  exit 1
fi
RESP_TMP="$(mktemp)"
POST_CODE="$(printf 'header = "Authorization: Bearer %s"\n' "$MOSS_PUBLISH_TOKEN" | curl -sS \
  --proto =https --proto-redir =https \
  -K - \
  -o "$RESP_TMP" -w '%{http_code}' \
  -X POST \
  -H "Content-Type: application/json" \
  --data-binary "@$OUT/release-metadata.json" \
  "$RELEASE_BASE_URL/v1/releases")"
if [[ "$POST_CODE" != "201" ]]; then
  echo "error: POST /v1/releases failed with HTTP $POST_CODE:" >&2
  cat "$RESP_TMP" >&2
  echo "" >&2
  rm -f "$RESP_TMP"
  exit 1
fi
rm -f "$RESP_TMP"

echo ""
echo "==> Release published!"
echo "    Channel:          $CHANNEL"
echo "    Version:          $MOSS_VERSION (build $MOSS_BUILD)"
echo "    Immutable URL:    $DOWNLOAD_URL"
echo "    Rolling latest:   $RELEASE_BASE_URL/$LATEST_ZIP"
echo "    Appcast feed:     $RELEASE_BASE_URL/appcast.xml"
echo "    JSON feed:        $RELEASE_BASE_URL/v1/feed/macos/arm64/${CHANNEL}.json"
echo ""
echo "Update moss-site download links to point at the immutable versioned URL:"
echo "  $DOWNLOAD_URL"
