# Linux AppImage packaging

Everything needed to turn `ClipCascade_Desktop/src` into a single, self-contained
`ClipCascade-<version>-<arch>.AppImage`.

| File | Purpose |
| --- | --- |
| `build_appimage.sh` | Builds the AppImage end to end. CI only calls this script, so a local build and a release build are the same build. |
| `verify_appimage.sh` | Smoke-tests a built AppImage. Run automatically at the end of `build_appimage.sh`. Its GUI startup check needs `xvfb-run`, and is skipped with a warning when that is missing. |
| `AppRun` | AppImage entry point. Locates the payload, puts the bundled clipboard helpers on `PATH`, and forces the GUI when there is no terminal to draw a CLI in. |
| `dev.sathvik.clipcascade.desktop` | Desktop entry (`@VERSION@` is substituted at build time). |
| `dev.sathvik.clipcascade.metainfo.xml` | AppStream metadata, so app stores and desktop integration tools can describe the app. |
| `../../src/ClipCascade_linux.spec` | PyInstaller spec for the Linux bundle. |

## Building locally

The build needs PyGObject and Tk from your distribution — they must match the
interpreter ABI, so they cannot come from PyPI:

```bash
# Debian/Ubuntu
sudo apt install -y python3 python3-venv python3-dev python3-gi python3-gi-cairo \
    python3-tk python3-dbus gir1.2-gtk-3.0 gir1.2-ayatanaappindicator3-0.1 \
    desktop-file-utils file curl patchelf xclip wl-clipboard

# Fedora
sudo dnf install -y python3 python3-devel python3-gobject python3-tkinter python3-dbus \
    gtk3 libayatana-appindicator-gtk3 desktop-file-utils file curl patchelf xclip wl-clipboard
```

Then:

```bash
./ClipCascade_Desktop/packaging/linux/build_appimage.sh
```

The result lands in `dist/`. Useful environment variables:

| Variable | Effect |
| --- | --- |
| `VERSION` | Version to stamp. Defaults to `linux_gui` from `version.json`. |
| `OUTPUT_DIR` | Where to write the AppImage. Defaults to `dist/`. |
| `UPDATE_INFO` | AppImage update information string. Set to empty to omit it. |
| `SKIP_DEPS=1` | Reuse the existing virtualenv instead of reinstalling wheels. |
| `SKIP_VERIFY=1` | Skip the post-build smoke test. |

`xclip`, `wl-copy` and `wl-paste` are copied into the AppDir together with the
shared libraries they need (`patchelf` sets an `$ORIGIN` RPATH so they resolve
from inside the bundle). ClipboardManager shells out to whichever one the
display server calls for and dies at startup if it is absent, which would
otherwise make the AppImage unusable on any system that has not installed them.

Whatever glibc the build machine has becomes the oldest glibc the AppImage runs
on. CI therefore builds inside an `ubuntu:22.04` container (glibc 2.35); a local
build on a newer distribution produces an AppImage that only runs on machines at
least as new.

## Releasing

`.github/workflows/appimage.yml` builds the AppImage for every pull request that
touches the desktop client, and publishes it when a `v*` tag is pushed:

1. Bump the `linux_gui` / `linux_non_gui` values in `version.json` (the workflow
   refuses to release when the tag and `version.json` disagree).
2. Push a tag: `git tag v3.3.0 && git push origin v3.3.0`.
3. The workflow uploads the AppImage, its `.sha256` and its `.zsync` file to the
   release for that tag, creating the release if it does not exist yet, and
   records a GitHub build provenance attestation.

A build can also be published to an existing tag by running the workflow
manually and passing that tag as `release_tag`.

## Pinned dependencies

`build_appimage.sh` pins PyInstaller, `appimagetool` and the AppImage runtime,
and checks the SHA-256 of both downloads. The AppImage project republishes
release assets in place, so a checksum mismatch means the upstream asset changed,
not necessarily that the download was tampered with — check upstream, then update
the version and the checksum together in one commit.
