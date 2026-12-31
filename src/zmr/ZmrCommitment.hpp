#pragma once

#include <cstddef>
#include <cstdint>

// Aturan share Zecnero (RandomX v2, algo "rx/zecnero2").
//
// Kuantitas yang dibandingkan dengan target BUKAN digest RandomX, melainkan
// commitment: blake2b-256( PoWInput || PoWHash ). PoWInput adalah blob 140 byte
// header Zecnero yang dikirim pool (nonce miner 4 byte LE di offset 108),
// PoWHash adalah digest RandomX v2 dengan salt Zecnero atas blob itu.
//
// Dokumen acuan: docs.zecnero.org/docs/pool-operators/integration-spec dan
// docs/pool-operators/hashing. XMRig memfilter share pada limb 24..31 dari
// commitment, little-endian; perbandingannya "strictly below" (<), bukan <=.
namespace zmr {

constexpr size_t BLOB_SIZE = 140;
constexpr size_t DIGEST_SIZE = 32;
constexpr size_t COMMITMENT_SIZE = 32;
constexpr size_t NONCE_OFFSET = 108;  // header Zecnero: byte nonce miner
constexpr size_t NONCE_SIZE = 4;

// Commitment = blake2b-256(blob || digest). `blobLen` boleh lebih pendek dari
// BLOB_SIZE bila input diuji bukan blob job (mis. test vector).
void commitment(const uint8_t* blob, size_t blobLen, const uint8_t digest[DIGEST_SIZE],
                uint8_t out[COMMITMENT_SIZE]);

// Nilai yang dibandingkan dengan target: 8 byte di offset 24 dari commitment,
// dibaca sebagai uint64 little-endian (sama persis dengan
// `*reinterpret_cast<uint64_t*>(m_hash + 24)` di XMRig).
uint64_t shareValue(const uint8_t commitment[COMMITMENT_SIZE]);

// Terima share bila shareValue < target. Target 0 berarti "mustahil menang",
// jadi ditolak tanpa menghitung.
bool meetsTarget(const uint8_t commitment[COMMITMENT_SIZE], uint64_t target);

// Target yang ditampilkan XMRig: 2^64 / target (0 bila target 0).
double difficulty(uint64_t target);

}  // namespace zmr
