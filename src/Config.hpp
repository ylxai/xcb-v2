#pragma once
#include <cstdint>
#include <set>
#include <string>
#include <vector>

struct PoolConfig {
    std::string host;
    uint16_t port = 8008;
    // Port ditulis eksplisit (host:port / port[N]=). Kalau false, port diisi
    // default per algo saat normalisasi: bloz 7170, zcd 17197, randomy 8008.
    bool portSet = false;
    // Pool datang dari -o (CLI), bukan dari file. Backend bloz/zcd memakai
    // pool ini lebih dulu: `xcb -a bloz -o host:port` harus menambang ke pool
    // yang disebut di CLI, bukan server[1] milik pool.cfg yang kebetulan ada.
    bool fromCli = false;
    std::string wallet;
    std::string worker = "worker";
    std::string password = "x";
};

struct MinerConfig {
    std::vector<PoolConfig> pools;
    // wallet= dari pool.cfg. Disimpan terpisah supaya file yang hanya berisi
    // wallet (tanpa server[N]) tetap berguna untuk pool yang dibuat -o.
    std::string wallet;
    int threads = 0;          // 0 = auto (CPU cores)
    bool useJIT = true;
    bool fullMem = true;
    bool hardAES = true;
    bool largePages = true;
#if defined(__ANDROID__)
    // Android/Termux (user build, tanpa root) tidak bisa hugepages eksplisit;
    // THP via MADV_COLLAPSE adalah satu-satunya jalan dan terukur +14% untuk
    // BLOZ, jadi default-nya aktif di sana.
    bool thpCollapse = true;
#else
    // Di Linux fleet memakai hugepages nyata; collapse hanya terjadi bila
    // alokasi hugepages gagal, dan hanya kalau user memintanya lewat
    // --thp=auto. Default mati supaya tidak ada perubahan perilaku.
    bool thpCollapse = false;
#endif
    // Auto = nilai di atas belum ditentukan user, jadi diisi dari hasil probe
    // host (RAM tersedia / hugepages bebas). Jadi false begitu ada nilai
    // eksplisit dari pool.cfg, env, atau CLI.
    bool fullMemAuto = true;
    bool largePagesAuto = true;
    bool reportHashrate = false;  // eth_submitHashrate every 60 s
    int pollMs = 1000;            // eth_getWork poll interval
    uint64_t benchmarkNonces = 0; // >0 => benchmark mode (no pool)
    bool selftest = false;        // run SHA3/keccak self test and exit
    std::string ui = "auto";      // auto | ftxui | ansi | log (display mode)
    // Backend PoW, dipilih lewat -a/--algo seperti cpuminer:
    //   randomy  RandomY (Core Coin XCB), pool stratum
    //   conn     ConnectCoin (RandomX V2), solo lewat RPC node
    //   bloz     Block Zero (RandomX v1), pool stratum dialek xmrig
    //   zcd      Zycord (RandomX V2 + commitment), pool stratum
    std::string algo = "randomy";
    // TLS pool bloz/zcd (backend punya pool stratum sendiri; jalur randomy
    // selalu plain TCP). poolTlsAuto = belum ditentukan user, jadi diisi dari
    // default per algo saat normalisasi: bloz plain, zcd TLS.
    bool poolTls = false;
    bool poolTlsAuto = true;
    // Parameter hanya untuk algo=conn.
    std::string connRpc = "http://127.0.0.1:48172";
    std::string connUser;
    std::string connPass;
    std::string connCookie = "~/.connectcoin/.cookie";
    std::string connAddress;  // alamat reward P2TR (5120<key>)
    // Pool rplant (opsional): algo rx/2b. Isi host untuk mode pool.
    std::string connPoolHost;
    int connPoolPort = 17194;
    bool connPoolTls = true;
    std::string connPoolWorker;  // label worker yang dikirim ke pool
    // Awal ruang nonce untuk algo=conn. Wajib berbeda per mesin saat beberapa
    // miner menambang solo ke node yang sama; tanpa ini semuanya menghitung
    // nonce 0.. dan menduplikasi pekerjaan.
    uint32_t nonceOffset = 0;
};

// Pool yang dipakai backend bloz/zcd. -o (CLI) menang atas isi pool.cfg,
// karena `xcb -a bloz -o host:port` harus menambang ke pool yang disebut di
// CLI; tanpa -o, pool pertama dari file/env yang dipakai.
inline const PoolConfig* backendPool(const MinerConfig& cfg) {
    if (cfg.pools.empty()) return nullptr;
    for (const auto& p : cfg.pools)
        if (p.fromCli) return &p;
    return &cfg.pools[0];
}

class Config {
public:
    static MinerConfig parse(int argc, char* argv[]);
    static MinerConfig loadFile(const std::string& path, bool* opened = nullptr,
                                bool* parsedAny = nullptr,
                                std::set<std::string>* keys = nullptr);
    // Muat rantai kandidat config: file pertama yang punya key backend menang,
    // semua file yang terbuka tanpa backend digabung sebagai partial. Dipisah
    // dari parse() supaya urutan kandidat bisa diuji tanpa path tetap.
    static MinerConfig loadChain(const std::vector<std::string>& candidates);
    // Isi fullMem/largePages dari kondisi host untuk field yang masih "auto".
    static void autoDetect(MinerConfig& cfg);
    // CPU yang benar-benar boleh dipakai proses ini (sched_getaffinity), bukan
    // semua CPU online. Di cpuset (cpuset / container CPU pinning)
    // _SC_NPROCESSORS_ONLN ikut menghitung CPU yang terlarang, sehingga
    // thread dibuat berlebih dan pinning-nya gagal dengan EINVAL.
    static std::vector<int> usableCpus();
    // Nama worker dari hostname mesin, dibersihkan agar aman dikirim ke pool
    // (huruf/angka/'-'/'_' saja, maks 32 char). Dipakai saat worker=auto,
    // supaya tiap devbox/VPS muncul dengan namanya sendiri di dashboard pool
    // tanpa perlu mengubah pool.cfg per mesin. Kembalikan "worker" bila
    // hostname tidak bisa dibaca atau tidak menyisakan karakter yang sah.
    static std::string hostWorkerName();
};
