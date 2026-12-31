cmake_minimum_required(VERSION 3.12)
option(NO_LTO "Disable LTO (musl alpine workaround)" OFF)
option(ENABLE_SELF_DEFENSE "Aktifkan proteksi diri: anti-debugging (deteksi ptrace, dumpable=0) + scrub environment" OFF)

project(xcb VERSION 1.0.0 LANGUAGES CXX C ASM)

# CTest: `cd build && ctest` menjalankan selftest yang sama dengan CI.
include(CTest)

# Versi + commit untuk --version. Build dari tarball tanpa .git -> fallback "unknown".
execute_process(
    COMMAND git rev-parse --short HEAD
    WORKING_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}
    OUTPUT_VARIABLE XCB_GIT_COMMIT
    OUTPUT_STRIP_TRAILING_WHITESPACE
    ERROR_QUIET
)
if(NOT XCB_GIT_COMMIT)
    set(XCB_GIT_COMMIT "unknown")
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Release hanya sebagai default — jangan menimpa -DCMAKE_BUILD_TYPE dari CLI,
# kalau ditimpa maka ./setup.sh --debug dan ./build.sh --debug tidak berefek.
if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

# ============================================================
# LTO: satu keputusan, dipakai konsisten compile + link
# ============================================================
# musl (Alpine) gagal build dengan -flto + _FORTIFY_SOURCE bawaan:
#   "inlining failed in call to 'always_inline' 'vsnprintf'" -> lto-wrapper fatal.
# Deteksi di sini, bukan di setup.sh, supaya build via cmake manual ikut
# terlindungi.
execute_process(
    COMMAND ${CMAKE_CXX_COMPILER} -dumpmachine
    OUTPUT_VARIABLE MINER_TARGET_TRIPLE
    OUTPUT_STRIP_TRAILING_WHITESPACE
    ERROR_QUIET
)
if(MINER_TARGET_TRIPLE MATCHES "musl")
    message(STATUS "Target musl (${MINER_TARGET_TRIPLE}): LTO dimatikan")
    set(NO_LTO ON)
endif()

if(NO_LTO)
    set(MINER_LTO_FLAGS "")
else()
    set(MINER_LTO_FLAGS -flto)
endif()

# ============================================================
# RandomY library (dari submodule)
# ============================================================
add_subdirectory(external/RandomY EXCLUDE_FROM_ALL)

# Tambahkan include path RandomY
include_directories(external/RandomY/src)

# ============================================================
# RandomX V2 (ConnectCoin) — vendor dari connectcoincrypto/connectcoin
# (src/randomx). "V2" = program VM 384 instruksi, bukan RandomX standar.
# Simbol library di-prefix rxv2_ (prefix_symbols.sh) supaya tidak bentrok
# dengan RandomY yang mengekspor nama randomx_* yang sama.
# ============================================================
add_subdirectory(external/randomx-v2 EXCLUDE_FROM_ALL)

