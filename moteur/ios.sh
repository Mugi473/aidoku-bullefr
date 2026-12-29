#!/bin/bash
# Compile le moteur en bibliothèque.   usage : moteur/ios.sh iphoneos|iphonesimulator
set -euo pipefail; cd "$(dirname "$0")"; S=$1; O=$PWD/lib/$S; mkdir -p "$O"
[ -d bullefr/dist ] || bash preparer.sh
cp vision/vision_ios.go bullefr/
# l'app lit les bulles avec Core ML : ces versions-là ne servent qu'au PC, et pèsent 65 Mo
rm -f bullefr/dist/models/{detect,rec}.onnx.gz bullefr/dist/lib/ort-wasm-simd-threaded.wasm.gz
T=arm64-apple-ios17.0; [ "$S" = iphonesimulator ] && T=$T-simulator
SDK=$(xcrun -sdk "$S" --show-sdk-path); export CC="$(xcrun -sdk "$S" -find clang)" CGO_ENABLED=1 GOOS=ios GOARCH=arm64
export CGO_CFLAGS="-isysroot $SDK -target $T -O2" CGO_LDFLAGS="-isysroot $SDK -target $T"
(cd bullefr && go build -trimpath -ldflags "-s -w" -buildmode=c-archive -o "$O/libbullefr.a" .); ls -la "$O"
