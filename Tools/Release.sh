#!/bin/bash
set -euo pipefail

version="${1#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Use VERSION=x.y.z"; exit 1; }

credentials="$HOME/Library/Application Support/Prism Signing"
p12="${PRISM_SIGN_P12_FILE:-$credentials/Prism Local Signing.p12}"
password="${PRISM_SIGN_PASSWORD_FILE:-$credentials/Prism Local Signing.password}"
[[ -s "$p12" && -s "$password" ]] || { echo "Prism signing credentials are missing."; exit 1; }

arch="$(uname -m)"
case "$arch" in
    arm64)
        signer_arch=aarch64
        signer_sha=d1a532150adaf90048260d76359261aa716abafc45c53c5dc18845029184334a ;;
    x86_64)
        signer_arch=x86_64
        signer_sha=14ef11bedd51a8d95eafd767939ae96d5900e5a61511bef75bb21db6e7c74140 ;;
    *) echo "Unsupported macOS architecture: $arch"; exit 1 ;;
esac
build_dir=".build/release-$arch"
archive="$build_dir/Prism-macOS-$arch.zip"
mkdir -p "$build_dir"
stage="$(mktemp -d "$build_dir/stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

signer_asset="apple-codesign-0.29.0-$signer_arch-apple-darwin"
signer_cache=".build/rcodesign/$signer_asset.tar.gz"
mkdir -p "$(dirname "$signer_cache")"
if [[ ! -f "$signer_cache" ]]; then
    curl --fail --location --silent --show-error \
        "https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign/0.29.0/$signer_asset.tar.gz" \
        --output "$stage/$signer_asset.tar.gz"
    printf '%s  %s\n' "$signer_sha" "$stage/$signer_asset.tar.gz" | shasum -a 256 -c -
    mv "$stage/$signer_asset.tar.gz" "$signer_cache"
fi
printf '%s  %s\n' "$signer_sha" "$signer_cache" | shasum -a 256 -c -
tar -xf "$signer_cache" -C "$stage" --strip-components=1 "$signer_asset/rcodesign"

source Tools/vendor-versions.env
java_home="$(Tools/update-vendor.sh jdk "$build_dir/Temurin")"
make check BUILD_DIR="$build_dir/unsigned" ARCH="$arch" JAVA_HOME="$java_home"
app="$stage/Prism.app"
ditto "$build_dir/unsigned/Prism.app" "$app"
cp Tools/PrismSigning.pem "$app/Contents/Resources/PrismSigning.pem"
plist="$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${PRISM_BUILD_NUMBER:-1}" "$plist"

bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")"
cert_sha="$(/usr/bin/openssl x509 -in Tools/PrismSigning.pem -noout -fingerprint -sha1 | cut -d= -f2 | tr -d : | tr '[:upper:]' '[:lower:]')"
requirement="identifier \"$bundle_id\" and certificate leaf = H\"$cert_sha\""
csreq -r "= $requirement" -b "$stage/requirement.bin"

sign=("$stage/rcodesign" sign --config-file /dev/null --timestamp-url none --p12-file "$p12" --p12-password-file "$password")
java="$app/Contents/Resources/Java"
while IFS= read -r -d '' component; do
    if /usr/bin/file -b "$component" | /usr/bin/grep -q 'Mach-O'; then
        "${sign[@]}" "$component"
    fi
done < <(find "$java" -type f -print0)
"${sign[@]}" "$app/Contents/MacOS/PrismClassicPluginHost"
"${sign[@]}" --shallow --code-requirements-file "$stage/requirement.bin" "$app"
executable="$app/Contents/MacOS/ReadWrite"
codesign -dr - "$app" 2>&1 | grep -Fx "designated => $requirement"
"$stage/rcodesign" extract cms-raw "$executable" > "$stage/signature.cms"
"$stage/rcodesign" extract code-directory-raw "$executable" > "$stage/code-directory"
# Verify with the pinned certificate in this process only. No Keychain trust changes.
/usr/bin/openssl smime -verify -binary -inform DER -in "$stage/signature.cms" \
    -content "$stage/code-directory" -noverify -nointern -certfile Tools/PrismSigning.pem -out /dev/null

ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/${archive##*/}"
unzip -tq "$stage/${archive##*/}"
/usr/bin/openssl pkcs12 -in "$p12" -passin "file:$password" -nocerts -nodes \
    | /usr/bin/openssl dgst -sha256 -sign /dev/stdin -out "$stage/${archive##*/}.sig" "$stage/${archive##*/}"
/usr/bin/openssl x509 -in Tools/PrismSigning.pem -pubkey -noout > "$stage/public-key.pem"
/usr/bin/openssl dgst -sha256 -verify "$stage/public-key.pem" -signature "$stage/${archive##*/}.sig" "$stage/${archive##*/}"
(cd "$stage" && shasum -a 256 "${archive##*/}" > "${archive##*/}.sha256")
mv "$stage/${archive##*/}" "$archive"
mv "$stage/${archive##*/}.sha256" "$archive.sha256"
mv "$stage/${archive##*/}.sig" "$archive.sig"
