#!/usr/bin/env bash
set -euo pipefail

APP_NAME="VocalFlow"
BUILD_DIR=".build/release"
APP_BUNDLE="${APP_NAME}.app"
CONTENTS="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS}/MacOS"
RESOURCES_DIR="${CONTENTS}/Resources"

echo "Building ${APP_NAME}..."
swift build -c release

echo "Creating .app bundle..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}"
mkdir -p "${RESOURCES_DIR}"

cp "${BUILD_DIR}/${APP_NAME}" "${MACOS_DIR}/${APP_NAME}"
cp "Resources/Info.plist" "${CONTENTS}/Info.plist"
# Zibi's server (superduperfast). Info.plist ships the production URL; for a local server run
#   ZIBI_BACKEND_URL=http://localhost:3000 ./build.sh
if [[ -n "${ZIBI_BACKEND_URL:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :ZibiBackendURL ${ZIBI_BACKEND_URL}" "${CONTENTS}/Info.plist"
    echo "Zibi server: ${ZIBI_BACKEND_URL}"
fi
cp "Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
# Localized display name ("Zibi") for Finder / Dock / Launchpad.
cp -R "Resources/en.lproj" "${RESOURCES_DIR}/en.lproj"
# Bundled typefaces (Space Grotesk, IBM Plex Mono; SIL OFL), loaded via ATSApplicationFontsPath.
cp -R "Resources/Fonts" "${RESOURCES_DIR}/Fonts"
# The landing page's photos (CC0 / public domain, sources in Resources/Landing/CREDITS.txt).
cp -R "Resources/Landing" "${RESOURCES_DIR}/Landing"
# Embed Sparkle.framework so the app can launch (the executable finds it via the
# @executable_path/../Frameworks rpath baked in at link time). --deep ad-hoc
# signs the nested helpers too — fine for the local dev loop.
SPARKLE_FW="$(find .build/artifacts -type d -name 'Sparkle.framework' -path '*macos*' 2>/dev/null | head -1)"
if [[ -d "${SPARKLE_FW}" ]]; then
    mkdir -p "${CONTENTS}/Frameworks"
    ditto "${SPARKLE_FW}" "${CONTENTS}/Frameworks/Sparkle.framework"
fi

# Prefer a stable local code-signing identity (a self-signed certificate named
# "VocalFlow Local Dev" in the login keychain, or set SIGN_IDENTITY): macOS keys
# Accessibility / Microphone / System Audio grants to the signature, so a stable
# one means grants survive rebuilds. Without it, fall back to ad-hoc signing,
# whose signature changes every build (so grants must be redone each time).
SIGN_IDENTITY="${SIGN_IDENTITY:-VocalFlow Local Dev}"
if security find-identity -p codesigning 2>/dev/null | grep -q "\"${SIGN_IDENTITY}\""; then
    STABLE_SIGNATURE=1
    echo "Code signing with local identity \"${SIGN_IDENTITY}\"..."
    codesign --force --deep --timestamp=none --sign "${SIGN_IDENTITY}" \
        --entitlements "Resources/VocalFlow.entitlements" \
        "${APP_BUNDLE}"
else
    STABLE_SIGNATURE=0
    echo "Code signing (ad-hoc)... tip: create a \"${SIGN_IDENTITY}\" code-signing certificate to keep permissions across rebuilds"
    codesign --force --deep --sign - \
        --entitlements "Resources/VocalFlow.entitlements" \
        "${APP_BUNDLE}"
fi

echo "Stripping quarantine..."
xattr -dr com.apple.quarantine "${APP_BUNDLE}" 2>/dev/null || true

if [[ "${STABLE_SIGNATURE}" == 0 ]]; then
    # The old grant can't match the new ad-hoc signature; clear it so the
    # System Settings toggle doesn't look "on" while silently not working.
    echo "Resetting Accessibility permission (re-add after launch)..."
    tccutil reset Accessibility "com.vocalflow.app" 2>/dev/null || true
fi

echo ""
echo "Done! Built: ${APP_BUNDLE}"
echo ""
echo "To run:    open ${APP_BUNDLE}"
echo "To install: cp -r ${APP_BUNDLE} /Applications/ && xattr -dr com.apple.quarantine /Applications/${APP_BUNDLE}"
echo ""
if [[ "${STABLE_SIGNATURE}" == 0 ]]; then
    echo "NOTE: After each rebuild you must re-grant Accessibility permission:"
    echo "  System Settings → Privacy & Security → Accessibility"
    echo "  Remove VocalFlow if present, then re-add it after launching."
else
    echo "Signed with a stable identity — permissions granted earlier stay valid."
fi
