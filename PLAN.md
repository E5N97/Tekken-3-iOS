# Tekken 3 HD: plan

Static recompilation of Tekken 3 (USA, SLUS-00402) for iOS, iPadOS and macOS, for personal use with your own
disc. The original game logic (physics, hitboxes, frame data, throws) runs unmodified as recompiled ARM64 code.
The HD presentation is layered on top. No disc data, and nothing generated from it, goes into git.

## 1. Findings

### 1.1 Hercules: what's reusable (nearly all of it)

Your Hercules port isn't a hand-written lifter. It's built on **psxrecomp**, a general PS1 static recompiler
(MIPS→C, GTE, GPU, SPU, CD-ROM, MDEC, SIO/pads, memory cards, OpenBIOS, savestates, netplay, mods). Tekken 3 uses
the same framework copy, with your Hercules patches 0001–0013 already applied, vendored at `port/psxrecomp`.

| Layer | Source | Status for Tekken 3 |
|---|---|---|
| MIPS lifter (`recompiler/`) | psxrecomp, as-is | Lifted the 1.16 MB EXE into 2,979 functions (1.8 M lines of C) on the first run |
| GTE | `runtime/src/gte.cpp` | As-is; the fights render correctly |
| GPU | software rasteriser (authoritative VRAM) + backends | As-is. iOS uses Hercules' Metal backend |
| SPU / CD-ROM / XA / CD-DA / MDEC | runtime | As-is; intro, music and FMV play |
| BIOS | OpenBIOS (MIT, bundled), recompiled | As-is: no Sony BIOS needed |
| Memory cards | runtime `saves/` | As-is |
| Determinism | HLE thread scheduler, guest-cycle timing | Verified: two boots give identical state hashes for 2,299 frames |
| iOS host (`port/ios/`) | Hercules `port/ios`, renamed `herc_`→`t3_` | Adapted (see 1.3) |

The one probe-tool bug: `probe_disc.py` assumed the boot EXE sits in the disc root. Tekken 3's is in `\TEKKEN3\`.
Fixed in the vendored copy (it now walks the SYSTEM.CNF path).

### 1.2 Disc layout and overlays

```
SYSTEM.CNF          BOOT = cdrom:\TEKKEN3\SLUS_004.02
TEKKEN3/SLUS_004.02 1.16 MB PS-X EXE, load 0x80010000, text 0x121000, entry 0x80079C70
TEKKEN3/TEKKEN3.XAS 511 MB   XA-ADPCM streams + STR movies (streamed, not code)
TEKKEN3/TEKKEN3.BNS  38 MB   container: stage/character data AND small code modules
TEKKEN3/TEKKEN3.DA   24 MB   data archive
TEKKEN3/TEKKEN3.DMY  24 MB   padding / dummy
Track 2, 3           CD-DA audio
```

- Almost all code is in the boot EXE (it fills over half of the 2 MB of RAM), so static recompilation covers boot,
  menus and the whole fighting engine.
- **Overlays.** Tekken 3 streams small code modules (4–8 KB windows seen so far, at 0x800DA000–0x800E2000 and
  0x8010D000–0x80111000) from **TEKKEN3.BNS**. They're stored uncompressed, but the game **patches them after
  loading** (relocation or fix-ups), so the bytes in RAM no longer match the disc. That breaks the framework's
  simple `fixed_address_extents` AOT method.
  - Mac: they're captured and compiled natively the first time they run (psxrecomp tier 2), and cached.
  - iOS: no runtime compiler is allowed (no JIT), so they run on psxrecomp's interpreter (plain C, allowed). They're
    small, so the cost should be low. **To verify on device.**
  - To fix properly: reverse-engineer the BNS module loader (header table at BNS+0x48 holds 0x800Dxxxx
    pointers), then declare a `tagged_relocated_files` / `counted_relocated_members` AOT profile in
    `port/aot/overlays.json`. That compiles every module ahead of time from disc bytes (`tools/t3_overlay_scan.py`
    maps resident modules).

### 1.3 Shared launcher and overlay

I read Hercules (`port/ios`), Rayman Legends (`legends/ios`) and NFSMW (`NFSMW_IOS`, a Swift app with its own
`kit`). Hercules and Rayman share one design, which came from NFSMW's kit: a Liquid Glass launcher, a settings
panel over the game, a controller bubble, and `ios.*` keys in NSUserDefaults.

| Piece | Reusable as-is | Adapted for Tekken 3 | Extract to shared code |
|---|---|---|---|
| Launcher (`ios_launcher.mm`) | layout, glass buttons, pad navigation, controller glyphs, import from folder/ZIP, save export/import | title, disc check (SLUS-00402 SHA-1), placeholder cover marked PLACEHOLDER, a **Versus** screen | the `Launcher` model + `RecompLauncherView` (identical in Hercules and Rayman apart from strings and the disc/game model) |
| Disc model (`ios_disc.mm`) | cue/bin checks, hashing with cache, import | release table → Tekken 3, exposes the SHA-1 for versus | PS1-only; shared between PS1 ports |
| Settings panel (`ios_overlay.mm`) | glass panel, tabs, rows, restart card, controller cards, touch editor, open gestures | render steps 960p/1440p/1920p, dynamic res, frame cap, temporal/spatial/off, PS1-look, texture pack | the panel shell (rows/sections/restart/gestures); options stay per game |
| Controller hints / bubble | as-is | none | yes |
| Touch controls (`ios_touch.mm`) | as-is (PS layout) | none | PS1 ports |
| Presenter + Metal renderer | as-is | + MetalFX temporal, frame cap | PS1 ports |
| Settings storage | `ios.*` in NSUserDefaults → written into game.toml/mods/state.toml at launch | new keys: `ios.dynamicRes`, `ios.frameCap`, `ios.ps1Affine`, `ios.ps1Wobble`, `ios.texturePack` | the key scheme |

