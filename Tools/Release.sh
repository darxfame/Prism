#!/bin/bash
set -euo pipefail

version="$1"
version="${version#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Use VERSION=x.y.z"; exit 1; }
: "${PRISM_SIGN_IDENTITY:?Set PRISM_SIGN_IDENTITY to a Developer ID Application identity}"
if [[ -z "${PRISM_NOTARY_PROFILE:-}" ]]; then
    : "${PRISM_NOTARY_KEY:?Set an App Store Connect key path or a notarytool profile}"
    : "${PRISM_NOTARY_KEY_ID:?Set the App Store Connect key ID}"
    : "${PRISM_NOTARY_ISSUER:?Set the App Store Connect issuer ID}"
fi

arch="$(uname -m)"
build_dir=".build/release-$arch"
app="$build_dir/Prism.app"
archive="$build_dir/Prism-macOS-$arch.zip"

make check BUILD_DIR="$build_dir" ARCH="$arch"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${PRISM_BUILD_NUMBER:-1}" "$app/Contents/Info.plist"

sign=(/usr/bin/codesign --force --timestamp --options runtime --sign "$PRISM_SIGN_IDENTITY")
if [[ -n "${PRISM_SIGN_KEYCHAIN:-}" ]]; then
    sign+=(--keychain "$PRISM_SIGN_KEYCHAIN")
fi
java="$app/Contents/Resources/Java"
while IFS= read -r -d '' component; do
    if /usr/bin/file -b "$component" | /usr/bin/grep -q 'Mach-O'; then
        if [[ "$component" == "$java/bin/java" ]]; then
            "${sign[@]}" --entitlements Tools/Java.entitlements "$component"
        else
            "${sign[@]}" "$component"
        fi
    fi
done < <(find "$java" -type f -print0)
"${sign[@]}" "$app"
codesign --verify --deep --strict "$app"
"$app/Contents/MacOS/ReadWrite" --check

notary=(xcrun notarytool submit)
if [[ -n "${PRISM_NOTARY_PROFILE:-}" ]]; then
    notary+=(--keychain-profile "$PRISM_NOTARY_PROFILE")
else
    notary+=(--key "$PRISM_NOTARY_KEY" --key-id "$PRISM_NOTARY_KEY_ID" --issuer "$PRISM_NOTARY_ISSUER")
fi
submission="$build_dir/Prism-notary-submission.zip"
ditto -c -k --keepParent "$app" "$submission"
"${notary[@]}" "$submission" --wait
xcrun stapler staple "$app"
/usr/sbin/spctl --assess --type execute --verbose=2 "$app"
ditto -c -k --sequesterRsrc --keepParent "$app" "$archive"
unzip -tq "$archive"
