#!/usr/bin/env bash
#
# Smoke-test a built ClipCascade AppImage.
#
#   ./verify_appimage.sh dist/ClipCascade-3.2.0-x86_64.AppImage
#
# Checks that the AppDir layout is complete, that the pieces PyInstaller has to
# pull in by hand (GTK typelibs, Tk) really made it into the bundle, and that the
# frozen interpreter starts. Runs without FUSE, so it works inside containers.
set -Eeuo pipefail

APP_ID="dev.sathvik.clipcascade"

failures=0
ok() { printf '  \033[1;32m✓\033[0m %s\n' "$*"; }
bad() {
    printf '  \033[1;31m✗\033[0m %s\n' "$*" >&2
    failures=$((failures + 1))
}
warn() { printf '  \033[1;33m!\033[0m %s\n' "$*" >&2; }

APPIMAGE="${1:-}"
[ -n "$APPIMAGE" ] || {
    echo "usage: $0 <path to .AppImage>" >&2
    exit 2
}
APPIMAGE=$(readlink -f "$APPIMAGE")
[ -x "$APPIMAGE" ] || {
    echo "error: $APPIMAGE is not an executable file" >&2
    exit 2
}

# Type 2 AppImages carry "AI\x02" at offset 8 of the ELF header.
magic=$(od -An -tx1 -j8 -N3 "$APPIMAGE" | tr -d ' \n')
if [ "$magic" = "414902" ]; then
    ok "type 2 AppImage magic present"
else
    bad "unexpected AppImage magic '$magic' (expected 414902)"
fi

