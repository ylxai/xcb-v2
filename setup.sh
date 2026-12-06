#!/usr/bin/env bash
# setup.sh — Setup lengkap dari fresh clone: deps → submodule → build → selftest
#
#   ./setup.sh              Setup + build Release
#   ./setup.sh --debug      Setup + build Debug
#   ./setup.sh --clean      Bersihkan build lama, lalu setup fresh
#
# Berjalan di: Ubuntu/Debian, Fedora/RHEL, Arch (+turunan), Alpine, macOS,
# Termux (Android)
set -euo pipefail
cd "$(dirname "$0")"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'; CYAN='\033[0;36m'; NC='\033[0m'
info()  { echo -e "${CYAN}[setup]${NC} $*"; }
ok()    { echo -e "${GREEN}[  ok]${NC} $*"; }
warn()  { echo -e "${YELLOW}[warn]${NC} $*"; }
err()   { echo -e "${RED}[err]${NC} $*"; }

BUILD_TYPE=Release; CLEAN=0
for arg in "$@"; do
  case "$arg" in
    --debug) BUILD_TYPE=Debug ;;
    --clean) CLEAN=1 ;;
    -h|--help)
      echo "Usage: $0 [--debug] [--clean]"
      echo "  --debug    Build type Debug (default: Release)"
      echo "  --clean    Hapus build/ lama lalu setup fresh"
      exit 0 ;;
    *) err "Unknown flag: $arg (lihat --help)"; exit 1 ;;
  esac
done

# ============================================================
# 1. Detect OS
# ============================================================
# ID bersifat opsional di /etc/os-release, dan ID_LIKE menangkap turunan
# (cachyos/endeavouros -> arch, pop -> debian) tanpa perlu daftar panjang.
detect_os() {
  # Termux (Android) bukan distro: tidak ada /etc/os-release, dan paketnya
  # dikelola pkg/apk di $PREFIX. Deteksi lebih dulu supaya whitelist distro
  # di bawah tidak menolaknya.
  if [ -n "${TERMUX_VERSION:-}" ]; then
    echo termux
    return
  fi
  case "${PREFIX:-}" in
    *com.termux*) echo termux; return ;;
  esac
  if [ -r /etc/os-release ]; then
    local ID="" ID_LIKE=""
    # shellcheck disable=SC1091
    . /etc/os-release
    if [ -n "$ID" ]; then echo "$ID"; return; fi
    if [ -n "$ID_LIKE" ]; then echo "${ID_LIKE%% *}"; return; fi
  fi
  case "$(uname -s)" in
    Darwin) echo macos ;;
    *)      echo unknown ;;
  esac
}

detect_os_family() {
  if [ -r /etc/os-release ]; then
    local ID_LIKE=""
    # shellcheck disable=SC1091
    . /etc/os-release
    [ -n "$ID_LIKE" ] && echo "$ID_LIKE" && return
  fi
  echo ""
}

OS=$(detect_os)
OS_FAMILY=$(detect_os_family)
info "Detected OS: $OS${OS_FAMILY:+ (family: $OS_FAMILY)}"

# sudo hanya dipakai kalau bukan root dan sudo tersedia (container biasanya root
# tanpa sudo terpasang). Termux tidak punya root maupun sudo — paket dipasang
# langsung sebagai user aplikasi.
SUDO=""
if [ "$OS" = "termux" ]; then
  SUDO=""
elif [ "$(id -u)" -ne 0 ]; then
  if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  else
    warn "Bukan root dan sudo tidak ada — install dependency bisa gagal"
  fi
fi

# ============================================================
# 2. Check dependencies — install HANYA kalau ada yang kurang
# ============================================================
check_cmd() { command -v "$1" >/dev/null 2>&1; }

