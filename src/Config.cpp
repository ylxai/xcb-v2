#include "Config.hpp"
#include "Hashing/RandomXV2.hpp"
#include "ConfigMerge.hpp"
#include "HostPort.hpp"
#include "Redact.hpp"
#include <algorithm>
#include <cctype>
#include <cstring>
#include <fstream>
#include <iostream>
#include <pwd.h>
#include <sched.h>
#include <sstream>
#include <unistd.h>

// Ambang memori auto-detect dihitung dari parameter PoW yang sebenarnya
// dikompilasi, per algo — bukan angka yang disalin. randomx.h memberi
// RANDOMX_DATASET_ITEM_SIZE + randomx_dataset_item_count(), configuration.h
// memberi RANDOMX_ARGON_MEMORY (ukuran cache, dalam KiB) untuk RandomY;
// RandomX V2 melaporkan kebutuhannya lewat rxv2::memNeed().
#include <configuration.h>
#include <randomx.h>

// CPU yang boleh dipakai proses ini. sched_getaffinity menghormati cpuset
// (cpuset, container CPU manager, taskset), sementara
// _SC_NPROCESSORS_ONLN tidak — memakai yang kedua berarti membuat thread untuk
// CPU yang tidak boleh disentuh dan pin-nya gagal EINVAL.
std::vector<int> Config::usableCpus() {
    std::vector<int> cpus;
    cpu_set_t set;
    CPU_ZERO(&set);
    if (sched_getaffinity(0, sizeof(set), &set) == 0) {
        for (int i = 0; i < CPU_SETSIZE; i++)
            if (CPU_ISSET(i, &set)) cpus.push_back(i);
    }
    if (cpus.empty()) {
        // Fallback: kernel tanpa sched_getaffinity yang bisa dibaca.
        long n = sysconf(_SC_NPROCESSORS_ONLN);
        if (n < 1) n = 1;
        // CPU_SET() menulis ke cpu_set_t berukuran CPU_SETSIZE; index di atas
        // itu akan merusak stack. Clamp supaya fallback tetap aman.
        for (long i = 0; i < n && i < CPU_SETSIZE; i++) cpus.push_back(static_cast<int>(i));
    }
    return cpus;
}

#if defined(__ANDROID__)
// Kuota CPU cgroup proses ini dalam core (ceil(quota/period)); 0 = tidak
// diketahui. sched_getaffinity() di atas melaporkan CPU yang boleh dipakai,
// tetapi cpu.max di Android bisa jauh lebih kecil (emulator: 20 vCPU dengan
// kuota 6 core) dan thread berlebih hanya menambah throttling. Path cgroup
// dibaca dari /proc/self/cgroup karena berbeda per proses.
static long readLong(const char* path);  // didefinisikan di bawah

static int androidCpuQuota() {
    std::ifstream cg("/proc/self/cgroup");
    if (!cg.is_open()) return 0;
    std::string line;
    while (std::getline(cg, line)) {
        // cgroup v2: "0::/path" -> /sys/fs/cgroup<path>/cpu.max ("quota period").
        if (line.rfind("0::", 0) == 0) {
            const std::string rel = line.substr(3);
            // Di Android, /sys/fs/cgroup di-mount di cgroup root proses (cgroup
            // namespace), jadi cpu.max ada di root mount — bukan di
            // <mount><path> seperti di host biasa. Coba keduanya.
            std::ifstream f("/sys/fs/cgroup" + rel + "/cpu.max");
            if (!f.is_open()) f.open("/sys/fs/cgroup/cpu.max");
            // cpu.max tidak ada = controller cpu bukan di hierarki v2 ini;
            // lanjut cari baris v1 di bawah.
            if (!f.is_open()) continue;
            std::string quota;
            long period = 0;
            if (!(f >> quota >> period) || period <= 0) return 0;
            if (quota == "max") return 0;
            long long q = 0;
            try {
                q = std::stoll(quota);
            } catch (...) {
                return 0;
            }
            if (q <= 0) return 0;
            return static_cast<int>((q + period - 1) / period);
        }
        // cgroup v1: "N:cpu,cpuacct:/path". Cocokkan token controller persis,
        // supaya "cpuset" tidak dianggap "cpu".
        const auto c1 = line.find(':');
        if (c1 == std::string::npos) continue;
        const auto c2 = line.find(':', c1 + 1);
        if (c2 == std::string::npos) continue;
        const std::string ctrls = "," + line.substr(c1 + 1, c2 - c1 - 1) + ",";
        if (ctrls.find(",cpu,") == std::string::npos) continue;
        const std::string dir = line.substr(c2 + 1);
        // Android me-mount cpu dan cpuacct terpisah di sebagian kernel.
        const char* bases[] = {"/sys/fs/cgroup/cpu", "/sys/fs/cgroup/cpu,cpuacct"};
        for (const char* b : bases) {
            const std::string base = std::string(b) + dir;
            const long q = readLong((base + "/cpu.cfs_quota_us").c_str());
            const long p = readLong((base + "/cpu.cfs_period_us").c_str());
            if (q > 0 && p > 0) return static_cast<int>((q + p - 1) / p);
        }
        return 0;
    }
    return 0;
}

// Turunkan jumlah thread default ke kuota cgroup; log hanya saat menurunkan.
static int clampThreadsToQuota(int threads) {
    const int quota = androidCpuQuota();
    if (quota <= 0 || quota >= threads) return threads;
    std::cout << "[Config] threads=" << quota << " (kuota cgroup " << quota
              << " core lebih kecil dari " << threads << " CPU yang terlihat)" << std::endl;
    return quota;
}
#endif

