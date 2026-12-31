// Uji aturan share Zecnero tanpa jaringan dan tanpa RandomX dataset.
//
// Yang dibuktikan:
//  1. commitment = blake2b-256(blob || digest) — vektor dihitung terpisah
//     dengan Python hashlib.blake2b.
//  2. nilai share = 8 byte di offset 24, little-endian.
//  3. perbandingan ketat: value == target ditolak (XMRig memakai `<`).
//  4. nonce di offset 108 mengubah commitment.

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>

#include "zmr/ZmrCommitment.hpp"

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

std::string hex(const uint8_t* p, size_t n) {
    static const char hx[] = "0123456789abcdef";
    std::string s;
    for (size_t i = 0; i < n; i++) {
        s += hx[p[i] >> 4];
        s += hx[p[i] & 0x0f];
    }
    return s;
}

}  // namespace

int main() {
    std::printf("zmr-commitment\n");

    check("ukuran blob 140 byte", zmr::BLOB_SIZE == 140);
    check("nonce offset 108", zmr::NONCE_OFFSET == 108);

    // --- 1. Vektor blake2b, dihitung dengan Python:
    //     hashlib.blake2b(blob + digest, digest_size=32)
    uint8_t blob[zmr::BLOB_SIZE];
    for (size_t i = 0; i < sizeof(blob); i++) blob[i] = static_cast<uint8_t>(i * 7 + 1);
    uint8_t digest[zmr::DIGEST_SIZE];
    for (size_t i = 0; i < sizeof(digest); i++) digest[i] = static_cast<uint8_t>(i);

    uint8_t c[zmr::COMMITMENT_SIZE];
    zmr::commitment(blob, sizeof(blob), digest, c);
    const std::string want = "46157bea25c25e8fdc30e4fc5db6a2f06a634fefb65da6f21ca9cad83237b5be";
    const std::string got = hex(c, sizeof(c));
    check("commitment = blake2b256(blob||digest)", got == want, "got " + got);

    // --- 2. Nilai share = limb 24..31 LE.
    {
        uint64_t expect = 0;
        for (size_t i = 0; i < 8; i++) expect |= static_cast<uint64_t>(c[24 + i]) << (8 * i);
        check("shareValue = limb24_31 LE", zmr::shareValue(c) == expect);
    }

    // --- 3. Batas perbandingan: value == target harus ditolak.
    {
        const uint64_t v = zmr::shareValue(c);
        check("value == target ditolak", !zmr::meetsTarget(c, v), "target ==" + std::to_string(v));
        check("value + 1 diterima", v == UINT64_MAX || zmr::meetsTarget(c, v + 1));
        check("value - 1 ditolak", v == 0 || !zmr::meetsTarget(c, v - 1));
        check("target 0 ditolak", !zmr::meetsTarget(c, 0));
    }

    // --- 4. Nonce di offset 108 mengubah commitment.
    {
        uint8_t blob2[zmr::BLOB_SIZE];
        std::memcpy(blob2, blob, sizeof(blob2));
        for (size_t k = 0; k < zmr::NONCE_SIZE; k++)
            blob2[zmr::NONCE_OFFSET + k] = static_cast<uint8_t>(0xab >> (8 * k));
        uint8_t c2[zmr::COMMITMENT_SIZE];
        zmr::commitment(blob2, sizeof(blob2), digest, c2);
        check("nonce di offset 108 mengubah commitment", std::memcmp(c, c2, sizeof(c)) != 0);
    }

    if (g_fail == 0) std::printf("SEMUA OK\n");
    else std::printf("%d GAGAL\n", g_fail);
    return g_fail == 0 ? 0 : 1;
}
