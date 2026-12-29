#!/bin/bash
# llama.cpp : version officielle compilée pour l'iPad et l'iPhone, et version compilée ici pour le simulateur, absente de l'officielle.
set -euo pipefail; cd "$(dirname "$0")/Llama"; V=b13368; SOMME=00ecc2c07b9f3c8fbbc428015e11757b431eec126ef8761b5f67dc18fa40fef6
[ -d llama.xcframework ] && exit 0
T=$(mktemp -d); curl -fsSL -o "$T/l.zip" "https://github.com/ggml-org/llama.cpp/releases/download/$V/llama-$V-xcframework.zip"
echo "$SOMME  $T/l.zip" | shasum -a 256 -c -; unzip -q "$T/l.zip" -d "$T/officiel"
D=$(find "$T/officiel" -type d -path '*/ios-arm64/llama.framework' | head -1); [ -n "$D" ] || { find "$T/officiel" -maxdepth 4 -type d; exit 1; }
which cmake > /dev/null || pip install -q cmake
git clone -q --depth 1 --branch $V https://github.com/ggml-org/llama.cpp "$T/src"
cmake -S "$T/src" -B "$T/b" -DCMAKE_BUILD_TYPE=Release -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphonesimulator -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
  -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=OFF -DGGML_BLAS=OFF -DGGML_OPENMP=OFF -DGGML_NATIVE=OFF -DLLAMA_BUILD_COMMON=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_SERVER=OFF > "$T/cmake.log" 2>&1 || { tail -20 "$T/cmake.log"; exit 1; }
cmake --build "$T/b" --target llama -j "$(sysctl -n hw.ncpu)" > "$T/make.log" 2>&1 || { grep -E "error" "$T/make.log" | head; exit 1; }
mkdir "$T/sim"; cp -R "$D" "$T/sim/"; F="$T/sim/llama.framework"; rm -rf "$F/_CodeSignature" "$F/llama"
A=(); while read -r a; do A+=("$a"); done < <(find "$T/b" -name '*.a')
xcrun -sdk iphonesimulator clang++ -dynamiclib -target arm64-apple-ios17.0-simulator -Wl,-all_load "${A[@]}" -framework Foundation -framework Accelerate -install_name @rpath/llama.framework/llama -o "$F/llama"
/usr/libexec/PlistBuddy -c "Delete :CFBundleSupportedPlatforms" "$F/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :CFBundleSupportedPlatforms array" -c "Add :CFBundleSupportedPlatforms:0 string iPhoneSimulator" "$F/Info.plist"
xcodebuild -create-xcframework -framework "$D" -framework "$F" -output llama.xcframework; ls llama.xcframework; rm -rf "$T"
