#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
source Tools/vendor-versions.env

check_versions() {
    local vendor="$1"
    grep -Fq "KaTeX $KATEX_VERSION]" "$vendor/NOTICES.md"
    grep -Fq "Mermaid $MERMAID_VERSION]" "$vendor/NOTICES.md"
    grep -Fq "PlantUML $PLANTUML_VERSION]" "$vendor/NOTICES.md"
    grep -Fq "Temurin $TEMURIN_VERSION]" "$vendor/NOTICES.md"
    grep -Fq "version:\"$KATEX_VERSION\"" "$vendor/KaTeX/katex.min.js"
    grep -Fq "version:\"$MERMAID_VERSION\"" "$vendor/mermaid.min.js"
    unzip -p "$vendor/plantuml-lgpl.jar" META-INF/MANIFEST.MF |
        tr -d '\r' | grep -Fx "Implementation-Version: $PLANTUML_VERSION" >/dev/null
}

vendor_hashes() {
    (cd "$1" && LC_ALL=C find . -type f ! -name '.DS_Store' -print | LC_ALL=C sort |
        while IFS= read -r file; do shasum -a 256 "$file"; done)
}

case "${1:-}" in
    check)
        check_versions Resources/Vendor
        vendor_hashes Resources/Vendor | diff -u Tools/vendor.sha256 -
        ;;
    update)
        # Import reviewed upstream assets and licenses from a staging directory.
        staging="${2:?Укажите абсолютный путь к подготовленной папке Vendor}"
        check_versions "$staging"
        vendor_hashes "$staging" > Tools/vendor.sha256
        rsync -r --delete --exclude '.DS_Store' "$staging/" Resources/Vendor/
        ;;
    jdk)
        cache="${2:-.build/Temurin}"
        case "$(uname -m)" in
            arm64) arch=aarch64; checksum="$TEMURIN_ARM64_SHA256" ;;
            x86_64) arch=x64; checksum="$TEMURIN_X64_SHA256" ;;
            *) echo "Архитектура не поддерживается" >&2; exit 1 ;;
        esac
        archive="OpenJDK21U-jdk_${arch}_mac_hotspot_${TEMURIN_VERSION/+/_}.tar.gz"
        mkdir -p "$cache"
        cache="$(cd "$cache" && pwd)"
        if [[ ! -f "$cache/$archive" ]]; then
            download="$(mktemp "$cache/download.XXXXXX")"
            trap 'rm -f "$download"' EXIT
            curl --fail --location --silent --show-error \
                "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-${TEMURIN_VERSION/+/%2B}/$archive" -o "$download"
            printf '%s  %s\n' "$checksum" "$download" | shasum -a 256 -c >&2
            mv "$download" "$cache/$archive"
        fi
        printf '%s  %s\n' "$checksum" "$cache/$archive" | shasum -a 256 -c >&2
        # Always extract from the verified archive so a stale cache cannot substitute the JDK.
        jdk="$(mktemp -d "$cache/jdk.XXXXXX")"
        tar -xzf "$cache/$archive" -C "$jdk" --strip-components=1
        printf '%s\n' "$jdk/Contents/Home"
        ;;
    *)
        echo "Использование: $0 check | update /путь/к/Vendor | jdk [папка-кэша]" >&2
        exit 1
        ;;
esac