WORK_DIR=$(mktemp -d)
hidden_typelibs=""
cleanup() {
    if [ -n "$hidden_typelibs" ] && [ -d "$hidden_typelibs.hidden-by-verify" ]; then
        mv "$hidden_typelibs.hidden-by-verify" "$hidden_typelibs"
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

(cd "$WORK_DIR" && "$APPIMAGE" --appimage-extract >/dev/null)
ROOT="$WORK_DIR/squashfs-root"
[ -d "$ROOT" ] || {
    echo "error: --appimage-extract produced no squashfs-root" >&2
    exit 1
}

# --- AppDir layout -------------------------------------------------------

for required in \
    "AppRun" \
    "$APP_ID.desktop" \
    "$APP_ID.png" \
    ".DirIcon" \
    "usr/bin/ClipCascade" \
    "usr/share/applications/$APP_ID.desktop" \
    "usr/share/metainfo/$APP_ID.metainfo.xml" \
    "usr/share/icons/hicolor/256x256/apps/$APP_ID.png" \
    "usr/share/licenses/ClipCascade/LICENSE"; do
    if [ -e "$ROOT/$required" ]; then
        ok "$required"
    else
        bad "missing $required"
    fi
done

[ -x "$ROOT/AppRun" ] || bad "AppRun is not executable"
[ -x "$ROOT/usr/bin/ClipCascade" ] || bad "usr/bin/ClipCascade is not executable"

if command -v desktop-file-validate >/dev/null 2>&1; then
    if desktop-file-validate "$ROOT/usr/share/applications/$APP_ID.desktop"; then
        ok "desktop entry validates"
    else
        bad "desktop entry failed validation"
    fi
else
    warn "desktop-file-validate not installed, skipping desktop entry validation"
fi

# --- Bundled dependencies ------------------------------------------------

# These are dlopen'd or imported dynamically, so a missing hook shows up only at
# runtime on a user's machine. Fail the build here instead.
find_in_bundle() { find "$ROOT/usr/bin" -name "$1" -print -quit 2>/dev/null; }

# Every gi namespace the frozen app can require at runtime. A typelib is looked
# up by name, so a missing one only fails on a machine that does not happen to
# have it installed system-wide -- which is exactly what the startup check below
# cannot see when it runs on the build machine. Keep this list exhaustive:
#   Gtk/Gdk        clipboard/clipboard_monitor_linux.py and every pystray backend
#   GdkPixbuf      tray icon rendering
#   Gio + DBus     pystray/_util/notify_dbus.py
for pattern in \
    "Gtk-3.0.typelib" \
    "Gdk-3.0.typelib" \
    "GdkPixbuf-2.0.typelib" \
    "Gio-2.0.typelib" \
    "GLib-2.0.typelib" \
    "GObject-2.0.typelib" \
    "DBus-1.0.typelib" \
    "libgtk-3.so*" \
    "libgirepository-1.0.so*"; do
    if [ -n "$(find_in_bundle "$pattern")" ]; then
        ok "bundled $pattern"
    else
        bad "missing $pattern in the bundle (GTK tray and X11 clipboard monitoring would break)"
    fi
done

if [ -n "$(find_in_bundle 'libtk8.6.so*')" ] || [ -n "$(find_in_bundle 'tk8.6')" ]; then
    ok "bundled Tk"
else
    bad "missing Tk in the bundle (the GUI login window would not open)"
fi

if [ -n "$(find_in_bundle '_dbus_bindings*.so')" ]; then
    ok "bundled dbus bindings"
else
    warn "no dbus bindings bundled; desktop notifications will need a notify-send binary on the host"
fi

if [ -n "$(find_in_bundle 'AyatanaAppIndicator3-0.1.typelib')" ] ||
    [ -n "$(find_in_bundle 'AppIndicator3-0.1.typelib')" ]; then
    ok "bundled AppIndicator typelib"
else
    warn "no AppIndicator typelib bundled; pystray will fall back to its GTK/X11 tray backend"
fi

# AppRun falls back to this when the host has no CA bundle of its own; without it
# TLS breaks on any distribution that does not use Debian's certificate paths.
if [ -n "$(find_in_bundle 'cacert.pem')" ]; then
    ok "bundled certifi CA bundle"
else
    bad "missing certifi cacert.pem (TLS would depend entirely on the host's CA paths)"
fi

# ClipboardManager dies at startup when the helper its display server needs is
# missing, so treat these as required rather than nice to have.
for helper in xclip wl-copy wl-paste; do
    if [ ! -x "$ROOT/usr/helpers/$helper" ]; then
        bad "missing bundled helper $helper"
    elif ldd "$ROOT/usr/helpers/$helper" 2>/dev/null | grep -q "not found"; then
        bad "bundled helper $helper has unresolved libraries:"
        ldd "$ROOT/usr/helpers/$helper" 2>&1 | grep "not found" >&2
    else
        ok "bundled helper $helper"
    fi
done

# --- Runtime -------------------------------------------------------------

# core/constants.py parses the Linux CLI flags while it is being imported and
# exits with status 2 on a bad value. That exercises the frozen interpreter and
# the application package without opening a window or waiting for a login.
set +e
output=$(APPIMAGE_EXTRACT_AND_RUN=1 "$APPIMAGE" --polling not-a-number 2>&1 </dev/null)
status=$?
set -e

if [ "$status" -eq 2 ] && printf '%s' "$output" | grep -q "not a number"; then
    ok "frozen interpreter starts and parses arguments"
else
    bad "unexpected startup result (exit $status): $output"
fi

# core/application.py imports gui.tray, and that imports pystray, which picks
# its tray backend at import time. PyInstaller cannot see that choice during
# analysis, so run the real thing against a virtual display: a healthy app
# reaches its login window and sits there until the timeout kills it.
if command -v xvfb-run >/dev/null 2>&1; then
    # girepository always falls back to the directory it was compiled against, so
    # on the build machine a typelib missing from the bundle still resolves and
    # this check passes for an AppImage that fails everywhere else. Move that
    # directory aside for the duration. Only CI sets this: it needs root and a
    # throwaway filesystem.
    if [ "${VERIFY_HIDE_SYSTEM_TYPELIBS:-0}" = "1" ]; then
        for candidate in /usr/lib/*/girepository-1.0 /usr/lib64/girepository-1.0; do
            if [ -d "$candidate" ]; then
                mv "$candidate" "$candidate.hidden-by-verify"
                hidden_typelibs="$candidate"
                break
            fi
        done
        if [ -n "$hidden_typelibs" ]; then
            ok "system typelibs hidden, the bundle has to stand on its own"
        else
            warn "no system typelib directory found to hide"
        fi
    fi

    set +e
    XDG_DATA_HOME="$WORK_DIR/xdg" APPIMAGE_EXTRACT_AND_RUN=1 \
        timeout 60 xvfb-run -a "$APPIMAGE" --gui true \
        >"$WORK_DIR/gui.log" 2>&1 </dev/null
    status=$?
    set -e

    if [ -n "$hidden_typelibs" ]; then
        mv "$hidden_typelibs.hidden-by-verify" "$hidden_typelibs"
        hidden_typelibs=""
    fi

    if [ "$status" -eq 124 ] && ! grep -q "Traceback" "$WORK_DIR/gui.log"; then
        ok "GUI stack starts (tkinter, pystray tray backend, GTK)"
    else
        bad "GUI startup failed (exit $status):"
        tail -n 25 "$WORK_DIR/gui.log" >&2
    fi

    # The window icon is loaded from a bundled data file and any failure is
    # only logged, so check the application's own log rather than the exit code.
    app_log="$WORK_DIR/xdg/ClipCascade/clipcascade_log.log"
    if [ ! -f "$app_log" ]; then
        warn "no application log written, cannot check the window icon"
    elif grep -q "Failed to set the window icon" "$app_log"; then
        bad "the window icon could not be loaded:"
        grep "Failed to set the window icon" "$app_log" >&2
    else
        ok "window icon loads"
    fi
else
    warn "xvfb-run not installed, skipping the GUI startup check"
fi

# --- Result --------------------------------------------------------------

if [ "$failures" -ne 0 ]; then
    printf '\n\033[1;31m%s check(s) failed\033[0m\n' "$failures" >&2
    exit 1
fi
printf '\n\033[1;32mAll checks passed\033[0m\n'
