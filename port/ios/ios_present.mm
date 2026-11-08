// ios_present.mm - the iOS presenter (psx_host_present_register).
//
// A frame from the Metal renderer (ios_metal_renderer.mm) stays on the GPU:
//   1. crop: the shown region of its targets becomes MetalFX's inputs: colour (BGRA), depth (GTE z), motion
//      (per-object, from vertex identities) and the HUD layer (BGRA with coverage),
//   2. MetalFX temporal (MTLFXTemporalScaler) upscales the scene to the size shown, with the frame's jitter;
//      its history restarts on cuts and round transitions (the renderer's reset), and after movies,
//   3. final: the upscaled scene and, over it, the HUD layer at its own resolution with sharp edges, into the
//      drawable.
// Movies (24-bit) and the software renderer's frames are CPU pixels: drawn sharp-bilinear, no MetalFX.
// Widescreen draws to the screen's own shape, so the picture fills it; 4:3 and movies keep bars.
// The game simulates 60 frames a second whatever is shown; frame cap 30 draws every other one.
#include "ios_present.h"
#include "ios_overlay.h"
#include "ios_metal_renderer.h"
#include "psx_game_launcher.h"
uint64_t t3_gpu_take_present_us(void);

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#if T3_HAVE_METALFX
#import <MetalFX/MetalFX.h>
#endif
#import <QuartzCore/CAMetalLayer.h>
#import <UIKit/UIKit.h>

#include <SDL3/SDL.h>

#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>

namespace {

const char *kShaders = R"(
#include <metal_stdlib>
using namespace metal;
struct V { float4 pos [[position]]; float2 uv; };
// uvr: the part of the picture the viewport shows (offset xy, size zw)
vertex V vs(uint vid [[vertex_id]], constant float4 &uvr [[buffer(0)]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    V o; o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0); o.uv = uvr.xy + float2(p.x, 1.0 - p.y) * uvr.zw;
    return o;
}
static float4 rgb555(ushort pix) {
    int r5 = pix & 0x1F, g5 = (pix >> 5) & 0x1F, b5 = (pix >> 10) & 0x1F;
    return float4(float((r5 << 3) | (r5 >> 2)), float((g5 << 3) | (g5 >> 2)), float((b5 << 3) | (b5 >> 2)), 255.0) / 255.0;
}
// 1. crop + decode the region of the renderer's targets
struct CropOut { float4 c [[color(0)]]; half2 m [[color(1)]]; float4 h [[color(2)]]; float d [[depth(any)]]; };
struct CropArgs { int4 rect; float2 motion_sign; };
vertex V crop_vs(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    V o; o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0); o.uv = float2(p.x, 1.0 - p.y);
    return o;
}
fragment CropOut crop_fs(V in [[stage_in]], texture2d<ushort, access::read> scene [[texture(0)]],
                         depth2d<float, access::read> depth [[texture(1)]],
                         texture2d<half, access::read> motion [[texture(2)]],
                         texture2d<ushort, access::read> hud [[texture(3)]], constant CropArgs &a [[buffer(0)]]) {
    uint2 at = uint2(int2(in.pos.xy) + a.rect.xy);
    at = min(at, uint2(scene.get_width() - 1, scene.get_height() - 1));
    CropOut o;
    o.c = rgb555(scene.read(at).r);
    o.m = motion.read(at).rg * half2(a.motion_sign);
    o.d = depth.read(at);
    const ushort hp = hud.read(at).r;
    o.h = (hp & 0x8000) ? float4(rgb555(hp & 0x7FFF).rgb, 1.0) : float4(0.0);
    return o;
}
// 3. the scene (upscaled), then the HUD layer over it with sharp edges
struct FinalArgs { float2 hud_scale; float hud_on; float pad; };
static float2 sharp_uv(float2 uv, float2 size, float2 scale) {
    float2 texel = uv * size;
    float2 f = fract(texel);
    float2 edge = clamp((f - 0.5) * scale + 0.5, 0.0, 1.0);
    return (floor(texel) + edge) / size;
}
fragment float4 final_fs(V in [[stage_in]], texture2d<float> scene [[texture(0)]], texture2d<float> hud [[texture(1)]],
                         sampler s [[sampler(0)]], constant FinalArgs &a [[buffer(0)]]) {
    float4 c = scene.sample(s, in.uv);
    if (a.hud_on > 0.5) {
        const float2 size = float2(hud.get_width(), hud.get_height());
        float4 h = hud.sample(s, sharp_uv(in.uv, size, a.hud_scale));
        c.rgb = mix(c.rgb, h.rgb / max(h.a, 1e-4), h.a);
    }
    return float4(c.rgb, 1.0);
}
// CPU frames: sharp bilinear (square pixels, smooth edges)
fragment float4 sharp_fs(V in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]],
                         constant FinalArgs &a [[buffer(0)]]) {
    const float2 size = float2(t.get_width(), t.get_height());
    return float4(t.sample(s, sharp_uv(in.uv, size, a.hud_scale)).rgb, 1.0);
}
)";

