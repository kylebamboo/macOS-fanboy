#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
# Support running both from repo/Packaging and from inside Fanboy.app/Contents/Resources
if [[ -f "$SCRIPT_DIR/../Package.swift" ]]; then
    REPO_DIR="${SCRIPT_DIR:h}"
    IN_APP_BUNDLE=0
else
    REPO_DIR=""
    IN_APP_BUNDLE=1
fi

SUPPORT_DIR="/Library/Application Support/Fanboy"
DAEMON_DEST="$SUPPORT_DIR/fanboyd"
PLIST_DEST="/Library/LaunchDaemons/io.fanboy.daemon.plist"
DAEMON_LABEL="io.fanboy.daemon"
APP_VERSION="1.0.0"

pick_signing_identity() {
    local id=""
    id=$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 "Developer ID Application" | sed -E 's/.*"([^"]+)".*/\1/' || true)
    if [[ -z "$id" ]]; then
        id=$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 "Apple Development" | sed -E 's/.*"([^"]+)".*/\1/' || true)
    fi
    if [[ -z "$id" ]]; then
        id="-"
    fi
    echo "$id"
}

pick_installer_identity() {
    security find-identity -v 2>/dev/null | grep -m1 "Developer ID Installer" | sed -E 's/.*"([^"]+)".*/\1/' || true
}

build_bundle() {
    if [[ $IN_APP_BUNDLE -eq 1 ]]; then
        echo "Already running inside Fanboy.app bundle; skipping build."
        return
    fi

    echo "==> Building release binaries (Fanboy + fanboyd)..."
    cd "$REPO_DIR"
    swift build -c release

    local BIN_DIR
    BIN_DIR="$(swift build -c release --show-bin-path)"
    local APP_DIR="$REPO_DIR/dist/Fanboy.app"

    echo "==> Assembling $APP_DIR ..."
    rm -rf "$APP_DIR"
    mkdir -p "$APP_DIR/Contents/MacOS"
    mkdir -p "$APP_DIR/Contents/Resources"

    cp "$BIN_DIR/Fanboy" "$APP_DIR/Contents/MacOS/Fanboy"
    cp "$BIN_DIR/fanboyd" "$APP_DIR/Contents/Resources/fanboyd"
    cp "$REPO_DIR/Packaging/Info.plist" "$APP_DIR/Contents/Info.plist"
    if [[ -f "$REPO_DIR/Packaging/AppIcon.icns" ]]; then
        cp "$REPO_DIR/Packaging/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
    fi
    cp "$REPO_DIR/Packaging/io.fanboy.daemon.plist" "$APP_DIR/Contents/Resources/io.fanboy.daemon.plist"
    cp "$REPO_DIR/Packaging/build_and_install.sh" "$APP_DIR/Contents/Resources/install_daemon.sh"
    chmod +x "$APP_DIR/Contents/MacOS/Fanboy" "$APP_DIR/Contents/Resources/fanboyd" "$APP_DIR/Contents/Resources/install_daemon.sh"

    local IDENTITY
    IDENTITY="$(pick_signing_identity)"
    echo "==> Code signing with identity: $IDENTITY"
    if [[ "$IDENTITY" == "-" ]]; then
        codesign --force --sign - "$APP_DIR/Contents/Resources/fanboyd"
        codesign --force --sign - "$APP_DIR"
    else
        codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP_DIR/Contents/Resources/fanboyd"
        codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP_DIR"
    fi

    echo "==> Built and signed: $APP_DIR"
}

install_app() {
    if [[ $IN_APP_BUNDLE -eq 1 ]]; then
        echo "Cannot run --install-app from inside bundle."
        exit 1
    fi
    local SRC="$REPO_DIR/dist/Fanboy.app"
    if [[ ! -d "$SRC" ]]; then
        build_bundle
    fi
    echo "==> Installing $SRC -> /Applications/Fanboy.app"
    rm -rf "/Applications/Fanboy.app"
    ditto "$SRC" "/Applications/Fanboy.app"
    echo "==> Installed /Applications/Fanboy.app"
}

install_daemon() {
    if [[ $EUID -ne 0 ]]; then
        echo "Error: --install-daemon must be run as root (use sudo)." >&2
        exit 1
    fi

    local DAEMON_SRC=""
    local PLIST_SRC=""
    if [[ $IN_APP_BUNDLE -eq 1 ]]; then
        DAEMON_SRC="$SCRIPT_DIR/fanboyd"
        PLIST_SRC="$SCRIPT_DIR/io.fanboy.daemon.plist"
    else
        if [[ ! -f "$REPO_DIR/dist/Fanboy.app/Contents/Resources/fanboyd" ]]; then
            echo "Error: Build first by running $0 without sudo." >&2
            exit 1
        fi
        DAEMON_SRC="$REPO_DIR/dist/Fanboy.app/Contents/Resources/fanboyd"
        PLIST_SRC="$REPO_DIR/Packaging/io.fanboy.daemon.plist"
    fi

    echo "==> Stopping any existing $DAEMON_LABEL ..."
    launchctl bootout "system/$DAEMON_LABEL" 2>/dev/null || true

    echo "==> Installing fanboyd to $DAEMON_DEST ..."
    mkdir -p "$SUPPORT_DIR"
    cp "$DAEMON_SRC" "$DAEMON_DEST"
    chown root:wheel "$DAEMON_DEST"
    chmod 755 "$DAEMON_DEST"

    echo "==> Installing LaunchDaemon plist to $PLIST_DEST ..."
    cp "$PLIST_SRC" "$PLIST_DEST"
    chown root:wheel "$PLIST_DEST"
    chmod 644 "$PLIST_DEST"

    echo "==> Bootstrapping $DAEMON_LABEL ..."
    launchctl bootstrap system "$PLIST_DEST"
    launchctl kickstart "system/$DAEMON_LABEL" 2>/dev/null || true

    echo "==> Done! fanboyd is running as a system LaunchDaemon."
}

