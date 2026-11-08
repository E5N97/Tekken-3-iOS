// ios_versus.mm - the two-device versus link (ios_versus.h) on Network.framework.
//
// Under Helix / LiveContainer the game runs inside the host app's process, so only the Bonjour services declared
// in the HOST's Info.plist can be advertised or browsed. Helix declares `_presence._tcp` (not a MultipeerConnectivity
// pair), so the link uses it: the host advertises a service named "T3VS <device>", the guest browses `_presence._tcp`
// and takes the first service whose name starts with "T3VS ". Peer-to-peer Wi-Fi is included, so two devices pair
// with no router. Our own Info.plist declares the same service for a standalone install.
//
// The connection is TCP without Nagle; each message is a 1-byte length and the bytes. Once both are verified the
// host also opens a UDP port ("T3UDP <port>" over TCP) and the guest connects to it at the TCP peer's address:
// lockstep packets then travel both ways at once. Whichever copy arrives first is used (the lockstep keeps frames
// by number, a repeat is ignored), so a TCP retransmit (which holds back everything behind it) never stalls a
// frame. Without UDP the link is TCP alone, as before.
// Handshake: "T3HELLO <data-track sha1> <build>" both ways; a different disc or build is refused and the link
// closed. Then only lockstep packets travel (t3_lockstep.c).

#include "ios_versus.h"

#import <Foundation/Foundation.h>
#import <Network/Network.h>
#import <UIKit/UIKit.h>

#include <netinet/in.h>
#include <sys/socket.h>

#include <atomic>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include "ios_host.h"
#include "t3_lockstep.h"

