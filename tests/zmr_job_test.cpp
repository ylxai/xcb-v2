// Uji parser job Zecnero (dialek stratum XMRig, algo rx/zecnero2).
//
// Yang dibuktikan: blob 140 byte diterima, seed_hash 64 hex, target 8 byte LE,
// algo selain rx/zecnero2 ditolak, dan nonce miner 4 byte LE ada di offset 108.

#include <cstdint>
#include <cstdio>
#include <string>

#include "zmr/ZmrJob.hpp"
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

// Blob 140 byte (280 hex) — header Zecnero: version 4, prevhash 32, merkle 32,
// commitments 32, time 4, bits 4, nonce 32 (108..111 nonce miner, sisanya
// extra nonce pool).
std::string blobHex() {
    std::string s;
    s.reserve(280);
    for (int i = 0; i < 140; i++) s += (i < 108) ? "ab" : "00";
    return s;
}

const char* kSeed = "14a8069b9e7fdeea17722086fc78a8191e7f87f8e94bdeab7f399fb66b1e4ac9";

std::string loginReply() {
    return "{\"id\":1,\"jsonrpc\":\"2.0\",\"result\":{\"id\":\"1\",\"job\":{"
           "\"blob\":\"" + blobHex() + "\","
           "\"job_id\":\"7c1\",\"target\":\"a38d23d6e2530000\","
           "\"algo\":\"rx/zecnero2\",\"height\":22337,"
           "\"seed_hash\":\"" + kSeed + "\""
           "},\"status\":\"OK\",\"extensions\":[\"keepalive\"]}}";
}

std::string jobNotify() {
    return "{\"jsonrpc\":\"2.0\",\"method\":\"job\",\"params\":{"
           "\"blob\":\"" + blobHex() + "\","
           "\"job_id\":\"7c2\",\"target\":\"a38d23d6e2530000\","
           "\"algo\":\"rx/zecnero2\",\"height\":22338,"
           "\"seed_hash\":\"" + kSeed + "\"}}";
}

std::string jobWith(const std::string& blob, const std::string& extra) {
    return "{\"result\":{\"job\":{\"blob\":\"" + blob +
           "\",\"job_id\":\"x\",\"target\":\"a38d23d6e2530000\","
           "\"height\":1,\"seed_hash\":\"" + std::string(64, 'b') + "\"" + extra + "}}}";
}

}  // namespace

