/* Lockstep versus for two devices (t3_lockstep.h). Platform-neutral: the transport (MultipeerConnectivity on
 * iOS, ios/ios_versus.mm) only moves bytes.
 *
 * Both devices boot the same disc from power-on with the same (blank) memory card, so their machines are
 * identical at frame 0 (the runtime is deterministic: no wall clock reaches the guest, the BIOS thread scheduler
 * is the deterministic HLE one, and every device is driven by guest cycles). Each VBlank:
 *   1. the local controller's buttons (port 1 on this device) are sent for frame N + delay,
 *   2. the frame waits until the peer's buttons for frame N + 1 have arrived,
 *   3. both pads of frame N + 1 are fed to the game: the host's controller is player 1, the guest's player 2, on
 *      both devices, through the title pad transform (which rewrites the whole pad, so the physical controller
 *      never reaches the guest directly) and a controller source on port 2 (so port 2 holds a pad).
 * Only inputs travel; each packet also carries the sender's state hash of an earlier frame, compared against our
 * own: the first mismatch is reported (t3_lockstep_desync_frame).
 *
 * Rollback later: t3_lockstep keeps every confirmed input; a rollback build would save machine state (RAM,
 * VRAM, SPU, CD, CPU: the framework's savestate.h snapshot, renderer state excluded) at each confirmed frame and
 * resimulate from it when a late input differs from the prediction. Nothing here assumes lockstep beyond step 2.
 */
#include "t3_lockstep.h"

#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#include "mod_plugins.h"
#include "t3_enhancements.h"

#define RING 256u /* frames of input kept (power of two) */
#define HASH_RING 512u

typedef struct {
    uint32_t frame;
    uint16_t buttons;
    uint8_t have;
} Slot;

static pthread_mutex_t s_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t s_cv = PTHREAD_COND_INITIALIZER;
static T3LockstepSend s_send;
static void *s_send_ctx;
static int s_active, s_seat, s_delay = 2, s_failed;
static uint32_t s_frame;          /* frames since the session began (the next VBlank ends frame s_frame) */
static Slot s_in[2][RING];        /* [seat][frame % RING] */
static uint16_t s_now[2] = {0xFFFF, 0xFFFF}; /* the pads of the frame being played (active-low) */
static uint16_t s_local = 0xFFFF; /* the latest local controller reading */
static uint64_t s_hash[HASH_RING], s_peer_hash[HASH_RING];
static uint32_t s_hash_frame[HASH_RING], s_peer_hash_frame[HASH_RING];
static int64_t s_desync = -1;
static uint32_t s_wait_ms_total, s_waits;

/* Packet: 'T3LS' magic, u32 frame, u16 buttons, u16 pad, u32 hash_frame, u64 hash, then the buttons of the
 * REDUNDANT frames before `frame` (u16 each, frame-1 first). Little-endian. The repeats mean a lost or late
 * datagram costs nothing as long as any of the next few arrives. */
enum { REDUNDANT = 7, PKT_SIZE = 24 + 2 * REDUNDANT };

static void put32(uint8_t *p, uint32_t v) { for (int i = 0; i < 4; ++i) p[i] = (uint8_t)(v >> (8 * i)); }
static uint32_t get32(const uint8_t *p) { return p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32_t)p[3] << 24); }

static void store(int seat, uint32_t frame, uint16_t buttons) {
    Slot *s = &s_in[seat][frame % RING];
    s->frame = frame;
    s->buttons = buttons;
    s->have = 1;
}

/* Both hashes of `frame` known and different: the first desync (under s_mu). */
static void check_hash(uint32_t frame) {
    const uint32_t i = frame % HASH_RING;
    if (s_desync < 0 && s_hash_frame[i] == frame && s_peer_hash_frame[i] == frame && s_hash[i] != s_peer_hash[i]) {
        s_desync = frame;
        fprintf(stderr, "[versus] DESYNC at frame %u: ours %016llx, peer %016llx\n", frame,
                (unsigned long long)s_hash[i], (unsigned long long)s_peer_hash[i]);
    }
}

static int have(int seat, uint32_t frame) {
    const Slot *s = &s_in[seat][frame % RING];
    return s->have && s->frame == frame;
}

