#!/bin/zsh
# Builds Vendor/Dav1dKit.xcframework: VideoLAN's dav1d AV1 decoder (BSD
# licence, see COPYING) plus the small C glue in glue/, for the Mac, Apple
# silicon and Intel in one library. Needs meson and ninja (brew install meson ninja).
#   Vendor/dav1d/build.sh
set -e
HERE=${0:A:h}
VERSION=1.5.1
WORK=${TMPDIR:-/tmp}/dav1d-build-mac
mkdir -p $WORK
if [ ! -d $WORK/src ]; then
  git clone -q --depth 1 --branch $VERSION https://code.videolan.org/videolan/dav1d.git $WORK/src
fi
SYSROOT=$(xcrun --sdk macosx --show-sdk-path)
CC=$(xcrun --sdk macosx -f clang)
SLICES=()
for ARCH in arm64 x86_64; do
  TGT=$ARCH-apple-macos14.0
  if [ $ARCH = arm64 ]; then FAMILY=aarch64; else FAMILY=x86_64; fi
  cat > $WORK/cross-$ARCH.txt <<CF
[binaries]
c = ['$CC', '-target', '$TGT', '-isysroot', '$SYSROOT']
ar = '$(xcrun -f ar)'
strip = '$(xcrun -f strip)'
nasm = 'nasm'
[host_machine]
system = 'darwin'
cpu_family = '$FAMILY'
cpu = '$ARCH'
endian = 'little'
CF
  B=$WORK/b-$ARCH; I=$WORK/i-$ARCH
  rm -rf $B $I
  # Intel's hand-written assembly needs nasm; without it that slice is plain C.
  ASM=true
  if [ $ARCH = x86_64 ] && ! command -v nasm >/dev/null; then ASM=false; fi
  meson setup $B $WORK/src --cross-file $WORK/cross-$ARCH.txt --default-library=static \
    --buildtype=release -Denable_tools=false -Denable_tests=false -Denable_examples=false \
    -Denable_asm=$ASM -Dbitdepths='["8","16"]' --prefix=$I >/dev/null
  ninja -C $B install >/dev/null
  $CC -target $TGT -isysroot $SYSROOT -O3 -I$I/include -c $HERE/glue/dav1d_glue.c -o $B/dav1d_glue.o
  libtool -static -o $B/libdav1dkit.a $I/lib/libdav1d.a $B/dav1d_glue.o 2>/dev/null
  SLICES+=($B/libdav1dkit.a)
done
OUT=$WORK/out; rm -rf $OUT; mkdir -p $OUT/Headers
lipo -create $SLICES -output $OUT/libdav1dkit.a
cp -R $WORK/i-arm64/include/dav1d $OUT/Headers/
cp $HERE/glue/dav1d_glue.h $HERE/glue/module.modulemap $OUT/Headers/
rm -rf $HERE/../Dav1dKit.xcframework
xcodebuild -create-xcframework -library $OUT/libdav1dkit.a -headers $OUT/Headers \
  -output $HERE/../Dav1dKit.xcframework >/dev/null
cp $WORK/src/COPYING $HERE/COPYING
echo "built Vendor/Dav1dKit.xcframework (dav1d $VERSION)"
