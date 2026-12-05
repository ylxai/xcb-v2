#pragma once
// bionic declares pthread_setaffinity_np only from API 36 (__INTRODUCED_IN(36)).
// Termux builds at API 24-28, so the symbol is missing at link time. The
// header itself points at sched_setaffinity, and pid 0 means "the calling
// thread", which is what every call site wants.
#if defined(__ANDROID__)
#include <errno.h>
#include <pthread.h>
#include <sched.h>
#if !defined(__ANDROID_API__) || __ANDROID_API__ < 36
// Return convention matches glibc's pthread_setaffinity_np: 0 on success,
// the error number on failure — callers log strerror(rc).
static inline int pthread_setaffinity_np(pthread_t, size_t setsize, const cpu_set_t* set) {
    if (sched_setaffinity(0, setsize, set) == 0) return 0;
    const int e = errno;
    return e != 0 ? e : EINVAL;
}
#endif
#endif