namespace {
const char *const kType = "_presence._tcp";
const char *const kPrefix = "T3VS ";

std::atomic<T3VersusState> g_state{T3VersusState::Idle};
std::mutex g_mu;  // g_text, g_conn
std::string g_text;
bool g_host = false;
std::string g_sha1;
std::atomic<bool> g_peer_ok{false};
nw_listener_t g_listener;
nw_browser_t g_browser;
nw_connection_t g_conn;
nw_listener_t g_ulistener;  // host: the UDP port
nw_connection_t g_udp;       // the UDP path, once one exists
std::atomic<bool> g_udp_ready{false};
dispatch_queue_t g_q;
std::vector<uint8_t> g_rx;  // on g_q
unsigned g_session = 0;      // bumps on stop: late callbacks of an old session do nothing

void set_state(T3VersusState s, const std::string &text) {
    g_state = s;
    std::lock_guard<std::mutex> lock(g_mu);
    g_text = text;
}

std::string build_id() {
    NSString *v = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"0";
    return v.UTF8String;
}

std::string device_name() {
    NSString *n = UIDevice.currentDevice.name ?: @"iPhone";
    return n.UTF8String;
}

std::string g_session_aspect = "16:9";
// This device's picture shape, read once on the main thread when hosting or joining starts. The link's queue must
// never ask the main thread for it: the launcher polls the status under g_mu on the main thread, so a main-thread
// hop from inside g_mu (the host's hello handling did one) deadlocked the host at "Checking both discs".
std::string g_own_aspect = "16:9";

void send_bytes(const void *data, size_t len) {
    nw_connection_t c;
    {
        std::lock_guard<std::mutex> lock(g_mu);
        c = g_conn;
    }
    if (!c || len > 255)
        return;
    uint8_t buf[256];
    buf[0] = (uint8_t)len;
    memcpy(buf + 1, data, len);
    dispatch_data_t d = dispatch_data_create(buf, len + 1, nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    nw_connection_send(c, d, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t) {});
}

void start_udp_guest(unsigned port);
void start_udp_host();

// The versus memory card. Both games must boot from the same card, and progress made in versus (unlocks, options)
// must last, so the host's versus card (versus_saves/card1.mcd, card2.mcd) travels to the guest before Play:
// "T3CARD <slot> <size>", then "T3CK" + slot + u32 offset + bytes, then "T3CARDEND". Both then save the same card.
std::vector<uint8_t> g_card[3];
std::atomic<bool> g_card_ok{false};

std::string card_path(int slot) {
    return t3_ios_runtime_root() + "/versus_saves/card" + std::to_string(slot) + ".mcd";
}

void send_cards() {
    for (int slot = 1; slot <= 2; ++slot) {
        std::vector<uint8_t> data;
        if (FILE *f = fopen(card_path(slot).c_str(), "rb")) {
            uint8_t buf[4096];
            size_t n;
            while ((n = fread(buf, 1, sizeof buf, f)) > 0) data.insert(data.end(), buf, buf + n);
            fclose(f);
        }
        const std::string head = "T3CARD " + std::to_string(slot) + " " + std::to_string(data.size());
        send_bytes(head.data(), head.size());
        for (size_t off = 0; off < data.size(); off += 240) {
            uint8_t m[4 + 1 + 4 + 240] = {'T', '3', 'C', 'K', (uint8_t)slot};
            for (int i = 0; i < 4; ++i) m[5 + i] = (uint8_t)(off >> (8 * i));
            const size_t n = std::min<size_t>(240, data.size() - off);
            memcpy(m + 9, data.data() + off, n);
            send_bytes(m, 9 + n);
        }
    }
    send_bytes("T3CARDEND", 9);
    fprintf(stderr, "[versus] sent the versus memory card\n");
}

void receive_card_message(const uint8_t *p, size_t n) {
    if (n >= 9 && memcmp(p, "T3CK", 4) == 0) {
        const int slot = p[4];
        const uint32_t off = p[5] | (p[6] << 8) | (p[7] << 16) | ((uint32_t)p[8] << 24);
        if (slot >= 1 && slot <= 2 && off + (n - 9) <= g_card[slot].size())
            memcpy(g_card[slot].data() + off, p + 9, n - 9);
        return;
    }
    std::string s((const char *)p, n);
    if (s.rfind("T3CARD ", 0) == 0 && s != "T3CARDEND") {
        int slot = 0;
        unsigned long size = 0;
        if (sscanf(s.c_str() + 7, "%d %lu", &slot, &size) == 2 && slot >= 1 && slot <= 2 && size <= (1u << 20))
            g_card[slot].assign(size, 0);
        return;
    }
    // end: the host's card replaces ours (none on the host: none here either)
    [NSFileManager.defaultManager createDirectoryAtPath:@((t3_ios_runtime_root() + "/versus_saves").c_str())
                            withIntermediateDirectories:YES attributes:nil error:nil];
    for (int slot = 1; slot <= 2; ++slot) {
        if (g_card[slot].empty()) {
            remove(card_path(slot).c_str());
        } else if (FILE *f = fopen(card_path(slot).c_str(), "wb")) {
            fwrite(g_card[slot].data(), 1, g_card[slot].size(), f);
            fclose(f);
        }
    }
    g_card_ok = true;
    fprintf(stderr, "[versus] received the host's versus memory card\n");
    set_state(T3VersusState::Ready, "Connected: you are player 2. Both press Play versus.");
}

void handle_message(const uint8_t *p, size_t n) {
    if (n >= 4 && memcmp(p, "T3LS", 4) == 0) {
        t3_lockstep_receive(p, n);
        return;
    }
    if (n >= 4 && (memcmp(p, "T3CK", 4) == 0 || (n >= 6 && memcmp(p, "T3CARD", 6) == 0))) {
        if (!g_host)
            receive_card_message(p, n);
        return;
    }
    std::string s((const char *)p, n);
    if (s.rfind("T3UDP ", 0) == 0) {
        if (!g_host)
            start_udp_guest((unsigned)atoi(s.c_str() + 6));
        return;
    }
    if (s.rfind("T3HELLO ", 0) != 0)
        return;
    const size_t a = 8, b = s.find(' ', a);
    if (b == std::string::npos)
        return;
    const size_t c = s.find(' ', b + 1);
    const bool same_disc = s.substr(a, b - a) == g_sha1;
    const bool same_build = s.substr(b + 1, c == std::string::npos ? std::string::npos : c - b - 1) == build_id();
    {
        std::lock_guard<std::mutex> lock(g_mu);
        g_session_aspect = g_host ? g_own_aspect
                                  : (c == std::string::npos ? std::string("16:9") : s.substr(c + 1));
    }
    if (!same_disc || !same_build) {
        set_state(T3VersusState::Refused, !same_disc ? "Refused: the other device's disc is a different copy or "
                                                       "release. Both players need Tekken 3 (USA), the Redump dump."
                                                     : "Refused: the other device runs a different build of the app. "
                                                       "Install the same IPA on both.");
        std::lock_guard<std::mutex> lock(g_mu);
        if (g_conn)
            nw_connection_cancel(g_conn);
        return;
    }
    g_peer_ok = true;
    if (g_host) {
        send_cards();
        g_card_ok = true;
        start_udp_host();
    } else if (!g_card_ok) {
        set_state(T3VersusState::Verifying, "Receiving the versus save from the host…");
        return;
    }
    set_state(T3VersusState::Ready, g_host ? "Connected: you are player 1. Both press Play versus."
                                           : "Connected: you are player 2. Both press Play versus.");
}

void receive_loop(nw_connection_t c, unsigned session) {
    nw_connection_receive(c, 1, 4096, ^(dispatch_data_t content, nw_content_context_t, bool complete, nw_error_t err) {
      if (session != g_session)
          return;
      if (content) {
          dispatch_data_apply(content, ^bool(dispatch_data_t, size_t, const void *buf, size_t size) {
            g_rx.insert(g_rx.end(), (const uint8_t *)buf, (const uint8_t *)buf + size);
            return true;
          });
          size_t off = 0;
          while (off < g_rx.size() && off + 1 + g_rx[off] <= g_rx.size()) {
              handle_message(g_rx.data() + off + 1, g_rx[off]);
              off += 1 + g_rx[off];
          }
          g_rx.erase(g_rx.begin(), g_rx.begin() + (long)off);
      }
      if (err || complete) {
          t3_lockstep_end();
          if (g_state != T3VersusState::Refused)
              set_state(T3VersusState::Failed, "The other device disconnected.");
          return;
      }
      receive_loop(c, session);
    });
}

nw_parameters_t make_params() {
    nw_parameters_t p = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, ^(nw_protocol_options_t tcp) {
      nw_tcp_options_set_no_delay(tcp, true);
    });
    nw_parameters_set_include_peer_to_peer(p, true);
    return p;
}

