#pragma once
#include "Invizent.h"

// Match the public binary interface without inlining either competitor into
// the harness. Only the valid, disjoint inputs constructed by bench.cpp apply.
#define DECLARE(name) decltype(spektr_##name) original_##name, control_##name
DECLARE(upscale);
DECLARE(luma);
DECLARE(wavebars);
DECLARE(choose);
#undef DECLARE
decltype(spektr_network_tier) original_network_tier;
