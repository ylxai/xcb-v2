#pragma once

#include <atomic>

#include "../Config.hpp"

// Integrasi backend Zecnero (ZMR) ke biner tunggal `xcb`.
//
// `-a zmr` memilih backend ini dan Config yang membaca wallet/pool/threads.
namespace zmr {

// Uji engine RandomX V2 + salt Zecnero + aturan commitment rx/zecnero2.
// Dipanggil dari `xcb --selftest`; true bila semua vektor cocok.
bool selftest();

// Jalankan miner sampai `running` menjadi false atau miner berhenti sendiri.
// Return code proses (0 = selesai normal).
int run(const ::MinerConfig& cfg, std::atomic<bool>& running);

}  // namespace zmr
