#include <atomic>
#include <chrono>
#include <string>
#include <thread>

#include "../Hashing/RandomXV2.hpp"
#include "../Log.hpp"
#include "ZmrCommitment.hpp"
#include "ZmrMiner.hpp"
#include "ZmrRun.hpp"

// Backend Zecnero untuk biner tunggal `xcb` (`-a zmr`).
//
// Tidak ada parser argv di sini: wallet, pool, worker, thread, light, hugepages,
// dan nonce-offset semuanya datang dari Config (file / env / CLI). File ini
// hanya berisi selftest backend dan loop yang menjalankan miner.

namespace {

int hexNib(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

bool unhex(const char* s, uint8_t* out, size_t n) {
    for (size_t i = 0; i < n; i++) {
        const int hi = hexNib(s[2 * i]);
        const int lo = hexNib(s[2 * i + 1]);
        if (hi < 0 || lo < 0) return false;
        out[i] = static_cast<uint8_t>((hi << 4) | lo);
    }
    return true;
}

std::string toHex(const uint8_t* p, size_t n) {
    static const char hx[] = "0123456789abcdef";
    std::string s;
    s.reserve(n * 2);
    for (size_t i = 0; i < n; i++) {
        s += hx[p[i] >> 4];
        s += hx[p[i] & 0x0f];
    }
    return s;
}

bool runSelftest() {
    bool ok = true;

    // 1. Engine RandomX V2 + salt Zecnero terhadap vektor resmi
    //    randomx-vectors (vectors-v2.json, branch v2f/v2-vectors), kasus
    //    chain_height_1: key 32 byte, input 140 byte.
    //    Hash harus cocok; commitment = blake2b-256(input || hash) juga cocok.
    //    Salt referensi ("RandomX\x03") akan menghasilkan hash berbeda, jadi
    //    uji ini sekaligus membuktikan salt Zecnero benar-benar terpakai.
    {
        static const char kKeyHex[] =
            "d085a20629600cdc33434aba1a204bbcef5cc35b8d8f6a8afc75cb1248a943a5";
        static const char kInputHex[] =
            "04000000d085a20629600cdc33434aba1a204bbcef5cc35b8d8f6a8afc75cb1248a943a5"
            "14c54978be2283f44eb0998a2f6ef6460a284495d8f1ebf429e8c9a4815dde12"
            "09c862f73a6f7030da7670af943c383237e05beaa375585e58da2e770cb02922"
            "cbec366b0000101e0000000000000000000000000000000000000000000000000000000000000000";
        static const char kWantHash[] =
            "4a089c2937164e3415646ed789a4828358ab92686cba2fe727c223f0709344f5";
        static const char kWantCommit[] =
            "2de9d334cb540df54e2c393fd3629d8771bfd42f66775de45581d7cdd061cdd0";
        static const uint8_t kSalt[] = {'Z', 'e', 'c', 'n', 'e', 'r', 'o', 'R', 'X', 0x01};

        uint8_t key[32];
        uint8_t input[zmr::BLOB_SIZE];
        bool pass = unhex(kKeyHex, key, sizeof(key)) &&
                    unhex(kInputHex, input, sizeof(input));
        if (!pass) {
            lg::error("selftest", "zmr: vektor bukan hex / panjang salah");
            ok = false;
        } else {
            rxv2::Context ctx(key, sizeof(key), /*fast=*/false, /*largePages=*/false, 1,
                              /*v2=*/true, /*thp=*/false, kSalt, sizeof(kSalt));
            std::unique_ptr<rxv2::Context::VM> vm;
            if (ctx.ok()) vm = ctx.createVM();
            if (!ctx.ok() || !vm || !vm->ok()) {
                lg::error("selftest", "zmr: context/VM gagal: " + ctx.error());
                ok = false;
            } else {
                uint8_t digest[zmr::DIGEST_SIZE];
                vm->hash(input, sizeof(input), digest);
                const std::string gotHash = toHex(digest, sizeof(digest));
                const bool hashOk = gotHash == kWantHash;
                ok &= hashOk;
                lg::info("selftest", std::string("zmr hash rx/zecnero2 (vec chain_height_1): ") +
                                         (hashOk ? "OK" : ("FAIL got " + gotHash)));

                uint8_t commit[zmr::COMMITMENT_SIZE];
                zmr::commitment(input, sizeof(input), digest, commit);
                const std::string gotCommit = toHex(commit, sizeof(commit));
                const bool commitOk = gotCommit == kWantCommit;
                ok &= commitOk;
                lg::info("selftest", std::string("zmr commitment (vec chain_height_1): ") +
                                         (commitOk ? "OK" : ("FAIL got " + gotCommit)));

                // Nilai share = limb 24..31 LE, perbandingan ketat < target.
                uint64_t want = 0;
                for (size_t i = 0; i < 8; i++)
                    want |= static_cast<uint64_t>(commit[24 + i]) << (8 * i);
                const bool svOk = zmr::shareValue(commit) == want;
                const bool tgtOk = !zmr::meetsTarget(commit, 0) &&
                                   !zmr::meetsTarget(commit, want) &&
                                   (want == UINT64_MAX || zmr::meetsTarget(commit, want + 1));
                ok &= svOk && tgtOk;
                lg::info("selftest", std::string("zmr shareValue/meetsTarget: ") +
                                         (svOk && tgtOk ? "OK" : "FAIL"));
            }
        }
    }

    lg::info("selftest", ok ? "SEMUA OK" : "ADA YANG GAGAL");
    return ok;
}

}  // namespace

namespace zmr {

bool selftest() { return runSelftest(); }

int run(const ::MinerConfig& cfg, std::atomic<bool>& running) {
    const ::PoolConfig* src = backendPool(cfg);
    if (!src) {
        lg::error("sysd", "tidak ada pool: isi POOL=host:port atau -o host:port");
        return 1;
    }

    MinerConfig mc;
    mc.pool.host = src->host;
    mc.pool.port = src->port;
    mc.pool.tls = cfg.poolTls;
    mc.pool.login = src->wallet;
    mc.pool.worker = src->worker;
    mc.threads = cfg.threads;
    mc.fastMem = cfg.fullMem;
    mc.largePages = cfg.largePages;
    mc.thpCollapse = cfg.thpCollapse;
    mc.nonceOffset = cfg.nonceOffset;

    lg::info("sysd", "mulai: pool " + mc.pool.host + ":" +
                        std::to_string(mc.pool.port) + (mc.pool.tls ? " (tls)" : " (plain)") +
                        ", worker " + mc.pool.worker + ", threads " +
                        std::to_string(mc.threads) + (mc.fastMem ? ", FAST" : ", LIGHT"));

    Miner miner;
    std::string err;
    if (!miner.start(mc, err)) {
        lg::error("sysd", "start gagal: " + err);
        return 1;
    }

    uint64_t lastHashes = 0;
    auto lastTick = std::chrono::steady_clock::now();
    while (running.load(std::memory_order_relaxed) && miner.running()) {
        std::this_thread::sleep_for(std::chrono::milliseconds(500));
        const auto now = std::chrono::steady_clock::now();
        const auto dt =
            std::chrono::duration_cast<std::chrono::milliseconds>(now - lastTick).count();
        if (dt < 10000) continue;
        const uint64_t h = miner.hashes();
        const double rate = (static_cast<double>(h - lastHashes) * 1000.0) / static_cast<double>(dt);
        lastHashes = h;
        lastTick = now;
        lg::info("sysd", "HR " + std::to_string(static_cast<long long>(rate)) + " H/s | found " +
                            std::to_string(miner.found()));
    }

    lg::info("sysd", "berhenti…");
    miner.stop();
    lg::info("sysd", miner.finalSummary());
    return 0;
}

}  // namespace zmr
