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
archive="$build_dir/Prism-macOS-$arch.zip"

source Tools/vendor-versions.env
release_build="$build_dir/Temurin-$TEMURIN_VERSION"
java_home="$(Tools/update-vendor.sh jdk "$build_dir/Temurin")"
make check BUILD_DIR="$release_build" ARCH="$arch" JAVA_HOME="$java_home"
mkdir -p "$build_dir"
stage="$(mktemp -d "$build_dir/stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Prism.app"
ditto "$release_build/Prism.app" "$app"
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
"${sign[@]}" "$app/Contents/MacOS/PrismClassicPluginHost"
"${sign[@]}" "$app"
codesign --verify --deep --strict "$app"
printf '@startuml\nAlice -> Bob: Prism release check\n@enduml\n' |
    "$java/bin/java" -Djava.awt.headless=true -DPLANTUML_SECURITY_PROFILE=SANDBOX \
        -jar "$app/Contents/Resources/Vendor/plantuml-lgpl.jar" -pipe -tsvg -failfast2 > "$stage/smoke.svg"
grep -Fq 'Prism release check' "$stage/smoke.svg"

notary=(xcrun notarytool submit)
if [[ -n "${PRISM_NOTARY_PROFILE:-}" ]]; then
    notary+=(--keychain-profile "$PRISM_NOTARY_PROFILE")
else
    notary+=(--key "$PRISM_NOTARY_KEY" --key-id "$PRISM_NOTARY_KEY_ID" --issuer "$PRISM_NOTARY_ISSUER")
fi
submission="$stage/Prism-notary-submission.zip"
ditto -c -k --keepParent "$app" "$submission"
"${notary[@]}" "$submission" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
/usr/sbin/spctl --assess --type execute --verbose=2 "$app"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/${archive##*/}"
unzip -tq "$stage/${archive##*/}"
(cd "$stage" && shasum -a 256 "${archive##*/}" > "${archive##*/}.sha256")
mv "$stage/${archive##*/}" "$archive"
mv "$stage/${archive##*/}.sha256" "$archive.sha256"