int main() {
    std::printf("zmr-job\n");

    // --- Job dari balasan login.
    {
        zmr::Job job;
        std::string err;
        const bool ok = zmr::parseJob(loginReply(), job, err);
        check("login reply di-parse", ok, err);
        if (ok) {
            check("blob 140 byte", job.blob.size() == zmr::BLOB_SIZE,
                  "dapat " + std::to_string(job.blob.size()));
            check("job_id", job.id == "7c1", job.id);
            check("algo rx/zecnero2", job.algo == "rx/zecnero2", job.algo);
            check("height", job.height == 22337, std::to_string(job.height));

            // Target 8 byte LE: a3 8d 23 d6 e2 53 00 00 ->
            // 0x000053e2d6238da3 = 92233720368547
            check("target LE 8 byte", job.target == 92233720368547ULL,
                  "dapat " + std::to_string(job.target));

            bool nonceZero = true;
            for (size_t i = zmr::NONCE_OFFSET; i < zmr::NONCE_OFFSET + zmr::NONCE_SIZE; i++)
                if (job.blob[i] != 0) nonceZero = false;
            check("nonce awalnya nol", nonceZero);
            check("seed_hash dipakai sebagai key", job.keyHex() == kSeed, job.keyHex());

            // Tulis nonce lalu baca kembali (LE) di offset 108.
            job.setNonce(0, 0xdeadbeef);
            check("setNonce/nonceHex LE di offset 108",
                  job.nonceHex(0) == "efbeadde", job.nonceHex(0));
            check("nonce ditulis di byte 108..111",
                  job.blob[108] == 0xef && job.blob[109] == 0xbe &&
                      job.blob[110] == 0xad && job.blob[111] == 0xde);
            check("setNonce tidak menyentuh byte lain",
                  job.blob[107] == 0xab && job.blob[112] == 0);
            check("nonceAt membaca LE", job.nonceAt(0) == 0xdeadbeef);
        }
    }

    // --- Notifikasi job.
    {
        zmr::Job job;
        std::string err;
        const bool ok = zmr::parseJob(jobNotify(), job, err);
        check("notifikasi job di-parse", ok, err);
        if (ok) {
            check("job_id notifikasi", job.id == "7c2", job.id);
            check("height notifikasi", job.height == 22338, std::to_string(job.height));
            check("algo default notifikasi", job.algo == "rx/zecnero2", job.algo);
        }
    }

    // --- Penolakan bentuk salah.
    {
        zmr::Job job;
        std::string err;
        check("blob 43 byte (ZCD) ditolak",
              !zmr::parseJob(jobWith(std::string(86, 'a'), ""), job, err), err);

        err.clear();
        check("blob 80 byte (BLOZ) ditolak",
              !zmr::parseJob(jobWith(std::string(160, 'a'), ""), job, err), err);

        err.clear();
        check("algo rx/2 ditolak",
              !zmr::parseJob(jobWith(blobHex(), ",\"algo\":\"rx/2\""), job, err), err);

        err.clear();
        check("algo rx/0 ditolak",
              !zmr::parseJob(jobWith(blobHex(), ",\"algo\":\"rx/0\""), job, err), err);

        err.clear();
        check("target nol ditolak",
              !zmr::parseJob("{\"result\":{\"job\":{\"blob\":\"" + blobHex() +
                                 "\",\"job_id\":\"x\",\"target\":\"0000000000000000\","
                                 "\"height\":1,\"seed_hash\":\"" + std::string(64, 'b') +
                                 "\"}}}",
                             job, err),
              err);

        err.clear();
        check("seed_hash pendek ditolak",
              !zmr::parseJob("{\"result\":{\"job\":{\"blob\":\"" + blobHex() +
                                 "\",\"job_id\":\"x\",\"target\":\"a38d23d6e2530000\","
                                 "\"height\":1,\"seed_hash\":\"abcd\"}}}",
                             job, err),
              err);

        err.clear();
        check("job_id hilang ditolak",
              !zmr::parseJob("{\"result\":{\"job\":{\"blob\":\"" + blobHex() +
                                 "\",\"target\":\"a38d23d6e2530000\",\"height\":1,"
                                 "\"seed_hash\":\"" + std::string(64, 'b') + "\"}}}",
                             job, err),
              err);

        err.clear();
        check("height 2^64 ditolak",
              !zmr::parseJob("{\"result\":{\"job\":{\"blob\":\"" + blobHex() +
                                 "\",\"job_id\":\"x\",\"target\":\"a38d23d6e2530000\","
                                 "\"height\":18446744073709551616,\"seed_hash\":\"" +
                                 std::string(64, 'b') + "\"}}}",
                             job, err),
              err);

        err.clear();
        check("height negatif ditolak",
              !zmr::parseJob("{\"result\":{\"job\":{\"blob\":\"" + blobHex() +
                                 "\",\"job_id\":\"x\",\"target\":\"a38d23d6e2530000\","
                                 "\"height\":-5,\"seed_hash\":\"" + std::string(64, 'b') +
                                 "\"}}}",
                             job, err),
              err);

        err.clear();
        const zmr::Json j = zmr::parseJson("{\"a\":1e}", &err);
        check("eksponen kosong '1e' ditolak", !j.isObj(), err);
    }

    if (g_fail == 0) std::printf("SEMUA OK\n");
    else std::printf("%d GAGAL\n", g_fail);
    return g_fail == 0 ? 0 : 1;
}
