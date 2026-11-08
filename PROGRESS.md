# Progress

Updated 2026-11-07.

## Status

| Phase | State | Verified on |
|---|---|---|
| 0 Research / PLAN.md | done | – |
| 1 Core recomp | boots → NAMCO logo → intro → attract demo → title → Arcade → character select → match | Mac (dev + release builds) |
| 1 Determinism | identical state hashes over 2,299 frames across two boots | Mac |
| 2 Renderer | Metal renderer (Hercules), MetalFX spatial, MetalFX temporal (zero motion + reactive mask), PS1-look toggles via PGXP / perspective texturing | iOS build compiles; **not run on device yet** |
| 3 Launcher + panel | Hercules launcher/panel adapted; new options added | iOS build compiles |
| 4 Input | two gamepads → P1/P2 on one device; Magic Keyboard → P1; touch controls | iOS build compiles |
| 5 Textures | framework dump/replace; `tools/texture_upscale.py` | script runs (`--help`); no pack made yet |
| 6 Versus | lockstep core + MultipeerConnectivity + disc SHA-1 check | Mac: two instances in lockstep over UDP, 3,725 frames, 0 hash mismatches, including inputs and a match |
| 7 HD models | not started | – |

## Builds

- macOS dev (debug server on :4370): `cmake -S port -B port/build-dev -G Ninja -DCMAKE_BUILD_TYPE=Release -DPSX_DEBUG_TOOLS=ON`
- iOS device: `cmake -S port -B port/build-ios -G Ninja -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_BUILD_TYPE=Release -DPSX_ENABLE_VULKAN=OFF [-DT3_IOS_BUNDLE_DISC=<folder with cue/bins>]`
- First IPA: `ipa/Tekken3-1405.ipa` (disc bundled, your own copy; git-ignored), copied to Helix `Documents/To Install`.

## First device run (iPhone 17 Pro Max, build 14:05, Helix)

- Launcher → game works; Backbone One detected as player 1; Metal renderer at 2× on the A19 Pro, MetalFX available.
- Logos 59.9 fps. The intro movie (256×240) presented at about 1 fps: likely your intro audio lag.
- Widescreen fights (1200×960 wide surface) at 59.7–60.7 fps, about 1,550 polygons a frame, GPU 1.7–2.0 ms, but
  main-thread CPU at 13–14.7 ms of the 16.67 ms budget (tight).
- The log said "text image guard NOT armed": the runtime couldn't find the boot EXE in `\TEKKEN3\` on the disc,
  so native dispatch ran conservatively. Fixed in build 14:08 (sent to Helix); check that the line now reads
  "text image guard armed … disc TEKKEN3\SLUS_004.02" and whether the intro movie and CPU time improve.

## Decisions

- psxrecomp (from Hercules, patched) instead of a new lifter: it already does everything Phase 1 asks.
- Generated C is **not** committed (it's derived from the disc); `python3 port/psxrecomp/psxrecomp_cli.py generate --config port/game.toml` rebuilds it in 15 s.
- Render steps are scales of Tekken's 480-line picture: 960p (2×, default), 1440p (3×), 1920p (4×). Dynamic resolution never goes below 2× (960p), which satisfies the 600p floor.
- Default upscaler: MetalFX temporal (falls back to spatial on iOS < 17.4 or without support).
- Frame cap: 60 by default; 30 shows every other frame; 90/120 present each new frame at the panel's next refresh (no invented frames, no interpolation yet).
- Open gestures match the family exactly (L3+R3 press, three-finger tap/hold, Cmd+S). No 1-second hold exists in any port.
- Versus uses a blank memory card per session (both devices identical from power-on).

## Open problems

1. BNS code modules run interpreted on iOS (they're patched after load, so simple AOT extents don't match): reverse-engineer the loader → AOT profile.
2. Temporal MetalFX has no motion vectors or jitter yet; depth from `gr_set_depth_triangle` (GTE SZ) is the hook for the real depth buffer.
3. Widescreen: the stage's 2D sky stretches at the far edges; needs backdrop hooks.
4. Texture replacements display only on OpenGL (Mac); the Metal renderer ignores them.
5. Metal 4 port of the renderer/presenter (Rayman's backend as the model).
6. In-app controller rebinding UI (the runtime reads `keybinds.ini` / `input.ini`).
7. Shared `RecompKit` module (needs your OK; other projects untouched).
8. 90/120 Hz render interpolation (needs the motion vectors from 2).

## To verify on device (I can't from the Mac)

- It launches under Helix, the launcher sees the bundled disc, Play reaches the title and a match.
- Frame rate at 960p + temporal on iPhone 17 Pro Max and iPad Pro M4 (see `Documents/Logs/tekken3.log`: fps, CPU/GPU ms, thermal every 5 s).
- MetalFX temporal speed and look vs spatial; any ghosting on fast moves.
- BNS overlay modules interpreted: any stutter when a round/stage loads.
- Thermal stepping (dynamic resolution logs `[dynres]` lines) over a long session.
- Memory use under Helix and the free-team limits.
- Two controllers as P1/P2; Magic Keyboard on iPad.
- Versus between your phone and iPad: discovery, the disc check, staying in sync (desync lines `[versus] DESYNC` in the log), input feel with the 2-frame delay.

## True widescreen: findings (2026-11-08)
- Widescreen in the app is a stretch for now (game at 4:3, presenter fills). True wide: `ios.wideMode = "true"` (test: `T3_SET=ios.wideMode=true`).
- Screen-space culls are widened correctly: live `x_margin` 115 equals the 2.17:1 reveal (gpu_state).
- Artifact 1, pop-in: stage objects (e.g. a building at the left edge, Paul's street stage) vanish as a whole between frames. A per-object visibility test (world-space angle/frustum, before projection) the screen-x patches never see. The runtime's backdrop check reports `short_frames` 192 in one fight. Next: find that test in the game code (trace the object's draw path) and widen it like the aspect_cone sites.
- Artifact 2, smear ("accordion"): textures squashed into streaks on stage polygons at the far edges: GTE screen-coordinate saturation on near-camera polygons the 4:3 view never shows. Next: unclamped vertex positions for those polygons.
- `func_8006CC98` builds stage polygons from GTE-projected vertices (not a 2D backdrop); stretching only the background is not geometric (feet would slide).

## True widescreen: fixes (2026-11-08, build 0042)
- Panel "Screen": Stretch (default) / Wide / 4:3. Wide = `ios.wideMode = "true"`.
- Pop-in cause 1: the stage's 6x6 block grid is drawn only inside a view wedge (`func_8006D95C`, two rays at yaw +/- a0/2). `[[widescreen.cull.angle]]` at 0x8006D1C4 (600) and 0x8006D24C (780) with the new framework option `[widescreen.cull] angle_full = true` (immediate is a whole angle: widened as 2 x widen(a0/2)). Live: 600 -> 920.
- Pop-in cause 2: only the first of the three stage polygon builders had its x culls widened; triangles (0x8006CDEC) and the third builder (0x8006CED8) now are too.
- Native-wide projection correction (exact X for GTE-clamped vertices) is on in Wide mode; it never triggered in 70 test rounds, so the edge smear is probably not saturation. Still open: the smear seen once on Paul's street stage.
- game.toml changes now re-run the iOS configure (CMAKE_CONFIGURE_DEPENDS): before, an edit could stay out of the app.
- Logs: tekken3.log + tekken3-1..5.log; versus sessions get versus-<date>-<time>.log (last 5).
