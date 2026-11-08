/* Lockstep versus between two devices (t3_lockstep.c). The platform supplies the transport. */
#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*T3LockstepSend)(void *ctx, const void *data, size_t len);

/* Start before the guest's first frame. seat 0: the host (player 1); seat 1: the guest (player 2).
 * input_delay: frames between a press and the frame it plays in (2 covers a local Wi-Fi/Bluetooth link). */
int t3_lockstep_begin(int seat, int input_delay, T3LockstepSend send, void *ctx);
void t3_lockstep_end(void);
/* Any thread: a packet from the peer. */
void t3_lockstep_receive(const void *data, size_t len);

int t3_lockstep_active(void);
int t3_lockstep_failed(void);          /* the peer stopped answering; the session ended */
int64_t t3_lockstep_desync_frame(void); /* first frame whose state hash differed, -1 none */
uint32_t t3_lockstep_frame(void);
double t3_lockstep_avg_wait_ms(void);

#ifdef __cplusplus
}
#endif