void adopt(nw_connection_t c, unsigned session) {
    {
        std::lock_guard<std::mutex> lock(g_mu);
        if (g_conn) {  // one opponent
            nw_connection_cancel(c);
            return;
        }
        g_conn = c;
    }
    nw_connection_set_queue(c, g_q);
    nw_connection_set_state_changed_handler(c, ^(nw_connection_state_t state, nw_error_t err) {
      if (session != g_session)
          return;
      if (state == nw_connection_state_ready) {
          if (g_listener)
              nw_listener_cancel(g_listener);
          if (g_browser)
              nw_browser_cancel(g_browser);
          set_state(T3VersusState::Verifying, "Checking both discs…");
          // the host's picture shape travels too: both games use it (it changes the game's projection maths)
          const std::string hello = "T3HELLO " + g_sha1 + " " + build_id() + " " + g_own_aspect;
          send_bytes(hello.data(), hello.size());
          receive_loop(c, session);
      } else if (state == nw_connection_state_failed) {
          set_state(T3VersusState::Failed, "Could not connect to the other device.");
      }
    });
    nw_connection_start(c);
    set_state(T3VersusState::Connecting, "Connecting…");
}

void start_host(unsigned session) {
    nw_listener_t l = nw_listener_create(make_params());
    const std::string name = kPrefix + device_name();
    nw_advertise_descriptor_t ad = nw_advertise_descriptor_create_bonjour_service(name.c_str(), kType, "local.");
    nw_listener_set_advertise_descriptor(l, ad);
    nw_listener_set_queue(l, g_q);
    nw_listener_set_new_connection_handler(l, ^(nw_connection_t c) {
      if (session == g_session)
          adopt(c, session);
      else
          nw_connection_cancel(c);
    });
    nw_listener_set_state_changed_handler(l, ^(nw_listener_state_t state, nw_error_t err) {
      if (session != g_session)
          return;
      if (state == nw_listener_state_ready)
          set_state(T3VersusState::Searching, "Hosting: waiting for player 2 to join (same Wi-Fi, or just nearby)…");
      else if (state == nw_listener_state_failed)
          set_state(T3VersusState::Failed, "Could not host (error " + std::to_string(err ? nw_error_get_error_code(err) : 0) +
                                               "). Allow Local Network for Helix in Settings → Privacy.");
    });
    g_listener = l;
    nw_listener_start(l);
}

