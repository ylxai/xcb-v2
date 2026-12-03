#pragma once

#include <cstddef>
#include <string>
#include <sys/socket.h>

// Kirim seluruh buffer ke fd, menangani short write.
//
// send() pada socket blocking boleh mengembalikan jumlah byte yang lebih kecil
// dari yang diminta (buffer penuh sementara, sinyal, dst). Mengabaikan nilai
// baliknya meninggalkan baris JSON terpotong, dan pada stream newline-delimited
// sisa baris itu menyatu dengan baris berikutnya sehingga pool membaca satu
// baris rusak. Loop sampai semua terkirim.
//
// Return false bila send() gagal (n <= 0). Pemanggil memperlakukannya sebagai
// kegagalan koneksi; tidak ada penanganan EINTR khusus di sini, sama seperti
// ConnPool::sendLineLocked().
inline bool sendAll(int fd, const char* data, std::size_t size, std::string& err) {
    std::size_t off = 0;
    while (off < size) {
        const ssize_t n = ::send(fd, data + off, size - off, MSG_NOSIGNAL);
        if (n <= 0) {
            err = "send gagal";
            return false;
        }
        off += static_cast<std::size_t>(n);
    }
    return true;
}

inline bool sendAll(int fd, const std::string& data, std::string& err) {
    return sendAll(fd, data.data(), data.size(), err);
}
