#pragma once
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
int spektr_upscale(const uint32_t*, int64_t, uint32_t*, int64_t, int64_t, int64_t, int64_t, int64_t*);
#ifdef __cplusplus
}
#endif