void start_join(unsigned session) {
    nw_browse_descriptor_t bd = nw_browse_descriptor_create_bonjour_service(kType, "local.");
    nw_parameters_t p = nw_parameters_create();
    nw_parameters_set_include_peer_to_peer(p, true);
    nw_browser_t b = nw_browser_create(bd, p);
    nw_browser_set_queue(b, g_q);
    nw_browser_set_browse_results_changed_handler(b, ^(nw_browse_result_t, nw_browse_result_t now, bool) {
      if (session != g_session || !now)
          return;
      nw_endpoint_t ep = nw_browse_result_copy_endpoint(now);
      const char *name = nw_endpoint_get_bonjour_service_name(ep);
      if (!name || strncmp(name, kPrefix, strlen(kPrefix)) != 0)
          return;
      {
          std::lock_guard<std::mutex> lock(g_mu);
          if (g_conn)
              return;
      }
      adopt(nw_connection_create(ep, make_params()), session);
    });
    nw_browser_set_state_changed_handler(b, ^(nw_browser_state_t state, nw_error_t err) {
      if (session != g_session)
          return;
      if (state == nw_browser_state_ready)
          set_state(T3VersusState::Searching, "Looking for a host nearby…");
      else if (state == nw_browser_state_failed)
          set_state(T3VersusState::Failed, "Could not search (error " + std::to_string(err ? nw_error_get_error_code(err) : 0) +
                                               "). Allow Local Network for Helix in Settings → Privacy.");
    });
    g_browser = b;
    nw_browser_start(b);
}

nw_parameters_t make_udp_params() {
    nw_parameters_t p = nw_parameters_create_secure_udp(NW_PARAMETERS_DISABLE_PROTOCOL,
                                                        NW_PARAMETERS_DEFAULT_CONFIGURATION);
    nw_parameters_set_include_peer_to_peer(p, true);
    return p;
}

void udp_receive(nw_connection_t c, unsigned session) {
    nw_connection_receive_message(c, ^(dispatch_data_t content, nw_content_context_t, bool, nw_error_t err) {
      if (session != g_session)
          return;
      if (content)
          dispatch_data_apply(content, ^bool(dispatch_data_t, size_t, const void *buf, size_t size) {
            handle_message((const uint8_t *)buf, size);
            return true;
          });
      if (err) {
          g_udp_ready = false;  // TCP carries on alone
          return;
      }
      udp_receive(c, session);
    });
}

void adopt_udp(nw_connection_t c, unsigned session) {
    {
        std::lock_guard<std::mutex> lock(g_mu);
        if (g_udp) {
            nw_connection_cancel(c);
            return;
        }
        g_udp = c;
    }
    nw_connection_set_queue(c, g_q);
    nw_connection_set_state_changed_handler(c, ^(nw_connection_state_t state, nw_error_t) {
      if (session != g_session)
          return;
      if (state == nw_connection_state_ready) {
          g_udp_ready = true;
          static const char probe[] = "T3U?";  // lets the host's listener see this path at once
          nw_connection_send(c, dispatch_data_create(probe, 4, nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT),
                             NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t) {});
          fprintf(stderr, "[versus] UDP path ready\n");
      } else if (state == nw_connection_state_failed || state == nw_connection_state_cancelled) {
          g_udp_ready = false;
      }
    });
    nw_connection_start(c);
    udp_receive(c, session);
}

void start_udp_host() {
    const unsigned session = g_session;
    nw_listener_t l = nw_listener_create(make_udp_params());
    if (!l)
        return;
    nw_listener_set_queue(l, g_q);
    nw_listener_set_new_connection_handler(l, ^(nw_connection_t c) {
      if (session == g_session)
          adopt_udp(c, session);
      else
          nw_connection_cancel(c);
    });
    nw_listener_set_state_changed_handler(l, ^(nw_listener_state_t state, nw_error_t) {
      if (session != g_session || state != nw_listener_state_ready)
          return;
      const std::string m = "T3UDP " + std::to_string(nw_listener_get_port(l));
      send_bytes(m.data(), m.size());
    });
    g_ulistener = l;
    nw_listener_start(l);
}

