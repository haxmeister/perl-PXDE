#!/bin/sh
# Test the unified shell on a private X display, not the host desktop.
set -eu
die() { printf '%s\n' "$*" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || die "Run as your desktop user, not root"
[ -n "${DISPLAY:-}" ] || die "Run from an existing X11 desktop"
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
number=${1:-101}
screen=${2:-1280x800}
[ "$#" -lt 1 ] || shift
[ "$#" -lt 1 ] || shift
case "$number" in ''|*[!0-9]*) die "Display number must be numeric";; esac
case "$screen" in ''|*[!0-9x]*) die "Use WIDTHxHEIGHT";; esac
case "$DISPLAY" in ":$number"|":$number."*|"unix:$number"|"unix:$number."*) die "Choose a different display";; esac
[ ! -e "/tmp/.X$number-lock" ] && [ ! -e "/tmp/.X11-unix/X$number" ] ||
    die "Display :$number is in use"
for program in Xephyr xauth xdpyinfo mcookie timeout dbus-run-session xfwm4 xprop xterm perl; do
    command -v "$program" >/dev/null 2>&1 || die "Missing program: $program"
done
perl -MPXDE::Desktop::X11 -MPXDE::Panel::X11 -e 1 ||
    die "Install the PXDE desktop and panel libraries, or set PERL5LIB to their source lib folders"
base=$(mktemp -d /tmp/pxde-shell.XXXXXXXX)
xephyr=
cleanup() {
    if [ -n "$xephyr" ]; then
        kill "$xephyr" 2>/dev/null || :
        wait "$xephyr" 2>/dev/null || :
    fi
    rm -rf -- "$base"
}
trap cleanup 0
trap 'exit 130' INT
trap 'exit 143' TERM HUP
umask 077
mkdir "$base/home" "$base/config" "$base/cache" "$base/data" "$base/runtime" "$base/system"
touch "$base/authority"
xauth -f "$base/authority" add ":$number" MIT-MAGIC-COOKIE-1 "$(mcookie)"
Xephyr ":$number" -screen "$screen" -nolisten tcp -noreset \
    -auth "$base/authority" >"$base/xephyr.log" 2>&1 &
xephyr=$!
ready=0
for attempt in $(seq 1 100); do
    kill -0 "$xephyr" 2>/dev/null || { cat "$base/xephyr.log" >&2; die "Xephyr stopped"; }
    if DISPLAY=":$number" XAUTHORITY="$base/authority" timeout 1 xdpyinfo >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 0.1
done
[ "$ready" -eq 1 ] || die "Xephyr did not become ready"
printf 'Private display :%s, size %s (software OpenGL)\n' "$number" "$screen"
printf 'Use Quit in the shell or Ctrl+C in this terminal to stop.\n'
# Only clients in the nested display receive the private environment.
env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_SESSION_BUS_PID -u DBUS_STARTER_ADDRESS \
    -u DBUS_STARTER_BUS_TYPE -u SESSION_MANAGER -u WAYLAND_DISPLAY \
    -u XDG_ACTIVATION_TOKEN -u DESKTOP_STARTUP_ID \
    HOME="$base/home" XDG_CONFIG_HOME="$base/config" XDG_CONFIG_DIRS="$base/system" \
    XDG_CACHE_HOME="$base/cache" XDG_DATA_HOME="$base/data" XDG_RUNTIME_DIR="$base/runtime" \
    DISPLAY=":$number" XAUTHORITY="$base/authority" SDL_VIDEO_DRIVER=x11 \
    LIBGL_ALWAYS_SOFTWARE=1 \
    dbus-run-session -- sh -c '
        set -eu
        wm= terminal=
        cleanup() {
            for pid in "$terminal" "$wm"; do
                if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || :; fi
            done
            for pid in "$terminal" "$wm"; do
                if [ -n "$pid" ]; then wait "$pid" 2>/dev/null || :; fi
            done
        }
        trap cleanup 0
        trap "exit 130" INT
        trap "exit 143" TERM HUP
        xfwm4 --compositor=off &
        wm=$!
        ready=0
        for attempt in $(seq 1 100); do
            kill -0 "$wm" 2>/dev/null || { echo "XFWM4 stopped" >&2; exit 1; }
            if timeout 1 xprop -root _NET_SUPPORTING_WM_CHECK 2>/dev/null |
                grep -Eq "window id # 0x[1-9a-fA-F][0-9a-fA-F]*"; then
                ready=1
                break
            fi
            sleep 0.1
        done
        [ "$ready" -eq 1 ] || { echo "XFWM4 did not become ready" >&2; exit 1; }
        xterm -title "PXDE stacking test" -geometry 70x20+180+100 &
        terminal=$!
        script=$1; shift
        perl "$script" --desktop "$@"
    ' sh "$here/shell.pl" "$@"