install_deps() {
  # Cocokkan ID dulu, lalu ID_LIKE sebagai fallback untuk distro turunan.
  case "$OS $OS_FAMILY" in
    alpine*|*" alpine"*)
      $SUDO apk add --no-cache build-base cmake git openssl-dev pkgconf ;;
    ubuntu*|debian*|pop*|*debian*)
      $SUDO apt-get update -qq
      $SUDO apt-get install -y --no-install-recommends \
        build-essential cmake git libssl-dev pkg-config ca-certificates ;;
    fedora*|rhel*|centos*|rocky*|almalinux*|*rhel*|*fedora*)
      if check_cmd dnf; then
        $SUDO dnf install -y gcc-c++ cmake git openssl-devel pkg-config ca-certificates
      else
        $SUDO yum install -y gcc-c++ cmake git openssl-devel pkg-config ca-certificates
      fi ;;
    arch*|manjaro*|cachyos*|endeavouros*|*arch*)
      $SUDO pacman -S --needed --noconfirm base-devel cmake git openssl pkgconf ;;
    macos*)
      check_cmd brew || { err "Homebrew required — https://brew.sh"; exit 1; }
      brew install cmake openssl pkg-config ;;
    termux*)
      # Tidak ada openssl-dev / libssl-dev / build-essential di Termux; paket
      # `openssl` sudah membawa header dan file .pc.
      pkg install -y clang cmake make git pkg-config openssl ;;
    *)
      err "Unsupported OS: $OS"
      err "Install manual: cmake, g++/clang++, git, openssl-dev, pkg-config"
      exit 1 ;;
  esac
  ok "Dependencies installed"
}

MISSING=()
check_cmd cmake      || MISSING+=(cmake)
check_cmd make       || MISSING+=(make)
check_cmd git        || MISSING+=(git)
check_cmd pkg-config || MISSING+=(pkg-config)
{ check_cmd g++ || check_cmd clang++; } || MISSING+=(compiler)
if [ "$OS" = "termux" ]; then
  # Header OpenSSL ada di $PREFIX/include, bukan /usr/include.
  pkg-config --exists openssl 2>/dev/null || MISSING+=(openssl)
elif ! pkg-config --exists openssl 2>/dev/null && [ ! -f /usr/include/openssl/ssl.h ]; then
  MISSING+=(openssl-dev)
fi

if [ ${#MISSING[@]} -gt 0 ]; then
  info "Missing dependencies: ${MISSING[*]}"
  install_deps
else
  ok "Semua dependency sudah ada — skip install"
fi

info "CMake: $(cmake --version | head -1)"

# ============================================================
# 3. Submodules
# ============================================================
# git rev-parse, bukan [ -d .git ] — .git adalah FILE di worktree/submodule.
git rev-parse --git-dir >/dev/null 2>&1 || { err "Bukan git repository — clone dulu"; exit 1; }

# Verifikasi isi, bukan hanya CMakeLists.txt: checkout parsial lolos cek dangkal
# lalu gagal saat compile dengan error yang membingungkan.
if [ ! -d external/RandomY/src ] || [ ! -d external/FTXUI/include ]; then
  info "Initializing submodules..."
  git submodule update --init --recursive
  ok "Submodules initialized"
else
  ok "Submodules already initialized"
fi

# ============================================================
# 4. Build
# ============================================================
if [ "$CLEAN" -eq 1 ]; then
  info "Cleaning build/ ..."
  rm -rf build
fi

# LTO/musl ditangani di CMakeLists.txt (deteksi via -dumpmachine), tidak lagi
# lewat probe `ldd --version` yang exit non-zero di musl dan tertelan pipefail.
info "Building xcb ($BUILD_TYPE)..."
mkdir -p build && cd build
# ENABLE_SELF_DEFENSE=ON = build setara fleet (anti-debug + scrub_environ),
# konsisten dengan docs/kb/runbooks/fresh-vps.md. SelfDefense.cpp memakai
# <sys/prctl.h> (Linux/Android) — macOS build tanpa flag ini, karena sumbernya
# tidak bisa dikompilasi di sana.
CMAKE_ARGS=(-DCMAKE_BUILD_TYPE="$BUILD_TYPE" -DCMAKE_EXPORT_COMPILE_COMMANDS=ON)
if [ "$OS" != "macos" ]; then
  CMAKE_ARGS+=(-DENABLE_SELF_DEFENSE=ON)
fi
cmake .. "${CMAKE_ARGS[@]}"
JOBS=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2)
# Termux/Android: CPU yang terlihat bisa jauh lebih banyak daripada kuota
# cgroup (emulator: 20 vCPU, kuota 6 core). -j20 hanya menambah throttling.
if [ "$OS" = "termux" ] && [ "$JOBS" -gt 4 ]; then JOBS=4; fi
cmake --build . --parallel "$JOBS"
cd ..
ok "Build: build/xcb"

# ============================================================
# 5. Selftest
# ============================================================
info "Selftest..."
./build/xcb --selftest
ok "Selftest passed"

echo
echo -e "${GREEN}✅ Setup complete${NC}"
echo "  ./mine.sh                    # auto-detect CPU/RAM, set hugepages"
echo "  ./build/xcb -t 4      # jalankan langsung"
echo "  ./build/xcb --selftest"
