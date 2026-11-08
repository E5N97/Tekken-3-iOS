// ios_present.h - the iOS presenter's settings (ios_present.mm), for the
// settings panel.
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

// METALFX is MetalFX spatial; TEMPORAL is MetalFX temporal (falls back to spatial where unsupported).
enum { T3_UPSCALER_METALFX = 0, T3_UPSCALER_SHARP = 1, T3_UPSCALER_NEAREST = 2, T3_UPSCALER_TEMPORAL = 3 };
enum { T3_FIT_FIT = 0, T3_FIT_FILL = 1, T3_FIT_STRETCH = 2 };

int t3_present_upscaler(void);           // T3_UPSCALER_*
void t3_present_set_upscaler(int mode);
int t3_present_fx_rows(void);            // MetalFX output height: 720, 900, 1080; 0 the size shown
void t3_present_set_fx_rows(int rows);
int t3_present_screen_fit(void);         // T3_FIT_*: bars, cropped to fill, or stretched
void t3_present_set_screen_fit(int fit);
int t3_present_metalfx_available(void);
double t3_present_fps(void);
// ios.frameCap: 30, 60, 90 or 120. The game always simulates 60 frames a second; 30 shows every other one (half
// the GPU work), 90/120 let a ProMotion screen show each new frame at its next refresh (no frames are invented).
int t3_present_frame_cap(void);
void t3_present_set_frame_cap(int cap);
int t3_present_temporal_available(void);             // frames presented per second (the game's full speed is 60)  // 0 until the first frame, or without MetalFX

#ifdef __cplusplus
}
#endif
