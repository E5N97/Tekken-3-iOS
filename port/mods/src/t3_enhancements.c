/* Tekken 3 (SLUS-00402) host enhancements. Nothing here changes game logic.
 *
 * tekken3.widescreen: asks the framework's native-wide renderer for the screen's own shape
 *   ([widescreen] gte_game_mode in game.toml marks GTE frames, i.e. fights, as gameplay;
 *   menus and movies stay 4:3). The guest still renders its 4:3 picture exactly.
 * tekken3.state-hash: one 64-bit hash of the emulated machine per frame (main RAM, scratchpad,
 *   VRAM + GPU registers, SPU, CD-ROM controller). Lockstep versus compares it between the two
 *   devices; T3_STATE_HASH_LOG=<file> appends "frame hash" lines for offline desync bisection.
 *   Renderer and host-only state are never part of it.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "mod_plugins.h"
#include "netplay_state_digest.h"
#include "psx_cyc.h"
#include "t3_enhancements.h"

#define XXH_INLINE_ALL
#include "xxhash.h"

static uint32_t s_frame;
static uint64_t s_hash;
static FILE *s_log;
static int s_hash_on;

static void on_widescreen(void) {
    char aspect[24] = "";
    const int have = psx_mod_current_option_value("aspect", aspect, sizeof aspect);
    int ok, w = 0, h = 0;
    if (!have || strcmp(aspect, "screen") == 0)
        ok = psx_mod_set_fixed_display_aspect(16, 9) && psx_mod_set_adaptive_display_aspect(0, 0);
    else if (sscanf(aspect, "%d:%d", &w, &h) == 2 && w > 0 && h > 0)
        ok = psx_mod_set_fixed_display_aspect(w, h);  /* "4:3", "16:9", or a versus session's fixed W:H */
    else
        ok = psx_mod_set_fixed_display_aspect(16, 9);
    if (!ok)
        psx_mod_counter_add("tekken3.widescreen.aspect_refused", 1);
    /* True widescreen (anything wider than 4:3): the PS1 clamps each projected X to -1024..1023, which bends
     * near-camera stage quads the wider view now shows (textures squashed into streaks at the screen edges).
     * The runtime's native-wide projection correction draws those vertices at their exact GTE position
     * (presentation only; the guest keeps its clamped words). Off at 4:3, where nothing is revealed. */
    psx_mod_set_native_wide_projection_correction(ok && strcmp(aspect, "4:3") != 0 ? 1 : 0);
}

uint64_t t3_compute_state_hash(void) {
    uint64_t h = g_psx_ram ? XXH3_64bits(g_psx_ram, 2u * 1024u * 1024u) : 0;
    const uint32_t parts[4] = {netplay_spad_digest(), netplay_av_digest(), netplay_spu_digest(),
                               netplay_cdrom_digest()};
    return XXH3_64bits_withSeed(parts, sizeof parts, h);
}

static void on_vblank(void) {
    ++s_frame;
    if (!s_hash_on)
        return;
    s_hash = t3_compute_state_hash();
    if (s_log) {
        fprintf(s_log, "%u %016llx\n", s_frame, (unsigned long long)s_hash);
        if ((s_frame & 63) == 0)
            fflush(s_log);
    }
}

static void on_state_hash(void) {
    s_hash_on = 1;
    const char *path = getenv("T3_STATE_HASH_LOG");
    if (path && *path && !s_log)
        s_log = fopen(path, "w");
}

uint32_t t3_frame(void) { return s_frame; }
uint64_t t3_last_state_hash(void) { return s_hash; }
int t3_state_hash_enabled(void) { return s_hash_on; }

PSX_MOD_CONSTRUCTOR(t3_register_enhancements) {
    (void)psx_mod_register_activation_plugin("tekken3.widescreen", on_widescreen);
    (void)psx_mod_register_activation_plugin("tekken3.state-hash", on_state_hash);
    (void)psx_mod_register_vblank_plugin("tekken3.state-hash", on_vblank);
}
