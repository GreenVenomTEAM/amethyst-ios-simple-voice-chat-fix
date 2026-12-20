#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK_DIR="${RUNNER_TEMP:-${ROOT_DIR}/.ci-tmp}/openal-soft-ios"
SOURCE_DIR="${WORK_DIR}/source"
BUILD_DIR="${WORK_DIR}/build"
DESTINATION="${ROOT_DIR}/Natives/resources/Frameworks/libopenal.dylib"

command -v git >/dev/null
command -v cmake >/dev/null
command -v xcrun >/dev/null
command -v codesign >/dev/null
command -v install_name_tool >/dev/null
command -v otool >/dev/null
command -v lipo >/dev/null

IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
if [[ ! -d "$IOS_SDK" ]]; then
    echo "::error::iPhoneOS SDK was not found: $IOS_SDK"
    exit 1
fi

rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"

echo "Cloning upstream OpenAL Soft..."
git clone --depth 1 https://github.com/kcat/openal-soft.git "$SOURCE_DIR"

echo "Configuring OpenAL Soft for iOS arm64 with required CoreAudio backend..."
cmake -S "$SOURCE_DIR" -B "$BUILD_DIR" \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$IOS_SDK" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DCMAKE_BUILD_TYPE=Release \
    -DLIBTYPE=SHARED \
    -DALSOFT_BACKEND_COREAUDIO=ON \
    -DALSOFT_REQUIRE_COREAUDIO=ON \
    -DALSOFT_UTILS=OFF \
    -DALSOFT_EXAMPLES=OFF \
    -DALSOFT_NO_CONFIG_UTIL=ON

# The required-backend CMake option must fail configuration if CoreAudio is unavailable.
CONFIG_HEADER="$(find "$BUILD_DIR" -type f -name config.h -print -quit)"
if [[ -z "$CONFIG_HEADER" ]] || ! grep -qE '^#define HAVE_COREAUDIO 1' "$CONFIG_HEADER"; then
    echo "::error::OpenAL Soft was configured without HAVE_COREAUDIO=1."
    if [[ -n "$CONFIG_HEADER" ]]; then
        grep -n 'HAVE_COREAUDIO' "$CONFIG_HEADER" || true
    fi
    exit 1
fi

echo "Building OpenAL Soft..."
cmake --build "$BUILD_DIR" --config Release --target OpenAL --parallel

BUILT_LIBRARY="$(find "$BUILD_DIR" -type f -name 'libopenal*.dylib' -print -quit)"
if [[ -z "$BUILT_LIBRARY" ]]; then
    echo "::error::CMake did not produce libopenal.dylib."
    find "$BUILD_DIR" -maxdepth 5 -type f -name '*.dylib' -print || true
    exit 1
fi

mkdir -p "$(dirname "$DESTINATION")"
cp "$BUILT_LIBRARY" "$DESTINATION"

# LWJGL loads this library from the app's Frameworks directory via @rpath.
install_name_tool -id '@rpath/libopenal.dylib' "$DESTINATION"

echo "Checking architecture and dynamic-library identity..."
lipo -verify_arch arm64 "$DESTINATION"
otool -D "$DESTINATION"
otool -L "$DESTINATION"
if ! otool -D "$DESTINATION" | grep -q '@rpath/libopenal.dylib'; then
    echo "::error::Unexpected libopenal install name."
    exit 1
fi

echo "Applying an ad-hoc signature to the rebuilt dylib..."
codesign --force --sign - "$DESTINATION"
codesign --verify --strict "$DESTINATION"

echo "OpenAL Soft iOS build completed:"
file "$DESTINATION"
shasum -a 256 "$DESTINATION"