struct Presenter {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    CAMetalLayer *layer;
    id<MTLRenderPipelineState> crop, final_pass, sharp;
    id<MTLDepthStencilState> ds_write;
    id<MTLSamplerState> linear;
    id<MTLTexture> input;                                // CPU frames
    id<MTLTexture> color_in, depth_in, motion_in, hud_in;  // MetalFX inputs (the region's size)
    id<MTLTexture> upscaled;
#if T3_HAVE_METALFX
    id<MTLFXTemporalScaler> tfx;
    id<MTLFXSpatialScaler> sfx;  // the compatibility upscaler: colour only (no depth, motion or history)
#endif
    id<MTLTexture> upscaled_s;
    int s_in_w = 0, s_in_h = 0, s_out_w = 0, s_out_h = 0;
    bool sfx_failed = false;
    const char *mode = "sharp";
    int in_w = 0, in_h = 0, out_w = 0, out_h = 0;
    bool tfx_supported = false, tfx_failed = false, reset_next = true;
    unsigned long frame_no = 0;
    double last_exit = 0, game_s = 0, present_s = 0, wait_s = 0;  // timing, logged every 5 s
    double last_cpu = 0, cpu_s = 0;
    int log_frames = 0, resets = 0;
    double fps = 0;
    float matched = 0;
    bool failed = false, temporal_live = false;
};

Presenter g;

// Testing (T3_SHOT_DIR=<folder>): a file "<folder>/shot" asks for the next presented frame as <folder>/shot.png, the
// picture exactly as shown (after MetalFX and the HUD layer). The file is removed when the PNG is written.
const char *shot_dir() {
    static const char *d = getenv("T3_SHOT_DIR");
    return d && *d ? d : nullptr;
}

void write_png(id<MTLBuffer> buf, int w, int h, NSString *path) {
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf.contents, w, h, 8, (size_t)w * 4, cs,
                                             kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],
                                                                CFSTR("public.png"), 1, nullptr);
    CGImageDestinationAddImage(dst, img, nullptr);
    CGImageDestinationFinalize(dst);
    CFRelease(dst);
    CGImageRelease(img);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
}

int setting_int(NSString *key, int fallback) {
    id v = [NSUserDefaults.standardUserDefaults objectForKey:key];
    return v ? (int)[v integerValue] : fallback;
}

CAMetalLayer *find_layer() {
    int count = 0;
    SDL_Window **windows = SDL_GetWindows(&count);
    CAMetalLayer *found = nil;
    for (int i = 0; windows && i < count && !found; ++i) {
        SDL_Renderer *r = SDL_GetRenderer(windows[i]);
        if (r)
            found = (__bridge CAMetalLayer *)SDL_GetRenderMetalLayer(r);
    }
    SDL_free(windows);
    return found;
}

id<MTLTexture> make_tex(MTLPixelFormat f, int w, int h, MTLTextureUsage usage, MTLStorageMode mode) {
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
    t.usage = usage;
    t.storageMode = mode;
    id<MTLTexture> tex = [g.device newTextureWithDescriptor:t];
    t3_gpu_resident(tex);
    return tex;
}

