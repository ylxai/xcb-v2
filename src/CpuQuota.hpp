#pragma once
// Kuota CPU cgroup untuk Android/Termux: dipakai Config::parse() dan jalur
// start backend (bloz/zcd) saat menyelesaikan threads=0 (auto).
//
// sched_getaffinity() melaporkan CPU yang boleh dipakai, tetapi cpu.max di
// Android bisa jauh lebih kecil (emulator: 20 vCPU dengan kuota 6 core) dan
// thread berlebih hanya menambah throttling. Path cgroup dibaca dari
// /proc/self/cgroup karena berbeda per proses.
//
// Seluruh isi di dalam __ANDROID__, jadi header ini mengosongkan diri di Linux.
#if defined(__ANDROID__)
#include <fstream>
#include <iostream>
#include <string>

// Baca satu integer dari file /proc atau /sys, -1 kalau gagal.
inline long androidQuotaRead(const char* path) {
    std::ifstream f(path);
    if (!f.is_open()) return -1;
    long v = 0;
    if (!(f >> v)) return -1;
    return v;
}

// ceil(quota/period) dari satu file cpu.max; 0 bila unlimited ("max") atau
// tidak terbaca.
inline int androidCpuMaxCores(const std::string& path) {
    std::ifstream f(path);
    if (!f.is_open()) return 0;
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

// Kuota CPU proses ini dalam core (nilai terketat dari cgroup proses ke root);
// 0 = unlimited atau tidak diketahui. Gagal baca/parse tidak mengubah apa pun.
inline int androidCpuQuota() {
    std::ifstream cg("/proc/self/cgroup");
    if (!cg.is_open()) return 0;
    std::string v2, v1;
    std::string line;
    while (std::getline(cg, line)) {
        // cgroup v2: "0::/path".
        if (line.rfind("0::", 0) == 0) {
            v2 = line.substr(3);
            continue;
        }
        // cgroup v1: "N:cpu,cpuacct:/path". Cocokkan token controller persis,
        // supaya "cpuset" tidak dianggap "cpu".
        const auto c1 = line.find(':');
        if (c1 == std::string::npos) continue;
        const auto c2 = line.find(':', c1 + 1);
        if (c2 == std::string::npos) continue;
        const std::string ctrls = "," + line.substr(c1 + 1, c2 - c1 - 1) + ",";
        if (ctrls.find(",cpu,") != std::string::npos) v1 = line.substr(c2 + 1);
    }

    int best = 0;
    auto consider = [&best](int cores) {
        if (cores > 0 && (best == 0 || cores < best)) best = cores;
    };

    // fn dipanggil untuk path cgroup dan semua leluhurnya sampai root ("/").
    // Kuota bisa diwariskan dari leluhur saat cgroup proses sendiri unlimited.
    auto walk = [](std::string p, const auto& fn) {
        if (p.empty()) p = "/";
        for (;;) {
            fn(p);
            if (p == "/") break;
            const auto slash = p.find_last_of('/');
            p = (slash == std::string::npos || slash == 0) ? "/" : p.substr(0, slash);
        }
    };

    // v2: baca cpu.max di cgroup proses dan semua leluhurnya, pakai nilai
    // terketat dari yang bukan "max". Lalu root mount: di Android
    // /sys/fs/cgroup di-mount di cgroup root proses (cgroup namespace), jadi
    // <mount><path>/cpu.max bisa tidak ada dan kuotanya ada di
    // <mount>/cpu.max.
    if (!v2.empty()) {
        walk(v2, [&consider](const std::string& p) {
            const std::string dir = (p == "/") ? "/sys/fs/cgroup" : "/sys/fs/cgroup" + p;
            consider(androidCpuMaxCores(dir + "/cpu.max"));
        });
    }
    consider(androidCpuMaxCores("/sys/fs/cgroup/cpu.max"));

    // v1: controller cpu di-mount terpisah di Android; lokasi umumnya
    // /dev/cpuctl, bukan /sys/fs/cgroup/cpu. Telusuri leluhurnya juga.
    if (!v1.empty()) {
        const char* bases[] = {"/sys/fs/cgroup/cpu", "/sys/fs/cgroup/cpu,cpuacct",
                               "/dev/cpuctl"};
        for (const char* b : bases) {
            walk(v1, [&consider, b](const std::string& p) {
                const std::string dir = (p == "/") ? b : std::string(b) + p;
                const long q = androidQuotaRead((dir + "/cpu.cfs_quota_us").c_str());
                const long per = androidQuotaRead((dir + "/cpu.cfs_period_us").c_str());
                if (q > 0 && per > 0) consider(static_cast<int>((q + per - 1) / per));
            });
        }
    }
    return best;
}

// Turunkan jumlah thread default ke kuota cgroup; log hanya saat menurunkan.
inline int clampThreadsToQuota(int threads) {
    const int quota = androidCpuQuota();
    if (quota <= 0 || quota >= threads) return threads;
    std::cout << "[Config] threads=" << quota << " (kuota cgroup " << quota
              << " core lebih kecil dari " << threads << " CPU yang terlihat)" << std::endl;
    return quota;
}
#endif