#!/usr/bin/env bash
#
# Build the ClipCascade Linux AppImage.
#
#   ./ClipCascade_Desktop/packaging/linux/build_appimage.sh
#
# The result lands in dist/ClipCascade-<version>-<arch>.AppImage together with a
# .sha256 checksum (and a .zsync file when update information is embedded).
#
# The script is the single source of truth for the build: CI only calls it, so a
# local build and a release build produce the same artifact.
#
# Environment overrides:
#   VERSION        version string to stamp (default: linux_gui from version.json)
#   ARCH           target architecture (default: uname -m); no cross-compiling
#   OUTPUT_DIR     where to place the AppImage (default: <repo>/dist)
#   UPDATE_INFO    AppImage update information; empty disables it. Defaults to
#                  gh-releases-zsync when GITHUB_REPOSITORY is set.
#   SKIP_DEPS=1    reuse the existing virtualenv instead of (re)installing wheels
#   SKIP_VERIFY=1  skip the post-build smoke test
set -Eeuo pipefail

PYINSTALLER_VERSION="6.22.2"
APPIMAGETOOL_VERSION="1.9.1"
# Pinned so a rebuild of an old tag keeps producing the same runtime. Bumping
# these two blocks is a deliberate, reviewable change.
RUNTIME_VERSION="20251108"

# The four checksums below are read indirectly, as "<prefix>_$ARCH".
# shellcheck disable=SC2034
APPIMAGETOOL_SHA256_x86_64="ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0"
# shellcheck disable=SC2034
APPIMAGETOOL_SHA256_aarch64="f0837e7448a0c1e4e650a93bb3e85802546e60654ef287576f46c71c126a9158"
# shellcheck disable=SC2034
RUNTIME_SHA256_x86_64="2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d"
# shellcheck disable=SC2034
RUNTIME_SHA256_aarch64="00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444"

APP_ID="dev.sathvik.clipcascade"
APP_NAME="ClipCascade"

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
die() {
    printf '\033[1;31merror: %s\033[0m\n' "$*" >&2
    exit 1
}

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/../../.." && pwd)
SRC_DIR="$REPO_ROOT/ClipCascade_Desktop/src"
BUILD_DIR="$REPO_ROOT/build/appimage"
APPDIR="$BUILD_DIR/$APP_NAME.AppDir"
VENV_DIR="$BUILD_DIR/venv"
CACHE_DIR="$BUILD_DIR/tools"
OUTPUT_DIR="${OUTPUT_DIR:-$REPO_ROOT/dist}"

# ---------------------------------------------------------------------------
# Inputs
# ---------------------------------------------------------------------------

ARCH="${ARCH:-$(uname -m)}"
case "$ARCH" in
    x86_64) ;;
    aarch64 | arm64) ARCH="aarch64" ;;
    *) die "unsupported architecture '$ARCH' (build natively on x86_64 or aarch64)" ;;
esac

if [ -z "${VERSION:-}" ]; then
    VERSION=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["linux_gui"])' \
        "$REPO_ROOT/version.json") || die "could not read version.json"
fi
# Tags are pushed as v3.2.0; the artifact name should not carry the "v".
VERSION="${VERSION#v}"
[ -n "$VERSION" ] || die "empty version"

if [ -z "${UPDATE_INFO+x}" ] && [ -n "${GITHUB_REPOSITORY:-}" ]; then
    UPDATE_INFO="gh-releases-zsync|${GITHUB_REPOSITORY%%/*}|${GITHUB_REPOSITORY##*/}|latest|$APP_NAME-*-$ARCH.AppImage.zsync"
fi
UPDATE_INFO="${UPDATE_INFO:-}"

# Reproducible-ish timestamps for the AppStream release entry and mksquashfs.
if [ -z "${SOURCE_DATE_EPOCH:-}" ] && git -C "$REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    SOURCE_DATE_EPOCH=$(git -C "$REPO_ROOT" log -1 --format=%ct)
    export SOURCE_DATE_EPOCH
fi
RELEASE_DATE=$(date -u -d "@${SOURCE_DATE_EPOCH:-$(date -u +%s)}" +%Y-%m-%d)

OUTPUT_NAME="$APP_NAME-$VERSION-$ARCH.AppImage"
OUTPUT_PATH="$OUTPUT_DIR/$OUTPUT_NAME"

log "Building $OUTPUT_NAME"
printf '    repo:        %s\n' "$REPO_ROOT"
printf '    version:     %s\n' "$VERSION"
printf '    arch:        %s\n' "$ARCH"
printf '    update info: %s\n' "${UPDATE_INFO:-<none>}"

# ---------------------------------------------------------------------------
# Host prerequisites
# ---------------------------------------------------------------------------

# `file` is not used here directly, but appimagetool refuses to start without it.
for tool in python3 curl sha256sum file ldd patchelf; do
    command -v "$tool" >/dev/null 2>&1 || die "'$tool' is required but not installed"
