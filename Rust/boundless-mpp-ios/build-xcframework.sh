#!/usr/bin/env bash
set -euo pipefail

# Builds BoundlessMPP.xcframework for iOS devices + Apple Silicon iOS Simulator.
# Requires:
#   rustup target add aarch64-apple-ios aarch64-apple-ios-sim

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

rustup target list --installed | grep -q '^aarch64-apple-ios$' || {
  echo "Install iOS Rust targets first:"
  echo "  rustup target add aarch64-apple-ios aarch64-apple-ios-sim"
  exit 1
}

cargo build --release --target aarch64-apple-ios
cargo build --release --target aarch64-apple-ios-sim

OUT_DIR="$SCRIPT_DIR/build/BoundlessMPP.xcframework"
rm -rf "$OUT_DIR"

xcodebuild -create-xcframework \
  -library "$SCRIPT_DIR/target/aarch64-apple-ios/release/libboundless_mpp_ios.a" \
  -headers "$SCRIPT_DIR/include" \
  -library "$SCRIPT_DIR/target/aarch64-apple-ios-sim/release/libboundless_mpp_ios.a" \
  -headers "$SCRIPT_DIR/include" \
  -output "$OUT_DIR"

echo "Built $OUT_DIR"
