#!/bin/sh
# Runs the iOS app's code on this Mac (Mac Catalyst build, port/build-catalyst): the real Metal renderer, presenter,
# MetalFX and HD textures on the Mac's GPU, before anything goes to a phone. Debug server on :4370 (tools/t3_drive.py).
#   tools/t3_mac_ios_test.sh start            launch (autoplay past the launcher)
#   tools/t3_mac_ios_test.sh shot <out.png>   the next presented frame, as shown
#   tools/t3_mac_ios_test.sh log              the run's log
#   tools/t3_mac_ios_test.sh stop
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/port/build-catalyst/Tekken_3_HD.app"
RUN="${T3_TEST_DIR:-/tmp/t3-mac-ios-test}"
case "$1" in
start)
    pkill -f Tekken_3_HD; sleep 1
    mkdir -p "$RUN/home/Documents" "$RUN/shots"
    # the iOS layout (files at the bundle root) inside the Mac bundle
    [ -e "$APP/Contents/Resources" ] || ln -s MacOS "$APP/Contents/Resources"
    for f in "$APP"/Contents/MacOS/*; do b=$(basename "$f"); [ -e "$APP/$b" ] || ln -s "Contents/MacOS/$b" "$APP/$b"; done
    cd "$APP/Contents/MacOS" && CFFIXED_USER_HOME="$RUN/home" T3_SHOT_DIR="$RUN/shots" T3_AUTOPLAY=1 T3_LOG_CONSOLE=1 T3_TEST_WINDOW="${T3_TEST_WINDOW:-}" T3_FX_SCALE="${T3_FX_SCALE:-}" T3_PRIM_DIAG=1 T3_LL_DIAG=1 T3_NO_FX="${T3_NO_FX:-}" \
        ./Tekken_3_HD > "$RUN/run.log" 2>&1 &
    ;;
shot)
    rm -f "$RUN/shots/shot.png"; touch "$RUN/shots/shot"
    for i in $(seq 1 50); do [ -s "$RUN/shots/shot.png" ] && break; sleep 0.1; done
    sleep 0.3; cp "$RUN/shots/shot.png" "$2" && echo "$2"
    ;;
log) grep -v libMTLHud "$RUN/run.log" ;;
stop) pkill -f Tekken_3_HD ;;
esac