done
# python3-gi is deliberately taken from the distribution rather than pip: it must
# match the interpreter ABI and the system GObject-Introspection typelibs.
python3 -c 'import gi' >/dev/null 2>&1 ||
    die "PyGObject not found. Install it from your distribution (python3-gi / python3-gobject) together with gir1.2-gtk-3.0."
python3 -c 'import tkinter' >/dev/null 2>&1 ||
    die "tkinter not found. Install it from your distribution (python3-tk / python3-tkinter)."

# ---------------------------------------------------------------------------
# Python environment
# ---------------------------------------------------------------------------

mkdir -p "$BUILD_DIR" "$CACHE_DIR" "$OUTPUT_DIR"

if [ "${SKIP_DEPS:-0}" != "1" ]; then
    log "Preparing virtualenv"
    rm -rf "$VENV_DIR"
    # --system-site-packages keeps the distribution's PyGObject importable.
    python3 -m venv --system-site-packages "$VENV_DIR"
    "$VENV_DIR/bin/python" -m pip install --upgrade --quiet pip wheel
    "$VENV_DIR/bin/python" -m pip install --quiet \
        -r "$SRC_DIR/requirements_linux.txt" \
        "pyinstaller==$PYINSTALLER_VERSION"
elif [ ! -x "$VENV_DIR/bin/python" ]; then
    die "SKIP_DEPS=1 was set but no virtualenv exists at $VENV_DIR"
fi

PYTHON="$VENV_DIR/bin/python"

# ---------------------------------------------------------------------------
# PyInstaller bundle
# ---------------------------------------------------------------------------

log "Running PyInstaller"
(
    cd "$SRC_DIR"
    "$PYTHON" -m PyInstaller \
        --clean --noconfirm \
        --distpath "$BUILD_DIR/pyinstaller/dist" \
        --workpath "$BUILD_DIR/pyinstaller/build" \
        ClipCascade_linux.spec
)

BUNDLE_DIR="$BUILD_DIR/pyinstaller/dist/$APP_NAME"
[ -x "$BUNDLE_DIR/$APP_NAME" ] || die "PyInstaller did not produce $BUNDLE_DIR/$APP_NAME"

# ---------------------------------------------------------------------------
# AppDir
# ---------------------------------------------------------------------------

log "Assembling AppDir"
rm -rf "$APPDIR"
mkdir -p \
    "$APPDIR/usr/bin" \
    "$APPDIR/usr/share/applications" \
    "$APPDIR/usr/share/metainfo" \
    "$APPDIR/usr/share/icons/hicolor/scalable/apps" \
    "$APPDIR/usr/share/licenses/$APP_NAME"

cp -a "$BUNDLE_DIR/." "$APPDIR/usr/bin/"
install -m 0755 "$SCRIPT_DIR/AppRun" "$APPDIR/AppRun"
install -m 0644 "$REPO_ROOT/LICENSE" "$APPDIR/usr/share/licenses/$APP_NAME/LICENSE"
install -m 0644 "$REPO_ROOT/logo/logo.svg" "$APPDIR/usr/share/icons/hicolor/scalable/apps/$APP_ID.svg"

# The desktop entry and the AppStream metadata carry the version, so they are
# templates rather than plain copies.
sed -e "s/@VERSION@/$VERSION/g" -e "s/@RELEASE_DATE@/$RELEASE_DATE/g" \
    "$SCRIPT_DIR/$APP_ID.desktop" >"$APPDIR/usr/share/applications/$APP_ID.desktop"
chmod 0644 "$APPDIR/usr/share/applications/$APP_ID.desktop"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@RELEASE_DATE@/$RELEASE_DATE/g" \
    "$SCRIPT_DIR/$APP_ID.metainfo.xml" >"$APPDIR/usr/share/metainfo/$APP_ID.metainfo.xml"
chmod 0644 "$APPDIR/usr/share/metainfo/$APP_ID.metainfo.xml"

log "Rendering icons"
# logo.png is not square; pad it instead of stretching it.
"$PYTHON" - "$REPO_ROOT/logo/logo.png" "$APPDIR/usr/share/icons/hicolor" "$APP_ID" <<'PY'
import os
import sys

from PIL import Image

source, icons_root, app_id = sys.argv[1:4]

