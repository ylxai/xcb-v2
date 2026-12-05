#include "ThpCollapse.hpp"
#if defined(__linux__)
#include <sys/mman.h>
#include <cstdint>
#endif

void xcbMaybeCollapseThp(void* base, size_t bytes) {
#if defined(__linux__) && defined(MADV_HUGEPAGE)
    if (base == nullptr || bytes < (2u << 20)) return;
    const uintptr_t align = 2u << 20;
    const uintptr_t begin = (reinterpret_cast<uintptr_t>(base) + align - 1) & ~(align - 1);
    const uintptr_t end = (reinterpret_cast<uintptr_t>(base) + bytes) & ~(align - 1);
    if (end <= begin) return;
    void* p = reinterpret_cast<void*>(begin);
    const size_t len = static_cast<size_t>(end - begin);
    (void)madvise(p, len, MADV_HUGEPAGE);
#if defined(MADV_COLLAPSE)
    (void)madvise(p, len, MADV_COLLAPSE);
#endif
#else
    (void)base;
    (void)bytes;
#endif
}
