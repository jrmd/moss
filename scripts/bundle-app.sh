#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

CHECK_VERSION_SYNC=0
BIN=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --check-version-sync)
      CHECK_VERSION_SYNC=1
      shift
      ;;
    -h|--help)
      cat <<'USAGE'
Usage: scripts/bundle-app.sh [--check-version-sync] [binary-path]

Environment overrides:
  MOSS_VERSION           CFBundleShortVersionString (default: VERSION file or 0.1.0)
  MOSS_BUILD             CFBundleVersion (default: VERSION file or 1)
  SU_FEED_URL            Sparkle appcast URL (default: empty for dev builds; "none" to omit)
  SU_PUBLIC_ED_KEY       Sparkle EdDSA public key (default: prod Moss key)
  SU_ENABLE_AUTO_CHECKS  true/false (default: false for ad-hoc, true for Developer ID)
  SU_CHECK_INTERVAL      Seconds between update checks (default: 86400)
  CODESIGN_IDENTITY      Signing identity (default: "-" for ad-hoc dev builds)
  ENTITLEMENTS           Optional path to entitlements plist for Moss.app
  APP_OUT                Output bundle path (default: build/Moss.app)
USAGE
      exit 0
      ;;
    -*)
      echo "error: unknown flag: $1" >&2
      exit 1
      ;;
    *)
      if [[ -n "$BIN" ]]; then
        echo "error: unexpected extra argument: $1" >&2
        exit 1
      fi
      BIN="$1"
      shift
      ;;
  esac
done

BIN="${BIN:-$ROOT/moss}"
ICON="$ROOT/design/icon/moss.icns"
NERD_FONT="$ROOT/design/fonts/SymbolsNerdFont-Regular.ttf"
NERD_LICENSE="$ROOT/design/fonts/SymbolsNerdFont-LICENSE"
SPARKLE_ARCHIVE="$ROOT/vendor/sparkle/Sparkle.framework.tar.gz"
SPARKLE_SRC="$ROOT/vendor/sparkle/Sparkle.framework"
APP="${APP_OUT:-$ROOT/build/Moss.app}"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
FRAMEWORKS="$CONTENTS/Frameworks"
RESOURCES="$CONTENTS/Resources"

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

MOSS_VERSION="${ENV_MOSS_VERSION:-${FILE_MOSS_VERSION:-0.1.0}}"
MOSS_BUILD="${ENV_MOSS_BUILD:-${FILE_MOSS_BUILD:-1}}"

