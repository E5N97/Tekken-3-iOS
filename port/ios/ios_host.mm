// ios_host.mm - what the game needs from iOS before it starts (ios.cmake).
//
// The runtime resolves every file next to its executable (game.toml, bios/,
// mods/, settings, saves) and writes some of them. On iOS the app bundle is
// read-only, so the runtime runs from a writable root instead,
// Library/Application Support/Tekken3, where each bundled file is linked
// back into the bundle (the links are remade every start: an app update
// moves the bundle). Saves live in Documents/Saves, where the Files app shows
// them.
//
// The launcher (ios_launcher.mm) calls t3_ios_prepare_runtime first.
#include "ios_host.h"
#include "ios_versus.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#include <cstdio>
#include <cstdlib>
#include <string>
#include <unistd.h>

namespace {

NSFileManager *fm() { return NSFileManager.defaultManager; }

NSString *documents_dir() {
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}

NSString *runtime_root() {
    NSString *support =
        NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [support stringByAppendingPathComponent:@"Tekken3"];
}

// Links `name` in `dir` to the same name in `target`, replacing a link from an earlier install. A real file or folder
// the runtime made there is kept.
void link_item(NSString *dir, NSString *target, NSString *name) {
    NSString *link = [dir stringByAppendingPathComponent:name];
    NSDictionary *attrs = [fm() attributesOfItemAtPath:link error:nil];
    if (attrs && ![attrs.fileType isEqualToString:NSFileTypeSymbolicLink])
        return;
    [fm() removeItemAtPath:link error:nil];
    [fm() createSymbolicLinkAtPath:link withDestinationPath:[target stringByAppendingPathComponent:name] error:nil];
}

// Links every bundled runtime file into the root. mods/ is a real folder of links instead, because the launcher
// writes the mod selection (mods/state.toml) there; game.toml is written by the launcher for each start
// (t3_ios_write_game_config).
void link_bundle_into(NSString *root, NSString *exe_name) {
    NSString *bundle = NSBundle.mainBundle.bundlePath;
    NSSet<NSString *> *skip = [NSSet setWithArray:@[
        exe_name, @"Info.plist", @"PkgInfo", @"_CodeSignature", @"embedded.mobileprovision", @"game",
        @"LauncherArt.png", @"Frameworks", @"game.toml", @"mods"
    ]];
    for (NSString *name in [fm() contentsOfDirectoryAtPath:bundle error:nil]) {
        if ([skip containsObject:name] || [name hasSuffix:@".lproj"] || [name hasSuffix:@".car"] ||
            [name hasPrefix:@"AppIcon"])
            continue;
        link_item(root, bundle, name);
    }
    NSString *mods = [root stringByAppendingPathComponent:@"mods"];
    NSDictionary *attrs = [fm() attributesOfItemAtPath:mods error:nil];
    if ([attrs.fileType isEqualToString:NSFileTypeSymbolicLink])
        [fm() removeItemAtPath:mods error:nil];  // an earlier build linked the whole folder
    [fm() createDirectoryAtPath:mods withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *bundled_mods = [bundle stringByAppendingPathComponent:@"mods"];
    for (NSString *name in [fm() contentsOfDirectoryAtPath:bundled_mods error:nil])
        link_item(mods, bundled_mods, name);

    NSString *saves = [documents_dir() stringByAppendingPathComponent:@"Saves"];
    [fm() createDirectoryAtPath:saves withIntermediateDirectories:YES attributes:nil error:nil];
    // remade each start: an app update moves the data container
    NSString *saves_link = [root stringByAppendingPathComponent:@"saves"];
    NSDictionary *saves_attrs = [fm() attributesOfItemAtPath:saves_link error:nil];
    if (!saves_attrs || [saves_attrs.fileType isEqualToString:NSFileTypeSymbolicLink]) {
        [fm() removeItemAtPath:saves_link error:nil];
        [fm() createSymbolicLinkAtPath:saves_link withDestinationPath:saves error:nil];
    }
}

std::string g_exe_path;  // argv[0] for the rest of the run

}  // namespace

std::string t3_ios_runtime_root() { return runtime_root().UTF8String; }

// The runtime's output (and the iOS host's own lines) into Documents/Logs/tekken3.log, the previous run's kept as
// tekken3-prev.log: under LiveContainer nothing else sees stdout or stderr.
static NSString *g_log_path;  // this launch's log

// A versus session starts after the app (and its log) did: the log becomes multiplayer-<date>-<time>.log.
void t3_ios_log_multiplayer() {
    if (!g_log_path || ![g_log_path.lastPathComponent hasPrefix:@"singleplayer-"]) return;
    NSString *to = [g_log_path.stringByDeletingLastPathComponent stringByAppendingPathComponent:
        [g_log_path.lastPathComponent stringByReplacingOccurrencesOfString:@"singleplayer-" withString:@"multiplayer-"]];
    if (rename(g_log_path.fileSystemRepresentation, to.fileSystemRepresentation) == 0)  // the open log follows
        g_log_path = to;
}

static void redirect_output() {
    NSString *logs = [documents_dir() stringByAppendingPathComponent:@"Logs"];
    [fm() createDirectoryAtPath:logs withIntermediateDirectories:YES attributes:nil error:nil];
    // multiplayer-<date>-<time>.log or singleplayer-<date>-<time>.log; the last 6 of each are kept.
    NSString *kind = t3_versus_session_pending() ? @"multiplayer" : @"singleplayer";
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd-HHmm";
    NSString *log = [logs stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@.log", kind,
                                                                                    [f stringFromDate:NSDate.date]]];
    NSMutableArray<NSString *> *old = [NSMutableArray array];
    for (NSString *n in [fm() contentsOfDirectoryAtPath:logs error:nil])
        if ([n hasPrefix:kind]) [old addObject:n];
    [old sortUsingSelector:@selector(compare:)];
    while (old.count >= 6) {
        [fm() removeItemAtPath:[logs stringByAppendingPathComponent:old.firstObject] error:nil];
        [old removeObjectAtIndex:0];
    }
    for (NSString *n in [fm() contentsOfDirectoryAtPath:logs error:nil])  // the old names
        if ([n hasPrefix:@"tekken3"]) [fm() removeItemAtPath:[logs stringByAppendingPathComponent:n] error:nil];
    g_log_path = log;
    if (freopen(log.fileSystemRepresentation, "w", stdout))
        setvbuf(stdout, nullptr, _IOLBF, 0);
    if (freopen(log.fileSystemRepresentation, "a", stderr))
        setvbuf(stderr, nullptr, _IOLBF, 0);
}

