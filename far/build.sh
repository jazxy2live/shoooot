#!/bin/sh
# Builds the part that reaches other networks, for the phone and the Mac. Needs Rust, and the Android
# NDK for the phone. Set CARGO_HOME and RUSTUP_HOME if Rust isn't in the usual place.
# Usage: far/build.sh [phone] [mac] [test], where test lets the phone's code run on this computer.
set -eu
cd "$(dirname "$0")"
[ $# -gt 0 ] || set -- phone mac
tools="$HOME/.shoooot-tools"
if [ -d "$tools/cargo" ]; then
  export CARGO_HOME="${CARGO_HOME:-$tools/cargo}" RUSTUP_HOME="${RUSTUP_HOME:-$tools/rustup}"
  PATH="$CARGO_HOME/bin:$PATH"
fi
# Paths on this computer are left out of what's built.
export RUSTFLAGS="--remap-path-prefix=$(pwd)=far --remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=cargo --remap-path-prefix=${RUSTUP_HOME:-$HOME/.rustup}=rustup"

for part; do
  case $part in
    phone)
      ndk=${ANDROID_NDK_HOME:-$(ls -d "$tools"/ndk/android-ndk-* "$HOME"/Library/Android/sdk/ndk/* 2>/dev/null | head -1)}
      bin=$(ls -d "$ndk"/toolchains/llvm/prebuilt/*/bin)
      export CC_aarch64_linux_android="$bin/aarch64-linux-android29-clang" AR_aarch64_linux_android="$bin/llvm-ar"
      export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC_aarch64_linux_android"
      # Newer phones need libraries laid out for 16 KB pages.
      export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="$RUSTFLAGS -C link-arg=-Wl,-z,max-page-size=16384"
      (unset RUSTFLAGS; cargo rustc --locked --release --lib --crate-type cdylib --target aarch64-linux-android)
      mkdir -p ../android/app/src/main/jniLibs/arm64-v8a
      cp target/aarch64-linux-android/release/libshoooot_far.so ../android/app/src/main/jniLibs/arm64-v8a/
      ;;
    mac)
      export MACOSX_DEPLOYMENT_TARGET=14.0
      for cpu in aarch64 x86_64; do
        cargo rustc --locked --release --lib --crate-type staticlib --target "$cpu-apple-darwin"
      done
      mkdir -p ../mac/Far
      lipo -create target/aarch64-apple-darwin/release/libshoooot_far.a target/x86_64-apple-darwin/release/libshoooot_far.a \
        -output ../mac/Far/libshoooot_far.a
      ;;
    test)
      cargo rustc --locked --release --lib --crate-type cdylib --features jni --target-dir target/test
      ;;
    *) echo "Unknown part: $part" >&2; exit 1 ;;
  esac
done