// replaces a texture: the old one leaves the residency set once the GPU is past it (a frame later is enough: the
// presenter waits on its own previous frames' allocators)
void replace(id<MTLTexture> __strong &slot, id<MTLTexture> tex) {
    if (slot) t3_gpu_unresident(slot);
    slot = tex;
}

// MetalFX temporal's output as a share of the size shown: its cost grows with the output, and 0.75 keeps the whole
// frame (PS1 raster + temporal + HUD) well inside 16.7 ms on an A19 / M3 (measured: about 8.4 ms at 1.0, 5.8 at 0.75)
double t3_fx_output_scale() { return 0.75; }
extern "C" int t3_lockstep_active(void);
static bool t3_present_versus() { return t3_lockstep_active() != 0; }
extern "C" int t3_fx_tier(void);

bool init() {
    if (g.layer)
        return true;
    if (g.failed)
        return false;
    g.queue = t3_gpu_queue();
    g.layer = find_layer();
    if (!g.layer || !g.queue) {
        g.failed = true;
        std::fprintf(stderr, "tekken3-ios: no Metal layer from SDL, presenting through SDL\n");
        g.layer = nil;
        return false;
    }
    g.device = t3_metal_device();
    g.layer.device = g.device;
    g.layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
#if T3_CATALYST
    // Mac test build: the window at a phone's shape (T3_TEST_WINDOW=WxH points), to see widescreen as a phone does
    if (const char *wh = getenv("T3_TEST_WINDOW")) {
        int ww = 0, hh = 0;
        if (sscanf(wh, "%dx%d", &ww, &hh) == 2)
            for (UIScene *sc in UIApplication.sharedApplication.connectedScenes)
                if ([sc isKindOfClass:UIWindowScene.class]) {
                    UIWindowScene *ws = (UIWindowScene *)sc;
                    ws.sizeRestrictions.minimumSize = CGSizeMake(ww, hh);
                    ws.sizeRestrictions.maximumSize = CGSizeMake(ww, hh);
                }
    }
#endif
    if (shot_dir()) g.layer.framebufferOnly = NO;
    NSError *err = nil;
    id<MTLLibrary> lib = [g.device newLibraryWithSource:@(kShaders) options:nil error:&err];
    if (!lib) {
        std::fprintf(stderr, "tekken3-ios: presenter shaders: %s\n", err.localizedDescription.UTF8String);
        g.failed = true;
        g.layer = nil;
        return false;
    }
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [lib newFunctionWithName:@"crop_vs"];
    d.fragmentFunction = [lib newFunctionWithName:@"crop_fs"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.colorAttachments[1].pixelFormat = MTLPixelFormatRG16Float;
    d.colorAttachments[2].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    g.crop = [g.device newRenderPipelineStateWithDescriptor:d error:&err];
    d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [lib newFunctionWithName:@"vs"];
    d.fragmentFunction = [lib newFunctionWithName:@"final_fs"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    g.final_pass = [g.device newRenderPipelineStateWithDescriptor:d error:&err];
    d.fragmentFunction = [lib newFunctionWithName:@"sharp_fs"];
    g.sharp = [g.device newRenderPipelineStateWithDescriptor:d error:&err];
    MTLDepthStencilDescriptor *dd = [MTLDepthStencilDescriptor new];
    dd.depthCompareFunction = MTLCompareFunctionAlways;
    dd.depthWriteEnabled = YES;
    g.ds_write = [g.device newDepthStencilStateWithDescriptor:dd];
    MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
    s.sAddressMode = s.tAddressMode = MTLSamplerAddressModeClampToEdge;
    s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear;
    g.linear = [g.device newSamplerStateWithDescriptor:s];
#if T3_HAVE_METALFX
    g.tfx_supported = [MTLFXTemporalScalerDescriptor supportsDevice:g.device];
#endif
    std::fprintf(stderr, "tekken3-ios: Metal presenter on %s, MetalFX temporal %s\n", g.device.name.UTF8String,
                 g.tfx_supported ? "available" : "not available");
    return g.crop && g.final_pass && g.sharp;
}

// The CPU's frame as a texture (BGRA: 0xAARRGGBB in little-endian memory).
id<MTLTexture> upload(const uint32_t *argb, int w, int h, int stride) {
    if (!g.input || (int)g.input.width != w || (int)g.input.height != h)
        replace(g.input, make_tex(MTLPixelFormatBGRA8Unorm, w, h, MTLTextureUsageShaderRead, MTLStorageModeShared));
    [g.input replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:argb bytesPerRow:(NSUInteger)stride * 4];  // stride in pixels
    return g.input;
}

#if T3_HAVE_METALFX
// The temporal scaler and its inputs for an input of iw x ih shown at ow x oh (clamped to MetalFX's range).
bool ensure_temporal(int iw, int ih, int ow, int oh) {
    static const bool no_fx = getenv("T3_NO_FX") && *getenv("T3_NO_FX");  // Mac test runs: MetalFX's ANE path wedges there
    if (!g.tfx_supported || no_fx)
        return false;
    const float maxs = [MTLFXTemporalScalerDescriptor supportedInputContentMaxScaleForDevice:g.device];
    ow = std::min(std::max(ow, iw), (int)std::floor(iw * maxs));  // MetalFX: input <= output <= input * max scale
    oh = std::min(std::max(oh, ih), (int)std::floor(ih * maxs));
    static int failed_key = 0;
    const int key = iw * 7919 + ih * 104729 + ow * 31 + oh;
    if (g.tfx_failed && key == failed_key)
        return false;  // this size could not be made; another may
    if (g.tfx && g.in_w == iw && g.in_h == ih && g.out_w == ow && g.out_h == oh)
        return true;
    MTLFXTemporalScalerDescriptor *d = [MTLFXTemporalScalerDescriptor new];
    d.inputWidth = iw;
    d.inputHeight = ih;
    d.outputWidth = ow;
    d.outputHeight = oh;
    d.colorTextureFormat = MTLPixelFormatBGRA8Unorm;
    d.depthTextureFormat = MTLPixelFormatDepth32Float;
    d.motionTextureFormat = MTLPixelFormatRG16Float;
    d.outputTextureFormat = MTLPixelFormatBGRA8Unorm;
    d.autoExposureEnabled = NO;
    g.tfx = [d newTemporalScalerWithDevice:g.device];
    if (!g.tfx) {
        std::fprintf(stderr, "[present] MetalFX temporal: could not make a %dx%d -> %dx%d scaler\n", iw, ih, ow, oh);
        g.tfx_failed = true;
        failed_key = key;
        return false;
    }
    const MTLTextureUsage rt = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    replace(g.color_in, make_tex(MTLPixelFormatBGRA8Unorm, iw, ih, rt | g.tfx.colorTextureUsage, MTLStorageModePrivate));
    replace(g.depth_in, make_tex(MTLPixelFormatDepth32Float, iw, ih, rt | g.tfx.depthTextureUsage, MTLStorageModePrivate));
    replace(g.motion_in, make_tex(MTLPixelFormatRG16Float, iw, ih, rt | g.tfx.motionTextureUsage, MTLStorageModePrivate));
    replace(g.upscaled, make_tex(MTLPixelFormatBGRA8Unorm, ow, oh, g.tfx.outputTextureUsage | MTLTextureUsageShaderRead,
                                 MTLStorageModePrivate));
    g.tfx.inputContentWidth = iw;
    g.tfx.inputContentHeight = ih;
    g.tfx.depthReversed = NO;
    g.in_w = iw; g.in_h = ih; g.out_w = ow; g.out_h = oh;
    g.reset_next = true;
    std::fprintf(stderr, "[present] MetalFX temporal %dx%d -> %dx%d\n", iw, ih, ow, oh);
    return true;
}

// MetalFX spatial: the picture alone, upscaled. Output: input <= output (an upscaler); a size that fails stays off.
bool ensure_spatial(int iw, int ih, int ow, int oh) {
    if (g.sfx_failed || ![MTLFXSpatialScalerDescriptor supportsDevice:g.device])
        return false;
    ow = std::max(ow, iw);
    oh = std::max(oh, ih);
    if (g.sfx && g.s_in_w == iw && g.s_in_h == ih && g.s_out_w == ow && g.s_out_h == oh)
        return true;
    MTLFXSpatialScalerDescriptor *d = [MTLFXSpatialScalerDescriptor new];
    d.inputWidth = iw;
    d.inputHeight = ih;
    d.outputWidth = ow;
    d.outputHeight = oh;
    d.colorTextureFormat = MTLPixelFormatBGRA8Unorm;
    d.outputTextureFormat = MTLPixelFormatBGRA8Unorm;
    d.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
    g.sfx = [d newSpatialScalerWithDevice:g.device];
    if (!g.sfx) {
        std::fprintf(stderr, "[present] MetalFX spatial: could not make a %dx%d -> %dx%d scaler\n", iw, ih, ow, oh);
        g.sfx_failed = true;
        return false;
    }
    replace(g.upscaled_s, make_tex(MTLPixelFormatBGRA8Unorm, ow, oh, g.sfx.outputTextureUsage | MTLTextureUsageShaderRead,
                                   MTLStorageModePrivate));
    g.s_in_w = iw; g.s_in_h = ih; g.s_out_w = ow; g.s_out_h = oh;
    std::fprintf(stderr, "[present] MetalFX spatial %dx%d -> %dx%d\n", iw, ih, ow, oh);
    return true;
}
#endif

void ensure_crop_targets(int w, int h) {
    const MTLTextureUsage rt = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    if (!g.color_in || (int)g.color_in.width != w || (int)g.color_in.height != h) {
        replace(g.color_in, make_tex(MTLPixelFormatBGRA8Unorm, w, h, rt, MTLStorageModePrivate));
        replace(g.depth_in, make_tex(MTLPixelFormatDepth32Float, w, h, rt, MTLStorageModePrivate));
        replace(g.motion_in, make_tex(MTLPixelFormatRG16Float, w, h, rt, MTLStorageModePrivate));
    }
    if (!g.hud_in || (int)g.hud_in.width != w || (int)g.hud_in.height != h)
        replace(g.hud_in, make_tex(MTLPixelFormatBGRA8Unorm, w, h, rt, MTLStorageModePrivate));
}

void log_timing(double entered, int w, int h) {
    static double since = entered, logged = entered;
    static int frames = 0;
    ++frames;
    if (g.last_exit > 0) g.game_s += entered - g.last_exit;
    struct timespec ts;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts);
    const double cpu = ts.tv_sec + ts.tv_nsec * 1e-9;
    if (g.last_cpu > 0) g.cpu_s += cpu - g.last_cpu;
    g.last_cpu = cpu;
    if (entered - since >= 1.0) {
        g.fps = frames / (entered - since);
        since = entered;
        frames = 0;
    }
    if (entered - logged >= 5.0) {
        const double n = std::max(1, g.log_frames);
        const char *thermal[] = {"nominal", "fair", "serious", "critical"};
        fprintf(stderr,
                "[present] %.1f fps, %dx%d %s | per frame: main thread cpu %.2f ms of 16.67, between presents %.2f ms, "
                "present %.2f ms (drawable wait %.2f ms), present gpu %.2f ms | motion matched %.0f%%, history resets %d | "
                "thermal %s\n",
                g.fps, w, h, g.mode, g.cpu_s * 1000 / n, g.game_s * 1000 / n,
                g.present_s * 1000 / n, g.wait_s * 1000 / n, t3_gpu_take_present_us() / 1000.0 / n, g.matched * 100.0,
                g.resets,
                thermal[std::clamp<NSInteger>(NSProcessInfo.processInfo.thermalState, 0, 3)]);
        g.game_s = g.present_s = g.wait_s = g.cpu_s = 0;
        g.log_frames = 0;
        g.resets = 0;
        logged = entered;
    }
    g.log_frames++;
}

int present(const uint32_t *argb, int w, int h, int stride, float aspect, int depth24) {
    if (w <= 0 || h <= 0 || !init())
        return 0;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        g.reset_next = true;  // iOS refuses GPU work from the background; the history restarts on return
        return 1;
    }
    t3_overlay_frame();  // the settings panel: installed on the first frame, and holds the game while open
    if (t3_present_frame_cap() <= 30 && (g.frame_no++ & 1))
        return 1;
    const double entered = CACurrentMediaTime();
    log_timing(entered, w, h);
    @autoreleasepool {
        // The layer at the screen's own pixels, and the game's view filling its window (a trip to the Home Screen
        // under LiveContainer can leave a stale frame).
        UIView *view = (UIView *)g.layer.delegate;
        if (view.window && view.superview && !CGRectEqualToRect(view.frame, view.superview.bounds))
            view.frame = view.superview.bounds;
        const CGFloat native = UIScreen.mainScreen.nativeScale;
        const CGSize want = CGSizeMake(std::round(g.layer.bounds.size.width * native),
                                       std::round(g.layer.bounds.size.height * native));
        if (g.layer.contentsScale != native || !CGSizeEqualToSize(g.layer.drawableSize, want)) {
            g.layer.contentsScale = native;
            g.layer.drawableSize = want;
            NSLog(@"[present] drawable %.0fx%.0f at %.1fx", want.width, want.height, native);
        }
        const CGSize ds = g.layer.drawableSize;
        if (ds.width < 1 || ds.height < 1)
            return 1;
        // Widescreen on: every picture fills the screen (gameplay is drawn to its shape; menus, movies and loading
        // screens are stretched). Off: the picture at its aspect, as large as fits.
        static const bool fill = ![[NSUserDefaults.standardUserDefaults stringForKey:@"ios.aspect"] isEqualToString:@"4:3"];
        double sw = ds.width, sh = ds.width / aspect;
        if (fill) {
            sh = ds.height;
        } else if (sh > ds.height) {
            sh = ds.height;
            sw = ds.height * aspect;
        }
        MTLViewport vp = {std::floor((ds.width - sw) / 2), std::floor((ds.height - sh) / 2), std::floor(sw),
                          std::floor(sh), 0, 1};

        id<MTLCommandBuffer> cb = t3_gpu_begin();
        id<MTLTexture> scene = nil, hud = nil;
        T3MetalFrame mf;
        bool temporal = false, use_spatial = false, spatial = false;
        int pw = w, ph = h;  // the picture's own pixels
        if (t3_metal_peek_hold()) {  // a half-drawn first frame: what is on screen stays
            T3MetalFrame skip;
            t3_metal_take_frame(&skip);
            t3_gpu_commit(cb);
            g.reset_next = true;
            return 1;
        }
        if (t3_metal_take_frame(&mf) && mf.w > 0 && mf.h > 0) {
            pw = mf.w;
            ph = mf.h;
#if T3_HAVE_METALFX
            {
                // MetalFX's output size: a share of the size shown (the final pass stretches the rest)
                static const double fx_scale = getenv("T3_FX_SCALE") && atof(getenv("T3_FX_SCALE")) > 0.2
                                                   ? atof(getenv("T3_FX_SCALE")) : t3_fx_output_scale();
                // Upscaler (the panel): temporal (default), spatial (compatibility), or none in Low power mode and
                // when the device is hot (thermal tier 2: a sharp stretch, the cheapest).
                NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
                const int tier = t3_fx_tier();  // thermal: 1 output at the input's size, 2 MetalFX off
                // Performance mode (the panel): quality = temporal, balanced = spatial, low = a stretch.
                // Versus: balanced on both devices (the smoothest pairing). Hot: a stretch.
                NSString *mode = t3_present_versus() ? @"balanced" : [ud stringForKey:@"ios.perfMode"];
                const bool low_power = [mode isEqualToString:@"low"];
                use_spatial = tier < 2 && !low_power && ![mode isEqualToString:@"quality"];
                if (low_power || tier >= 2 || use_spatial)
                    temporal = false;
                else if (tier == 1)
                    temporal = ensure_temporal(mf.w, mf.h, mf.w, mf.h);
                else
                    temporal = ensure_temporal(mf.w, mf.h, (int)(vp.width * fx_scale), (int)(vp.height * fx_scale));
                if (!temporal && g.temporal_live) g.reset_next = true;  // history restarts when MetalFX returns
            }
#endif
            if (!temporal)
                ensure_crop_targets(mf.w, mf.h);
#if T3_HAVE_METALFX
            if (use_spatial) {
                static const double fx_scale_s = getenv("T3_FX_SCALE") && atof(getenv("T3_FX_SCALE")) > 0.2
                                                     ? atof(getenv("T3_FX_SCALE")) : t3_fx_output_scale();
                spatial = ensure_spatial(mf.w, mf.h, (int)(vp.width * fx_scale_s), (int)(vp.height * fx_scale_s));
            }
#endif
            else if (!g.hud_in || (int)g.hud_in.width != mf.w || (int)g.hud_in.height != mf.h)
                ensure_crop_targets(mf.w, mf.h);
            // 1. crop
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            id<MTLTexture> outs[3] = {g.color_in, g.motion_in, g.hud_in};
            for (int i = 0; i < 3; ++i) {
                pass.colorAttachments[i].texture = outs[i];
                pass.colorAttachments[i].loadAction = MTLLoadActionDontCare;
                pass.colorAttachments[i].storeAction = MTLStoreActionStore;
            }
            pass.depthAttachment.texture = g.depth_in;
            pass.depthAttachment.loadAction = MTLLoadActionDontCare;
            pass.depthAttachment.storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
            struct { int32_t rect[4]; float sign[2]; float pad[2]; } ca = {{mf.x, mf.y, mf.w, mf.h}, {1.0f, 1.0f}, {0, 0}};
            if ([NSUserDefaults.standardUserDefaults boolForKey:@"ios.motionFlip"]) ca.sign[0] = ca.sign[1] = -1.0f;
            [enc setFragmentBytes:&ca length:sizeof ca atIndex:0];
            [enc setFragmentTexture:(__bridge id<MTLTexture>)mf.texture atIndex:0];
            [enc setFragmentTexture:(__bridge id<MTLTexture>)mf.depth atIndex:1];
            [enc setFragmentTexture:(__bridge id<MTLTexture>)mf.motion atIndex:2];
            [enc setFragmentTexture:(__bridge id<MTLTexture>)mf.hud atIndex:3];
            [enc setRenderPipelineState:g.crop];
            [enc setDepthStencilState:g.ds_write];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [enc endEncoding];
            hud = g.hud_in;
            scene = g.color_in;
            g.matched = mf.matched;
#if T3_HAVE_METALFX
            // 2. MetalFX temporal
            if (temporal) {
                const float flip = [NSUserDefaults.standardUserDefaults boolForKey:@"ios.jitterFlip"] ? -1.0f : 1.0f;
                g.tfx.colorTexture = g.color_in;
                g.tfx.depthTexture = g.depth_in;
                g.tfx.motionTexture = g.motion_in;
                g.tfx.outputTexture = g.upscaled;
                g.tfx.jitterOffsetX = mf.has_3d ? flip * mf.jitter_x : 0.0f;
                g.tfx.jitterOffsetY = mf.has_3d ? flip * mf.jitter_y : 0.0f;
                g.tfx.motionVectorScaleX = 1.0f;
                g.tfx.motionVectorScaleY = 1.0f;
                const bool reset = g.reset_next || mf.reset;
                g.tfx.reset = reset;
                if (reset) g.resets++;
                g.reset_next = false;
                [g.tfx encodeToCommandBuffer:cb];
                scene = g.upscaled;
            }
            if (spatial) {
                g.sfx.colorTexture = g.color_in;
                g.sfx.outputTexture = g.upscaled_s;
                g.sfx.inputContentWidth = mf.w;
                g.sfx.inputContentHeight = mf.h;
                [g.sfx encodeToCommandBuffer:cb];
                scene = g.upscaled_s;
            }
#endif
        } else {
            scene = upload(argb, w, h, stride);
            g.reset_next = true;  // movies and 2D screens interrupt the history
        }
        g.temporal_live = temporal;
        g.mode = temporal ? "-> MetalFX temporal" : spatial ? "-> MetalFX spatial" : "sharp";

        const double wait0 = CACurrentMediaTime();
        id<CAMetalDrawable> drawable = [g.layer nextDrawable];
        g.wait_s += CACurrentMediaTime() - wait0;
        if (!drawable) {
            t3_gpu_commit(cb);
            return 1;
        }
        // 3. final
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = drawable.texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
        [enc setViewport:vp];
        const float uvr[4] = {0, 0, 1, 1};
        [enc setVertexBytes:uvr length:sizeof uvr atIndex:0];
        struct { float scale[2]; float hud_on, pad; } fa = {
            {std::max(1.0f, (float)sw / (float)pw), std::max(1.0f, (float)sh / (float)ph)}, hud ? 1.0f : 0.0f, 0};
        [enc setFragmentBytes:&fa length:sizeof fa atIndex:0];
        [enc setFragmentTexture:scene atIndex:0];
        [enc setFragmentTexture:hud ?: scene atIndex:1];
        [enc setFragmentSamplerState:g.linear atIndex:0];
        [enc setRenderPipelineState:(temporal || hud) ? g.final_pass : g.sharp];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
        if (const char *dir = shot_dir()) {
            NSString *req = [@(dir) stringByAppendingPathComponent:@"shot"];
            if ([NSFileManager.defaultManager fileExistsAtPath:req]) {
                [NSFileManager.defaultManager removeItemAtPath:req error:nil];
                id<MTLTexture> t = drawable.texture;
                const int tw = (int)t.width, th = (int)t.height;
                id<MTLBuffer> buf = [g.device newBufferWithLength:(NSUInteger)tw * th * 4 options:MTLResourceStorageModeShared];
                id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
                [blit copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                           sourceSize:MTLSizeMake(tw, th, 1) toBuffer:buf destinationOffset:0
               destinationBytesPerRow:(NSUInteger)tw * 4 destinationBytesPerImage:(NSUInteger)tw * th * 4];
                [blit endEncoding];
                NSString *out = [@(dir) stringByAppendingPathComponent:@"shot.png"];
                [cb addCompletedHandler:^(id<MTLCommandBuffer>) { write_png(buf, tw, th, out); }];
            }
        }
        t3_gpu_commit_drawable(cb, drawable);
    }
    g.last_exit = CACurrentMediaTime();
    g.present_s += g.last_exit - entered;
    return 1;
}

