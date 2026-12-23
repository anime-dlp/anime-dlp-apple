#!/usr/bin/env bash
# Builds a standalone Release macOS dist/AnimeDlp.app using the unified
# AnimeDlp.xcodeproj and embedded BeeWare Python 3.14 XCFramework.
# Does NOT touch VERSION (version is managed only by CI).
#
# Optional env:
#   DEVELOPMENT_TEAM=<TEAM_ID>  Sign with your Apple Development Team (required for Handoff).
#                               Defaults to ad-hoc signing ("-") for local/CI .dmg builds.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$REPO_ROOT/dist"
DERIVED_DATA="$REPO_ROOT/build/DerivedData-macOS-Release"

if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

if ! command -v xcodegen >/dev/null 2>&1; then
    echo "error: xcodegen is required (brew install xcodegen)"
    exit 1
fi

VERSION="$(tr -d '[:space:]' < "$REPO_ROOT/VERSION")"
if [ -z "$VERSION" ]; then
    echo "error: VERSION file is empty" >&2
    exit 1
fi
echo "==> Building AnimeDlp macOS Release .app (v${VERSION})..."

# 1. Ensure embedded Python 3.14 XCFramework + pure-Python site-packages are fresh
"$SCRIPT_DIR/prepare_python_runtime.sh"

# 2. Generate Xcode project from project.yml
(cd "$REPO_ROOT" && xcodegen generate)

# 3. Clean Release build for macOS (arm64)
rm -rf "$DERIVED_DATA"

SIGN_ARGS=()
if [ -n "${DEVELOPMENT_TEAM:-}" ]; then
    echo "==> Signing macOS app with DEVELOPMENT_TEAM=${DEVELOPMENT_TEAM}..."
    SIGN_ARGS+=(
        "DEVELOPMENT_TEAM=${DEVELOPMENT_TEAM}"
        "-allowProvisioningUpdates"
    )
else
    echo "==> Using ad-hoc signing (set DEVELOPMENT_TEAM=<ID> for Team-signed Handoff build)..."
    SIGN_ARGS+=(
        "CODE_SIGN_IDENTITY=-"
        "CODE_SIGNING_REQUIRED=NO"
    )
fi

xcodebuild \
    -project "$REPO_ROOT/AnimeDlp.xcodeproj" \
    -scheme AnimeDlp \
    -configuration Release \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$DERIVED_DATA" \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$VERSION" \
    "${SIGN_ARGS[@]}" \
    build

BUILT_APP="$DERIVED_DATA/Build/Products/Release/AnimeDlp.app"
if [ ! -d "$BUILT_APP" ]; then
    echo "error: Built macOS app not found at $BUILT_APP"
    exit 1
fi

# 4. Copy into dist/AnimeDlp.app
mkdir -p "$DIST_DIR"
OUT_APP="$DIST_DIR/AnimeDlp.app"
rm -rf "$OUT_APP"
ditto "$BUILT_APP" "$OUT_APP"

# 5. Run built-in self-test to verify embedded Python 3.14 + anime_dlp.core + genre posters
echo "==> Running --self-test on $OUT_APP..."
"$OUT_APP/Contents/MacOS/AnimeDlp" --self-test

echo "==> Created: $OUT_APP ($(du -sh "$OUT_APP" | awk '{print $1}'))"
