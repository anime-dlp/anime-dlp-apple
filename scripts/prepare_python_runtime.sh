#!/usr/bin/env bash
# Prepares the embedded BeeWare Python 3.14 XCFrameworks (iOS + macOS) and
# 100% pure-Python site-packages for the unified Apple Xcode target.
#
# Core resolution order:
#   1. $ANIME_DLP_CORE_PATH (if set and contains pyproject.toml)
#   2. Sibling ../core (automatic local parallel development!)
#   3. Pinned tag from core-version.txt (GitHub Releases wheel -> git tag fallback)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

PY_TAG="3.14-b15"
PY_BUILD="b15"
BASE_URL="https://github.com/beeware/Python-Apple-support/releases/download/${PY_TAG}"

VENDOR_DIR="$REPO_ROOT/Vendor"
CACHE_DIR="$VENDOR_DIR/cache"
IOS_DIR="$VENDOR_DIR/Python-iOS"
MACOS_DIR="$VENDOR_DIR/Python-macOS"
BUILD_RES_DIR="$REPO_ROOT/BuildResources"
SITE_PACKAGES_DIR="$BUILD_RES_DIR/site-packages"

mkdir -p "$CACHE_DIR"

fetch_and_extract() {
    local platform="$1"
    local dest_dir="$2"
    local archive="Python-3.14-${platform}-support.${PY_BUILD}.tar.gz"
    local archive_path="$CACHE_DIR/$archive"

    if [ ! -f "$archive_path" ]; then
        echo "==> Downloading $archive..."
        curl -fL -o "$archive_path" "${BASE_URL}/${archive}"
    fi

    if [ ! -d "$dest_dir/Python.xcframework" ]; then
        echo "==> Extracting $archive to $dest_dir..."
        rm -rf "$dest_dir"
        mkdir -p "$dest_dir"
        tar -xzf "$archive_path" -C "$dest_dir"
    else
        echo "==> Using cached $dest_dir/Python.xcframework"
    fi
}

fetch_and_extract "iOS" "$IOS_DIR"
fetch_and_extract "macOS" "$MACOS_DIR"

UNIFIED_XCFW="$VENDOR_DIR/Python.xcframework"
if [ ! -d "$UNIFIED_XCFW" ]; then
    echo "==> Merging iOS + macOS slices into unified $UNIFIED_XCFW..."
    if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
        export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    fi
    xcodebuild -create-xcframework \
        -framework "$IOS_DIR/Python.xcframework/ios-arm64/Python.framework" \
        -framework "$IOS_DIR/Python.xcframework/ios-arm64_x86_64-simulator/Python.framework" \
        -framework "$MACOS_DIR/Python.xcframework/macos-arm64_x86_64/Python.framework" \
        -output "$UNIFIED_XCFW"
else
    echo "==> Using cached unified $UNIFIED_XCFW"
fi

# Resolve anime-dlp core source
LOCAL_CORE=""
if [ -n "${ANIME_DLP_CORE_PATH:-}" ] && [ -f "$ANIME_DLP_CORE_PATH/pyproject.toml" ]; then
    LOCAL_CORE="$(cd "$ANIME_DLP_CORE_PATH" && pwd)"
elif [ -f "$REPO_ROOT/../core/pyproject.toml" ]; then
    LOCAL_CORE="$(cd "$REPO_ROOT/../core" && pwd)"
fi

# Pick Python binary (prefer local .venv, then core/.venv, then python3)
PYTHON_BIN=""
for cand in \
    "$REPO_ROOT/.venv/bin/python" \
    "${LOCAL_CORE:+$LOCAL_CORE/.venv/bin/python}" \
    "$(command -v python3)"
do
    if [ -n "$cand" ] && [ -x "$cand" ]; then
        PYTHON_BIN="$cand"
        break
    fi
done

echo "==> Building pure-Python site-packages in $SITE_PACKAGES_DIR using $PYTHON_BIN..."
rm -rf "$SITE_PACKAGES_DIR"
mkdir -p "$SITE_PACKAGES_DIR"

if [ -n "$LOCAL_CORE" ]; then
    echo "==> Using local anime-dlp core from: $LOCAL_CORE"
    CORE_VENV_SITE="$(echo "$LOCAL_CORE"/.venv/lib/python*/site-packages 2>/dev/null || true)"
    if [ -d "$CORE_VENV_SITE" ] && "$PYTHON_BIN" -c "import anime_parsers_ru, bs4, requests, rich, certifi, setuptools" >/dev/null 2>&1; then
        echo "==> Syncing runtime dependencies from $LOCAL_CORE/.venv (offline-ready)..."
        "$PYTHON_BIN" - "$CORE_VENV_SITE" "$SITE_PACKAGES_DIR" <<'PYEOF'
import importlib.metadata as md
import re
import shutil
import sys
from pathlib import Path

