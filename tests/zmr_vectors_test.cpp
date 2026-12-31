// Uji vektor resmi rx/zecnero2 (tests/zmr_vectors_v2.json, 19 kasus, 8 key).
//
// Tiap kasus: hash RandomX v2 dengan salt "ZecneroRX\x01" atas input (140 byte
// header atau string uji) harus sama dengan field "hash", dan commitment =
// blake2b-256(input || hash) harus sama dengan field "commitment".
// Context dibangun per key lalu dilepas sebelum key berikutnya supaya hanya
// satu cache LIGHT (256 MiB) hidup pada satu waktu.

#include <cstdint>
#include <cstdio>
#include <fstream>
#include <map>
#include <memory>
#include <sstream>
#include <string>
#include <vector>

#include "Hashing/RandomXV2.hpp"
#include "zmr/ZmrCommitment.hpp"
#include "zmr/ZmrJson.hpp"

namespace {

int g_fail = 0;

void check(const char* name, bool pass, const std::string& detail = "") {
    if (pass) {
        std::printf("  OK   %s\n", name);
    } else {
        std::printf("  FAIL %s %s\n", name, detail.c_str());
        g_fail++;
    }
}

int hexNib(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

bool unhex(const std::string& h, std::vector<uint8_t>& out) {
    if (h.size() % 2 != 0) return false;
    out.clear();
    out.reserve(h.size() / 2);
    for (size_t i = 0; i < h.size(); i += 2) {
        const int hi = hexNib(h[i]);
        const int lo = hexNib(h[i + 1]);
        if (hi < 0 || lo < 0) return false;
        out.push_back(static_cast<uint8_t>((hi << 4) | lo));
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

}  // namespace

int main() {
    std::printf("zmr-vectors\n");

    std::ifstream in(ZMR_VECTORS_PATH);
    if (!in) {
        std::printf("  FAIL tidak bisa buka %s\n", ZMR_VECTORS_PATH);
        return 1;
    }
    std::stringstream ss;
    ss << in.rdbuf();

    std::string perr;
    const zmr::Json doc = zmr::parseJson(ss.str(), &perr);
    const zmr::Json* cases = doc.get("cases");
    if (!doc.isObj() || !cases || !cases->isArr()) {
        std::printf("  FAIL JSON vektor tidak valid: %s\n", perr.c_str());
        return 1;
    }
    check("19 kasus vektor", cases->arr.size() == 19,
          "dapat " + std::to_string(cases->arr.size()));

    // Kelompokkan kasus per key supaya cache tidak diduplikasi.
    std::map<std::string, std::vector<const zmr::Json*>> byKey;
    for (const zmr::Json& c : cases->arr) {
        std::string key;
        if (!c.getStr("key", key)) {
            check("kasus punya key", false);
            continue;
        }
        byKey[key].push_back(&c);
    }

    static const uint8_t kSalt[] = {'Z', 'e', 'c', 'n', 'e', 'r', 'o', 'R', 'X', 0x01};
    static const uint8_t kEmpty = 0;

    for (const auto& kv : byKey) {
        std::vector<uint8_t> key;
        if (!unhex(kv.first, key)) {
            check("key hex", false, kv.first);
            continue;
        }
        rxv2::Context ctx(key.data(), key.size(), /*fast=*/false, /*largePages=*/false,
                          /*initThreads=*/1, /*v2=*/true, /*thp=*/false, kSalt, sizeof(kSalt));
        if (!ctx.ok()) {
            check("context siap", false, ctx.error());
            continue;
        }
        auto vm = ctx.createVM();
        if (!vm || !vm->ok()) {
            check("VM siap", false);
            continue;
        }

        for (const zmr::Json* c : kv.second) {
            std::string name, inputHex, wantHash, wantCommit;
            c->getStr("name", name);
            c->getStr("input", inputHex);
            c->getStr("hash", wantHash);
            c->getStr("commitment", wantCommit);

            std::vector<uint8_t> input;
            if (!unhex(inputHex, input)) {
                check(name.c_str(), false, "input bukan hex");
                continue;
            }

            uint8_t digest[zmr::DIGEST_SIZE];
            vm->hash(input.empty() ? &kEmpty : input.data(), input.size(), digest);
            const std::string gotHash = toHex(digest, sizeof(digest));
            check((name + " hash").c_str(), gotHash == wantHash, "got " + gotHash);

            uint8_t commit[zmr::COMMITMENT_SIZE];
            zmr::commitment(input.empty() ? &kEmpty : input.data(), input.size(), digest, commit);
            const std::string gotCommit = toHex(commit, sizeof(commit));
            check((name + " commitment").c_str(), gotCommit == wantCommit,
                  "got " + gotCommit);
        }
    }

    if (g_fail == 0) std::printf("SEMUA OK\n");
    else std::printf("%d GAGAL\n", g_fail);
    return g_fail == 0 ? 0 : 1;
}
