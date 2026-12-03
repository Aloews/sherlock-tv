#!/usr/bin/env bash
set -euo pipefail

readonly TRUNK_VERSION="0.21.14"
readonly TARGET="wasm32-unknown-unknown"
readonly ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}"
export RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}"
export PATH="$CARGO_HOME/bin:$PATH"

if ! command -v rustup >/dev/null 2>&1; then
  command -v curl >/dev/null 2>&1 || {
    echo "curl is required to install the Rust toolchain" >&2
    exit 1
  }
  curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs \
    | sh -s -- -y --profile minimal --default-toolchain stable
  export PATH="$CARGO_HOME/bin:$PATH"
fi

if ! rustup toolchain list | grep -Eq '^stable(-|$)'; then
  rustup toolchain install stable --profile minimal
fi
rustup target add "$TARGET" --toolchain stable
export RUSTUP_TOOLCHAIN=stable

if ! command -v trunk >/dev/null 2>&1 \
  || ! trunk --version 2>&1 | grep -Fq "$TRUNK_VERSION"; then
  command -v curl >/dev/null 2>&1 || {
    echo "curl is required to install the pinned Trunk release" >&2
    exit 1
  }
  command -v sha256sum >/dev/null 2>&1 || {
    echo "sha256sum is required to verify the pinned Trunk release" >&2
    exit 1
  }

  mkdir -p "$CARGO_HOME/bin"
  tmp_dir="$(mktemp -d)"
  trap 'rm -rf "$tmp_dir"' EXIT
  archive="trunk-x86_64-unknown-linux-gnu.tar.gz"
  release_url="https://github.com/trunk-rs/trunk/releases/download/v${TRUNK_VERSION}/${archive}"

  curl --retry 3 --retry-all-errors -fsSL "$release_url" -o "$tmp_dir/$archive"
  curl --retry 3 --retry-all-errors -fsSL "${release_url}.sha256" -o "$tmp_dir/$archive.sha256"

  expected_sha="$(awk 'NR == 1 { print $1 }' "$tmp_dir/$archive.sha256")"
  actual_sha="$(sha256sum "$tmp_dir/$archive" | awk '{ print $1 }')"
  test -n "$expected_sha"
  test "$actual_sha" = "$expected_sha" || {
    echo "Trunk archive checksum mismatch" >&2
    exit 1
  }

  tar -xzf "$tmp_dir/$archive" -C "$CARGO_HOME/bin" trunk
fi

# Vercel's default Linux image may have an older glibc than the upstream
# prebuilt Trunk release. Compile the exact pinned release against the current
# build image when the verified binary cannot execute.
if ! trunk --version 2>/dev/null | grep -Fq "$TRUNK_VERSION"; then
  echo "Prebuilt Trunk cannot run on this build image; compiling Trunk $TRUNK_VERSION from source."
  rm -f "$CARGO_HOME/bin/trunk"
  cargo install trunk \
    --version "$TRUNK_VERSION" \
    --locked \
    --root "$CARGO_HOME" \
    --jobs "${CARGO_BUILD_JOBS:-2}" \
    --force
fi

trunk --version | grep -F "$TRUNK_VERSION"

cd "$ROOT_DIR/crates/web"
trunk build --release

test -s dist/index.html || {
  echo "Trunk did not produce dist/index.html" >&2
  exit 1
}
find dist -type f -name '*.wasm' -size +0c -print -quit | grep -q . || {
  echo "Trunk did not produce a non-empty WebAssembly module" >&2
  exit 1
}

echo "Verified deployment bundle: crates/web/dist"