void t3_lockstep_receive(const void *data, size_t len) {
    const uint8_t *p = (const uint8_t *)data;
    if (len != PKT_SIZE || memcmp(p, "T3LS", 4) != 0)
        return;
    const uint32_t frame = get32(p + 4);
    const uint16_t buttons = (uint16_t)(p[8] | (p[9] << 8));
    const uint32_t hframe = get32(p + 12);
    const uint64_t hash = (uint64_t)get32(p + 16) | ((uint64_t)get32(p + 20) << 32);
    pthread_mutex_lock(&s_mu);
    if (s_active) {
        store(1 - s_seat, frame, buttons);
        for (uint32_t k = 1; k <= REDUNDANT && k < frame; ++k)
            if (!have(1 - s_seat, frame - k))
                store(1 - s_seat, frame - k, (uint16_t)(p[24 + 2 * (k - 1)] | (p[25 + 2 * (k - 1)] << 8)));
        const uint32_t i = hframe % HASH_RING;
        if (hframe) {
            s_peer_hash[i] = hash;
            s_peer_hash_frame[i] = hframe;
            check_hash(hframe);
        }
        pthread_cond_broadcast(&s_cv);
    }
    pthread_mutex_unlock(&s_mu);
}

static void send_local(uint32_t frame, uint16_t buttons) {
    uint8_t p[PKT_SIZE] = {'T', '3', 'L', 'S'};
    put32(p + 4, frame);
    p[8] = (uint8_t)buttons;
    p[9] = (uint8_t)(buttons >> 8);
    /* our hash of the last fully hashed frame */
    const uint32_t hf = s_frame;
    const uint64_t h = s_hash[hf % HASH_RING];
    put32(p + 12, s_hash_frame[hf % HASH_RING] == hf ? hf : 0);
    put32(p + 16, (uint32_t)h);
    put32(p + 20, (uint32_t)(h >> 32));
    for (uint32_t k = 1; k <= REDUNDANT; ++k) {
        const uint16_t b = (k < frame && have(s_seat, frame - k)) ? s_in[s_seat][(frame - k) % RING].buttons : 0xFFFF;
        p[24 + 2 * (k - 1)] = (uint8_t)b;
        p[25 + 2 * (k - 1)] = (uint8_t)(b >> 8);
    }
    if (s_send)
        s_send(s_send_ctx, p, sizeof p);
}