# ============================================================
# FTXUI - terminal TUI library (dashboard, dari submodule)
# ============================================================
set(FTXUI_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(FTXUI_BUILD_DOCS OFF CACHE BOOL "" FORCE)
set(FTXUI_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(FTXUI_BUILD_MODULES OFF CACHE BOOL "" FORCE)
set(FTXUI_ENABLE_INSTALL OFF CACHE BOOL "" FORCE)
set(FTXUI_QUIET ON CACHE BOOL "" FORCE)
add_subdirectory(external/FTXUI)

# ============================================================
# Cari dependency
# ============================================================
# Prefer -pthread over -lpthread: pada glibc >= 2.34 pthread sudah di libc dan
# CMAKE_THREAD_LIBS_INIT kosong, tapi musl/toolchain lain masih butuh flagnya.
set(THREADS_PREFER_PTHREAD_FLAG ON)
find_package(Threads REQUIRED)
find_package(OpenSSL REQUIRED)

# ============================================================
# Source files xcb
# ============================================================
set(MINER_SOURCES
    src/main.cpp
    src/StratumClient.cpp
    src/Miner.cpp
    src/ConnRpc.cpp
    src/ConnPool.cpp
    src/ConnMiner.cpp
    src/bloz/BlozJob.cpp
    src/bloz/BlozJson.cpp
    src/bloz/BlozMiner.cpp
    src/bloz/BlozPool.cpp
    src/bloz/BlozRun.cpp
    src/zcd/ZcdCommitment.cpp
    src/zcd/ZcdJob.cpp
    src/zcd/ZcdJson.cpp
    src/zcd/ZcdMiner.cpp
    src/zcd/ZcdPool.cpp
    src/zcd/ZcdRun.cpp
    src/zmr/ZmrCommitment.cpp
    src/zmr/ZmrJob.cpp
    src/zmr/ZmrJson.cpp
    src/zmr/ZmrMiner.cpp
    src/zmr/ZmrPool.cpp
    src/zmr/ZmrRun.cpp
    src/Hashing/RandomXV2.cpp
    src/ThpCollapse.cpp
    src/Config.cpp
    src/Log.cpp
    src/Stats.cpp
    src/Submitter.cpp
    src/Sha3_512.cpp
    src/Dashboard.cpp
)

set(MINER_HEADERS
    src/StratumClient.hpp
    src/Miner.hpp
    src/ConnRpc.hpp
    src/ConnPool.hpp
    src/ConnMiner.hpp
    src/bloz/BlozJob.hpp
    src/bloz/BlozJson.hpp
    src/bloz/BlozMiner.hpp
    src/bloz/BlozPool.hpp
    src/bloz/BlozRun.hpp
    src/zcd/ZcdCommitment.hpp
    src/zcd/ZcdJob.hpp
    src/zcd/ZcdJson.hpp
    src/zcd/ZcdMiner.hpp
    src/zcd/ZcdPool.hpp
    src/zcd/ZcdRun.hpp
    src/zmr/ZmrCommitment.hpp
    src/zmr/ZmrJob.hpp
    src/zmr/ZmrJson.hpp
    src/zmr/ZmrMiner.hpp
    src/zmr/ZmrPool.hpp
    src/zmr/ZmrRun.hpp
    src/Hashing/RandomXV2.hpp
    src/ThpCollapse.hpp
    src/Config.hpp
    src/JsonUtil.hpp
    src/SendAll.hpp
    src/Log.hpp
    src/LogSanitize.hpp
    src/Redact.hpp
    src/Stats.hpp
    src/Submitter.hpp
    src/Sha3_512.hpp
    src/Dashboard.hpp
)

# ============================================================
# Self-defense (opsional, OFF default): anti-debugging + scrub environment
# ============================================================
if(ENABLE_SELF_DEFENSE)
    list(APPEND MINER_SOURCES src/SelfDefense.cpp)
    list(APPEND MINER_HEADERS src/SelfDefense.hpp)
    message(STATUS "ENABLE_SELF_DEFENSE=ON: anti-debugging aktif")
endif()

# ============================================================
# Executable
# ============================================================
add_executable(xcb ${MINER_SOURCES} ${MINER_HEADERS})
# bionic (Android/Termux) lacks pthread_setaffinity_np below API 36. The shim
# header expands to nothing on other platforms (its body is #if __ANDROID__),
# so force-including it is a no-op for Linux builds.
target_compile_definitions(xcb PRIVATE _GNU_SOURCE)
target_compile_options(xcb PRIVATE -include ${CMAKE_CURRENT_SOURCE_DIR}/src/PlatformAffinity.hpp)
# Header src/*.hpp (Log.hpp, Redact.hpp, dst.) juga di-include dari
# subdirektori (src/bloz/, src/zcd/, src/Hashing/); quoted include hanya
# mencari relatif ke direktori file sumber, jadi -I src wajib eksplisit.
target_include_directories(xcb PRIVATE src)

if(BUILD_TESTING)
    add_test(NAME xcb-selftest COMMAND xcb --selftest)

    # json_escape() header-only: cukup satu TU tanpa link ke binary miner.
    add_executable(json-escape-test tests/json_escape_test.cpp)
    target_include_directories(json-escape-test PRIVATE src)
    add_test(NAME xcb-json-escape COMMAND json-escape-test)

    # Parser host:port / IPv6 yang dipakai --conn-pool dan CONN_POOL.
    add_executable(hostport-test tests/hostport_test.cpp)
    target_include_directories(hostport-test PRIVATE src)
    add_test(NAME xcb-hostport COMMAND hostport-test)

    # sendAll(): loop short-write untuk stream JSON newline-delimited.
    add_executable(send-all-test tests/send_all_test.cpp)
    target_include_directories(send-all-test PRIVATE src)
    target_link_libraries(send-all-test PRIVATE Threads::Threads)
    add_test(NAME xcb-send-all COMMAND send-all-test)

    # sanitizeForTerminal(): buang byte kontrol dari string pool sebelum printf.
    add_executable(log-sanitize-test tests/log_sanitize_test.cpp)
    target_include_directories(log-sanitize-test PRIVATE src)
    add_test(NAME xcb-log-sanitize COMMAND log-sanitize-test)

    # Presedensi file parsial + fallback (wallet/worker/threads/light).
    add_executable(config-merge-test tests/config_merge_test.cpp)
    target_include_directories(config-merge-test PRIVATE src)
    add_test(NAME xcb-config-merge COMMAND config-merge-test)

    # Normalisasi target pool ke 64 hex char (CatchThatRabbit mengirim 60).
    add_executable(target-norm-test tests/target_norm_test.cpp)
    target_include_directories(target-norm-test PRIVATE src)
    add_test(NAME xcb-target-norm COMMAND target-norm-test)

    # Config::parse/loadFile: env vs CLI invalid, backend kosong, fallback.
    # Config.cpp ditautkan langsung; rxv2::memNeed() distub di test.
    add_executable(config-parse-test tests/config_parse_test.cpp src/Config.cpp)
    target_include_directories(config-parse-test PRIVATE src)
    # Config.cpp memakai cpu_set_t/CPU_ZERO; di bionic itu butuh _GNU_SOURCE.
    # Di Linux flag ini sudah didefinisikan g++, jadi tidak mengubah apa pun.
    target_compile_definitions(config-parse-test PRIVATE _GNU_SOURCE)
    add_test(NAME xcb-config-parse COMMAND config-parse-test)

    # Backend BLOZ: parser job (blob 80 byte, target 8 byte LE, seed_hash 64
    # hex, algo rx/blockzero saja).
    add_executable(bloz-job-test
        tests/bloz_job_test.cpp
        src/bloz/BlozJob.cpp
        src/bloz/BlozJson.cpp)
    target_include_directories(bloz-job-test PRIVATE src)
    add_test(NAME bloz-job COMMAND bloz-job-test)

    # Backend ZCD: aturan share (commitment blake2b(blob||digest), limb 24..31)
    # dan parser job (blob 43 byte, target 8 byte LE).
    add_executable(zcd-commitment-test
        tests/zcd_commitment_test.cpp
        src/zcd/ZcdCommitment.cpp)
    target_include_directories(zcd-commitment-test PRIVATE src)
    target_link_libraries(zcd-commitment-test PRIVATE randomx_v2)
    add_test(NAME zcd-commitment COMMAND zcd-commitment-test)

    add_executable(zcd-job-test
        tests/zcd_job_test.cpp
        src/zcd/ZcdJob.cpp
        src/zcd/ZcdJson.cpp)
    target_include_directories(zcd-job-test PRIVATE src)
    add_test(NAME zcd-job COMMAND zcd-job-test)

    # Regresi temuan review PR #29: parser host/port, validasi algo & height.
    add_executable(zcd-review-test
        tests/zcd_review_test.cpp
        src/zcd/ZcdJob.cpp
        src/zcd/ZcdJson.cpp)
    target_include_directories(zcd-review-test PRIVATE src)
    add_test(NAME zcd-review COMMAND zcd-review-test)

    # Backend ZMR: aturan share (commitment blake2b(blob||digest), limb 24..31)
    # dan parser job (blob 140 byte, target 8 byte LE, nonce offset 108).
    add_executable(zmr-commitment-test
        tests/zmr_commitment_test.cpp
        src/zmr/ZmrCommitment.cpp)
    target_include_directories(zmr-commitment-test PRIVATE src)
    target_link_libraries(zmr-commitment-test PRIVATE randomx_v2)
    add_test(NAME zmr-commitment COMMAND zmr-commitment-test)

    add_executable(zmr-job-test
        tests/zmr_job_test.cpp
        src/zmr/ZmrJob.cpp
        src/zmr/ZmrJson.cpp)
    target_include_directories(zmr-job-test PRIVATE src)
    add_test(NAME zmr-job COMMAND zmr-job-test)

    # Vektor resmi rx/zecnero2 (tests/zmr_vectors_v2.json, 19 kasus) lewat
    # RandomX V2 + salt runtime "ZecneroRX\x01".
    add_executable(zmr-vectors-test
        tests/zmr_vectors_test.cpp
        src/Hashing/RandomXV2.cpp
        src/ThpCollapse.cpp
        src/zmr/ZmrCommitment.cpp
        src/zmr/ZmrJson.cpp)
    target_include_directories(zmr-vectors-test PRIVATE src)
    target_compile_definitions(zmr-vectors-test PRIVATE
        ZMR_VECTORS_PATH="${CMAKE_CURRENT_SOURCE_DIR}/tests/zmr_vectors_v2.json")
    target_link_libraries(zmr-vectors-test PRIVATE randomx_v2)
    add_test(NAME zmr-vectors COMMAND zmr-vectors-test)
endif()

# Runtime butuh libsyscache.so di direktori yang sama (RPATH $ORIGIN).
# Salin ke samping binary supaya tes langsung dari build/ jalan tanpa
# mengubah LD_LIBRARY_PATH; cmake --install tetap memasang keduanya di bin/.
add_custom_command(TARGET xcb POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            $<TARGET_FILE:randomx_v2> $<TARGET_FILE_DIR:xcb>
    COMMENT "Copy libsyscache.so ke samping xcb"
)

target_link_libraries(xcb
    PRIVATE
        randomx               # RandomY library (Core Coin XCB)
        randomx_v2            # RandomX V2 (ConnectCoin) — simbol rxv2_
        ftxui::ftxui          # FTXUI dashboard (TUI)
        Threads::Threads      # find_package(Threads) di atas — bukan -lpthread literal
        OpenSSL::SSL
        OpenSSL::Crypto
)

# Optimasi portabel per arsitektur CPU
# PORTABLE=ON menurunkan baseline x86 ke x86-64-v2 (tanpa AVX2) untuk binary yang
# didistribusikan ke host CPU tak diketahui (runner CI, node cloud pre-Haswell).
option(PORTABLE "Turunkan baseline x86 ke x86-64-v2 (tanpa AVX2)" OFF)

if(CMAKE_SYSTEM_PROCESSOR MATCHES "x86_64|AMD64")
    if(PORTABLE)
        set(MINER_ARCH_FLAGS -march=x86-64-v2)
    else()
        set(MINER_ARCH_FLAGS -march=x86-64-v3)
    endif()
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64|arm64")
    set(MINER_ARCH_FLAGS -march=armv8-a+crypto)
else()
    set(MINER_ARCH_FLAGS "")
endif()

# -O3 dan LTO hanya untuk build non-Debug — kalau tidak, --debug tetap
# menghasilkan binary teroptimasi penuh yang sulit di-debug.
target_compile_options(xcb PRIVATE
    ${MINER_ARCH_FLAGS}
    $<$<NOT:$<CONFIG:Debug>>:-O3>
    $<$<NOT:$<CONFIG:Debug>>:${MINER_LTO_FLAGS}>
)
# -s (strip) juga hanya non-Debug, supaya simbol debug tidak dibuang.
target_link_options(xcb PRIVATE
    $<$<NOT:$<CONFIG:Debug>>:${MINER_LTO_FLAGS}>
    $<$<NOT:$<CONFIG:Debug>>:-s>
)

# ============================================================
# Backend bloz, zcd, dan zmr ikut di biner xcb
# ============================================================
# Satu biner, lima algo (randomy, conn, bloz, zcd, zmr) seperti cpuminer:
# pemilihan backend lewat -a/--algo saat runtime. Sebelumnya bloz-miner dan
# zcd-miner adalah target terpisah dengan main() dan parser argv sendiri;
# sekarang entry point-nya ada di src/*/…Run.cpp dan hanya menambah ~190 KB
# pada biner 1 MB, tanpa library tambahan (semua memakai randomx_v2 yang sama).
#
# Konsekuensi build: artefak CI `xcb-2204` sekarang melayani kelima coin, jadi
# tidak ada lagi biner yang harus dipaketkan terpisah untuk BLOZ/ZCD/ZMR.

install(TARGETS xcb DESTINATION bin)
# libsyscache.so harus di direktori yang sama dengan xcb (RPATH $ORIGIN).
install(TARGETS randomx_v2 LIBRARY DESTINATION bin)
# Deploy: libsyscache.so diletakkan di samping biner.
set_target_properties(xcb PROPERTIES BUILD_RPATH "$ORIGIN" INSTALL_RPATH "$ORIGIN")

target_compile_definitions(xcb PRIVATE
    XCB_VERSION="${PROJECT_VERSION}"
    XCB_GIT_COMMIT="${XCB_GIT_COMMIT}"
)

if(ENABLE_SELF_DEFENSE)
    target_compile_definitions(xcb PRIVATE XCB_SELF_DEFENSE)
endif()