if [[ ! "$MOSS_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9._-]+)?$ ]]; then
  echo "error: invalid MOSS_VERSION format: $MOSS_VERSION" >&2
  exit 1
fi

CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
ENTITLEMENTS="${ENTITLEMENTS:-}"
SU_PUBLIC_ED_KEY="${SU_PUBLIC_ED_KEY:-RLhwbAUNp1OzoVnlk9cY5p/acYxXpP1v/rr7BHdz84M=}"
SU_CHECK_INTERVAL="${SU_CHECK_INTERVAL:-86400}"

if [[ -z "${SU_FEED_URL+x}" ]]; then
  SU_FEED_URL=""
elif [[ "$SU_FEED_URL" == "none" ]]; then
  SU_FEED_URL=""
fi

if [[ -z "${SU_ENABLE_AUTO_CHECKS+x}" ]]; then
  if [[ "$CODESIGN_IDENTITY" == "-" ]]; then
    SU_ENABLE_AUTO_CHECKS="false"
  else
    SU_ENABLE_AUTO_CHECKS="true"
  fi
fi

if [[ ! "$MOSS_BUILD" =~ ^[0-9]+$ ]] || [[ "$MOSS_BUILD" -lt 1 ]]; then
  echo "error: MOSS_BUILD must be a positive integer, got: $MOSS_BUILD" >&2
  exit 1
fi
if [[ ! "$SU_CHECK_INTERVAL" =~ ^[0-9]+$ ]]; then
  echo "error: SU_CHECK_INTERVAL must be a non-negative integer, got: $SU_CHECK_INTERVAL" >&2
  exit 1
fi
if [[ "$SU_ENABLE_AUTO_CHECKS" != "true" && "$SU_ENABLE_AUTO_CHECKS" != "false" ]]; then
  echo "error: SU_ENABLE_AUTO_CHECKS must be 'true' or 'false', got: $SU_ENABLE_AUTO_CHECKS" >&2
  exit 1
fi

# Check VERSION vs src/cli.blood when MOSS_VERSION was not overridden
CLI_BLOOD="$ROOT/src/cli.blood"
if [[ "$VERSION_OVERRIDDEN" -eq 0 && -f "$CLI_BLOOD" ]]; then
  CLI_VERSION="$(python3 - "$CLI_BLOOD" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r'^pub\s+const\s+VERSION\s*:\s*str\s*=\s*"([^"]+)"', text, re.MULTILINE)
print(m.group(1) if m else "")
PY
)"
  if [[ -n "$CLI_VERSION" && "$CLI_VERSION" != "$MOSS_VERSION" ]]; then
    if [[ "$CHECK_VERSION_SYNC" -eq 1 ]]; then
      echo "error: version mismatch: VERSION has MOSS_VERSION=$MOSS_VERSION, src/cli.blood has VERSION=$CLI_VERSION" >&2
      exit 1
    else
      echo "warning: version mismatch: VERSION has MOSS_VERSION=$MOSS_VERSION, src/cli.blood has VERSION=$CLI_VERSION" >&2
    fi
  fi
fi

if [[ ! -f "$BIN" ]]; then
  echo "error: binary not found: $BIN" >&2
  exit 1
fi
if [[ ! -f "$ICON" ]]; then
  echo "error: icon not found: $ICON" >&2
  exit 1
fi
EXPECTED_SPARKLE_ARCHIVE_SHA256="979d792c3d25d2813b1954f0eed7a5e9a428e3946e8d40deda61986b8d61b6c4"
if [[ ! -f "$SPARKLE_ARCHIVE" || -L "$SPARKLE_ARCHIVE" ]]; then
  echo "error: Sparkle archive not found or is a symlink: $SPARKLE_ARCHIVE" >&2
  exit 1
fi
ACTUAL_SPARKLE_ARCHIVE_SHA256="$(shasum -a 256 "$SPARKLE_ARCHIVE" | awk '{print $1}')"
if [[ "$ACTUAL_SPARKLE_ARCHIVE_SHA256" != "$EXPECTED_SPARKLE_ARCHIVE_SHA256" ]]; then
  echo "error: Sparkle archive SHA-256 mismatch!" >&2
  echo "  expected: $EXPECTED_SPARKLE_ARCHIVE_SHA256" >&2
  echo "  actual:   $ACTUAL_SPARKLE_ARCHIVE_SHA256" >&2
  exit 1
fi
if [[ -n "$ENTITLEMENTS" && ! -f "$ENTITLEMENTS" ]]; then
  echo "error: entitlements file not found: $ENTITLEMENTS" >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$MACOS" "$FRAMEWORKS" "$RESOURCES"

cp "$BIN" "$MACOS/moss"
chmod +x "$MACOS/moss"
cp "$ICON" "$RESOURCES/moss.icns"
if [[ -f "$NERD_FONT" ]]; then
  cp "$NERD_FONT" "$RESOURCES/SymbolsNerdFont-Regular.ttf"
fi
if [[ -f "$NERD_LICENSE" ]]; then
  cp "$NERD_LICENSE" "$RESOURCES/SymbolsNerdFont-LICENSE"
fi
if [[ -d "$ROOT/design/icons" ]]; then
  rm -rf "$RESOURCES/icons"
  mkdir -p "$RESOURCES/icons"
  cp "$ROOT/design/icons/"*.svg "$RESOURCES/icons/"
fi

# Preserve Sparkle.framework internal symlinks (stored archived so Blood load sees no symlinks)
tar -xzf "$SPARKLE_ARCHIVE" -C "$FRAMEWORKS"

python3 - \
  "$CONTENTS/Info.plist" \
  "$MOSS_VERSION" \
  "$MOSS_BUILD" \
  "$SU_FEED_URL" \
  "$SU_PUBLIC_ED_KEY" \
  "$SU_ENABLE_AUTO_CHECKS" \
  "$SU_CHECK_INTERVAL" <<'PY'
import plistlib, sys

out_path, version, build, feed_url, public_key, auto_checks_str, interval_str = sys.argv[1:8]

info = {
    "CFBundleDevelopmentRegion": "en",
    "CFBundleDisplayName": "Moss",
    "CFBundleDocumentTypes": [
        {
            "CFBundleTypeExtensions": ["blood"],
            "CFBundleTypeIconFile": "moss",
            "CFBundleTypeName": "Blood Source File",
            "CFBundleTypeRole": "Editor",
            "LSHandlerRank": "Alternate",
        }
    ],
    "CFBundleExecutable": "moss",
    "CFBundleIconFile": "moss",
    "CFBundleIdentifier": "dev.moss.editor",
    "CFBundleInfoDictionaryVersion": "6.0",
    "CFBundleName": "Moss",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": version,
    "CFBundleVersion": build,
    "LSMinimumSystemVersion": "14.0",
    "NSHighResolutionCapable": True,
    "NSPrincipalClass": "NSApplication",
    "SUEnableAutomaticChecks": auto_checks_str == "true",
    "SUScheduledCheckInterval": int(interval_str),
}

if public_key:
    info["SUPublicEDKey"] = public_key
if feed_url:
    info["SUFeedURL"] = feed_url

with open(out_path, "wb") as f:
    plistlib.dump(info, f, fmt=plistlib.FMT_XML, sort_keys=True)
PY

plutil -lint "$CONTENTS/Info.plist"

if ! command -v codesign >/dev/null 2>&1; then
  if [[ "$CODESIGN_IDENTITY" != "-" ]]; then
    echo "error: codesign not found; cannot sign with identity: $CODESIGN_IDENTITY" >&2
    exit 1
  fi
elif [[ "$CODESIGN_IDENTITY" == "-" ]]; then
  codesign --force --deep --sign - "$APP"
else
  SPARKLE_FRAMEWORK="$FRAMEWORKS/Sparkle.framework"
  if [[ -L "$SPARKLE_FRAMEWORK/Versions/Current" ]]; then
    SPARKLE_CURRENT="$(readlink "$SPARKLE_FRAMEWORK/Versions/Current")"
    SPARKLE_VERSION="$SPARKLE_FRAMEWORK/Versions/$SPARKLE_CURRENT"
  else
    SPARKLE_VERSION="$SPARKLE_FRAMEWORK/Versions/B"
  fi
  if [[ ! -d "$SPARKLE_VERSION" ]]; then
    echo "error: Sparkle version directory not found: $SPARKLE_VERSION" >&2
    exit 1
  fi

  SIGN_ARGS=(--force --options runtime --timestamp --sign "$CODESIGN_IDENTITY")

  # Sign inside-out: XPCServices -> Updater.app -> Autoupdate -> Sparkle.framework -> Moss.app
  shopt -s nullglob
  for xpc in "$SPARKLE_VERSION/XPCServices/"*.xpc; do
    codesign "${SIGN_ARGS[@]}" "$xpc"
  done
  shopt -u nullglob

  codesign "${SIGN_ARGS[@]}" "$SPARKLE_VERSION/Updater.app"
  codesign "${SIGN_ARGS[@]}" "$SPARKLE_VERSION/Autoupdate"
  codesign "${SIGN_ARGS[@]}" "$SPARKLE_FRAMEWORK"

  APP_SIGN_ARGS=("${SIGN_ARGS[@]}")
  if [[ -n "$ENTITLEMENTS" ]]; then
    APP_SIGN_ARGS+=(--entitlements "$ENTITLEMENTS")
  fi
  codesign "${APP_SIGN_ARGS[@]}" "$APP"

  codesign --verify --deep --strict --verbose=2 "$APP"
fi

touch "$APP"
echo "Bundled $APP (version=$MOSS_VERSION build=$MOSS_BUILD identity=$CODESIGN_IDENTITY)"