/* Each VBlank (main thread): hash, send, wait, advance. */
static void on_vblank(void) {
    if (!s_active)
        return;
    pthread_mutex_lock(&s_mu);
    ++s_frame;
    const uint32_t hi = s_frame % HASH_RING;
    s_hash[hi] = t3_compute_state_hash();
    s_hash_frame[hi] = s_frame;
    check_hash(s_frame);
    const uint32_t target = s_frame + (uint32_t)s_delay;
    store(s_seat, target, s_local);
    pthread_mutex_unlock(&s_mu);
    send_local(target, s_local);

    pthread_mutex_lock(&s_mu);
    const uint32_t next = s_frame + 1;
    struct timespec t0;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    while (s_active && !have(1 - s_seat, next)) {
        struct timespec dl;
        clock_gettime(CLOCK_REALTIME, &dl);
        dl.tv_nsec += 50 * 1000 * 1000;
        if (dl.tv_nsec >= 1000000000L) { dl.tv_sec++; dl.tv_nsec -= 1000000000L; }
        pthread_cond_timedwait(&s_cv, &s_mu, &dl);
        struct timespec t1;
        clock_gettime(CLOCK_MONOTONIC, &t1);
        const long waited = (t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000;
        /* The peer is gone: end the session, the game carries on locally. Generous at the start (the other
         * player may press Play later) and while a settings panel holds the other game. */
        if (waited > (next < 600 ? 90000 : 30000)) {
            fprintf(stderr, "[versus] no input from the peer at frame %u: session ended\n", next);
            s_active = 0;
            s_failed = 1;
            break;
        }
        if (waited > 0 && !have(1 - s_seat, next)) {
            /* resend our recent inputs in case the transport dropped one (unreliable mode) */
            pthread_mutex_unlock(&s_mu);
            for (uint32_t f = next; f <= target; ++f)
                if (have(s_seat, f))
                    send_local(f, s_in[s_seat][f % RING].buttons);
            pthread_mutex_lock(&s_mu);
        }
    }
    struct timespec t1;
    clock_gettime(CLOCK_MONOTONIC, &t1);
    s_wait_ms_total += (uint32_t)((t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000);
    s_waits++;
    if (s_active) {
        const uint16_t mine = have(s_seat, next) ? s_in[s_seat][next % RING].buttons : 0xFFFF;
        const uint16_t theirs = s_in[1 - s_seat][next % RING].buttons;
        s_now[0] = s_seat == 0 ? mine : theirs; /* the host plays player 1 */
        s_now[1] = s_seat == 0 ? theirs : mine;
    }
    pthread_mutex_unlock(&s_mu);
}

static int transform(const PSXModPadFrame *in, PSXModPadOutput *out) {
    if (!s_active)
        return 0;
    if (in->player == 0)
        s_local = (uint16_t)in->buttons; /* this device's controller is on its port 1 */
    out->buttons = s_now[in->player ? 1 : 0];
    out->type = PSX_MOD_PAD_DIGITAL;
    out->lx = out->ly = out->rx = out->ry = 0x80;
    return 1;
}

static int port2_source(PSXModControllerState *st) {
    if (!s_active)
        return 0;
    st->buttons = 0xFFFF; /* released: the transform supplies player 2's pad */
    st->lx = st->ly = st->rx = st->ry = 0x80;
    st->analog = 0;
    return 1;
}

static const PSXModPadTransform k_transform = {sizeof(PSXModPadTransform), PSX_MOD_PAD_TYPE_BIT(PSX_MOD_PAD_DIGITAL),
                                               PSX_MOD_PAD_DIGITAL, transform};

int t3_lockstep_begin(int seat, int input_delay, T3LockstepSend send, void *ctx) {
    pthread_mutex_lock(&s_mu);
    memset(s_in, 0, sizeof s_in);
    memset(s_hash_frame, 0, sizeof s_hash_frame);
    memset(s_peer_hash_frame, 0, sizeof s_peer_hash_frame);
    s_seat = seat ? 1 : 0;
    s_delay = input_delay < 1 ? 1 : input_delay > 8 ? 8 : input_delay;
    s_send = send;
    s_send_ctx = ctx;
    s_frame = 0;
    s_desync = -1;
    s_failed = 0;
    s_wait_ms_total = s_waits = 0;
    s_now[0] = s_now[1] = 0xFFFF;
    /* frames 1..delay: nobody has pressed anything yet */
    for (uint32_t f = 1; f <= (uint32_t)s_delay; ++f) {
        store(0, f, 0xFFFF);
        store(1, f, 0xFFFF);
    }
    s_active = 1;
    pthread_mutex_unlock(&s_mu);
    fprintf(stderr, "[versus] lockstep from power-on: this device is player %d, input delay %d frames\n", s_seat + 1,
            s_delay);
    return 1;
}

void t3_lockstep_end(void) {
    pthread_mutex_lock(&s_mu);
    s_active = 0;
    pthread_cond_broadcast(&s_cv);
    pthread_mutex_unlock(&s_mu);
}

int t3_lockstep_active(void) { return s_active; }
int t3_lockstep_failed(void) { return s_failed; }
int64_t t3_lockstep_desync_frame(void) { return s_desync; }
uint32_t t3_lockstep_frame(void) { return s_frame; }
double t3_lockstep_avg_wait_ms(void) { return s_waits ? (double)s_wait_ms_total / s_waits : 0; }

/* Registered at load (main thread, before the guest starts); inert until t3_lockstep_begin. */
#if !defined(T3_IOS)
void t3_lockstep_udp_autostart(void); /* t3_lockstep_udp.c: T3_VERSUS_UDP, development */
#endif

static void on_activate(void) {
#if !defined(T3_IOS)
    t3_lockstep_udp_autostart();
#endif
    (void)psx_mod_set_pad_transform(0, &k_transform);
    (void)psx_mod_set_pad_transform(1, &k_transform);
    (void)psx_mod_set_controller_source(1, port2_source);
}

PSX_MOD_CONSTRUCTOR(t3_register_lockstep) {
    (void)psx_mod_register_activation_plugin("tekken3.versus", on_activate);
    (void)psx_mod_register_vblank_plugin("tekken3.versus", on_vblank);
}
