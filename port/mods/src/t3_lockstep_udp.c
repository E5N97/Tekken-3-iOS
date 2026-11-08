/* Development transport for lockstep versus: two instances on one Mac (or two Macs on a LAN) over UDP.
 *   T3_VERSUS_UDP="<seat 0|1>,<local port>,<peer host>:<peer port>"
 * e.g. host:  T3_VERSUS_UDP=0,47001,127.0.0.1:47002   guest: T3_VERSUS_UDP=1,47002,127.0.0.1:47001
 * iOS uses MultipeerConnectivity instead (ios/ios_versus.mm). Not built into iOS. */
#if !defined(T3_IOS)
#include <arpa/inet.h>
#include <netdb.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "mod_plugins.h"
#include "t3_lockstep.h"

static int s_sock = -1;
static struct sockaddr_in s_peer;

static void udp_send(void *ctx, const void *data, size_t len) {
    (void)ctx;
    (void)sendto(s_sock, data, len, 0, (const struct sockaddr *)&s_peer, sizeof s_peer);
}

static void *udp_recv(void *arg) {
    (void)arg;
    unsigned char buf[64];
    for (;;) {
        const ssize_t n = recv(s_sock, buf, sizeof buf, 0);
        if (n > 0)
            t3_lockstep_receive(buf, (size_t)n);
    }
    return NULL;
}

void t3_lockstep_udp_autostart(void) {
    const char *cfg = getenv("T3_VERSUS_UDP");
    if (!cfg || !*cfg || s_sock >= 0)
        return;
    int seat = 0, lport = 0, pport = 0;
    char host[128] = "127.0.0.1";
    if (sscanf(cfg, "%d,%d,%127[^:]:%d", &seat, &lport, host, &pport) != 4) {
        fprintf(stderr, "[versus] T3_VERSUS_UDP: expected seat,localport,host:port\n");
        return;
    }
    s_sock = socket(AF_INET, SOCK_DGRAM, 0);
    struct sockaddr_in me = {0};
    me.sin_family = AF_INET;
    me.sin_port = htons((uint16_t)lport);
    me.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(s_sock, (struct sockaddr *)&me, sizeof me) != 0) {
        perror("[versus] bind");
        return;
    }
    memset(&s_peer, 0, sizeof s_peer);
    s_peer.sin_family = AF_INET;
    s_peer.sin_port = htons((uint16_t)pport);
    inet_pton(AF_INET, host, &s_peer.sin_addr);
    pthread_t th;
    pthread_create(&th, NULL, udp_recv, NULL);
    pthread_detach(th);
    t3_lockstep_begin(seat, 3, udp_send, NULL);
}
#endif