**Open gestures, and how they differ from your brief:** all your ports open the panel with **L3+R3 pressed
together** (it toggles on press, with no 1-second hold), a **three-finger tap** (or a three-finger hold for 0.6 s),
and **Cmd+S** on a keyboard. Tekken 3 keeps exactly that to match the family. A 1-second L3+R3 hold isn't
implemented anywhere, so tell me if you want it in every port.

**Shared module proposal (not done: your other projects are untouched):** a Swift package or an Obj-C++ static
library, `RecompKit`, containing:

- `LauncherView` + `LauncherModel` (games supply a `GameModel`: check/import/title/art)
- `SettingsPanel` (games register sections and rows)
- `ControllerBubble`, `TouchControls`
- `PadGlyphs`

Hercules, Rayman and Tekken 3 would then depend on it. NFSMW (Swift, its own kit) would adopt it last. This needs
your OK, because it touches the other three repos.

## 2. Architecture

```
port/
  psxrecomp/            framework (vendored, Hercules-patched; see 1.1)
  game.toml             Tekken 3 config (disc digests, widescreen, 480-line reference)
  seeds/                function seeds (EXE JAL targets)
  generated/            lifted C (git-ignored, regenerate: README)
  mods/
    preloaded/          tekken3.enhancements package (widescreen, state-hash, versus)
    src/t3_enhancements.c   widescreen aspect, per-frame state hash
    src/t3_lockstep.c       lockstep versus core (platform-neutral)
    src/t3_lockstep_udp.c   Mac/LAN development transport
  ios/                  iOS host (from Hercules) + ios_versus.mm (MultipeerConnectivity)
tools/                  disc_ls.py, t3_drive.py (debug input), t3_overlay_scan.py, texture_upscale.py
```

- **Game state vs renderer.** The software rasteriser owns the guest VRAM (CPU, exact). The Metal backend draws
  the high-resolution picture on the GPU from the same commands. Game state never depends on the render scale,
  upscaler or PS1-look settings, which is what makes lockstep safe.
- **Timing.** The simulation is locked to guest VBlank at 60 Hz (NTSC). Frame caps only change presentation.
- **Determinism.** No wall clock reaches the guest, the BIOS scheduler is the deterministic HLE one, CD/SPU/timers
  run on guest cycles, and RNG is the game's own (seeded from its own counters). `tekken3.state-hash` hashes RAM,
  scratchpad, VRAM + GPU, SPU and CD-ROM every frame (`T3_STATE_HASH_LOG=<file>`).
- **Platform isolation.** iOS code lives only in `port/ios` (`T3_IOS`). The Mac build never sees it.

## 3. Phases

| Phase | Content | State |
|---|---|---|
| 0 | Research, this plan | done |
| 1 | Lift EXE, runtime, boot → title → match, determinism, state hash | done on Mac; iOS builds; BNS overlays interpreted on iOS |
| 2 | Metal renderer, depth from GTE z, MetalFX temporal with motion vectors, spatial fallback, PS1-look toggles | partly: Metal renderer + spatial + temporal (zero motion + reactive mask) + PS1-look; **depth buffer and per-object motion vectors not built** |
| 3 | Shared launcher + overlay, options | done (integration); shared-module extraction awaits your OK |
| 4 | Keyboard, gamepads, rebinding, touch | inherited: GameController pads (two pads = P1/P2), keyboard as P1, touch. In-app rebinding UI not built (keybinds.ini only) |
| 5 | Texture replacement, dump, AI upscale script | framework dump + replace (Mac/OpenGL displays them); script done; **Metal display of replacements not built** |
| 6 | Lockstep versus on two devices | built: MultipeerConnectivity, disc SHA-1 + build check, inputs only, per-frame hash compare; verified with two Mac instances |
| 7 | HD models | not started |

## 4. Risks

1. **BNS overlays on iOS** run interpreted until the loader is reverse-engineered (performance, to verify).
2. **Temporal MetalFX without motion vectors.** The reactive mask avoids ghosting on fighters, but the gain over
   spatial is limited until the renderer emits per-object motion and sub-pixel jitter (Phase 2 remainder:
   `gr_set_depth_triangle` gives GTE z per vertex, so the depth half has a clean hook).
3. **Widescreen** shows the stage's 2D sky/backdrop stretching at the far left/right edges. Like Hercules'
   backdrop hooks, it needs Tekken-specific instruction hooks on the backdrop builder.
4. **Lockstep pacing.** Each frame waits for the peer, so a slow or hot device slows both. The 2-frame input delay
   suits a local link; over a congested one, rollback would be the upgrade (design note in `t3_lockstep.c`).
5. **Metal 4.** The iOS renderer and presenter are Hercules' Metal 3 path (MTLCommandQueue). Rayman's Metal 4
   backend (argument tables, residency sets) is the model for porting it. Not done.