// Nama worker dari hostname. Pool ETHPROXY memakai worker sebagai label bebas,
// tapi ia ikut dalam string login "wallet.worker" — karakter aneh (titik,
// spasi, kutip) bisa merusak pemisahan itu atau JSON-nya, jadi dibersihkan
// ketat: huruf/angka/'-'/'_' dipertahankan, sisanya jadi '-'.
std::string Config::hostWorkerName() {
    char buf[256];
    if (gethostname(buf, sizeof(buf)) != 0) return "worker";
    buf[sizeof(buf) - 1] = '\0';

    std::string h(buf);
    // Hanya bagian pertama FQDN: "mesin.domain.tld" -> "mesin". Titik juga
    // pemisah wallet.worker, jadi tidak boleh ikut.
    auto dot = h.find('.');
    if (dot != std::string::npos) h = h.substr(0, dot);

    std::string out;
    for (char c : h) {
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
            c == '-' || c == '_')
            out += c;
        else if (!out.empty() && out.back() != '-')
            out += '-';
        if (out.size() >= 32) break;  // pool umumnya membatasi panjang worker
    }
    while (!out.empty() && out.back() == '-') out.pop_back();

    return out.empty() ? "worker" : out;
}

static std::string expandHome(const std::string& path) {
    if (path.empty() || path[0] != '~') return path;
    const char* home = getenv("HOME");
    if (!home) {
        // UID tanpa entry passwd (container, user namespace) membuat getpwuid
        // mengembalikan null. Kembalikan path apa adanya: pemanggil akan
        // gagal membuka file dan melaporkannya, bukan crash.
        const passwd* pw = getpwuid(getuid());
        if (pw) home = pw->pw_dir;
    }
    if (!home || !home[0]) return path;
    return std::string(home) + path.substr(1);
}

// ------------------------------------------------------------
// Parsing angka yang tidak boleh mematikan proses.
// std::stoi/std::stoul/std::stoull melempar std::invalid_argument untuk input
// bukan angka dan std::out_of_range untuk yang kelewat besar. Nilai-nilai ini
// datang dari env & argv (THREADS=abc, -t x, POLL_MS=…), jadi input salah harus
// jadi peringatan + nilai default, bukan std::terminate.
// ------------------------------------------------------------
static bool parseLong(const std::string& s, long long& out) {
    if (s.empty()) return false;
    try {
        size_t pos = 0;
        long long v = std::stoll(s, &pos);
        if (pos != s.size()) return false;  // ada sisa karakter: "12abc"
        out = v;
        return true;
    } catch (const std::exception&) {
        return false;
    }
}

// Angka wajar (thread, port, poll interval). Di luar [min,max] -> fallback.
static long long numOr(const std::string& s, long long fallback, long long min, long long max,
                       const char* what) {
    long long v = 0;
    if (!parseLong(s, v)) {
        std::cerr << "[Config] " << what << " bukan angka ('" << s << "'), pakai " << fallback
                  << std::endl;
        return fallback;
    }
    if (v < min || v > max) {
        std::cerr << "[Config] " << what << "=" << v << " di luar rentang [" << min << ".." << max
                  << "], pakai " << fallback << std::endl;
        return fallback;
    }
    return v;
}

// Boolean dari config/env. Nilai tak dikenal tidak boleh berarti "false":
// `tls=treu` pada zcd akan mematikan TLS tanpa peringatan dan login wallet
// terkirim plaintext. Salah tulis harus berhenti, bukan menebak.
static bool boolOrDie(const std::string& v, const char* what) {
    if (v == "1" || v == "true" || v == "yes" || v == "on") return true;
    if (v == "0" || v == "false" || v == "no" || v == "off") return false;
    std::cerr << "[Config] " << what << ": nilai tidak dikenal '" << v
              << "' (pakai true/false, 1/0, yes/no, on/off)" << std::endl;
    exit(1);
}

// "host[:port]" -> host + port, dipakai bersama oleh --conn-pool dan
// CONN_POOL. Aturan parsing ada di HostPort.hpp supaya bisa diuji ctest.
static void parseHostPort(const std::string& v, std::string& host, int& port, int defaultPort,
                          const char* what) {
    // Nilai invalid tidak boleh menghapus host/port yang sudah valid dari
    // env atau file (mis. CONN_POOL=host:port lalu --conn-pool :17194).
    if (!applyHostPort(v, host, port, defaultPort))
        std::cerr << "[Config] " << what << " tidak valid ('" << v << "'), diabaikan" << std::endl;
}

