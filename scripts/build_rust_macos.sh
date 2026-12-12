#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then echo 'macOS with Xcode is required.' >&2; exit 1; fi
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-12.0}"
export CARGO_PROFILE_RELEASE_STRIP=debuginfo
configuration="${CONFIGURATION:-Release}"
if [[ "$configuration" == Debug ]]; then
  profile_dir=debug
  profile_args=()
else
  profile_dir=release
  profile_args=(--release)
fi
architectures="${ARCHS:-arm64 x86_64}"
libraries=()
for arch in $architectures; do
  case "$arch" in
    arm64) target=aarch64-apple-darwin ;;
    x86_64) target=x86_64-apple-darwin ;;
    *) echo "Unsupported architecture: $arch" >&2; exit 2 ;;
  esac
  if ! rustup target list --installed | grep -qx "$target"; then
    rustup target add "$target"
  fi
  cargo build --manifest-path "$ROOT/rust/Cargo.toml" --target-dir "$ROOT/rust/target" --locked ${profile_args[@]+"${profile_args[@]}"} --target "$target"
  libraries+=("$ROOT/rust/target/$target/$profile_dir/libfqapi_core.dylib")
done
mkdir -p "$ROOT/macos/Frameworks"
output="$ROOT/macos/Frameworks/libfqapi_core.dylib"
if [[ ${#libraries[@]} -eq 1 ]]; then cp "${libraries[0]}" "$output"; else lipo -create "${libraries[@]}" -output "$output"; fi
install_name_tool -id '@rpath/libfqapi_core.dylib' "$output"
lipo "$output" -verify_arch $architectures
if [[ -n "${TARGET_BUILD_DIR:-}" && -n "${FRAMEWORKS_FOLDER_PATH:-}" ]]; then
  destination="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
  mkdir -p "$destination"
  cp "$output" "$destination/libfqapi_core.dylib"
  codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --timestamp=none "$destination/libfqapi_core.dylib"
fi
