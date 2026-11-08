// ios_versus.h - two-device versus over Network.framework (ios_versus.mm). The launcher finds the other device,
// both check they hold the same disc, then each starts the game from power-on in lockstep (mods/src/t3_lockstep.c).
#pragma once

#include <string>

enum class T3VersusState { Idle, Searching, Connecting, Verifying, Ready, Refused, Failed };

// Host (player 1) advertises, Join (player 2) browses and connects to the first host it finds. disc_sha1: this
// device's data-track SHA-1 (ios_disc.mm), compared with the peer's before anything else is sent.
void t3_versus_start(bool host, const std::string &disc_sha1);
void t3_versus_stop();
T3VersusState t3_versus_state();
std::string t3_versus_status_text();  // for the launcher ("Looking for a host…", "Connected to iPad")
bool t3_versus_session_pending();     // Ready: the next game start is a versus session

// Called as the game starts (after the launcher): arms lockstep with the connected peer.
void t3_versus_begin_lockstep();
// Versus: the picture shape both games use (the host's): "W:H". Widescreen's width changes the game's projection
// maths, so two screens of different shapes would play two different games.
std::string t3_versus_session_aspect();
std::string t3_versus_own_aspect();  // this device's own: its screen's W:H, or "4:3" with widescreen off (ios_host.mm)