MinerConfig Config::loadFile(const std::string& path, bool* opened, bool* parsedAny,
                             std::set<std::string>* keys) {
    MinerConfig cfg;
    if (opened) *opened = false;
    if (parsedAny) *parsedAny = false;
    if (keys) keys->clear();
    std::string expanded = expandHome(path);
    std::ifstream file(expanded);
    if (!file.is_open()) {
        std::cerr << "[Config] Cannot open: " << expanded << std::endl;
        return cfg;
    }
    if (opened) *opened = true;
    
    std::cout << "[Config] Loading: " << expanded << std::endl;
    PoolConfig pool;
    std::string line;
    
    while (std::getline(file, line)) {
        // Strip comments
        auto hash = line.find('#');
        if (hash != std::string::npos) line = line.substr(0, hash);
        
        // Trim whitespace
        auto start = line.find_first_not_of(" \t\r");
        if (start == std::string::npos) continue;
        auto end = line.find_last_not_of(" \t\r");
        line = line.substr(start, end - start + 1);
        
        auto eq = line.find('=');
        if (eq == std::string::npos) continue;
        
        std::string key = line.substr(0, eq);
        std::string val = line.substr(eq + 1);
        
        // Remove surrounding quotes
        if (val.size() >= 2 && val.front() == '"' && val.back() == '"')
            val = val.substr(1, val.size() - 2);

        // Catat key yang benar-benar muncul di file. Fallback butuh ini untuk
        // membedakan "file tidak menyinggung field ini" dari "file menulis
        // nilai default", dan untuk tahu apakah file hanya berisi key tuning
        // (threads/worker/light): file seperti itu belum punya backend.
        std::string normKey = key;
        if (key.compare(0, 6, "server") == 0 && key.back() == ']') normKey = "server";
        else if (key.compare(0, 4, "port") == 0 && key.back() == ']') normKey = "port";
        // Catat key yang benar-benar di-set. Nilai kosong (placeholder
        // `wallet=`, `threads=`, `conn_cookie=`, ...) tidak dicatat: overlay
        // tidak boleh menganggapnya sebagai override eksplisit.
        if (keys && !val.empty()) keys->insert(normKey);

        // port[N] sendirian bukan backend: tanpa server[N] tidak ada pool.
        // Nilai kosong (server[1]=, algo=, conn_rpc=, conn_address=) juga
        // berarti "tidak di-set", bukan backend yang valid.
        if (!val.empty() && isBackendKey(normKey) && parsedAny) *parsedAny = true;

        if (key == "wallet") {
            // Pool config uses single wallet for all servers
            cfg.wallet = val;
            if (cfg.pools.empty()) {
                pool.wallet = val;
            } else {
                for (auto& p : cfg.pools) p.wallet = val;
            }
        } else if (key == "worker") {
            if (!val.empty()) {
                pool.worker = val;
                // Jalur CONN menyimpan worker di luar PoolConfig, dan file
                // CONN-only tidak pernah push pool. Simpan juga di sini supaya
                // worker=dev1 / worker=auto berlaku untuk pool CONN.
                cfg.connPoolWorker = val;
            }
        } else if (key.compare(0, 6, "server") == 0 && key.back() == ']') {
            // server[N]=host — push previous pool if exists
            if (!pool.host.empty()) {
                cfg.pools.push_back(pool);
                pool = PoolConfig();
                // Apply shared wallet/worker across all pools
                if (!cfg.pools.empty()) {
                    pool.wallet = cfg.pools[0].wallet;
                    pool.worker = cfg.pools[0].worker;
                }
            }
            pool.host = val;
        } else if (key.compare(0, 4, "port") == 0 && key.back() == ']') {
            pool.port = static_cast<uint16_t>(numOr(val, 8008, 1, 65535, "port"));
            pool.portSet = true;
        } else if (key == "threads") {
            cfg.threads = static_cast<int>(numOr(val, 0, 0, 4096, "threads"));
        } else if (key == "no_jit") {
            cfg.useJIT = (val != "true" && val != "1" && val != "yes");
        } else if (key == "light") {
            cfg.fullMem = (val == "false" || val == "0" || val == "no");
            cfg.fullMemAuto = false;
        } else if (key == "no_aes") {
            cfg.hardAES = (val != "true" && val != "1" && val != "yes");
        } else if (key == "algo") {
            if (!val.empty()) cfg.algo = val;
        } else if (key == "tls") {
            // Hanya untuk pool bloz/zcd; jalur randomy selalu plain.
            cfg.poolTls = boolOrDie(val, "tls");
            cfg.poolTlsAuto = false;
        } else if (key == "plain") {
            cfg.poolTls = !boolOrDie(val, "plain");
            cfg.poolTlsAuto = false;
        } else if (key == "conn_rpc") {
            if (!val.empty()) cfg.connRpc = val;
        } else if (key == "conn_cookie") {
            if (!val.empty()) cfg.connCookie = val;
        } else if (key == "conn_address") {
            if (!val.empty()) cfg.connAddress = val;
        } else if (key == "conn_nonce_offset") {
            cfg.nonceOffset = static_cast<uint32_t>(
                numOr(val, 0, 0, 4294967295LL, "conn_nonce_offset"));
        }
    }
    
    // Push last pool
    if (!pool.host.empty()) {
        cfg.pools.push_back(pool);
    }
    // Wallet/worker bisa ditulis setelah server[N] di file — propagasikan ke
    // semua pool yang sudah terlanjur di-push supaya tidak ada yang kosong.
    {
        std::string lastWallet, lastWorker;
        for (auto& p : cfg.pools) {
            if (!p.wallet.empty()) lastWallet = p.wallet;
            if (!p.worker.empty()) lastWorker = p.worker;
        }
        for (auto& p : cfg.pools) {
            if (p.wallet.empty()) p.wallet = lastWallet;
            if (p.worker.empty() || p.worker == "worker") {
                if (!lastWorker.empty()) p.worker = lastWorker;
            }
        }
    }

    // port[N] tanpa server[N] tidak membentuk pool. Jangan biarkan file
    // seperti itu dianggap backend; beri tahu juga supaya nilainya tidak
    // hilang diam-diam.
    if (keys && keys->count("port") && !keys->count("server")) {
        std::cerr << "[Config] " << path << ": port[N] tanpa server[N] diabaikan" << std::endl;
    }
    
    return cfg;
}

MinerConfig Config::loadChain(const std::vector<std::string>& candidates) {
    std::vector<FilePartial> partials;
    MinerConfig last;
    bool haveBackend = false;
    MinerConfig cfg;
    for (const auto& path : candidates) {
        bool opened = false;
        bool parsed = false;
        std::set<std::string> keys;
        MinerConfig cand = loadFile(path, &opened, &parsed, &keys);
        last = cand;
        if (parsed) {
            cfg = cand;
            applyPartials(cfg, partials);
            haveBackend = true;
            break;
        }
        // Semua file yang terbuka ikut dipertahankan: file lokal kosong
        // tidak boleh menyembunyikan tuning dari /etc atau ~/xcb.
        if (opened && !keys.empty()) partials.push_back({cand, keys});
    }
    if (!haveBackend) {
        if (!partials.empty()) {
            cfg = partials.back().cfg;
            partials.pop_back();
            applyPartials(cfg, partials);
        } else {
            cfg = last;
        }
    }
    return cfg;
}