venv_site = Path(sys.argv[1]).resolve()
dest_site = Path(sys.argv[2]).resolve()

seen = set()
queue = ["anime-dlp"]
runtime_dists = []

while queue:
    name = queue.pop(0)
    norm = re.sub(r"[-_.]+", "-", name).lower()
    if norm in seen:
        continue
    seen.add(norm)
    try:
        dist = md.distribution(name)
    except md.PackageNotFoundError:
        continue
    if norm != "anime-dlp":
        runtime_dists.append(dist)
    for req in dist.requires or []:
        if "extra ==" in req or "extra==" in req:
            continue
        dep_name = re.split(r"[\s\[;(<>=!~]", req.strip(), maxsplit=1)[0]
        if dep_name:
            queue.append(dep_name)

copied_roots = set()
for dist in runtime_dists:
    for f in dist.files or []:
        rel = Path(f)
        if not rel.parts or rel.parts[0] == ".." or rel.suffix in (".so", ".pyc"):
            continue
        if "__pycache__" in rel.parts:
            continue
        src = (venv_site / rel).resolve()
        if not src.exists() or not str(src).startswith(str(venv_site)):
            continue
        dst = dest_site / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
        copied_roots.add(rel.parts[0])

print(f"Copied {len(runtime_dists)} runtime distributions ({len(copied_roots)} top-level entries)")
PYEOF
        "$PYTHON_BIN" -m pip install \
            --no-deps \
            --no-build-isolation \
            --target "$SITE_PACKAGES_DIR" \
            --no-compile \
            --upgrade \
            "$LOCAL_CORE"
    else
        "$PYTHON_BIN" -m pip install \
            --target "$SITE_PACKAGES_DIR" \
            --no-compile \
            --upgrade \
            --ignore-installed \
            "$LOCAL_CORE"
    fi
else
    CORE_TAG="$(tr -d '[:space:]' < "$REPO_ROOT/core-version.txt")"
    CORE_VER="${CORE_TAG#v}"
    WHEEL_URL="https://github.com/anime-dlp/core/releases/download/${CORE_TAG}/anime_dlp-${CORE_VER}-py3-none-any.whl"
    echo "==> Installing anime-dlp core ${CORE_TAG} from GitHub Releases..."
    "$PYTHON_BIN" -m pip install \
        --target "$SITE_PACKAGES_DIR" \
        --no-compile \
        --upgrade \
        --ignore-installed \
        "$WHEEL_URL" || \
    "$PYTHON_BIN" -m pip install \
        --target "$SITE_PACKAGES_DIR" \
        --no-compile \
        --upgrade \
        --ignore-installed \
        "git+https://github.com/anime-dlp/core.git@${CORE_TAG}"
fi

# Ensure 100% pure-Python site-packages (no compiled macOS .so extensions in iOS bundle).
find "$SITE_PACKAGES_DIR" -name "*.so" -delete
find "$SITE_PACKAGES_DIR" -name "__pycache__" -type d -exec rm -rf {} + 2>/dev/null || true
find "$SITE_PACKAGES_DIR" -name "*.pyc" -delete 2>/dev/null || true

# Copy apple_bridge.py right into site-packages so it's always importable on both iOS & macOS.
cp "$REPO_ROOT/Sources/AnimeDlp/Resources/apple_bridge.py" "$SITE_PACKAGES_DIR/apple_bridge.py"

# Remove CLI-only / unused clutter to reduce app bundle size.
rm -rf "$SITE_PACKAGES_DIR/bin" \
       "$SITE_PACKAGES_DIR/pip" \
       "$SITE_PACKAGES_DIR/pip-"*.dist-info \
       "$SITE_PACKAGES_DIR/setuptools" \
       "$SITE_PACKAGES_DIR/wheel" 2>/dev/null || true

# Verify zero .so files remain
REMAINING_SO="$(find "$SITE_PACKAGES_DIR" -name "*.so" || true)"
if [ -n "$REMAINING_SO" ]; then
    echo "ERROR: Found compiled .so files in pure-Python site-packages:"
    echo "$REMAINING_SO"
    exit 1
fi

# Smoke-test importing anime_dlp & apple_bridge from this pure-Python site-packages
PYTHONPATH="$SITE_PACKAGES_DIR" "$PYTHON_BIN" -c "
import charset_normalizer, requests, bs4, certifi, anime_dlp, apple_bridge
from anime_dlp.core import GENRES, get_genre_poster
assert len(GENRES) == 19
assert len(get_genre_poster(GENRES[0])) > 1000
print('OK: pure-Python site-packages verified, anime_dlp', anime_dlp.__version__)
print('OK: certifi CA bundle:', certifi.where())
"

echo "==> Done! Size of site-packages: $(du -sh "$SITE_PACKAGES_DIR" | awk '{print $1}')"
