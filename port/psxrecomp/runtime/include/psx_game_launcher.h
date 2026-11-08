#ifndef PSX_GAME_LAUNCHER_H
#define PSX_GAME_LAUNCHER_H
#include <stdint.h>
/* A game's own launcher, compiled into the game executable.
 *
 * A title registers one function (usually from a static constructor). When it
 * is set, main() calls it right after parsing the command line, before any
 * disc, BIOS or window setup, unless the run asked for no launcher
 * (--no-launcher, PSX_NO_LAUNCHER, --headless*). Its return value becomes the
 * process exit code. The usual pattern: show a menu, write settings, then run
 * this same executable again with --no-launcher for the actual game. */
#ifdef __cplusplus
extern "C" {
#endif
typedef int (*PsxGameLauncherFn)(int argc, char** argv);
void psx_game_launcher_register(PsxGameLauncherFn fn);
/* Returned by a launcher to start the game in this same process instead of
 * exiting (platforms that cannot start a second process, such as iOS). The
 * disc set with psx_game_launcher_set_disc, if any, overrides --disc. */
#define PSX_GAME_LAUNCHER_CONTINUE (-0x7C0)
void psx_game_launcher_set_disc(const char* path);

/* A title's own presenter for the software renderer's frames (iOS: Metal +
 * MetalFX). Called with the finished frame (0xAARRGGBB, `stride` pixels per
 * row) and the aspect it is shown at; return 1 when it presented the frame,
 * 0 to let the SDL renderer present it as usual. */
typedef int (*PsxHostPresentFn)(const uint32_t* argb, int w, int h, int stride,
                                float display_aspect, int depth24);
void psx_host_present_register(PsxHostPresentFn fn);

/* A title's own input for a player (iOS: on-screen touch controls), merged
 * into that player's pad whatever device drives it: the PSX button word,
 * active low (0xFFFF none pressed; bit 0 Select .. bit 15 Square, as
 * psx_keybinds.c PSXKB_BIT_*). Called once per pad read. */
typedef uint16_t (*PsxHostPadFn)(int player);
void psx_host_pad_register(PsxHostPadFn fn);
#ifdef __cplusplus
}
#endif
#endif
