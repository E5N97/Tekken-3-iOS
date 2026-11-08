/* Tekken 3 host enhancements shared with the platform layers (t3_enhancements.c). */
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Frames since boot, counted at guest VBlank (the 60 Hz simulation tick). */
uint32_t t3_frame(void);
/* The machine-state hash at the last VBlank (0 until tekken3.state-hash is active). */
uint64_t t3_last_state_hash(void);
int t3_state_hash_enabled(void);
/* Hash now: main RAM, scratchpad, VRAM + GPU, SPU, CD-ROM. Never renderer state. */
uint64_t t3_compute_state_hash(void);

#ifdef __cplusplus
}
#endif