void start_udp_guest(unsigned port) {
    nw_connection_t tcp;
    {
        std::lock_guard<std::mutex> lock(g_mu);
        tcp = g_conn;
    }
    if (!tcp || !port || port > 65535)
        return;
    // the host's address as the TCP link reached it (Wi-Fi or peer-to-peer), with the UDP port
    nw_path_t path = nw_connection_copy_current_path(tcp);
    nw_endpoint_t remote = path ? nw_path_copy_effective_remote_endpoint(path) : nil;
    if (!remote || nw_endpoint_get_type(remote) != nw_endpoint_type_address)
        return;
    const struct sockaddr *sa = nw_endpoint_get_address(remote);
    if (!sa)
        return;
    struct sockaddr_storage ss = {};
    memcpy(&ss, sa, sa->sa_len <= sizeof ss ? sa->sa_len : sizeof ss);
    if (ss.ss_family == AF_INET)
        ((struct sockaddr_in *)&ss)->sin_port = htons((uint16_t)port);
    else if (ss.ss_family == AF_INET6)
        ((struct sockaddr_in6 *)&ss)->sin6_port = htons((uint16_t)port);
    else
        return;
    nw_endpoint_t ep = nw_endpoint_create_address((const struct sockaddr *)&ss);
    adopt_udp(nw_connection_create(ep, make_udp_params()), g_session);
}

void lockstep_send(void *, const void *data, size_t len) {
    if (g_udp_ready) {
        nw_connection_t u;
        {
            std::lock_guard<std::mutex> lock(g_mu);
            u = g_udp;
        }
        if (u)
            nw_connection_send(u, dispatch_data_create(data, len, nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT),
                               NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t) {});
    }
    send_bytes(data, len);  // TCP too: the reliable copy
}
}  // namespace

void t3_versus_start(bool host, const std::string &disc_sha1) {
    t3_versus_stop();
    if (!g_q)
        g_q = dispatch_queue_create("t3.versus", DISPATCH_QUEUE_SERIAL);
    g_host = host;
    g_sha1 = disc_sha1;
    g_card_ok = false;
    g_own_aspect = t3_versus_own_aspect();  // here, on the main thread (the launcher's button)
    g_peer_ok = false;
    const unsigned session = ++g_session;
    dispatch_async(g_q, ^{
      g_rx.clear();
      host ? start_host(session) : start_join(session);
    });
    set_state(T3VersusState::Searching, host ? "Starting to host…" : "Starting to look for a host…");
}

void t3_versus_stop() {
    ++g_session;
    if (g_listener) nw_listener_cancel(g_listener);
    if (g_browser) nw_browser_cancel(g_browser);
    if (g_ulistener) nw_listener_cancel(g_ulistener);
    g_listener = nil;
    g_browser = nil;
    g_ulistener = nil;
    g_udp_ready = false;
    {
        std::lock_guard<std::mutex> lock(g_mu);
        if (g_conn) nw_connection_cancel(g_conn);
        g_conn = nil;
        if (g_udp) nw_connection_cancel(g_udp);
        g_udp = nil;
    }
    t3_lockstep_end();
    g_peer_ok = false;
    set_state(T3VersusState::Idle, "");
}

T3VersusState t3_versus_state() { return g_state; }

std::string t3_versus_session_aspect() {
    std::lock_guard<std::mutex> lock(g_mu);
    return g_session_aspect;
}

std::string t3_versus_status_text() {
    std::lock_guard<std::mutex> lock(g_mu);
    return g_text;
}

bool t3_versus_session_pending() { return g_state == T3VersusState::Ready && g_peer_ok && g_card_ok; }

void t3_versus_begin_lockstep() {
    if (!t3_versus_session_pending())
        return;
    // Both devices press Play on their own; the first frames wait for the peer's first input, so they start
    // together within the link's latency, and each boots from power-on identically.
    t3_ios_log_multiplayer();
    t3_lockstep_begin(g_host ? 0 : 1, 3, lockstep_send, nullptr);  // 3 frames: ~50 ms of link jitter absorbed
}