uninstall_daemon() {
    if [[ $EUID -ne 0 ]]; then
        echo "Error: --uninstall-daemon must be run as root (use sudo)." >&2
        exit 1
    fi

    echo "==> Stopping $DAEMON_LABEL (failsafe will revert fans to macOS Auto)..."
    launchctl bootout "system/$DAEMON_LABEL" 2>/dev/null || true
    rm -f "$PLIST_DEST" "$DAEMON_DEST" "/var/run/fanboyd.sock"
    echo "==> Uninstalled fanboyd LaunchDaemon."
}

build_dmg() {
    if [[ $IN_APP_BUNDLE -eq 1 ]]; then
        echo "Cannot run --dmg from inside bundle."
        exit 1
    fi
    local APP_SRC="$REPO_DIR/dist/Fanboy.app"
    if [[ ! -d "$APP_SRC" ]]; then
        build_bundle
    fi

    local STAGE_DIR="$REPO_DIR/dist/.dmg-stage"
    local DMG_OUT="$REPO_DIR/dist/Fanboy-${APP_VERSION}.dmg"
    rm -rf "$STAGE_DIR" "$DMG_OUT"
    mkdir -p "$STAGE_DIR"

    ditto "$APP_SRC" "$STAGE_DIR/Fanboy.app"
    ln -s /Applications "$STAGE_DIR/Applications"

    echo "==> Creating compressed disk image: $DMG_OUT ..."
    hdiutil create -volname "Fanboy ${APP_VERSION}" \
        -srcfolder "$STAGE_DIR" \
        -ov -format UDZO \
        "$DMG_OUT"

    rm -rf "$STAGE_DIR"

    local IDENTITY
    IDENTITY="$(pick_signing_identity)"
    if [[ "$IDENTITY" != "-" ]]; then
        echo "==> Signing DMG with identity: $IDENTITY"
        codesign --force --timestamp=none --sign "$IDENTITY" "$DMG_OUT"
    fi

    echo "==> Built DMG: $DMG_OUT"
}

build_pkg() {
    if [[ $IN_APP_BUNDLE -eq 1 ]]; then
        echo "Cannot run --pkg from inside bundle."
        exit 1
    fi
    local APP_SRC="$REPO_DIR/dist/Fanboy.app"
    if [[ ! -d "$APP_SRC" ]]; then
        build_bundle
    fi

    local PKG_ROOT="$REPO_DIR/dist/.pkg-root"
    local SCRIPTS_DIR="$REPO_DIR/Packaging/pkg_scripts"
    local RAW_PKG="$REPO_DIR/dist/.Fanboy-${APP_VERSION}-unsigned.pkg"
    local PKG_OUT="$REPO_DIR/dist/Fanboy-${APP_VERSION}.pkg"

    rm -rf "$PKG_ROOT" "$RAW_PKG" "$PKG_OUT"
    mkdir -p "$PKG_ROOT/Applications"
    mkdir -p "$PKG_ROOT/Library/Application Support/Fanboy"
    mkdir -p "$PKG_ROOT/Library/LaunchDaemons"

    ditto "$APP_SRC" "$PKG_ROOT/Applications/Fanboy.app"
    cp "$APP_SRC/Contents/Resources/fanboyd" "$PKG_ROOT/Library/Application Support/Fanboy/fanboyd"
    cp "$REPO_DIR/Packaging/io.fanboy.daemon.plist" "$PKG_ROOT/Library/LaunchDaemons/io.fanboy.daemon.plist"
    chmod +x "$SCRIPTS_DIR/preinstall" "$SCRIPTS_DIR/postinstall"

    echo "==> Building macOS installer package: $PKG_OUT ..."
    pkgbuild \
        --root "$PKG_ROOT" \
        --scripts "$SCRIPTS_DIR" \
        --identifier "io.fanboy.pkg" \
        --version "$APP_VERSION" \
        --install-location "/" \
        "$RAW_PKG"

    rm -rf "$PKG_ROOT"

    local INSTALLER_ID
    INSTALLER_ID="$(pick_installer_identity)"
    if [[ -n "$INSTALLER_ID" ]]; then
        echo "==> Signing PKG with identity: $INSTALLER_ID"
        productsign --sign "$INSTALLER_ID" "$RAW_PKG" "$PKG_OUT"
        rm -f "$RAW_PKG"
    else
        mv "$RAW_PKG" "$PKG_OUT"
        echo "==> Built unsigned PKG (no 'Developer ID Installer' cert in Keychain): $PKG_OUT"
    fi
}

case "${1:-build}" in
    build)
        build_bundle
        ;;
    --dmg)
        build_bundle
        build_dmg
        ;;
    --pkg)
        build_bundle
        build_pkg
        ;;
    --release)
        build_bundle
        build_dmg
        build_pkg
        ;;
    --install-app)
        build_bundle
        install_app
        ;;
    --install-daemon)
        install_daemon
        ;;
    --uninstall-daemon)
        uninstall_daemon
        ;;
    --install-all)
        build_bundle
        install_app
        echo "Now run: sudo \"$0\" --install-daemon"
        ;;
    *)
        echo "Usage: $0 [build|--dmg|--pkg|--release|--install-app|--install-daemon|--uninstall-daemon|--install-all]"
        exit 1
        ;;
esac
