#pragma once
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
#ifdef __cplusplus
int spektr_upscale(const uint32_t*, int64_t, uint32_t*, int64_t, int64_t, int64_t, int64_t, int64_t*) noexcept;
#else
int spektr_upscale(const uint32_t*, int64_t, uint32_t*, int64_t, int64_t, int64_t, int64_t, int64_t*);
#endif
#ifdef __cplusplus
int spektr_wavebars(const double*, int64_t, double*, int64_t, double*) noexcept;
#else
int spektr_wavebars(const double*, int64_t, double*, int64_t, double*);
#endif
#ifdef __cplusplus
int spektr_luma(const uint32_t*, int64_t, uint8_t*, int64_t, int64_t*) noexcept;
#else
int spektr_luma(const uint32_t*, int64_t, uint8_t*, int64_t, int64_t*);
#endif
#ifdef __cplusplus
int spektr_choose(const double*, int64_t, int64_t, int64_t*) noexcept;
#else
int spektr_choose(const double*, int64_t, int64_t, int64_t*);
#endif
#ifdef __cplusplus
int spektr_network_tier(double, double, int64_t*) noexcept;
#else
int spektr_network_tier(double, double, int64_t*);
#endif
#ifdef __cplusplus
int spektr_segment(const uint32_t*, int64_t, const uint32_t*, int64_t, int64_t, uint32_t*, int64_t, int64_t*) noexcept;
#else
int spektr_segment(const uint32_t*, int64_t, const uint32_t*, int64_t, int64_t, uint32_t*, int64_t, int64_t*);
#endif
#ifdef __cplusplus
}
#endif
