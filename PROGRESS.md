# Progress

Updated 2026-12-29, for version 1.1.

**Released and maintained.** The game is playable on iPhone and iPad, and gets small fixes and tweaks from time to
time. See the [README](README.md) to install it and [Releases](../../releases) for the builds.

## What works

| Area | State |
|---|---|
| Game | Statically recompiled ARM64 code: logos, intro, menus, arcade and versus fights |
| Performance | A locked 60 fps on an iPhone 15 Pro Max and 17 Pro Max at normal temperature |
| Picture | Metal renderer at 960p. Quality (MetalFX temporal), Balanced (MetalFX spatial, the default) or Low power (a plain stretch). It steps down by itself while the device is hot |
| Screen shape | Stretch (the default), Wide (fights drawn out to the screen's real shape) or 4:3 |
| Launcher | Disc check, import from a folder or a ZIP |
| Input | Controllers for two players, keyboard, touch controls |
| Versus on two devices | Lockstep over the local network, with a versus save shared by both devices |
| Play Together | Through Helix 3.0: guests' controllers are seated by their Helix player number (new in 1.1) |

## Known limits

- **Wide:** textures were once seen smearing at the far edges of Paul's street stage. The cause isn't known.
- **Code modules:** the small code modules the game loads from `TEKKEN3.BNS` run on psxrecomp's interpreter on iOS,
  because the game patches them after loading (see [PLAN.md](PLAN.md), 1.2).
- **Controls:** controller buttons can't be remapped inside the app.
- **Frame rate:** the game runs at its original 60 fps; there is no 90 or 120 fps interpolation.

## Decisions

- **psxrecomp** rather than a new recompiler: it already did everything the port needed.
- **Generated C is not committed**, because it is derived from the disc. Rebuild it with
  `python3 port/psxrecomp/psxrecomp_cli.py generate --config port/game.toml`.
- **Metal 3, not Metal 4:** a Metal 4 renderer was tried and stalled the GPU on a device.
- **No HD textures:** they were tried and removed (no visible gain, more heat).

## Notes on true widescreen

- **Stage blocks popping in:** the stage's 6x6 block grid is drawn only inside a view wedge (`func_8006D95C`, two rays
  at yaw +/- a0/2). `[[widescreen.cull.angle]]` at 0x8006D1C4 (600) and 0x8006D24C (780) widens it, with
  `[widescreen.cull] angle_full = true` because the immediate is a whole angle.
- **Stage polygons popping in:** all three stage polygon builders have their x culls widened, including the triangles
  (0x8006CDEC) and the third builder (0x8006CED8).
- **Edge smear:** the exact-X correction for GTE-clamped vertices is on in Wide, but never triggered in 70 test
  rounds, so GTE saturation is probably not the cause of the smear above.
- `func_8006CC98` builds stage polygons from GTE-projected vertices; it is not a 2D backdrop.

## Logs

`Documents/Logs`, named `singleplayer-<date>-<time>.log` or `multiplayer-<date>-<time>.log`; the last 6 of each are
kept.
