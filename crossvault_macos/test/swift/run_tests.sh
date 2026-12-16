#!/usr/bin/env bash
# Builds CrossvaultKeychain.swift without Flutter (FlutterStub.swift stands
# in) and runs the Swift keychain tests in main.swift. Also type-checks the
# file for the iOS simulator, where the macOS file-keychain code must not
# be compiled in. macOS only; CI runs it in the "integration (macOS)" job.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
package="$(cd "$here/../.." && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

# CrossvaultKeychain.swift calls into FssKeychain.swift (the
# flutter_secure_storage import), so both are built.
for source in CrossvaultKeychain.swift FssKeychain.swift; do
  grep -v -E '^ *import Flutter(MacOS)?$' "$package/macos/Classes/$source" \
    > "$out/$source"
done

echo "Type-checking CrossvaultKeychain.swift for the iOS simulator"
xcrun --sdk iphonesimulator swiftc -swift-version 5 -typecheck \
  -target "$(uname -m)-apple-ios13.0-simulator" \
  "$here/FlutterStub.swift" "$out/CrossvaultKeychain.swift" "$out/FssKeychain.swift"

echo "Building the macOS keychain tests"
xcrun swiftc -swift-version 5 -o "$out/keychain_tests" \
  "$here/FlutterStub.swift" "$out/CrossvaultKeychain.swift" "$out/FssKeychain.swift" \
  "$here/main.swift"

"$out/keychain_tests"
