// ios_metal_renderer.h - the Metal renderer (ios_metal_renderer.mm) and what it shares with the presenter.
#pragma once

#ifdef __OBJC__
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

// A finished frame: a region of the target's textures (all the target's size), in target pixels.
typedef struct T3MetalFrame {
    void *texture;  // id<MTLTexture>, R16Uint: the 15-bit picture (the scene)
    void *depth;    // id<MTLTexture>, Depth32Float: GTE depth, far for 2D
    void *motion;   // id<MTLTexture>, RG16Float: previous minus current position, target pixels
    void *hud;      // id<MTLTexture>, R16Uint: the HUD layer, bit 15 set where drawn
    int x, y, w, h;
    float jitter_x, jitter_y;  // the sub-pixel offset 3D was drawn with (target pixels)
    int reset;                 // a cut: the temporal history restarts
    int has_3d;                // the frame has GTE geometry (a fight); else menus, logos
    float matched;             // share of 3D vertices found in the previous frame
    int hold;                  // not ready to show (a surface's first frame): keep the picture already shown
} T3MetalFrame;

// The frame the last display readout handed over, once.
int t3_metal_take_frame(T3MetalFrame *frame);
int t3_metal_peek_hold(void);  // the pending frame is one to hold back
int t3_metal_active(void);
// The backend itself, and everything recorded drawn and finished.
struct GpuRenderBackend;
const struct GpuRenderBackend *t3_metal_backend(void);
void t3_metal_finish(void);

// The presenter's say on the renderer's temporal inputs (ios_present.mm): jitter only while MetalFX temporal
// runs; the HUD layer whenever the presenter composites it.
int t3_temporal_jitter_enabled(void);
int t3_temporal_hud_layer_enabled(void);

#ifdef __cplusplus
}
#endif

#ifdef __OBJC__
id<MTLDevice> t3_metal_device(void);
// Submission shared by the renderer and the presenter (one queue, the main thread).
id<MTLCommandQueue> t3_gpu_queue(void);
id<MTLCommandBuffer> t3_gpu_begin(void);                 // a command buffer (at most 4 in flight)
uint64_t t3_gpu_commit(id<MTLCommandBuffer> cb);         // commits it; returns its serial
uint64_t t3_gpu_commit_drawable(id<MTLCommandBuffer> cb, id<CAMetalDrawable> drawable);  // and presents
uint64_t t3_gpu_completed(void);                         // the newest serial the GPU finished
void t3_gpu_wait_idle(void);
void t3_gpu_resident(id<MTLResource> resource);          // no-ops on this path (Metal tracks residency)
void t3_gpu_unresident(id<MTLResource> resource);
#endif
