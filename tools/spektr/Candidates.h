#pragma once
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
int spektr_wavebars(const double*, int64_t, double*, int64_t, double*);
int spektr_luma(const uint32_t*, int64_t, uint8_t*, int64_t, int64_t*);
#ifdef __cplusplus
}
#endif