void t3_ios_prepare_runtime(char **argv) {
    @autoreleasepool {
        // Tekken 3 defaults: temporal MetalFX from 960p, dynamic resolution on, 60 fps, clean (non-PS1) look.
        [NSUserDefaults.standardUserDefaults registerDefaults:@{
            @"ios.dynamicRes" : @YES,
            @"ios.perfMode" : @"balanced",
            @"ios.lowPower" : @NO,
            @"ios.upscaler" : @"temporal",
            @"ios.lowPowerUpscaler" : @"spatial",
            @"ios.frameCap" : @60,
            @"ios.ps1Affine" : @NO,
            @"ios.ps1Wobble" : @YES,
            @"ios.renderLines" : @"960",
        }];
        if (const char *set = getenv("T3_SET")) {  // testing: "key=value,..." settings for this run (1/0 are switches)
            for (NSString *kv in [@(set) componentsSeparatedByString:@","]) {
                NSArray<NSString *> *p = [kv componentsSeparatedByString:@"="];
                if (p.count != 2) continue;
                if ([p[1] isEqualToString:@"1"] || [p[1] isEqualToString:@"0"])
                    [NSUserDefaults.standardUserDefaults setBool:[p[1] isEqualToString:@"1"] forKey:p[0]];
                else
                    [NSUserDefaults.standardUserDefaults setObject:p[1] forKey:p[0]];
            }
        }
        if (!getenv("T3_LOG_CONSOLE"))  // development: keep the console (simctl --console-pty)
            redirect_output();
        NSString *root = runtime_root();
        [fm() createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *exe_name = [NSString stringWithUTF8String:argv[0]].lastPathComponent;
        link_bundle_into(root, exe_name);
        g_exe_path = [root stringByAppendingPathComponent:exe_name].UTF8String;
        argv[0] = (char *)g_exe_path.c_str();
        chdir(root.fileSystemRepresentation);
        setenv("PSX_P1_KEYBOARD_TOO", "1", 0);  // a keyboard plays player 1 beside the controller
    }
}

// gpu_gl_renderer.c calls glClearDepth directly; OpenGLES has only
// glClearDepthf. The GL renderer never starts on iOS (ios.cmake), so this is
// unreachable.
extern "C" void glClearDepth(double) {
    std::fprintf(stderr, "tekken3-ios: glClearDepth called, but iOS has no OpenGL renderer\n");
    std::abort();
}

// ---- the settings the game reads at start --------------------------------------------------------------------
// The settings panel (ios.* in NSUserDefaults) decides; these turn them into the runtime's own files, as the desktop
// launcher does (launcher_native/hl_launcher.cpp write_mod_state).

std::string t3_ios_aspect() {
    NSString *v = [NSUserDefaults.standardUserDefaults stringForKey:@"ios.aspect"];
    return v ? v.UTF8String : "screen";  // the screen's own shape: no bars, nothing cropped
}

// The shape the game itself runs at. Widescreen on is a stretch for now: the game at its own 4:3 (none of the
// widescreen patches), the picture stretched to the screen by the presenter. ios.wideMode = "true" (hidden until
// it is right) keeps true widescreen: the game drawn out to the screen's shape.
std::string t3_ios_game_aspect() {
    const std::string a = t3_ios_aspect();
    if (a == "4:3")
        return a;
    return [[NSUserDefaults.standardUserDefaults stringForKey:@"ios.wideMode"] isEqualToString:@"true"] ? a : "4:3";
}

std::string t3_versus_own_aspect() {
    // A value the widescreen mod's manifest accepts (choices: screen, 16:9, 4:3): any other W:H made the game
    // refuse to launch ("invalid value for aspect"). Both devices play at 16:9 and each presenter fills its screen.
    return t3_ios_game_aspect() == "4:3" ? "4:3" : "16:9";
    if (t3_ios_game_aspect() == "4:3")
        return "4:3";
    // the screen's own shape, landscape, in lowest terms
    // Main thread only (t3_versus_start): no hop to it from another thread, which can deadlock.
    const CGSize px = NSThread.isMainThread ? UIScreen.mainScreen.nativeBounds.size : CGSizeMake(16, 9);
    long w = (long)std::max(px.width, px.height), h = (long)std::min(px.width, px.height);
    if (w <= 0 || h <= 0)
        return "16:9";
    // the closest W:H with both under 100 (the runtime's limit): 2868x1320 -> 89:41, 2752x2064 -> 4:3
    const double r = (double)w / (double)h;
    long bn = 16, bd = 9;
    double best = 1e9;
    for (long d = 1; d <= 99; ++d) {
        const long n = std::lround(r * d);
        if (n < 1 || n > 99) continue;
        const double e = std::fabs((double)n / d - r);
        if (e < best - 1e-12) { best = e; bn = n; bd = d; }
    }
    return std::to_string(bn) + ":" + std::to_string(bd);
}

std::string t3_ios_render_lines() {
    return "960";  // 2x Tekken 3's 480 lines (fixed: the panel no longer offers it)
}

static void write_file(NSString *path, const std::string &text) {
    NSDictionary *attrs = [fm() attributesOfItemAtPath:path error:nil];
    if ([attrs.fileType isEqualToString:NSFileTypeSymbolicLink])
        [fm() removeItemAtPath:path error:nil];
    [@(text.c_str()) writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

void t3_ios_write_game_config() {
    @autoreleasepool {
        NSString *bundled = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"game.toml"];
        NSMutableString *t = [[NSString stringWithContentsOfFile:bundled encoding:NSUTF8StringEncoding error:nil]
            mutableCopy];
        if (!t)
            return;
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"internal_resolution = \"[^\"]*\""
                                                                            options:0
                                                                              error:nil];
        NSString *line = [NSString stringWithFormat:@"internal_resolution = \"%s\"", t3_ios_render_lines().c_str()];
        [re replaceMatchesInString:t options:0 range:NSMakeRange(0, t.length) withTemplate:line];
        // PS1 look: texture warping off = perspective-correct textures on 3D polygons.
        const bool affine = false;  // clean look, fixed: perspective-correct textures
        [t replaceOccurrencesOfString:@"[video]\n"
                           withString:[NSString stringWithFormat:@"[video]\nperspective_texturing = %s\n",
                                                                 affine ? "false" : "true"]
                              options:0
                                range:NSMakeRange(0, t.length)];
        // Player 1 on the first controller (a release build's default is the keyboard: the desktop launcher assigns
        // the pad, and iOS has none of its own). A keyboard plays player 1 too (PSX_P1_KEYBOARD_TOO, set at start):
        // an iPad's Magic Keyboard, or a phone's Bluetooth one.
        // Tekken 3 local versus: the second controller plays player 2 (each seat claims its own pad).
        [t replaceOccurrencesOfString:@"[controller]\n"
                           withString:@"[controller]\np1_device = \"gamepad\"\np2_device = \"gamepad\"\n"
                              options:0
                                range:NSMakeRange(0, t.length)];
        // Versus: both devices boot with the same versus memory card (the host's, sent before Play), so the two
        // games match and versus progress lasts. Their own single-player saves are untouched.
        if (t3_versus_session_pending()) {
            NSString *vs = [runtime_root() stringByAppendingPathComponent:@"versus_saves"];
            // kept between sessions: the host's card reached the guest before Play (ios_versus.mm)
            [fm() createDirectoryAtPath:vs withIntermediateDirectories:YES attributes:nil error:nil];
            [t replaceOccurrencesOfString:@"memcard_dir = \"saves\""
                               withString:@"memcard_dir = \"versus_saves\""
                                  options:0
                                    range:NSMakeRange(0, t.length)];
        }
        write_file([runtime_root() stringByAppendingPathComponent:@"game.toml"], t.UTF8String);
    }
}

void t3_ios_write_mod_state() {
    std::string t = "format_version = 2\n";
    for (const char *p : {"psx.enhancement.hd-textures", "psx.enhancement.cd-speed", "psx.enhancement.pgxp",
                          "tekken3.enhancements"})
        t += std::string("\n[[package]]\nid = \"") + p + "\"\n";
    auto feature = [&](const char *pkg, const char *id, bool on) {
        t += std::string("\n[[feature]]\npackage_id = \"") + pkg + "\"\nid = \"" + id + "\"\nenabled = " +
             (on ? "true" : "false") + "\n";
    };
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    // HD textures are off for good (the owner's call: no visible gain, CPU and heat). The copy an earlier build
    // put in Documents is removed to give the space back.
    feature("psx.enhancement.hd-textures", "hd-textures", false);
    @autoreleasepool {
        NSString *pack = [[documents_dir() stringByAppendingPathComponent:@"Textures"]
            stringByAppendingPathComponent:@"SLUS-00402"];
        NSString *marker = [pack stringByAppendingPathComponent:@"replacements/.tekken3-pack"];
        if ([fm() fileExistsAtPath:marker])  // only the app's own copy; a player's own pack is left alone
            [fm() removeItemAtPath:[pack stringByAppendingPathComponent:@"replacements"] error:nil];
    }
    // Faster disc reads shorten the loading screens; game logic never sees a different frame count in a match.
    feature("psx.enhancement.cd-speed", "cd-speed", false);
    t += "\n[feature.values]\nmultiplier = \"2\"\n";
    // PS1 look: vertex wobble off = PGXP sub-pixel vertices (presentation only; the guest's VRAM stays exact).
    feature("psx.enhancement.pgxp", "pgxp", false);  // fixed: whole-pixel vertices (no PGXP cost)
    feature("tekken3.enhancements", "state-hash", false);  // versus hashes on its own (t3_lockstep.c); none in solo play
    // Tekken 3 widescreen: the stage drawn to the screen's own shape (mods/src/t3_widescreen.c).
    // Versus: both games use the host's shape (see t3_versus_session_aspect).
    const std::string aspect = t3_versus_session_pending() ? t3_versus_session_aspect() : t3_ios_game_aspect();
    feature("tekken3.enhancements", "widescreen", aspect != "4:3");
    t += "\n[feature.values]\naspect = \"" + aspect + "\"\n";
    @autoreleasepool {
        write_file([runtime_root() stringByAppendingPathComponent:@"mods/state.toml"], t);
    }
}
