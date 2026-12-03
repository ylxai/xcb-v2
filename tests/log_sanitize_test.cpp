// Unit test untuk sanitizeForTerminal(). Dijalankan lewat ctest (xcb-log-sanitize).
// String dari pool (pesan error, notification) dicetak ke terminal; byte
// kontrol mentah memecah baris log dan ESC bisa mengendalikan terminal.
#include <cstdio>
#include <string>

#include "LogSanitize.hpp"

static int g_fail = 0;

static void expect(const char* what, const std::string& got, const std::string& want) {
    if (got == want) return;
    std::fprintf(stderr, "FAIL %s\n  got  [%s]\n  want [%s]\n", what, got.c_str(), want.c_str());
    ++g_fail;
}

int main() {
    expect("plain", sanitizeForTerminal("abc123"), "abc123");
    expect("empty", sanitizeForTerminal(""), "");
    expect("esc", sanitizeForTerminal("a\x1b[31mb"), "a?[31mb");
    expect("newline", sanitizeForTerminal("a\nb"), "a?b");
    expect("cr", sanitizeForTerminal("a\rb"), "a?b");
    expect("nul", sanitizeForTerminal(std::string("a\0b", 3)), "a?b");
    expect("tab kept", sanitizeForTerminal("a\tb"), "a\tb");
    expect("backspace", sanitizeForTerminal("a\bb"), "a?b");
    expect("formfeed", sanitizeForTerminal("a\fb"), "a?b");
    // DEL (0x7F) sengaja tidak disanitasi: di luar cakupan < 0x20.
    expect("del kept", sanitizeForTerminal(std::string("a\x7f" "b", 3)),
           std::string("a\x7f" "b", 3));
    // Byte >= 0x80 adalah UTF-8 dan harus lewat apa adanya.
    expect("utf8", sanitizeForTerminal("caf\xc3\xa9"), "caf\xc3\xa9");

    // Setiap byte < 0x20 kecuali tab harus menjadi '?'.
    for (int c = 0; c < 0x20; ++c) {
        const std::string in(1, static_cast<char>(c));
        const std::string out = sanitizeForTerminal(in);
        const std::string want = (c == '\t') ? in : std::string("?");
        if (out != want) {
            std::fprintf(stderr, "FAIL byte 0x%02x -> [%s]\n", c, out.c_str());
            ++g_fail;
        }
    }

    if (g_fail) {
        std::fprintf(stderr, "%d kasus gagal\n", g_fail);
        return 1;
    }
    std::printf("sanitizeForTerminal: semua kasus lulus\n");
    return 0;
}
