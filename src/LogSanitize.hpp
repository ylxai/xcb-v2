#pragma once

#include <string>

// Saring byte kontrol dari string yang berasal dari luar (mis. balasan pool)
// sebelum dicetak ke terminal. Setiap byte < 0x20 kecuali tab diganti '?'.
//
// Alasannya: newline/CR mentah memecah satu baris log jadi beberapa dan CR
// bisa menimpa baris di terminal, sementara ESC (0x1b) memulai escape sequence
// ANSI yang bisa mengendalikan terminal. Tab dibiarkan supaya indentasi tetap
// terbaca. Byte 0x7F (DEL) sengaja di luar cakupan — plan remediasi menyebut
// < 0x20 saja.
inline std::string sanitizeForTerminal(const std::string& s) {
    std::string out;
    out.reserve(s.size());
    for (unsigned char c : s) {
        if (c < 0x20 && c != '\t') {
            out += '?';
        } else {
            out += static_cast<char>(c);
        }
    }
    return out;
}
