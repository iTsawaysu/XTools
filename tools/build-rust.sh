#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
RUST_DIR="$PROJECT_DIR/CoreRust"
OUT_DIR="$RUST_DIR/lib"
OUT_LIB="$OUT_DIR/libxtools_core_rs.a"
STAMP_FILE="$OUT_DIR/.rust-inputs.sha256"

mkdir -p "$OUT_DIR"

INPUT_HASH="$({
  printf '%s\n' "${ARCH:-$(uname -m)}"
  {
    printf '%s\0' "$RUST_DIR/Cargo.toml"
    if [[ -f "$RUST_DIR/build.rs" ]]; then
      printf '%s\0' "$RUST_DIR/build.rs"
    fi
    if [[ -f "$RUST_DIR/Cargo.lock" ]]; then
      printf '%s\0' "$RUST_DIR/Cargo.lock"
    fi
    find "$RUST_DIR/src" -type f -name '*.rs' -print0
  } | xargs -0 shasum -a 256 | LC_ALL=C sort
} | shasum -a 256 | awk '{print $1}')"

if [[ -f "$OUT_LIB" && -f "$STAMP_FILE" && "$(< "$STAMP_FILE")" == "$INPUT_HASH" ]]; then
  echo "OK Rust core up to date ($OUT_LIB)"
  exit 0
fi

export MACOSX_DEPLOYMENT_TARGET=14.0
if [[ "${ARCH:-$(uname -m)}" == "arm64" ]]; then
  export RUSTFLAGS="${RUSTFLAGS:-} -C target-feature=+aes,+sha2,+sha3,+neon"
fi

echo ".. Building CoreRust release staticlib..."
(cd "$RUST_DIR" && cargo build --release)
cp -f "$RUST_DIR/target/release/libxtools_core_rs.a" "$OUT_LIB"
printf '%s\n' "$INPUT_HASH" > "$STAMP_FILE"
ls -lh "$OUT_LIB"
