// ios_touch.h - the on-screen glass controls (ios_touch.mm).
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

// Puts the controls over the game's window (the settings panel's install does).
void t3_touch_install(void *uiwindow);
// The settings panel is open: the controls step aside (and let go of every button).
void t3_touch_set_panel_open(int open);
// Layout editing (drag the controls; the game stays paused until Done).
void t3_touch_begin_edit(void);
int t3_touch_editing(void);

// ios.touchMode: 0 Auto (shown while no controller or keyboard is connected), 1 Always, 2 Off.
int t3_touch_mode(void);
void t3_touch_set_mode(int mode);
// ios.touchSize: 0 small, 1 medium, 2 large. ios.touchOpacity: 0 low, 1 medium, 2 high.
int t3_touch_size(void);
void t3_touch_set_size(int size);
int t3_touch_opacity(void);
void t3_touch_set_opacity(int opacity);
void t3_touch_reset_layout(void);
// A controller button was pressed: controls shown by the one-finger hold hide again (Auto mode).
void t3_touch_controller_used(void);

#ifdef __cplusplus
}
#endif