// Alias algo -> nama kanonik. String kosong = algo tidak dikenal.
// Dipakai sebelum validasi pool: `-a connectcoin` harus lolos sebagai conn
// (solo RPC, tanpa pool), bukan ditolak "No pool configured" karena namanya
// belum dinormalisasi.
static std::string canonicalAlgo(const std::string& in) {
    std::string a = in;
    for (auto& c : a) c = static_cast<char>(tolower(static_cast<unsigned char>(c)));
    if (a == "randomy" || a == "randomx") return "randomy";
    if (a == "conn" || a == "connectcoin" || a == "randomx-v2" || a == "randomxv2") return "conn";
    if (a == "bloz" || a == "blockzero" || a == "rx/blockzero" || a == "rx-blockzero")
        return "bloz";
    if (a == "zcd" || a == "zycord") return "zcd";
    return "";
}

MinerConfig Config::parse(int argc, char* argv[]) {
    MinerConfig cfg;
    
    // 1. Try environment variables first (env/systemd friendly)
    const char* envWallet = getenv("WALLET");
    const char* envPool = getenv("POOL");
    const char* envWorker = getenv("WORKER");
    const char* envThreads = getenv("THREADS");
    const char* envFullMem = getenv("FULL_MEM");
    const char* envLargePages = getenv("LARGE_PAGES");
    const char* envReportHr = getenv("REPORT_HASHRATE");
    const char* envPollMs = getenv("POLL_MS");
    const char* envBench = getenv("BENCHMARK");
    const char* envAlgo = getenv("ALGO");
    const char* envPoolTls = getenv("POOL_TLS");
    const char* envPoolPlain = getenv("POOL_PLAIN");
    const char* envConnRpc = getenv("CONN_RPC");
    const char* envConnUser = getenv("CONN_USER");
    const char* envConnPass = getenv("CONN_PASS");
    const char* envConnCookie = getenv("CONN_COOKIE");
    const char* envConnAddress = getenv("CONN_ADDRESS");
    const char* envConnPool = getenv("CONN_POOL");
    const char* envNonceOffset = getenv("CONN_NONCE_OFFSET");

    // Env feature flags, applied in both the env-pool and file-pool paths.
    auto applyEnvFlags = [&]() {
        if (envFullMem && envFullMem[0] != '\0') {
            std::string fm = envFullMem;
            cfg.fullMem = (fm != "0" && fm != "false" && fm != "no");
            cfg.fullMemAuto = false;
        }
        if (envLargePages && envLargePages[0] != '\0') {
            std::string lp = envLargePages;
            cfg.largePages = (lp != "0" && lp != "false" && lp != "no");
            cfg.largePagesAuto = false;
        }
        if (envReportHr && envReportHr[0] != '\0') {
            std::string rh = envReportHr;
            cfg.reportHashrate = (rh != "0" && rh != "false" && rh != "no");
        }
        if (envPollMs && envPollMs[0] != '\0')
            cfg.pollMs = static_cast<int>(numOr(envPollMs, 1000, 200, 600000, "POLL_MS"));
        if (envBench && envBench[0] != '\0')
            cfg.benchmarkNonces =
                static_cast<uint64_t>(numOr(envBench, 0, 0, 1000000000LL, "BENCHMARK"));
        if (envAlgo && envAlgo[0] != '\0') cfg.algo = envAlgo;
        if (envPoolTls && envPoolTls[0] != '\0') {
            cfg.poolTls = boolOrDie(envPoolTls, "POOL_TLS");
            cfg.poolTlsAuto = false;
        }
        if (envPoolPlain && envPoolPlain[0] != '\0') {
            cfg.poolTls = !boolOrDie(envPoolPlain, "POOL_PLAIN");
            cfg.poolTlsAuto = false;
        }
        if (envConnRpc && envConnRpc[0] != '\0') cfg.connRpc = envConnRpc;
        if (envConnUser && envConnUser[0] != '\0') cfg.connUser = envConnUser;
        if (envConnPass && envConnPass[0] != '\0') cfg.connPass = envConnPass;
        if (envConnCookie && envConnCookie[0] != '\0') cfg.connCookie = envConnCookie;
        if (envConnAddress && envConnAddress[0] != '\0') {
            // CONN_ADDRESS lebih spesifik daripada WALLET: kalau keduanya
            // di-set, yang khusus CONN menang.
            cfg.connAddress = envConnAddress;
        } else if (envWallet && envWallet[0] != '\0') {
            // WALLET hanya fallback. Berlaku juga di jalur CONN, yang tidak
            // punya POOL; sebelumnya ketiganya hanya dibaca di cabang env POOL,
            // jadi unit systemd harus menulis -u/--worker/-t di ExecStart.
            cfg.connAddress = envWallet;
            // Sama seperti -u: "alamat.worker" -> alamat, suffix jadi worker.
            // Env > file: suffix ini menimpa worker= dari pool.cfg. WORKER
            // eksplisit tetap menang karena diterapkan setelah blok ini.
            const auto dot = cfg.connAddress.find('.');
            if (dot != std::string::npos) {
                if (dot + 1 < cfg.connAddress.size())
                    cfg.connPoolWorker = cfg.connAddress.substr(dot + 1);
                cfg.connAddress.resize(dot);
            }
        }
        if (envConnPool && envConnPool[0] != '\0')
            parseHostPort(envConnPool, cfg.connPoolHost, cfg.connPoolPort, 17194,
                          "CONN_POOL port");
        if (envWorker && envWorker[0] != '\0') cfg.connPoolWorker = envWorker;
        if (envThreads && envThreads[0] != '\0')
            cfg.threads = static_cast<int>(numOr(envThreads, 0, 0, 4096, "THREADS"));
        if (envNonceOffset && envNonceOffset[0] != '\0')
            cfg.nonceOffset = static_cast<uint32_t>(
                numOr(envNonceOffset, 0, 0, 4294967295LL, "CONN_NONCE_OFFSET"));
    };

    if (envWallet && envPool) {
        PoolConfig p;
        // Parser yang sama dengan --conn-pool: menangani [v6]:port dan literal
        // IPv6 tanpa port. Split naif di ':' membuat POOL=[::1]:17197 menjadi
        // host "[" dan port 8008.
        int port = 8008;
        bool portGiven = false;
        if (!applyHostPort(envPool, p.host, port, 8008, &portGiven)) {
            std::cerr << "[Config] POOL tidak valid ('" << envPool << "')" << std::endl;
            exit(1);
        }
        p.port = static_cast<uint16_t>(port);
        p.portSet = portGiven;
        p.wallet = envWallet;
        p.worker = envWorker ? envWorker : "worker";
        cfg.pools.push_back(p);
        if (envThreads && envThreads[0] != '\0')
            cfg.threads = static_cast<int>(numOr(envThreads, 0, 0, 4096, "THREADS"));
        // Default threads = CPU yang boleh dipakai (sama seperti jalur file/CLI)
        if (cfg.threads <= 0) {
            cfg.threads = std::max(1, static_cast<int>(usableCpus().size()));
#if defined(__ANDROID__)
            cfg.threads = clampThreadsToQuota(cfg.threads);
#endif
        }
        applyEnvFlags();
        std::cout << "[Config] Using env: POOL=" << envPool
                  << " WALLET=" << xcb::redactWallet(envWallet) << std::endl;
    } else {
        // 2. Try loading pool.cfg (skipped when env WALLET+POOL are set)
        // Kandidat pertama yang punya key backend menang. Semua file yang
        // terbuka tetapi belum punya backend disimpan sebagai partial dan
        // ditimpakan ke kandidat backend sesuai prioritas (lokal > /etc >
        // ~/xcb). File lokal yang kosong tidak boleh menyembunyikan tuning
        // atau wallet dari file berikutnya.
        cfg = loadChain({"pool.cfg", "/etc/syscache/pool.cfg", "~/xcb/pool.cfg"});
        
        // 3. Apply env overrides on top of the file (precedence: file < env < CLI).
        applyEnvFlags();
    }
    
    // 4. Parse CLI args (override file & env). Always runs, even with env
    //    pools, so flags like --selftest/--benchmark/-t/--light still work
    //    (e.g. when WALLET/POOL come from environment).
    bool cliWorkerSet = false;  // --worker eksplisit menang atas suffix -u
    std::string cliWallet;      // -u, diterapkan setelah semua pool terkumpul
    std::string cliWorkerSuffix;  // suffix .worker dari -u
    for (int i = 1; i < argc; i++) {
        std::string arg = argv[i];
        
        if (arg == "-o" && i + 1 < argc) {
            // pool:port format, termasuk [v6]:port.
            PoolConfig p;
            const std::string s = argv[++i];
            int port = 8008;
            bool portGiven = false;
            if (!applyHostPort(s, p.host, port, 8008, &portGiven)) {
                std::cerr << "[Config] -o tidak valid ('" << s << "')" << std::endl;
                exit(1);
            }
            p.port = static_cast<uint16_t>(port);
            p.portSet = portGiven;
            p.fromCli = true;
            cfg.pools.push_back(p);
            
        } else if (arg == "-u" && i + 1 < argc) {
            std::string s = argv[++i];
            // Alamat reward CONN juga diambil dari -u: untuk algo conn tidak
            // ada pool, jadi cfg.pools kosong dan nilai ini tidak akan
            // tersimpan di PoolConfig.
            cfg.connAddress = s;
            cliWallet = s;
            auto dot = s.find('.');
            if (dot != std::string::npos) {
                // wallet.worker format
                cfg.connAddress = s.substr(0, dot);
                cliWallet = s.substr(0, dot);
                // Jalur CONN tidak punya PoolConfig, jadi suffix harus
                // disimpan sendiri; kalau tidak, worker jatuh ke default "xcb".
                // CLI > env: suffix -u menimpa WORKER dari env, tetapi
                // --worker eksplisit tetap yang tertinggi.
                if (!cliWorkerSet && dot + 1 < s.size()) {
                    cfg.connPoolWorker = s.substr(dot + 1);
                    cliWorkerSuffix = s.substr(dot + 1);
                }
                for (auto& p : cfg.pools) {
                    p.wallet = s.substr(0, dot);
                    p.worker = s.substr(dot + 1);
                }
            } else {
                for (auto& p : cfg.pools) p.wallet = s;
            }
            
        } else if (arg == "-p" && i + 1 < argc) {
            for (auto& p : cfg.pools) p.password = argv[++i];
            
        } else if (arg == "-t" && i + 1 < argc) {
            cfg.threads = static_cast<int>(numOr(argv[++i], 0, 0, 4096, "-t"));
            
        } else if (arg == "--light") {
            cfg.fullMem = false;
            cfg.fullMemAuto = false;

        } else if (arg == "--full-mem") {
            cfg.fullMem = true;
            cfg.fullMemAuto = false;

        } else if (arg == "--large-pages") {
            cfg.largePages = true;
            cfg.largePagesAuto = false;

        } else if (arg == "--no-large-pages") {
            cfg.largePages = false;
            cfg.largePagesAuto = false;

        } else if (arg == "--no-jit") {
            cfg.useJIT = false;

        } else if (arg == "--tls") {
            cfg.poolTls = true;
            cfg.poolTlsAuto = false;

        } else if (arg == "--plain") {
            cfg.poolTls = false;
            cfg.poolTlsAuto = false;

        } else if ((arg == "-a" || arg == "--algo") && i + 1 < argc) {
            cfg.algo = argv[++i];

        } else if (arg.compare(0, 7, "--algo=") == 0) {
            cfg.algo = arg.substr(7);

        } else if (arg == "--conn-rpc" && i + 1 < argc) {
            cfg.connRpc = argv[++i];

        } else if (arg == "--conn-user" && i + 1 < argc) {
            cfg.connUser = argv[++i];

        } else if (arg == "--conn-pass" && i + 1 < argc) {
            cfg.connPass = argv[++i];

        } else if (arg == "--conn-cookie" && i + 1 < argc) {
            cfg.connCookie = argv[++i];

        } else if ((arg == "--address" || arg == "--conn-address") && i + 1 < argc) {
            cfg.connAddress = argv[++i];

        } else if (arg == "--conn-pool" && i + 1 < argc) {
            parseHostPort(argv[++i], cfg.connPoolHost, cfg.connPoolPort, 17194,
                          "--conn-pool port");

        } else if (arg == "--conn-pool-plain") {
            cfg.connPoolTls = false;

        } else if (arg == "--nonce-offset" && i + 1 < argc) {
            cfg.nonceOffset = static_cast<uint32_t>(
                numOr(argv[++i], 0, 0, 4294967295LL, "--nonce-offset"));

        } else if (arg == "--worker" && i + 1 < argc) {
            cfg.connPoolWorker = argv[++i];
            cliWorkerSet = true;

        } else if (arg == "-R" || arg == "--report-hashrate") {
            cfg.reportHashrate = true;
            
        } else if (arg == "--selftest") {
            cfg.selftest = true;
            
        } else if (arg == "--benchmark" && i + 1 < argc) {
            cfg.benchmarkNonces =
                static_cast<uint64_t>(numOr(argv[++i], 0, 0, 1000000000LL, "--benchmark"));
            
        } else if (arg.compare(0, 5, "--ui=") == 0) {
            cfg.ui = arg.substr(5);
            
        } else if (arg == "--ui" && i + 1 < argc) {
            cfg.ui = argv[++i];
            
        } else if (arg == "--help" || arg == "-h") {
            std::cout << "Usage: xcb [options]\n"
                      << "  -o host:port          Pool address\n"
                      << "  -u wallet[.worker]    Wallet address (worker 'auto' = hostname)\n"
                      << "  -p password           Pool password\n"
                      << "  -t N                  Thread count\n"
                      << "  -a, --algo ALGO       randomy (XCB) | conn (ConnectCoin, solo RPC)\n"
                      << "                        | bloz (Block Zero) | zcd (Zycord)\n"
                      << "  --tls / --plain       TLS pool bloz/zcd (default: bloz plain, zcd TLS)\n"
                      << "  --conn-rpc URL        connectcoind RPC (default http://127.0.0.1:48172)\n"
                      << "  --conn-user USER      RPC user   (default: baca cookie)\n"
                      << "  --conn-pass PASS      RPC password\n"
                      << "  --conn-cookie PATH    Cookie RPC (default ~/.connectcoin/.cookie)\n"
                      << "  --address ADDR        Alamat reward CONN (atau pakai -u)\n"
                      << "  --conn-pool HOST[:PORT] Mining pool rplant rx/2b (default port 17194)\n"
                      << "  --conn-pool-plain     Pool tanpa TLS (default TLS)\n"
                      << "  --nonce-offset N      Awal nonce 32-bit algo conn (default 0)\n"
                      << "  -R, --report-hashrate Submit hashrate to pool every 60s\n"
                      << "  --benchmark N         Benchmark N nonces (no pool)\n"
                      << "  --selftest            Verify SHA3-512 implementation, then exit\n"
                      << "  -V, --version         Print version and exit\n"
                      << "  --ui=MODE             Display: auto|ftxui|ansi|log (default auto)\n"
                      << "  --light               Force light dataset (~256MB)\n"
                      << "  --full-mem            Force full dataset (~264MB randomy, ~2080MB conn)\n"
                      << "  --large-pages         Force hugepages on\n"
                      << "  --no-large-pages      Force hugepages off\n"
                      << "  --no-jit              Disable JIT\n"
                      << "  Tanpa flag di atas, FULL_MEM & LARGE_PAGES dipilih otomatis\n"
                      << "  dari RAM tersedia / cgroup limit / hugepages bebas.\n"
                      << "  Config file: pool.cfg\n"
                      << "  Env: WALLET POOL WORKER THREADS FULL_MEM LARGE_PAGES LOG_LEVEL\n"
                      << "       LOG_FORMAT REPORT_HASHRATE POLL_MS BENCHMARK ALGO POOL_TLS POOL_PLAIN\n"
                      << "       CONN_RPC CONN_USER CONN_PASS CONN_COOKIE CONN_ADDRESS CONN_POOL\n"
                      << "       CONN_NONCE_OFFSET\n";
            exit(0);
        }
    }
    
    // -u dan --worker berlaku untuk semua pool, termasuk yang dibuat -o
    // setelahnya; tanpa ini urutan argumen mengubah hasil. Wallet/worker dari
    // file atau env hanya mengisi pool yang belum punya nilai sendiri.
    applyCliPoolDefaults(cfg, cliWallet, cliWorkerSuffix, cliWorkerSet);

    // Apply wallet from file if CLI didn't override
    // (already done in loadFile)

    // worker=auto -> nama hostname mesin. Berguna saat satu pool.cfg dipakai di
    // beberapa mesin (devbox, VPS, laptop): tiap mesin muncul dengan namanya
    // sendiri di dashboard pool tanpa perlu file berbeda per mesin. Wallet
    // tidak tersentuh. Berlaku untuk nilai dari pool.cfg, env WORKER, maupun
    // -u wallet.auto.
    {
        std::string hostName;
        for (auto& p : cfg.pools) {
            if (p.worker != "auto") continue;
            if (hostName.empty()) hostName = hostWorkerName();
            p.worker = hostName;
        }
        // Worker CONN disimpan di luar cfg.pools, jadi "auto" dari env WORKER
        // atau --worker auto harus diresolusi di sini juga. Tanpa ini pool
        // menerima literal "alamat.auto".
        if (cfg.connPoolWorker == "auto") {
            if (hostName.empty()) hostName = hostWorkerName();
            cfg.connPoolWorker = hostName;
        }
        if (!hostName.empty())
            std::cout << "[Config] worker=auto -> \"" << hostName << "\" (hostname mesin)"
                      << std::endl;
    }

    // --- Normalisasi algo. Alias: randomx = randomy; conn = ConnectCoin;
    // blockzero/rx-blockzero = bloz; zycord = zcd. Algo tak dikenal => exit
    // non-zero, bukan fallback diam-diam ke backend lain (share/blok pasti
    // ditolak semua kalau salah backend). Dilakukan sebelum validasi pool
    // supaya alias conn (`-a connectcoin`) tidak diminta pool. ---
    {
        const std::string canon = canonicalAlgo(cfg.algo);
        if (canon.empty()) {
            std::cerr << "[Config] Algo tidak dikenal: '" << cfg.algo
                      << "' (pilihan: randomy, conn, bloz, zcd)" << std::endl;
            exit(1);
        }
        cfg.algo = canon;
    }

    // Validate — but only for modes that actually talk to a pool.
    // --selftest and --benchmark never open a stratum connection, so requiring
    // pool.cfg there breaks `miner-saya --selftest` from any directory (CI
    // gate) for no reason.
    // Algo conn tidak memakai pool/stratum sama sekali (solo RPC), jadi
    // validasi pool dilewati; yang wajib adalah alamat reward.
    const bool needsPool = !cfg.selftest && cfg.benchmarkNonces == 0 && cfg.algo != "conn";
    if (needsPool) {
        if (cfg.pools.empty()) {
            std::cerr << "[Config] No pool configured! Use -o, POOL=, or set in pool.cfg"
                      << std::endl;
            exit(1);
        }
        for (auto& p : cfg.pools) {
            if (p.wallet.empty()) {
                std::cerr << "[Config] No wallet configured! Use -u or set in pool.cfg" << std::endl;
                exit(1);
            }
        }
    }

    // Sisa kerja per-algo setelah pool tervalidasi.
    {
        if (cfg.algo == "conn") {
            // -u wallet dianggap alamat reward bila --address/--conn-address
            // tidak diberikan.
            if (cfg.connAddress.empty() && !cfg.pools.empty())
                cfg.connAddress = cfg.pools[0].wallet;
            if (cfg.connAddress.empty()) {
                std::cerr << "[Config] algo conn butuh alamat reward: -u ADDR atau --address ADDR"
                          << std::endl;
                exit(1);
            }
        }
        // Default transport per backend: rplant BLOZ plain, rplant ZCD TLS.
        if (cfg.poolTlsAuto) cfg.poolTls = (cfg.algo == "zcd");
        // Port default per backend bila pool ditulis tanpa port. Tanpa ini
        // `-o eu.rplant.xyz` menyambung ke 8008 (default randomy) dan BLOZ
        // tidak pernah login.
        for (auto& p : cfg.pools) {
            if (p.portSet) continue;
            if (cfg.algo == "bloz") p.port = 7170;
            else if (cfg.algo == "zcd") p.port = 17197;
        }
    }

    // Default threads = jumlah CPU yang boleh dipakai proses ini.
    // Di cpuset (cpuset / container CPU pinning) jumlah CPU online
    // lebih besar dari yang diizinkan, jadi memakai _SC_NPROCESSORS_ONLN
    // membuat thread berlebih yang berebut core yang sama.
    if (cfg.threads <= 0) {
        const size_t usable = usableCpus().size();
        cfg.threads = std::max(1, static_cast<int>(usable));
#if defined(__ANDROID__)
        cfg.threads = clampThreadsToQuota(cfg.threads);
#endif
        const long online = sysconf(_SC_NPROCESSORS_ONLN);
        if (online > 0 && usable > 0 && static_cast<size_t>(online) != usable)
            std::cout << "[Config] threads=" << cfg.threads << " (CPU boleh dipakai " << usable
                      << " dari " << online << " online — cpuset aktif)" << std::endl;
    }

    // 5. Isi fullMem/largePages dari kondisi host untuk yang belum di-set user.
    autoDetect(cfg);

    return cfg;
}

