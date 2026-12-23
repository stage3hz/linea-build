#include <stdint.h>
#include <sys/resource.h>
#include <time.h>

// Linux getrusage(2) reports ru_maxrss in KiB. Report bytes as on Apple systems.
int64_t study_peak_rss_bytes(void) {
    struct rusage usage = {0};
    return getrusage(RUSAGE_SELF, &usage) == 0 ? (int64_t)usage.ru_maxrss * 1024 : -1;
}
uint64_t study_thread_ns(void) {
    struct timespec ts = {0};
    if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)) return 0;
    return (uint64_t)ts.tv_sec * 1000000000 + ts.tv_nsec;
}
