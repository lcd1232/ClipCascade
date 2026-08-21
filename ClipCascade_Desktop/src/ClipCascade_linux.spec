# -*- mode: python ; coding: utf-8 -*-
#
# Linux (GUI + CLI) build. Produces a one-directory bundle that is packaged as an
# AppImage by ../packaging/linux/build_appimage.sh.
#
# Build manually from this directory with:
#     pyinstaller --clean --noconfirm ClipCascade_linux.spec

hiddenimports = [
    # plyer resolves its platform backend lazily, so it is invisible to the analyzer.
    'plyer.platforms.linux.notification',
    # plyer's preferred notification backend talks to the session bus directly;
    # without it the app depends on a notify-send binary being installed.
    'dbus',
    # pystray picks its tray backend at runtime; ship all Linux ones and let it choose.
    'pystray._appindicator',
    'pystray._gtk',
    'pystray._xorg',
    # GTK is imported inside functions in clipboard/clipboard_monitor_linux.py.
    'gi',
    'gi.repository.Gtk',
    'gi.repository.Gdk',
    'gi.repository.GdkPixbuf',
    # pystray._util.notify_dbus requires these two. PyInstaller cannot see them:
    # it gives up on pystray during analysis (importing it needs a display), so
    # they have to be named explicitly or the typelibs are left out.
    'gi.repository.Gio',
    'gi.repository.DBus',
]

a = Analysis(
    ['main.py'],
    pathex=[],
    binaries=[],
    # Tk has no icon of its own on Linux; utils/window_manager.py loads this.
    datas=[('../../logo/logo.png', 'logo')],
    hiddenimports=hiddenimports,
    hookspath=[],
    hooksconfig={
        # Pin the GObject-Introspection versions the app asks for at runtime,
        # otherwise the gi hooks may bundle typelibs for a different major version.
        'gi': {
            'module-versions': {
                'Gtk': '3.0',
                'Gdk': '3.0',
                'GdkPixbuf': '2.0',
                'AyatanaAppIndicator3': '0.1',
                'Gio': '2.0',
                'DBus': '1.0',
            },
        },
    },
    runtime_hooks=[],
    excludes=[],
    noarchive=False,
    optimize=0,
)
pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name='ClipCascade',
    debug=False,
    bootloader_ignore_signals=False,
    # Stripping and UPX are skipped on purpose: both have a track record of
    # corrupting the GTK/ffmpeg shared libraries that get bundled here.
    strip=False,
    upx=False,
    # Keep stdio attached: on native Wayland the app defaults to its terminal UI.
    console=True,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
)

coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=False,
    upx_exclude=[],
    name='ClipCascade',
)