// ============================================================
// Auto-detect: pilih fullMem & largePages dari kondisi host
// ============================================================

// Baca satu field angka dari /proc/meminfo (satuan kB, atau jumlah halaman
// untuk field HugePages_*). -1 kalau field tidak ada.
// Parsing per-baris, bukan `f >> key >> val >> unit`: baris HugePages_* tidak
// punya kolom satuan, jadi stream extraction akan menyerap key baris berikutnya.
static long readMeminfoKb(const std::string& field) {
    std::ifstream f("/proc/meminfo");
    if (!f.is_open()) return -1;
    std::string line;
    while (std::getline(f, line)) {
        auto colon = line.find(':');
        if (colon == std::string::npos) continue;
        if (line.compare(0, colon, field) != 0) continue;
        std::istringstream iss(line.substr(colon + 1));
        long val = 0;
        if (iss >> val) return val;
        return -1;
    }
    return -1;
}

// Baca satu integer dari file /proc atau /sys, -1 kalau gagal.
static long readLong(const char* path) {
    std::ifstream f(path);
    if (!f.is_open()) return -1;
    long v = 0;
    if (!(f >> v)) return -1;
    return v;
}

// Cgroup memory limit (v2 lalu v1). -1 = unlimited / tidak diketahui.
static long cgroupLimitMb() {
    std::ifstream v2("/sys/fs/cgroup/memory.max");
    if (v2.is_open()) {
        std::string s;
        v2 >> s;
        if (s == "max") return -1;
        try {
            long long bytes = std::stoll(s);
            if (bytes > 0) return static_cast<long>(bytes / (1024 * 1024));
        } catch (...) {
        }
    }
    long v1 = readLong("/sys/fs/cgroup/memory/memory.limit_in_bytes");
    // Nilai "unlimited" di cgroup v1 adalah angka raksasa (~2^63 dibulatkan).
    if (v1 > 0 && v1 < (1LL << 53)) return static_cast<long>(v1 / (1024 * 1024));
    return -1;
}