image = Image.open(source).convert("RGBA")
side = max(image.size)
canvas = Image.new("RGBA", (side, side), (0, 0, 0, 0))
canvas.paste(image, ((side - image.width) // 2, (side - image.height) // 2))

for size in (512, 256, 128, 64, 48, 32):
    target_dir = os.path.join(icons_root, f"{size}x{size}", "apps")
    os.makedirs(target_dir, exist_ok=True)
    canvas.resize((size, size), Image.LANCZOS).save(
        os.path.join(target_dir, f"{app_id}.png"), optimize=True
    )
PY

log "Bundling clipboard helpers"
# ClipboardManager shells out to xclip / wl-copy / wl-paste, and dies at startup
# if the one its display server needs is missing. Distributions that ship a
# read-only root (Fedora Atomic, Bazzite, SteamOS) turn installing them into a
# reboot, so carry a copy. AppRun appends this directory to PATH rather than
# prepending it, so a host-installed tool still wins.
HELPER_DIR="$APPDIR/usr/helpers"
mkdir -p "$HELPER_DIR"

bundle_helper() {
    local name="$1" source_path lib
    source_path=$(command -v "$name") || die "'$name' is required but not installed"
    install -m 0755 "$source_path" "$HELPER_DIR/$name"

    # Carry its libraries too, so the helper does not depend on the host having
    # e.g. libXmu. glibc and the loader must keep coming from the host.
    ldd "$source_path" | awk '/=> \//{print $3}' | while read -r lib; do
        case "${lib##*/}" in
            libc.so.* | libm.so.* | libpthread.so.* | libdl.so.* | librt.so.* | ld-linux*)
                continue
                ;;
        esac
        [ -e "$HELPER_DIR/${lib##*/}" ] || install -m 0644 "$lib" "$HELPER_DIR/"
    done

    # $ORIGIN keeps the lookup inside this directory, so nothing has to be
    # exported into the environment of processes the helpers spawn.
    # shellcheck disable=SC2016  # $ORIGIN is resolved by the loader, not the shell
    patchelf --set-rpath '$ORIGIN' "$HELPER_DIR/$name"
}

for helper in xclip wl-copy wl-paste; do
    bundle_helper "$helper"
done

# appimagetool expects the .desktop file, the icon it names, and .DirIcon at the
# AppDir root; symlinks keep a single copy of each.
ln -sf "usr/share/applications/$APP_ID.desktop" "$APPDIR/$APP_ID.desktop"
ln -sf "usr/share/icons/hicolor/256x256/apps/$APP_ID.png" "$APPDIR/$APP_ID.png"
ln -sf "$APP_ID.png" "$APPDIR/.DirIcon"

# ---------------------------------------------------------------------------
# appimagetool
# ---------------------------------------------------------------------------

fetch_verified() {
    local url="$1" dest="$2" expected="$3" actual
    if [ ! -f "$dest" ]; then
        log "Downloading $(basename "$dest")"
        curl --fail --location --silent --show-error --retry 3 --retry-delay 2 \
            --output "$dest.tmp" "$url"
        mv "$dest.tmp" "$dest"
    fi
    actual=$(sha256sum "$dest" | cut -d' ' -f1)
    if [ "$actual" != "$expected" ]; then
        rm -f "$dest"
        die "checksum mismatch for $url (expected $expected, got $actual)"
    fi
}

appimagetool_sha=APPIMAGETOOL_SHA256_$ARCH
runtime_sha=RUNTIME_SHA256_$ARCH
APPIMAGETOOL="$CACHE_DIR/appimagetool-$APPIMAGETOOL_VERSION-$ARCH.AppImage"
RUNTIME_FILE="$CACHE_DIR/runtime-$RUNTIME_VERSION-$ARCH"

fetch_verified \
    "https://github.com/AppImage/appimagetool/releases/download/$APPIMAGETOOL_VERSION/appimagetool-$ARCH.AppImage" \
    "$APPIMAGETOOL" "${!appimagetool_sha}"
fetch_verified \
    "https://github.com/AppImage/type2-runtime/releases/download/$RUNTIME_VERSION/runtime-$ARCH" \
    "$RUNTIME_FILE" "${!runtime_sha}"
chmod +x "$APPIMAGETOOL"

log "Packaging AppImage"
appimagetool_args=(--runtime-file "$RUNTIME_FILE")
if [ -n "$UPDATE_INFO" ]; then
    appimagetool_args+=(--updateinformation "$UPDATE_INFO")
fi

rm -f "$OUTPUT_PATH" "$OUTPUT_PATH.zsync"
# Run from the output directory and name the destination relatively: appimagetool
# writes the .zsync file into its working directory rather than next to an
# absolute destination path.
(
    cd "$OUTPUT_DIR"
    # Containers and CI runners rarely have FUSE, so run appimagetool unmounted.
    APPIMAGE_EXTRACT_AND_RUN=1 ARCH="$ARCH" \
        "$APPIMAGETOOL" "${appimagetool_args[@]}" "$APPDIR" "$OUTPUT_NAME"
)

[ -f "$OUTPUT_PATH" ] || die "appimagetool did not produce $OUTPUT_PATH"
chmod +x "$OUTPUT_PATH"

(cd "$OUTPUT_DIR" && sha256sum "$OUTPUT_NAME" >"$OUTPUT_NAME.sha256")

# ---------------------------------------------------------------------------
# Smoke test
# ---------------------------------------------------------------------------

if [ "${SKIP_VERIFY:-0}" != "1" ]; then
    log "Verifying AppImage"
    "$SCRIPT_DIR/verify_appimage.sh" "$OUTPUT_PATH"
fi

log "Done"
ls -lh "$OUTPUT_PATH" "$OUTPUT_PATH.sha256" "$OUTPUT_PATH.zsync" 2>/dev/null || true
