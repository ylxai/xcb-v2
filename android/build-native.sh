#!/bin/sh
# Build OpenSSL + xcb untuk satu ABI Android, lalu salin hasilnya ke direktori
# assets (bin/xcb + lib/libsyscache.so). Dipanggil dari Gradle (task buildNative)
# atau manual:
#
#   android/build-native.sh <abi> <api-level> <assets-out-dir>
#
# Env opsional:
#   ANDROID_NDK_HOME / ANDROID_SDK_ROOT / ANDROID_HOME  — lokasi NDK
#   XCB_JOBS            — jumlah job build (default: nproc)
#   XCB_OPENSSL_VER     — versi OpenSSL (default: 3.5.2)
#   XCB_OPENSSL_URL     — override URL tarball
set -eu

ABI=${1:?usage: build-native.sh <abi> <api-level> <assets-out-dir>}
API=${2:?api level, mis. 28}
OUT=${3:?direktori assets keluaran}

APP_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH='' cd -- "$APP_DIR/.." && pwd)
WORK="$ROOT/build-android/$ABI"

# ---- NDK / SDK ---------------------------------------------------------
SDK=${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Android/Sdk}}
NDK=${ANDROID_NDK_HOME:-}
if [ -z "$NDK" ]; then
    NDK=$(find "$SDK/ndk" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -V | tail -n 1 || true)
fi
if [ -z "$NDK" ] || [ ! -f "$NDK/build/cmake/android.toolchain.cmake" ]; then
    echo "NDK tidak ditemukan — set ANDROID_NDK_HOME" >&2
    exit 1
fi
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$(
    case "$(uname -s)" in
        Darwin) echo darwin-x86_64 ;;
        *)      echo linux-x86_64 ;;
    esac
)"
if [ ! -d "$TOOLCHAIN" ]; then
    echo "toolchain NDK tidak ditemukan: $TOOLCHAIN" >&2
    exit 1
fi

# cmake/ninja: pakai yang dari Android SDK bila tidak ada di PATH.
CMAKE=$(command -v cmake || true)
NINJA=$(command -v ninja || true)
if [ -z "$CMAKE" ]; then
    CMAKE_DIR=$(find "$SDK/cmake" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -V | tail -n 1 || true)
    if [ -n "$CMAKE_DIR" ] && [ -x "$CMAKE_DIR/bin/cmake" ]; then
        CMAKE="$CMAKE_DIR/bin/cmake"
        [ -n "$NINJA" ] || NINJA="$CMAKE_DIR/bin/ninja"
    fi
fi
if [ -z "$CMAKE" ]; then
    echo "cmake tidak ditemukan (PATH atau $SDK/cmake)" >&2
    exit 1
fi

case "$ABI" in
    x86_64)      OSSL_TARGET=android-x86_64 ;;
    arm64-v8a)   OSSL_TARGET=android-arm64 ;;
    armeabi-v7a) OSSL_TARGET=android-arm ;;
    *)
        echo "ABI tidak dikenal: $ABI (x86_64|arm64-v8a|armeabi-v7a)" >&2
        exit 1 ;;
esac

JOBS=${XCB_JOBS:-$(nproc 2>/dev/null || echo 4)}

# ---- OpenSSL (statis, untuk TLS pool + SHA) -----------------------------
PREFIX="$WORK/openssl"
if [ ! -f "$PREFIX/lib/libssl.a" ] || [ ! -f "$PREFIX/lib/libcrypto.a" ]; then
    OSSL_VER=${XCB_OPENSSL_VER:-3.5.2}
    OSSL_URL=${XCB_OPENSSL_URL:-https://github.com/openssl/openssl/releases/download/openssl-$OSSL_VER/openssl-$OSSL_VER.tar.gz}
    echo "== OpenSSL $OSSL_VER untuk $OSSL_TARGET (API $API)"
    mkdir -p "$WORK"
    cd "$WORK"
    if [ ! -f openssl.tar.gz ]; then
        curl -fsSL --retry 3 --retry-delay 2 -o openssl.tar.gz "$OSSL_URL"
    fi
    rm -rf "openssl-$OSSL_VER"
    tar xf openssl.tar.gz
    cd "openssl-$OSSL_VER"
    # Resep resmi OpenSSL untuk Android (NOTES-ANDROID.md): clang dari NDK
    # lewat PATH, target + API level lewat Configure.
    # no-zstd/no-jitter: OpenSSL 3.5 mengaktifkan keduanya secara default dan
    # menambahkan -lzstd + -l:libjitterentropy.a ke link statis, padahal sysroot
    # NDK tidak menyediakannya (build GitHub Actions gagal di link arm64).
    PATH="$TOOLCHAIN/bin:$PATH" ANDROID_NDK_ROOT="$NDK" \
        ./Configure "$OSSL_TARGET" -D__ANDROID_API__="$API" \
            --prefix="$PREFIX" --openssldir="$PREFIX/ssl" \
            no-shared no-tests no-ui-console no-zstd no-jitter
    PATH="$TOOLCHAIN/bin:$PATH" make -j"$JOBS" build_libs
    PATH="$TOOLCHAIN/bin:$PATH" make install_sw
    echo "== OpenSSL terpasang di $PREFIX"
fi

# ---- xcb ----------------------------------------------------------------
BUILD="$WORK/build"
echo "== cmake xcb ($ABI, API $API) memakai $CMAKE"
if [ -n "$NINJA" ]; then
    GEN_ARGS="-G Ninja -DCMAKE_MAKE_PROGRAM=$NINJA"
else
    GEN_ARGS=""
fi
# shellcheck disable=SC2086
# Pkg-config dibatasi ke prefix hasil build silang: tanpa ini FindOpenSSL
# membaca openssl.pc host (runner punya OpenSSL lain) dan menambahkan
# dependensi yang tidak ada di sysroot NDK, mis. -lzstd/-ljitterentropy.
PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" PKG_CONFIG_PATH='' \
"$CMAKE" -S "$ROOT" -B "$BUILD" $GEN_ARGS \
    -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI="$ABI" \
    -DANDROID_PLATFORM="android-$API" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_TESTING=OFF \
    -DNO_LTO=ON \
    -DOPENSSL_ROOT_DIR="$PREFIX" \
    -DOPENSSL_USE_STATIC_LIBS=TRUE \
    -DCMAKE_FIND_ROOT_PATH="$PREFIX" \
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH \
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH \
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH

"$CMAKE" --build "$BUILD" --target xcb --parallel "$JOBS"

# ---- salin ke assets ----------------------------------------------------
# libsyscache.so sudah disalin ke samping xcb oleh post-build CMake.
mkdir -p "$OUT/bin" "$OUT/lib"
cp "$BUILD/xcb" "$OUT/bin/xcb"
cp "$BUILD/libsyscache.so" "$OUT/lib/libsyscache.so"
chmod 755 "$OUT/bin/xcb"
echo "== OK: $OUT/bin/xcb + $OUT/lib/libsyscache.so"