// Kebutuhan dataset + cache per algo, dalam MB. RandomY memakai dataset
// 256 MiB + 8 MiB (RandomX standar: 2 GiB + 32 MiB); CONN, BLOZ, dan ZCD
// memakai library rxv2 dengan dataset 2 GiB + 32 MiB. Ukuran dataset/cache
// tidak berubah antara mode v1 (BLOZ) dan v2 (CONN/ZCD) — yang berbeda hanya
// panjang program VM-nya.
static void algoMemNeed(const std::string& algo, long& datasetMb, long& cacheMb) {
    if (algo == "conn" || algo == "bloz" || algo == "zcd") {
        const rxv2::MemNeed need = rxv2::memNeed();
        datasetMb = need.datasetMb;
        cacheMb = need.cacheMb;
        return;
    }
    datasetMb =
        (long)((randomx_dataset_item_count() * RANDOMX_DATASET_ITEM_SIZE) / (1024 * 1024));
    cacheMb = RANDOMX_ARGON_MEMORY / 1024;
}

void Config::autoDetect(MinerConfig& cfg) {
    // Selftest tidak mengalokasi dataset sama sekali — jangan buang waktu probe.
    if (cfg.selftest) {
        if (cfg.fullMemAuto) cfg.fullMem = false;
        if (cfg.largePagesAuto) cfg.largePages = false;
        return;
    }

    // --- Memori yang benar-benar bisa dipakai ---
    long availMb = readMeminfoKb("MemAvailable");
    availMb = (availMb > 0) ? availMb / 1024 : -1;
    long limitMb = cgroupLimitMb();
    // Di container, cgroup limit lebih jujur daripada MemAvailable host.
    long usableMb = availMb;
    if (limitMb > 0 && (usableMb < 0 || limitMb < usableMb)) usableMb = limitMb;

    // --- Hugepages bebas ---
    long hpFree = readMeminfoKb("HugePages_Free");
    long hpSizeKb = readMeminfoKb("Hugepagesize");
    if (hpSizeKb <= 0) hpSizeKb = 2048;

    // Dataset dan cache berbeda per algo: RandomY 264 MB + 256 MB, CONN
    // (RandomX V2) 2080 MB + 256 MB. Memakai angka RandomY untuk CONN membuat
    // ambang 776 MB — mesin 1 GB memilih FAST 2 GiB lalu OOM, dan hugepages
    // 520-2336 MB dianggap cukup.
    long datasetMb = 0;
    long cacheMb = 0;
    algoMemNeed(cfg.algo, datasetMb, cacheMb);

    if (cfg.fullMemAuto) {
        // Cache dan dataset hidup bersamaan selama init (cache baru dilepas
        // setelah randomx_init_dataset selesai), jadi puncaknya jumlah keduanya.
        // Diukur di devbox untuk RandomY: RSS puncak 524MB rata dari 1 sampai 8
        // thread — scratchpad hanya 128KiB per VM, jadi thread tidak menambah.
        // Lantai OOM dengan swap dimatikan ada di antara 512MB dan 576MB.
        // Sisa untuk biner, stack, kode hasil JIT, buffer stratum, dan
        // optimisme MemAvailable/proses lain di mesin yang sama.
        const long kInitOverheadMb = 256;
        const long kFullMemNeedMb = datasetMb + cacheMb + kInitOverheadMb;
        cfg.fullMem = (usableMb < 0) ? false : (usableMb >= kFullMemNeedMb);
        std::cout << "[Config] auto FULL_MEM=" << (cfg.fullMem ? 1 : 0) << " (usable "
                  << (usableMb < 0 ? std::string("unknown") : std::to_string(usableMb) + "MB")
                  << ", butuh " << kFullMemNeedMb << "MB untuk mode full: dataset " << datasetMb
                  << "MB + cache " << cacheMb << "MB + overhead " << kInitOverheadMb << "MB)"
                  << std::endl;
    }

    if (cfg.largePagesAuto) {
        // Butuh hugepages yang sudah dialokasikan host DAN cukup untuk mode yang
        // dipilih. Kalau nol (default hampir semua distro, container, CI runner),
        // langsung matikan supaya tidak ada alloc gagal + fallback.
        const long needMb = cfg.fullMem ? datasetMb + cacheMb : cacheMb;
        const long freeMb = (hpFree > 0) ? (hpFree * hpSizeKb) / 1024 : 0;
        cfg.largePages = (freeMb >= needMb);
        std::cout << "[Config] auto LARGE_PAGES=" << (cfg.largePages ? 1 : 0) << " (hugepages free "
                  << freeMb << "MB, butuh " << needMb << "MB)" << std::endl;
    }
}
