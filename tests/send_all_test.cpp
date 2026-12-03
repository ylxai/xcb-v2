// Unit test untuk sendAll(). Dijalankan lewat ctest (xcb-send-all).
//
// Ini uji loop-nya saja, bukan fake pool: socketpair AF_UNIX, SO_SNDBUF kecil,
// payload jauh lebih besar dari buffer, dan thread penguras yang membaca
// perlahan supaya send() benar-benar menulis sebagian (short write).
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>
#include <sys/socket.h>
#include <unistd.h>

#include "SendAll.hpp"

static int g_fail = 0;

static bool make_pair(int sv[2]) {
    if (::socketpair(AF_UNIX, SOCK_STREAM, 0, sv) == 0) return true;
    std::fprintf(stderr, "FAIL socketpair: %s\n", std::strerror(errno));
    ++g_fail;
    return false;
}

// Payload 1 MiB lewat SO_SNDBUF 4 KiB, dikuras perlahan dari ujung lain.
// sendAll harus mengulang sampai semua byte terkirim dan penerima menerima
// persis payload yang sama.
static void test_large_payload() {
    int sv[2];
    if (!make_pair(sv)) return;
    int sndbuf = 4096;
    ::setsockopt(sv[0], SOL_SOCKET, SO_SNDBUF, &sndbuf, sizeof sndbuf);

    const std::size_t N = 1u << 20;
    std::string payload(N, 'x');
    for (std::size_t i = 0; i < N; ++i)
        payload[i] = static_cast<char>('a' + (i % 26));

    std::string received;
    received.reserve(N);
    std::thread drainer([&]() {
        char buf[4096];
        while (received.size() < N) {
            const ssize_t n = ::recv(sv[1], buf, sizeof buf, 0);
            if (n <= 0) break;
            received.append(buf, static_cast<std::size_t>(n));
            // Kuras perlahan: pengirim harus melihat short write dan mengulang.
            std::this_thread::sleep_for(std::chrono::microseconds(200));
        }
    });

    std::string err;
    const bool ok = sendAll(sv[0], payload, err);
    drainer.join();
    ::close(sv[0]);
    ::close(sv[1]);

    if (!ok) {
        std::fprintf(stderr, "FAIL payload besar: sendAll=false err=[%s]\n", err.c_str());
        ++g_fail;
        return;
    }
    if (received != payload) {
        std::fprintf(stderr, "FAIL payload besar: terima %zu byte, harap %zu\n", received.size(),
                     payload.size());
        ++g_fail;
    }
}

// Payload kecil: jalur normal harus mengembalikan true dan byte utuh.
static void test_small_payload() {
    int sv[2];
    if (!make_pair(sv)) return;
    const std::string payload = "{\"id\":1,\"method\":\"eth_getWork\",\"params\":[]}\n";

    std::string err;
    const bool ok = sendAll(sv[0], payload, err);

    char buf[256];
    const ssize_t n = ::recv(sv[1], buf, sizeof buf, 0);
    ::close(sv[0]);
    ::close(sv[1]);

    if (!ok || n != static_cast<ssize_t>(payload.size()) ||
        std::string(buf, static_cast<std::size_t>(n)) != payload) {
        std::fprintf(stderr, "FAIL payload kecil: ok=%d n=%zd\n", ok, n);
        ++g_fail;
    }
}

// Ujung penerima ditutup: send() gagal (EPIPE) dan helper harus return false.
static void test_peer_closed() {
    int sv[2];
    if (!make_pair(sv)) return;
    ::close(sv[1]);

    std::string err;
    const bool ok = sendAll(sv[0], std::string(1u << 20, 'z'), err);
    ::close(sv[0]);

    if (ok) {
        std::fprintf(stderr, "FAIL peer tertutup: sendAll=true\n");
        ++g_fail;
    }
}

int main() {
    test_small_payload();
    test_large_payload();
    test_peer_closed();

    if (g_fail) {
        std::fprintf(stderr, "%d kasus gagal\n", g_fail);
        return 1;
    }
    std::printf("sendAll: semua kasus lulus\n");
    return 0;
}
