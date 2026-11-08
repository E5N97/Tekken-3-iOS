# Tekken 3 — Native for iPhone and iPad

A native iOS build of Tekken 3 (PlayStation, 1998), made by **static recompilation**: the game's own MIPS code is
translated to C ahead of time and compiled for Apple silicon, with a Metal renderer, MetalFX upscaling, native audio
and native controller support. There is no emulator.

> **You need your own copy of the game.** This repository and the `Tekken3-NGF.ipa` build contain **no game
> files**: no disc, no music, no movies, no textures. You add your own copy of the disc the first time you open the
> app. Nothing here is meant to be shared with the game included.

This project is not affiliated with or endorsed by Bandai Namco. *Tekken* is a trademark of Bandai Namco
Entertainment Inc.

## What you need

- **Your own disc image of Tekken 3 (USA), SLUS-00402**: one `.cue` file and its `.bin` files (usually three:
  `Tekken 3 (USA) (Track 1).bin`, `(Track 2)`, `(Track 3)`). The app checks the disc and turns away other
  versions.
- An iPhone or iPad on **iOS 26** or later.
- **[LiveContainer](https://github.com/LiveContainer/LiveContainer)**, SideStore or a similar installer.

## Install

1. Download **`Tekken3-NGF.ipa`** from [Releases](../../releases).
2. Install it with LiveContainer (or SideStore), then **open the app once**. It says "Disc not found": that's
   expected, and it means the app's folders now exist.
3. Add your disc, using **one** of the two ways below.

### Way 1 (easiest): import from inside the app

1. Put your `.cue` and `.bin` files in one folder, or zip that folder. Then move the folder or ZIP to your iPhone
   or iPad: **AirDrop**, **iCloud Drive**, or a cable to your computer all work.
2. Open Tekken 3. On the start screen choose **Import disc folder…** (for a folder) or **Import disc ZIP…** (for a
   ZIP).
3. Pick your folder or ZIP in the window that opens. The app copies the disc in and checks it. When it says
   **Ready**, press **Play**.

### Way 2: copy the files yourself with the Files app

The app reads the disc from a folder named exactly **`game`** inside its **Documents** folder.

1. Open the **Files** app → **Browse** → **On My iPhone** (or **On My iPad**).
2. Find the app's Documents folder:
   - **LiveContainer**: **LiveContainer** → **Data** → **Application** → the Tekken 3 folder (its long name is
     shown in LiveContainer's settings for the app) → **Documents**.
   - **SideStore** (installed as a normal app): **Tekken 3** → that is the Documents folder.
3. In Documents, make a new folder and name it exactly **`game`** (all lower case).
4. Copy your `.cue` and all of its `.bin` files into **`game`**. A folder inside `game` holding them is fine too.

   You should end up with something like:

   ```
   Documents/
     game/
       Tekken 3 (USA).cue
       Tekken 3 (USA) (Track 1).bin
       Tekken 3 (USA) (Track 2).bin
       Tekken 3 (USA) (Track 3).bin
   ```

5. Open Tekken 3 again. It finds the disc and says **Ready**. Press **Play**.

The first check of a new disc takes a few seconds. Your saves are kept in **Documents/Saves**, and stay there if
you replace the disc.

## Playing

- **Controllers:** any MFi, PlayStation or Xbox controller (a Backbone works). The first is player 1, a second
  is player 2.
- **Touch controls:** hold one finger still on the screen to show them. They hide when you use a controller.
- **Settings:** press **L3 + R3**, tap with three fingers, or press **Cmd+S** on a keyboard.
  - **Screen:** **Stretch** (default) fills the screen with the arcade picture. **Wide** draws fights out to
    your screen's real shape. **4:3** is the original with bars.
  - **Performance:** **Quality** (MetalFX temporal), **Balanced** (MetalFX spatial, default) or **Low power**
    (a plain stretch, coolest). The picture also steps down by itself while the device is hot.
- **Versus on two devices:** both devices on the same Wi-Fi (or just near each other). In the launcher choose
  **Versus on two devices**. One person picks **Host**, the other **Join**, then both press **Play versus**. The
  host's versus save (unlocked characters, options) is shared, so progress made in versus is kept on both.
- **Logs:** `Documents/Logs`, named `singleplayer-<date>-<time>.log` or `multiplayer-<date>-<time>.log`.

## Changes

- **Performance:** a locked 60 fps on an iPhone 15 Pro Max and 17 Pro Max at normal temperature. The KO and
  round-end stall is fixed, a GPU fault that froze the picture is fixed, and HD textures were removed (no visible
  gain, more heat).
- **Widescreen:** Stretch fills every screen. Wide fixes the stage pieces that popped in at the screen edges.
- **Versus:** works across different iPhone models, uses a faster UDP link, and keeps a shared versus save.

## Build it yourself (developers)

```sh
# once: the recompiler and the OpenBIOS backend
cmake -S port/psxrecomp/recompiler -B port/psxrecomp/recompiler/build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build port/psxrecomp/recompiler/build
(cd port/psxrecomp && bash tools/regen_bios.sh --config bios/OpenBIOS.toml)

# your disc: port/disc/ holds the .cue + 3 .bin (links are fine) and the extracted EXE
python3 tools/disc_ls.py "port/disc/Tekken 3 (USA) (Track 1).bin" --extract TEKKEN3/SLUS_004.02 port/disc/SLUS_004.02
python3 port/psxrecomp/psxrecomp_cli.py generate --config port/game.toml

# Mac
cmake -S port -B port/build-mac -G Ninja -DCMAKE_BUILD_TYPE=Release && cmake --build port/build-mac --target psx-runtime
# iOS (add -DT3_IOS_BUNDLE_DISC=$PWD/port/disc to put your disc inside your own IPA)
cmake -S port -B port/build-ios -G Ninja -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos \
      -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_BUILD_TYPE=Release -DPSX_ENABLE_VULKAN=OFF
cmake --build port/build-ios --target psx-runtime
```

Package: `Payload/Tekken_3_HD.app` zipped as an `.ipa`, then installed with Helix/LiveContainer.


More detail: [PLAN.md](PLAN.md) (design) and [PROGRESS.md](PROGRESS.md) (status and open issues).