struct Register {
    Register() { psx_host_present_register(&present); }
} g_register;

}  // namespace

int t3_temporal_jitter_enabled(void) { return g.temporal_live ? 1 : 0; }
int t3_temporal_hud_layer_enabled(void) { return g.layer && !g.failed ? 1 : 0; }

int t3_present_upscaler(void) { return T3_UPSCALER_TEMPORAL; }
void t3_present_set_upscaler(int) {}
int t3_present_fx_rows(void) { return 0; }
void t3_present_set_fx_rows(int) {}
int t3_present_screen_fit(void) { return T3_FIT_FIT; }
void t3_present_set_screen_fit(int) {}
double t3_present_fps(void) { return g.fps; }
int t3_present_metalfx_available(void) { init(); return g.tfx_supported ? 1 : 0; }
int t3_present_temporal_available(void) { init(); return g.tfx_supported ? 1 : 0; }

int t3_present_frame_cap(void) {
    return 60;  // locked 60 (the panel no longer offers a cap)
    const int v = setting_int(@"ios.frameCap", 60);
    return v == 30 || v == 90 || v == 120 ? v : 60;
}
void t3_present_set_frame_cap(int cap) { [NSUserDefaults.standardUserDefaults setInteger:cap forKey:@"ios.frameCap"]; }
