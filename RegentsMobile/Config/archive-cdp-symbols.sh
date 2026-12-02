#!/bin/sh
set -eu

# Only device archives are distributed through TestFlight.
[ "$PLATFORM_NAME" = iphoneos ] || exit 0

# Coinbase publishes the dSYMs separately from its Swift package's binary target.
lockfile="$PROJECT_FILE_PATH/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
version=$(/usr/bin/jq -er '.pins[] | select(.identity == "cdp-swift") | .state.version' "$lockfile")
release="https://github.com/coinbase/cdp-swift/releases/download/$version"
scratch=$(mktemp -d "$TARGET_TEMP_DIR/cdp-symbols.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

curl --fail --silent --show-error --location --retry 2 --proto '=https' "$release/manifest.json" -o "$scratch/manifest.json"
checksum=$(/usr/bin/jq -er '.assets[] | select(.name == "CDPCore.dSYMs.zip") | .sha256' "$scratch/manifest.json")
curl --fail --silent --show-error --location --retry 2 --proto '=https' "$release/CDPCore.dSYMs.zip" -o "$scratch/CDPCore.dSYMs.zip"
(cd "$scratch" && printf '%s  CDPCore.dSYMs.zip\n' "$checksum" | /usr/bin/shasum -a 256 --check --status)

unzip -q "$scratch/CDPCore.dSYMs.zip" 'dSYMs/CDPCore.framework-ios.dSYM/*' -d "$scratch"
symbols="$scratch/dSYMs/CDPCore.framework-ios.dSYM"
framework="$BUILT_PRODUCTS_DIR/CDPCore.framework/CDPCore"
binary_uuid=$(xcrun dwarfdump --uuid "$framework" | awk '$3 == "(arm64)" {print $2}')
symbols_uuid=$(xcrun dwarfdump --uuid "$symbols" | awk '$3 == "(arm64)" {print $2}')
if [ -z "$binary_uuid" ] || [ "$binary_uuid" != "$symbols_uuid" ]; then
    echo "error: Coinbase $version device symbols do not match the embedded framework." >&2
    exit 1
fi
/usr/bin/ditto "$symbols" "$DWARF_DSYM_FOLDER_PATH/CDPCore.framework.dSYM"
